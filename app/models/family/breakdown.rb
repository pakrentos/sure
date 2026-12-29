# frozen_string_literal: true

# The family's money by who owns the accounts: net worth now, income and
# spending over a period, for everyone together and for each owner.
#
# It counts the same accounts as the rest of the dashboard, so the owners add up
# to the total. Spending belongs to whoever's account paid for it.
class Family::Breakdown
  # owner is nil for everyone together. A whole family's accounts may include
  # some without an owner; they are in the total only.
  Share = Data.define(:owner, :net_worth, :income, :expense, :account_ids) do
    def total? = owner.nil?
    def balance = income - expense
  end

  def initialize(family, user:, period:, balance_sheet: nil, statement: nil)
    @family = family
    @user = user
    @period = period
    @balance_sheet = balance_sheet || BalanceSheet.new(family, user: user)
    @statement = statement || IncomeStatement.new(family, user: user)
  end

  # One person has nothing to break down.
  def available?
    owners.many?
  end

  def shares
    @shares ||= [ nil, *owners ].map { |owner| share_of(owner) }
  end

  private
    attr_reader :family, :user, :period, :balance_sheet, :statement

    def owners
      @owners ||= family.users.where(id: rows.map(&:owner_id).uniq).sort_by { |owner| [ owner.id == user&.id ? 0 : 1, owner.created_at ] }
    end

    def rows
      @rows ||= balance_sheet.account_groups.flat_map(&:accounts).then { |all| BalanceSheet::ClassificationGroup.counted_accounts(all) }
    end

    def share_of(owner)
      own = owner ? rows.select { |row| row.owner_id == owner.id } : rows
      eligible = statement.eligible_accounts.to_a.select { |account| owner.nil? || account.owner_id == owner.id }.map { |account| account.id.to_s }
      # No ids would mean no filter, that is, everyone's money.
      totals = statement.totals_for(period, account_ids: eligible) if eligible.any?
      zero = Money.new(0, family.currency)
      worth = own.sum { |row| row.classification == "liability" ? -row.converted_balance : row.converted_balance }

      Share.new(owner: owner, net_worth: Money.new(worth, family.currency), income: totals&.income_money || zero, expense: totals&.expense_money || zero, account_ids: eligible)
    end
end
