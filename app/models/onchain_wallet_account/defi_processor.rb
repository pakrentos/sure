# frozen_string_literal: true

# Writes the DeFi positions of one address into the account linked to it: a
# holding per protocol and their sum as the balance.
#
# A position has no unit price of its own, so a unit is one US dollar of net
# value and the quantity is that value. A day's snapshot stays as it was read,
# which is the only history there is.
class OnchainWalletAccount::DefiProcessor
  TICKER_PREFIX = "DEFI:"

  # The index's own ids for networks, where they are not already their names.
  CHAIN_NAMES = {
    "eth" => "Ethereum", "op" => "Optimism", "arb" => "Arbitrum", "matic" => "Polygon", "xdai" => "Gnosis",
    "scrl" => "Scroll", "bsc" => "BNB Chain", "avax" => "Avalanche", "era" => "zkSync", "uni" => "Unichain"
  }.freeze

  attr_reader :onchain_wallet_account

  def initialize(onchain_wallet_account)
    @onchain_wallet_account = onchain_wallet_account
  end

  def process
    return unless account

    rate = usd_rate
    # Without a rate the value is unknown, not zero: keep what is there.
    return report_missing_rate if rate.nil?

    Account.transaction do
      current = positions.map { |position| import_holding(security_for(position), position["usd"].to_d, rate) }
      close_missing(current, rate)

      account.update!(balance: total_at(rate), cash_balance: 0, currency: currency)
      onchain_wallet_account.update!(current_balance: total_at(rate))
    end
  end

  # Positions that did not change are still worth a different amount once the
  # exchange rate moves.
  # @return [Boolean] whether the value changed
  def revalue
    return false unless account

    rate = usd_rate
    return false if rate.nil?
    return false if total_at(rate) == account.balance && currency == account.currency

    Account.transaction do
      process
      account.sync_later
    end
    true
  end

  # Positions have no transfers to repair.
  def repair_display_only_movements
    0
  end

  private
    def account
      onchain_wallet_account.current_account
    end

    def currency
      onchain_wallet_account.currency.presence || account.currency
    end

    def positions
      Array(onchain_wallet_account.raw_payload&.dig("details"))
    end

    def total_at(rate)
      (positions.sum(0.to_d) { |position| position["usd"].to_d } * rate).round(4)
    end

    def usd_rate
      return 1.to_d if currency.to_s.upcase == Onchain::Pricing::PRICE_CURRENCY

      ExchangeRate.find_or_fetch_rate(from: Onchain::Pricing::PRICE_CURRENCY, to: currency, date: Date.current)&.rate&.to_d
    end

    # Offline, so no market data provider is ever asked about it.
    def security_for(position)
      chain = position["chain"].to_s
      name = "#{position["name"]} (#{CHAIN_NAMES.fetch(chain, chain.titleize)})"

      Security.find_or_create_by!(ticker: "#{TICKER_PREFIX}#{position["id"]}".upcase) do |security|
        security.name = name
        security.offline = true
      end
    end

    # A protocol the address has left keeps its past days and gets a zero for
    # today: without it the last reading would go on standing for the present.
    def close_missing(current, rate)
      latest = provider_holdings.where(date: ...Date.current).maximum(:date)
      stale = provider_holdings.where(date: [ latest, Date.current ].compact).where("holdings.qty <> 0").where.not(security_id: current.map(&:id))

      stale.includes(:security).map(&:security).uniq.each { |security| import_holding(security, 0.to_d, rate) }
    end

    def provider_holdings
      account.holdings.where(account_provider_id: onchain_wallet_account.account_provider.id)
    end

    def import_holding(security, usd, rate)
      Account::ProviderImportAdapter.new(account).import_holding(
        security: security,
        quantity: usd,
        amount: (usd * rate).round(4),
        currency: currency,
        date: Date.current,
        price: rate,
        external_id: "onchain_#{onchain_wallet_account.id}_#{security.id}_#{Date.current}",
        account_provider_id: onchain_wallet_account.account_provider.id,
        source: OnchainWalletAccount::Processor::SOURCE
      )
      security
    end

    def report_missing_rate
      DebugLogEntry.capture(
        category: "provider_sync_error",
        level: "warn",
        message: "DeFi positions kept their last value: no USD exchange rate",
        source: self.class.name,
        provider_key: "onchain_wallet",
        family: onchain_wallet_account.onchain_wallet_item.family,
        account: account,
        metadata: { onchain_wallet_account_id: onchain_wallet_account.id, currency: currency }
      )
    end
end
