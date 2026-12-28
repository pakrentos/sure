# frozen_string_literal: true

# The money that changed hands for coins: handed to a person, who then paid to a
# card or in cash, or bought from one.
#
# The coins and the money are two halves of one exchange, so the money is
# neither income nor spending. A payment remembers the movements it was for in
# its transaction's `extra`; several movements can share one, since people send
# USDT and some ETH and get a single transfer back.
class OnchainMovement::Payments
  DAYS = 30
  # What a payment may be, next to the coins' value and day, to be offered at all.
  OFFERED = (0.8..1.25)
  OFFERED_DAYS = 10
  LIMIT = 8
  # Close enough to point at: 5%, within three days. The chain's day is UTC, so a
  # bank's is never earlier, and a refund of the day before is left alone.
  LIKELY_DISTANCE = 0.05
  LIKELY_DAYS = (0..3)

  class << self
    def attach!(payment, movement)
      update!(payment, notes(payment).merge(movement.entry.id => movement.coins))
    end

    def release!(payment, movement)
      update!(payment, notes(payment).except(movement.entry.id))
    end

    # { movement's entry id => "100 USDT" }
    def notes(payment)
      payment.entryable.extra.to_h.dig(OnchainMovement::NAMESPACE, "movements").to_h
    end

    # Cash leaves no trace of its own, so it is written down here, and goes when
    # the last movement lets go of it.
    def record_cash!(movement, account:, amount:)
      raise ArgumentError, "Not a positive amount" unless amount.positive?

      account.entries.create!(
        date: movement.entry.date, amount: movement.incoming? ? amount : -amount, currency: account.currency,
        name: I18n.t("onchain_movements.cash_entry", coins: movement.coins),
        source: movement.entry.source, external_id: "#{movement.entry.external_id}_cash_#{SecureRandom.hex(4)}",
        entryable: Transaction.new(kind: "funds_movement", extra: { OnchainMovement::NAMESPACE => { "recorded" => true } })
      )
    end

    private
      def update!(payment, movements)
        transaction = payment.entryable
        own = transaction.extra.to_h.fetch(OnchainMovement::NAMESPACE, {})
        return payment.destroy! if movements.empty? && own["recorded"]

        if movements.any?
          Transfer.pending.where(inflow_transaction: transaction).or(Transfer.pending.where(outflow_transaction: transaction)).destroy_all
          transaction.update!(kind: "funds_movement", extra: transaction.extra.to_h.merge(OnchainMovement::NAMESPACE => own.merge("movements" => movements)))
        else
          transaction.update!(kind: "standard", extra: transaction.extra.to_h.except(OnchainMovement::NAMESPACE))
        end
      end
  end

  # accounts: where the money may have come to or from.
  def initialize(accounts)
    @accounts = accounts.where(accountable_type: %w[Depository CreditCard])
    @values = {}
  end

  def find(id)
    scope.find(id)
  end

  def cash_accounts
    @accounts.where(accountable_type: "Depository", accountable_id: Depository.where(subtype: "cash").select(:id)).order(:name)
  end

  # Best first. With `wide`, everything of that month, newest first.
  def for(movement, wide: false)
    pool = nearby(movement)
    offered = if wide
      pool.sort_by(&:date).reverse
    else
      pool.select { |payment| (payment.date - movement.entry.date).abs <= OFFERED_DAYS && ratios(movement, payment).any? { |ratio| OFFERED.cover?(ratio) } }
        .sort_by { |payment| distance(movement, payment) + (payment.date - movement.entry.date).abs * 0.01 }.first(LIMIT)
    end

    [ movement.payment, *offered ].compact.uniq
  end

  def likely_for(movement)
    return nil if movement.treatment.present? || movement.data["contract"]

    self.for(movement).find do |payment|
      LIKELY_DAYS.cover?((payment.date - movement.entry.date).to_i) && distance(movement, payment) <= LIKELY_DISTANCE &&
        (payment.entryable.standard? || for_all?(movement, payment))
    end
  end

  # Whether the payment is for everything sent along rather than this alone.
  def for_all?(movement, payment)
    alone, together = ratios(movement, payment)
    together.present? && Math.log(together).abs < Math.log(alone).abs
  end

  private
    def scope
      Entry.joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
        .where(account_id: @accounts.select(:id), excluded: false)
        .where("transactions.kind = 'standard' OR jsonb_exists(transactions.extra, ?)", OnchainMovement::NAMESPACE)
        .where("NOT EXISTS (SELECT 1 FROM transfers t WHERE t.status = 'confirmed' AND transactions.id IN (t.inflow_transaction_id, t.outflow_transaction_id))")
        .includes(:account, :entryable)
    end

    # Coins out, money in, and the other way round.
    def nearby(movement)
      date = movement.entry.date
      scope.where(date: date - DAYS..date + DAYS).where(movement.incoming? ? "entries.amount > 0" : "entries.amount < 0").to_a
    end

    # The payment over the coins' value: this movement alone, then with what
    # was sent along, if anything was.
    def ratios(movement, payment)
      values_in(payment.currency, movement).map { |value| (payment.amount.abs / value).to_f }
    end

    def distance(movement, payment)
      ratios(movement, payment).map { |ratio| Math.log(ratio).abs }.min || Float::INFINITY
    end

    # Converting the coins needs one rate per currency; converting each payment
    # would need one per payment.
    def values_in(currency, movement)
      @values[[ movement.entry.id, currency ]] ||= begin
        along = movement.companions.sum { |other| other.value.amount }
        [ movement.value.amount, (movement.value.amount + along if along.positive?) ].compact
          .map { |amount| Money.new(amount, movement.entry.currency).exchange_to(currency, date: movement.entry.date).amount }
          .select(&:positive?)
      rescue Money::ConversionError
        []
      end
    end
end
