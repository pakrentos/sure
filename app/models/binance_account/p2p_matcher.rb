# frozen_string_literal: true

# Links the fiat side of a Binance P2P trade to the bank transaction that
# received or sent the money.
#
# Selling coins to a person and getting paid to a bank card is moving one's own
# money. Unlinked, the bank side reads as income and the exchange side as
# spending. The order's total and the payment can differ by the change someone
# did not bother with, which is why the ordinary matcher does not see them.
class BinanceAccount::P2pMatcher
  EXTERNAL_ID = "binance_p2p_%_funding"
  # How far apart the two amounts may be: a unit of the currency, or 0.1%.
  TOLERANCE_SQL = "GREATEST(1, ABS(leg.amount) * 0.001)"

  def self.leg?(entry)
    entry.source == "binance" && entry.external_id.to_s.match?(/\Abinance_p2p_.*_funding\z/)
  end

  def self.within_tolerance?(one, other)
    (one.amount + other.amount).abs <= [ 1.to_d, one.amount.abs * 0.001.to_d ].max
  end

  def initialize(family)
    @family = family
  end

  def match!
    return if legs.none?

    book_as_movements
    taken = Set.new
    pairs.each do |leg_id, bank_id|
      next if taken.include?(leg_id) || taken.include?(bank_id)

      link!(Transaction.find(leg_id), Transaction.find(bank_id))
      taken << leg_id << bank_id
    end
  end

  private
    attr_reader :family

    def legs
      Entry.where(account_id: family.accounts.select(:id), entryable_type: "Transaction", source: "binance")
        .where("entries.external_id LIKE ?", EXTERNAL_ID)
    end

    # Money going to or from a bank is neither spending nor income even when
    # the bank itself is not in the app.
    def book_as_movements
      standard = legs.joins("INNER JOIN transactions ON transactions.id = entries.entryable_id").where(transactions: { kind: "standard" })
      ids = standard.pluck(:id, :entryable_id)
      return if ids.empty?

      Transaction.where(id: ids.map(&:last)).update_all(kind: "funds_movement")
      Entry.where(id: ids.map(&:first)).touch_all
    end

    # Closest amount first, then closest day.
    def pairs
      Entry.connection.select_rows(Entry.sanitize_sql_array([ <<~SQL, { family_id: family.id, external_id: EXTERNAL_ID } ]))
        SELECT leg.entryable_id, bank.entryable_id
        FROM entries leg
        JOIN accounts exchange ON exchange.id = leg.account_id AND exchange.family_id = :family_id
        JOIN accounts holder ON holder.family_id = :family_id AND holder.accountable_type = 'Depository'
        JOIN entries bank ON bank.account_id = holder.id AND bank.entryable_type = 'Transaction'
          AND bank.currency = leg.currency AND SIGN(bank.amount) = -SIGN(leg.amount) AND NOT bank.excluded
          AND bank.date BETWEEN leg.date - 1 AND leg.date + 3
          AND ABS(bank.amount + leg.amount) <= #{TOLERANCE_SQL}
        WHERE leg.entryable_type = 'Transaction' AND leg.source = 'binance' AND leg.external_id LIKE :external_id
          AND NOT EXISTS (SELECT 1 FROM transfers t WHERE t.status = 'confirmed'
            AND (t.inflow_transaction_id IN (leg.entryable_id, bank.entryable_id) OR t.outflow_transaction_id IN (leg.entryable_id, bank.entryable_id)))
          AND NOT EXISTS (SELECT 1 FROM rejected_transfers r
            WHERE (r.inflow_transaction_id = leg.entryable_id AND r.outflow_transaction_id = bank.entryable_id)
               OR (r.inflow_transaction_id = bank.entryable_id AND r.outflow_transaction_id = leg.entryable_id))
        ORDER BY ABS(bank.amount + leg.amount), ABS(bank.date - leg.date), leg.date
      SQL
    end

    def link!(leg, bank)
      inflow, outflow = leg.entry.amount.negative? ? [ leg, bank ] : [ bank, leg ]

      Transfer.transaction do
        guesses = Transfer.pending.where(inflow_transaction: [ leg, bank ]).or(Transfer.pending.where(outflow_transaction: [ leg, bank ])).to_a
        same, others = guesses.partition { |guess| guess.inflow_transaction_id == inflow.id && guess.outflow_transaction_id == outflow.id }
        others.each(&:destroy!)
        (same.first || Transfer.create!(inflow_transaction: inflow, outflow_transaction: outflow)).confirm!
      end
    end
end
