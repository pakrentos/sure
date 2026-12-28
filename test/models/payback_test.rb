# frozen_string_literal: true

require "test_helper"

class PaybackTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @account = @family.accounts.create!(name: "Card", balance: 0, currency: "USD", accountable: Depository.new)
    @food = @family.categories.create!(name: "Dinners", color: "#22c55e", lucide_icon: "utensils")
    @before = totals
    @dinner = entry("Dinner", 900, days: 5, category: @food)
  end

  test "money that came back lowers the purchase and is not income" do
    friends = [ entry("Ann", -200), entry("Bob", -100) ]
    friends.each { |friend| payback.attach!(friend) }

    assert_equal [ 600, 0 ], change
    assert_equal({ "own" => 600, "returned" => 300 }, parts)
    assert_equal @food, own_part.entryable.category
    assert_equal friends.map(&:id).sort, payback.repayments.map(&:id).sort
    assert friends.all? { |friend| Payback.purchase_of(friend.reload) == @dinner }
    assert_equal 600, @account.entries.excluding_split_parents.sum(:amount)
  end

  test "the totals above the transactions list agree with the reports" do
    payback.attach!(entry("Ann", -200))
    totals = Transaction::Search.new(@family, filters: { "account_ids" => [ @account.id ] }).totals

    assert_equal [ 700, 0 ], [ totals.expense_money.amount, totals.income_money.amount ]
  end

  test "taking it back restores both" do
    ann = entry("Ann", -200)
    payback.attach!(ann)
    payback.detach!(ann.reload)

    assert_equal [ 900, 200 ], change
    assert_not @dinner.reload.split_parent?
    assert_not ann.reload.excluded?
  end

  test "a category changed on one's own part survives the next repayment" do
    payback.attach!(entry("Ann", -200))
    other = @family.categories.create!(name: "Parties", color: "#22c55e", lucide_icon: "gift")
    own_part.entryable.update!(category: other)
    payback.attach!(entry("Bob", -100))

    assert_equal [ other, 600 ], [ own_part.entryable.category, own_part.amount ]
  end

  test "a full refund leaves nothing, and more than the price is not counted" do
    payback.attach!(entry("Shop", -950))

    assert_equal [ 0, 0 ], change
    assert_equal({ "returned" => 900 }, parts)
  end

  test "a repayment moves to another purchase" do
    taxi = entry("Taxi", 300)
    ann = entry("Ann", -200)
    payback.attach!(ann)
    Payback.new(taxi).attach!(ann.reload)

    assert_not @dinner.reload.split_parent?
    assert_equal 100, Payback.new(taxi.reload).own
  end

  test "a person's share is their debt until they pay" do
    ann = Debt.person!(@family, "Ann")
    payback.share!(ann.id => 300)

    assert_equal [ 600, 0 ], change
    assert_equal({ "USD" => 300 }, debt(ann).balances)

    Debt.mark!(entry("Ann", -300), ann)

    assert_equal [ 600, 0 ], change
    assert debt(ann).settled?
  end

  test "shares and refunds work on one purchase together" do
    ann = Debt.person!(@family, "Ann")
    payback.share!(ann.id => 300)
    payback.attach!(entry("Shop", -100))

    assert_equal({ "own" => 500, "returned" => 100, "share" => 300 }, parts)

    payback.share!({})
    assert_equal({ "own" => 800, "returned" => 100 }, parts)
    assert debt(ann).settled?
  end

  test "money borrowed and given back in parts is neither income nor spending" do
    friend = Debt.person!(@family, "  Долг: Alex ")
    assert_equal "Долг: Alex", friend.name

    Debt.mark!(entry("Alex", -915), friend)
    back = entry("Alex", 589)
    Debt.mark!(back, friend)

    assert_equal [ 900, 0 ], change
    assert_equal({ "USD" => -326 }, debt(friend).balances)
    assert_equal friend, Debt.of(back.reload)

    Debt.unmark!(back)
    assert_equal [ 1489, 0 ], change
    assert_nil Debt.of(back.reload)
  end

  test "debts within the family are not listed" do
    @family.tags.create!(name: "Долг: A ↔ B", color: Debt::COLOR)
    Debt.person!(@family, "Ann")

    assert_equal [ "Ann" ], Debt.all(@family, @family.accounts).map(&:name)
  end

  test "the same shop is offered first, then the same currency and the nearest days" do
    near, far = entry("Taxi", 300), entry("ANTHROPIC* CLAUDE SUB", 118, days: 40)
    refund = entry("ANTHROPIC, USA", -20, days: 1)
    entry("Too old", 100, days: 120)

    assert_equal [ far, near, @dinner ], Payback.purchases_for(refund, @family.accounts).first(3)
    assert_nil Payback.shop_in("Anna Viktorovna P.")

    payback.attach!(entry("Ann", -200))
    assert_equal @dinner, Payback.purchases_for(entry("Bob", -100), @family.accounts).first
  end

  test "what does not fit is refused and changes nothing" do
    ann = Debt.person!(@family, "Ann")
    by_hand = entry("Shop", 100)
    by_hand.split!([ { name: "a", amount: 60 }, { name: "b", amount: 40 } ])

    assert_raises(Payback::Error) { payback.share!(ann.id => 901) }
    assert_raises(Payback::Error) { payback.attach!(entry("Other", 50)) }
    assert_raises(Payback::Error) { Payback.new(by_hand).attach!(entry("Shop", -10)) }
    assert_not @dinner.reload.split_parent?
    assert_equal 2, by_hand.reload.child_entries.count
  end

  private
    def payback = Payback.new(@dinner.reload)
    def debt(tag) = Debt.new(tag, @family.accounts)
    def own_part = @dinner.reload.child_entries.find { |part| part.entryable.extra.dig("payback", "part") == "own" }
    def parts = @dinner.reload.child_entries.to_h { |part| [ part.entryable.extra.dig("payback", "part"), part.amount ] }

    def entry(name, amount, days: 2, category: nil)
      @account.entries.create!(name: name, amount: amount, date: days.days.ago.to_date, currency: "USD", entryable: Transaction.new(category: category))
    end

    # Spending and income since the setup.
    def change = totals.zip(@before).map { |now, before| now - before }

    def totals
      result = IncomeStatement.new(Family.find(@family.id)).totals(date_range: 1.month.ago.to_date..Date.current)
      [ result.expense_money.amount, result.income_money.amount ]
    end
end
