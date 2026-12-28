# frozen_string_literal: true

# What one person owes, or is owed.
#
# A person is a tag named "Долг: <name>", and their debt is everything excluded
# from reports under that tag: money lent and given back, and their shares of
# purchases (see Payback). Money out makes them owe more, money in less.
class Debt
  KEY = "debt"
  PREFIX = "Долг: "
  # A tag between two members of the family ("A ↔ B") is not anyone else's debt.
  WITHIN_FAMILY = "↔"
  COLOR = "#e99537"

  attr_reader :tag

  class << self
    def tags(family)
      family.tags.where("tags.name LIKE ?", "#{PREFIX}%").where.not("tags.name LIKE ?", "%#{WITHIN_FAMILY}%").order(:name)
    end

    def all(family, accounts)
      tags(family).map { |tag| new(tag, accounts) }
    end

    def person!(family, name)
      name = name.to_s.squish.delete_prefix(PREFIX)
      raise ArgumentError, "No name" if name.blank?

      family.tags.find_or_create_by!(name: "#{PREFIX}#{name}") { |tag| tag.color = COLOR }
    end

    # The whole transaction is money lent, borrowed or given back.
    def mark!(entry, tag)
      raise ArgumentError, "Not available" unless entry.entryable.splittable? || of(entry)

      Entry.transaction do
        entry.entryable.update!(tag_ids: others(entry) + [ tag.id ])
        entry.update!(excluded: true)
        entry.mark_user_modified!
      end
    end

    def unmark!(entry)
      Entry.transaction do
        entry.entryable.update!(tag_ids: others(entry))
        entry.update!(excluded: false)
      end
    end

    # The person a transaction is marked with, unless it is only a tag on
    # something that still counts, or a part of a purchase.
    def of(entry)
      tags(entry.account.family).find_by(id: entry.entryable.tag_ids) if entry.excluded? && !entry.split_child?
    end

    def close!(transaction, closed: true)
      extra = transaction.extra.to_h.except(KEY)
      transaction.update!(extra: closed ? extra.merge(KEY => { "closed" => true }) : extra)
    end

    private
      def others(entry)
        entry.entryable.tag_ids - tags(entry.account.family).pluck(:id)
      end
  end

  def initialize(tag, accounts)
    @tag = tag
    @accounts = accounts
  end

  def name = tag.name.delete_prefix(PREFIX)

  def entries
    Entry.excluding_split_parents
      .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
      .joins("INNER JOIN taggings ON taggings.taggable_id = entries.entryable_id AND taggings.taggable_type = 'Transaction' AND entries.entryable_type = 'Transaction'")
      .where(taggings: { tag_id: tag.id }, account_id: @accounts.select(:id), excluded: true)
      .order(date: :desc, created_at: :desc)
  end

  # { "RUB" => 500 }: positive is owed to us. Settled currencies are left out.
  def balances
    @balances ||= entries.where("transactions.extra #>> '{#{KEY},closed}' IS NULL").reorder(nil).group(:currency).sum(:amount).reject { |_currency, amount| amount.zero? }
  end

  def settled? = balances.empty?

  # Called even: what is left is forgiven, or is only the exchange rates. What
  # comes later opens a new account with them.
  def settle! = toggle!(true)
  def reopen! = toggle!(false)

  # Together, at today's rates; nil when a rate is missing.
  def total
    currency = tag.family.currency
    balances.sum(Money.new(0, currency)) { |code, amount| Money.new(amount, code).exchange_to(currency) }
  rescue Money::ConversionError
    nil
  end

  private
    def toggle!(closed)
      Entry.transaction { entries.includes(:entryable).each { |entry| self.class.close!(entry.entryable, closed: closed) } }
      @balances = nil
    end
end
