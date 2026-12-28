# frozen_string_literal: true

# A transfer of coins in or out of a tracked wallet, and what it was for.
#
# The wallet books every transfer as a trade at amount 0, which moves the
# quantity and nothing else. That is right for coins moved between one's own
# wallets or swapped for others, and wrong for a salary or a payment. So a
# movement can be settled as a "flow": the trade then carries the coins' value
# on the day, and a transaction of the opposite amount beside it carries the
# category. Cash stays at zero, and reports and budgets read the transaction
# like any other. Coins handed to a person who pays for them in money are "paid":
# still nothing for the trade, and the payment stops being income (see Payments).
#
# Everything is kept in the trade's `extra`, under NAMESPACE: who was on the
# other side, as the chain reports it, and what was chosen. A choice made with
# "always" is the rule for that address; there is no separate list of rules.
class OnchainMovement
  NAMESPACE = "onchain"
  TREATMENTS = %w[flow own exchange paid debt].freeze
  CHOICE_KEYS = %w[treatment category_id tag_id payment_id by always].freeze

  # Payers change addresses, so a repeating payment is recognised by rhythm.
  REPEAT_DAYS = (20..45)
  REPEAT_RATIO = (0.5..2)

  # A multisig is a contract, yet what it sends is not a swap.
  MULTISIG = /safe|multisig/i

  attr_reader :entry

  class << self
    def for?(entryable)
      entryable.is_a?(Trade) && entryable.extra.to_h.key?(NAMESPACE)
    end

    # Movements in these accounts, newest first. Dust says nothing worth sorting.
    def entries(accounts)
      Entry.joins("INNER JOIN trades ON trades.id = entries.entryable_id AND entries.entryable_type = 'Trade'")
        .where(account_id: accounts.select(:id))
        .where("jsonb_exists(trades.extra, ?)", NAMESPACE)
        .order(date: :desc, created_at: :desc)
    end

    def unsorted(accounts, dust: 0)
      entries(accounts)
        .where("trades.extra #>> '{#{NAMESPACE},treatment}' IS NULL")
        .where("ABS(trades.qty * trades.price) >= ?", dust)
    end

    # One US dollar in the family's currency.
    def dust_for(family)
      return 1.to_d if family.currency == "USD"

      ExchangeRate.find_or_fetch_rate(from: "USD", to: family.currency, date: Date.current)&.rate&.to_d || 1.to_d
    end

    # What was not recognised when it was read may be by now: a rule was made,
    # a wallet added, an exchange reported the transfer.
    def settle_unsorted!(family)
      unsorted(family.accounts).includes(:account, :entryable).each { |entry| new(entry).settle! }
    end

    def short(address)
      address.present? && address.length > 12 ? "#{address.first(6)}…#{address.last(4)}" : address
    end
  end

  def initialize(entry)
    @entry = entry
  end

  def trade = entry.entryable
  def data = trade.extra.to_h.fetch(NAMESPACE, {})
  def treatment = data["treatment"]
  def counterparty = data["counterparty"]
  def counterparty_name = data["name"]
  def transaction_hash = data["hash"]
  def always? = data["always"] == true
  def incoming? = trade.qty.positive?
  def flow? = treatment == "flow"
  def paid? = treatment == "paid"
  def debt? = treatment == "debt"

  # Who lent the coins, or was lent them.
  def person
    @person ||= Debt.tags(family).find_by(id: data["tag_id"]) if data["tag_id"].present?
  end

  # "100 USDT"
  def coins
    "#{trade.qty.abs.round(8).to_s("F").delete_suffix(".0")} #{trade.security.ticker.delete_prefix(Onchain::SecurityResolver::TICKER_PREFIX)}"
  end

  # The bank or cash entry the coins were exchanged for.
  def payment
    return nil if data["payment_id"].blank?

    @payment ||= Entry.where(account_id: family.accounts.select(:id)).find_by(id: data["payment_id"])
  end

  # What went to the same address, or came from it, at about the same time and
  # is not explained yet, or is by the same payment.
  def companions
    return [] if counterparty.blank?

    @companions ||= self.class.entries(family.accounts)
      .where.not(id: entry.id).where(date: entry.date - 1..entry.date + 1)
      .where(incoming? ? "trades.qty > 0" : "trades.qty < 0")
      .where("trades.extra #>> '{#{NAMESPACE},counterparty}' = ?", counterparty)
      .includes(:account, entryable: :security).map { |other| self.class.new(other) }
      .select { |other| other.treatment.nil? || (payment && other.data["payment_id"] == payment.id) }
  end

  def category
    return nil if data["category_id"].blank?

    @category ||= family.categories.find_by(id: data["category_id"])
  end

  def value
    Money.new((trade.qty.abs * trade.price.to_d).round(4), entry.currency)
  end

  # What the trade's amount is with the movement settled as it is: the coins'
  # value for a flow or a debt, nothing for a transfer or a swap.
  def trade_amount
    flow? || debt? ? value.amount * (incoming? ? 1 : -1) : 0.to_d
  end

  # Records what the chain reports and settles the movement by the first of:
  # the user's own choice, a rule for the address, what can be told for certain.
  def settle!(facts = {})
    settled = data.merge(facts.stringify_keys)
    settled = settled.except(*CHOICE_KEYS).merge(rule_for(settled) || certain_for(settled) || {}) unless settled["by"] == "user"
    write!(settled)
  end

  # The user's choice. A blank treatment takes it back. Each payment is for its
  # own coins, so "paid" is never a rule for the address.
  def choose!(treatment:, category_id: nil, payment: nil, tag: nil, always: false)
    raise ArgumentError, "Unknown treatment: #{treatment}" if treatment.present? && TREATMENTS.exclude?(treatment)
    raise ArgumentError, "No payment" if treatment == "paid" && payment.nil?
    raise ArgumentError, "No person" if treatment == "debt" && tag.nil?

    category_id = family.categories.find(category_id).id if treatment == "flow" && category_id.present?
    facts = data.except(*CHOICE_KEYS)

    Entry.transaction do
      if treatment.blank?
        write!(facts)
      else
        write!(facts.merge({
          "treatment" => treatment, "category_id" => (category_id if treatment == "flow"), "by" => "user",
          "payment_id" => (payment.id if treatment == "paid"),
          "tag_id" => (tag.id if treatment == "debt"),
          "always" => (true if always && counterparty.present? && treatment != "paid")
        }.compact_blank))
        settle_others! if always?
      end
    end
  end

  # The category of a payment that looks like the previous one of its kind:
  # about a month apart, of a similar size, whoever sent it.
  def suggested_category
    return nil if treatment.present? || data["contract"] || !incoming?

    dates = REPEAT_DAYS.minmax.then { |near, far| [ entry.date - far..entry.date - near, entry.date + near..entry.date + far ] }
    match = self.class.entries(family.accounts)
      .where(date: dates).where("trades.qty > 0")
      .where("trades.extra #>> '{#{NAMESPACE},treatment}' = 'flow'")
      .includes(:entryable, :account)
      .find { |other| REPEAT_RATIO.cover?(value.amount / self.class.new(other).value.amount) }

    self.class.new(match).category if match
  end

  def explorer_url
    chain = entry.account.account_providers.filter_map { |link| link.provider.try(:chain) }.first
    base = Onchain::Chains.find(chain)&.adapter_options&.dig(:explorer_url)

    "#{base}/tx/#{transaction_hash}" if base && transaction_hash
  end

  private
    def family = entry.account.family

    def rule_for(settled)
      return nil if settled["counterparty"].blank?

      rule = Trade.joins(:entry)
        .where(entries: { account_id: family.accounts.select(:id) })
        .where("trades.extra @> ?", { NAMESPACE => { counterparty: settled["counterparty"], always: true } }.to_json)
        .where(incoming? ? "trades.qty > 0" : "trades.qty < 0")
        .order(updated_at: :desc).first

      rule && rule.extra[NAMESPACE].slice("treatment", "category_id", "tag_id").merge("by" => "rule")
    end

    def certain_for(settled)
      treatment = if own_address?(settled["counterparty"]) || on_exchange?(settled["hash"])
        "own"
      elsif settled["contract"] && !settled["name"].to_s.match?(MULTISIG)
        "exchange"
      end

      treatment && { "treatment" => treatment, "by" => "auto" }
    end

    def own_address?(address)
      address.present? && OnchainWalletAccount.joins(:onchain_wallet_item)
        .where(onchain_wallet_items: { family_id: family.id }, wallet_address: address).exists?
    end

    # The exchange's own list of deposits and withdrawals names the transaction,
    # which an address cannot do: a hot wallet pays strangers too.
    def on_exchange?(hash)
      hash.present? && BinanceAccount.joins(:binance_item).where(binance_items: { family_id: family.id })
        .any? { |account| account.raw_transactions_payload.to_h.fetch("chain", {}).key?(hash.downcase) }
    end

    def settle_others!
      self.class.entries(family.accounts)
        .where.not(id: entry.id)
        .where("trades.extra #>> '{#{NAMESPACE},counterparty}' = ?", counterparty)
        .includes(:account, :entryable)
        .each { |other| self.class.new(other).settle! }
    end

    def write!(settled)
      recategorized = settled["category_id"] != data["category_id"]
      released = payment if settled["payment_id"] != data["payment_id"]
      @category = @payment = @person = nil

      Entry.transaction do
        trade.update!(extra: trade.extra.to_h.merge(NAMESPACE => settled))
        entry.update!(amount: trade_amount)
        (flow? || debt?) && !entry.amount.zero? ? write_flow!(recategorized) : flow_scope.destroy_all
        Payments.release!(released, self) if released
        Payments.attach!(payment, self) if payment && Payments.notes(payment)[entry.id] != coins
      end
    end

    # The category is only written when the choice changes, so one the user sets
    # on the transaction itself stays.
    def write_flow!(recategorized)
      flow = flow_scope.first || flow_scope.build(entryable: Transaction.new)
      flow.entryable.category_id = settled_category_id if flow.new_record? || recategorized
      flow.assign_attributes(date: entry.date, amount: -entry.amount, currency: entry.currency, name: flow_name, excluded: debt?)
      flow.entryable.tag_ids = flow.entryable.tag_ids - Debt.tags(family).pluck(:id) + [ person&.id ].compact
      flow.entryable.save! if flow.persisted?
      flow.save!
    end

    def settled_category_id = category&.id

    def flow_scope
      entry.account.entries.where(source: entry.source, external_id: "#{entry.external_id}_flow")
    end

    def flow_name
      other = counterparty_name.presence || self.class.short(counterparty)

      [ coins, other ].compact_blank.join(incoming? ? " ← " : " → ")
    end
end
