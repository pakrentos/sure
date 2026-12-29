# frozen_string_literal: true

require "test_helper"

class Family::BreakdownTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @one = users(:empty)
    @two = @family.users.create!(first_name: "Two", email: "two@example.com", password: "Password-1!", role: "member")
    @mine = account("Mine", 1000, @one)
    @theirs = account("Theirs", 500, @two)
    @theirs.share_with!(@one, permission: "full_control")
    @mine.share_with!(@two, permission: "full_control")
  end

  test "owners add up to the total, and spending is whoever's account paid" do
    debt = @family.accounts.create!(name: "Debt", balance: 300, currency: "USD", owner: @one, accountable: OtherLiability.new)
    entry(@mine, -900)
    entry(@mine, 100)
    entry(@theirs, 250)
    lent = entry(@theirs, 70)
    lent.update!(excluded: true)

    total, one, two = breakdown.shares

    assert total.total?
    assert_equal [ @one, @two ], [ one.owner, two.owner ]
    assert_equal [ 1200, 700, 500 ], [ total, one, two ].map { |share| share.net_worth.amount }
    assert_equal [ 900, 900, 0 ], [ total, one, two ].map { |share| share.income.amount }
    assert_equal [ 350, 100, 250 ], [ total, one, two ].map { |share| share.expense.amount }
    assert_equal(-250, two.balance.amount)
    assert_not_includes one.account_ids, @theirs.id
    assert debt.persisted?
  end

  test "an owner whose accounts have no income or spending is not given everyone's" do
    @theirs.update!(exclude_from_reports: true)
    property = @family.accounts.create!(name: "Flat", balance: 9000, currency: "USD", owner: @two, accountable: Property.new)
    property.share_with!(@one)
    property.update!(exclude_from_reports: false)
    entry(@mine, 100)

    two = breakdown.shares.last
    assert_equal 0, two.expense.amount
  end

  test "the viewer comes first, and an account they leave out of their finances does not count" do
    assert_equal @two, breakdown(@two).shares.second.owner

    @theirs.account_shares.find_by!(user: @one).update!(include_in_finances: false)
    assert_not breakdown.available?
  end

  private
    def breakdown(user = @one)
      Family::Breakdown.new(Family.find(@family.id), user: user, period: Period.last_30_days)
    end

    def account(name, balance, owner)
      @family.accounts.create!(name: name, balance: balance, currency: "USD", owner: owner, accountable: Depository.new)
    end

    def entry(account, amount)
      account.entries.create!(name: "x", amount: amount, date: 2.days.ago.to_date, currency: "USD", entryable: Transaction.new)
    end
end
