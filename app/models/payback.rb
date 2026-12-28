# frozen_string_literal: true

# What a purchase cost after others paid their part: a shop's refund, friends
# chipping in, or a share someone still owes.
#
# The purchase is split into one's own part, which keeps its category, and the
# rest, which is excluded. Money that came back is excluded too, so it is not
# income. The parts add up to the purchase, and balances never move.
#
# The shares are kept on the purchase and each repayment remembers its purchase,
# both in `extra` under KEY. The split is worked out from them every time.
class Payback
  KEY = "payback"

  class Error < StandardError; end

  attr_reader :purchase

  def self.purchase_of(repayment)
    id = repayment.entryable.extra.to_h.dig(KEY, "purchase_id")

    Entry.where(account_id: repayment.account.family.accounts.select(:id)).find_by(id: id) if id
  end

  def initialize(entry)
    @purchase = entry.split_child? ? entry.parent_entry : entry
  end

  # A split made by hand is the user's own; it is not rebuilt.
  def available?
    return parts.all? { |part| part.entryable.extra.to_h.key?(KEY) } if purchase.split_parent?

    purchase.amount.positive? && purchase.entryable.splittable?
  end

  def repayments
    self.class.linked(family.accounts)
      .where("transactions.extra #>> '{#{KEY},purchase_id}' = ?", purchase.id)
      .includes(:account, :entryable).order(:date)
  end

  # { tag id => amount } of what people owe for it.
  def shares
    purchase.entryable.extra.to_h.dig(KEY, "shares").to_h.transform_values(&:to_d)
  end

  # Purchases a repayment may be for: the same shop's and those others already
  # chipped in for come first, then the nearest days.
  def self.purchases_for(repayment, accounts, wide: false)
    found = transactions(accounts).where("entries.amount > 0").where(parent_entry_id: nil)
      .where(date: repayment.date - 90..repayment.date + 3).to_a
    split = Entry.split_parent_ids_among(found.map(&:id))
    paid_back = linked(repayment.account.family.accounts).pluck(Arel.sql("transactions.extra #>> '{#{KEY},purchase_id}'")).to_set
    found.select! { |entry| split.include?(entry.id) ? new(entry).available? : entry.entryable.splittable? }
    return found.sort_by(&:date).reverse if wide

    shop = shop_in(repayment.name)
    [ purchase_of(repayment), *found.sort_by { |entry|
      [ shop && shop_in(entry.name) == shop ? 0 : 1, entry.currency == repayment.currency ? 0 : 1,
        paid_back.include?(entry.id) ? 0 : 1, entry.amount >= -repayment.amount ? 0 : 1, (repayment.date - entry.date).abs ]
    }.first(12) ].compact.uniq
  end

  # "ANTHROPIC* CLAUDE SUB" and "ANTHROPIC, USA" are one shop. People's names,
  # which end with an initial, say nothing.
  def self.shop_in(name)
    name[/\p{L}{4,}/]&.downcase unless name.match?(/\s\p{L}\.?\z/)
  end

  def self.linked(accounts)
    Entry.joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
      .where(account_id: accounts.select(:id)).where("transactions.extra #>> '{#{KEY},purchase_id}' IS NOT NULL")
  end

  # Money of the following two months that may have come back for the purchase.
  def repayments_offered(accounts)
    found = self.class.transactions(accounts).where("entries.amount < 0").where(excluded: false, parent_entry_id: nil)
      .where(date: purchase.date - 3..purchase.date + 60)
      .where("entries.currency <> ? OR -entries.amount BETWEEN ? AND ?", purchase.currency, purchase.amount * 0.02.to_d, purchase.amount * 1.1.to_d)
      .order(:date).limit(60).to_a

    (repayments.to_a + found).uniq
  end

  def self.transactions(accounts)
    Entry.joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
      .where(account_id: accounts.select(:id)).where(transactions: { kind: "standard" }).not_excluded_or_split_parent
      .includes(:account, :entryable)
  end

  # Shares left without an amount are equal, one's own included.
  def even_out(amounts)
    blank = amounts.select { |_tag_id, amount| amount.nil? }.keys
    each = ((purchase.amount - amounts.values.compact.sum) / (blank.size + 1)).floor(2)

    amounts.merge(blank.index_with { each })
  end

  def attach!(repayment)
    raise Error, "Not money that came back" unless repayment.amount.negative? && repayment.entryable.is_a?(Transaction)

    previous = self.class.purchase_of(repayment)
    return if previous == purchase
    raise Error, "Already explained" unless previous || repayment.entryable.splittable?

    change! do
      write(repayment.entryable, "purchase_id" => purchase.id)
      repayment.update!(excluded: true)
      repayment.mark_user_modified!
    end
    self.class.new(previous).rebuild! if previous
  end

  def detach!(repayment)
    raise Error, "Not linked here" unless self.class.purchase_of(repayment) == purchase

    change! do
      write(repayment.entryable, nil)
      repayment.update!(excluded: false)
    end
  end

  def share!(amounts)
    amounts = amounts.transform_values(&:to_d).select { |_tag_id, amount| amount.nonzero? }
    raise Error, "Shares do not fit the purchase" if amounts.values.any?(&:negative?) || amounts.values.sum > purchase.amount

    ids = family.tags.where(id: amounts.keys).pluck(:id)
    raise Error, "Unknown person" unless ids.size == amounts.size

    change! { write(purchase.entryable, amounts.any? ? { "shares" => amounts.transform_values(&:to_s) } : nil) }
  end

  def rebuild!
    change! { }
  end

  # What is left as one's own spending.
  def own
    purchase.amount - shares.values.sum - returned
  end

  # More than the purchase cannot come back; the rest of it explains nothing.
  def returned
    [ repaid, purchase.amount - shares.values.sum ].min
  end

  private
    def family = purchase.account.family
    def parts = purchase.child_entries.includes(:entryable).to_a

    def repaid
      repayments.reload.sum(0.to_d) do |entry|
        Money.new(-entry.amount, entry.currency).exchange_to(purchase.currency, date: entry.date).amount.round(2)
      end
    end

    def change!
      Entry.transaction do
        purchase.lock!
        raise Error, "Not a purchase that can be split" unless available?

        kept = parts.find { |part| part.entryable.extra.dig(KEY, "part") == "own" }&.entryable || purchase.entryable
        yield
        split!(kept)
      end
    end

    def split!(kept)
      closed = parts.select { |part| part.entryable.extra.dig(Debt::KEY, "closed") }.flat_map { |part| part.entryable.tag_ids }
      own_part = { name: purchase.name, category_id: kept.category_id, merchant_id: kept.merchant_id, tag_ids: kept.tag_ids }
      purchase.unsplit! if purchase.split_parent?
      return if own == purchase.amount

      people = family.tags.where(id: shares.keys).index_by(&:id)
      wanted = [ [ "own", own_part.merge(amount: own) ], [ "returned", { name: purchase.name, category_id: kept.category_id, amount: returned, excluded: true } ] ]
      wanted += shares.map { |id, amount| [ "share", { name: purchase.name, category_id: kept.category_id, amount: amount, tag_ids: [ people.fetch(id).id ], excluded: true } ] }
      wanted.reject! { |_part, attributes| attributes[:amount].zero? }

      purchase.split!(wanted.map(&:last)).zip(wanted) do |child, (part, attributes)|
        write(child.entryable, "part" => part)
        Debt.close!(child.entryable) if part == "share" && closed.intersect?(attributes[:tag_ids])
      end
    end

    def write(transaction, value)
      extra = transaction.extra.to_h.except(KEY)
      transaction.update!(extra: value ? extra.merge(KEY => value) : extra)
    end
end
