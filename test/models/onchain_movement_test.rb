# frozen_string_literal: true

require "test_helper"

class OnchainMovementTest < ActiveSupport::TestCase
  include OnchainTestHelper

  PAYER = "0x765c0c3f106cd7550d3c126914a796230c40e1da"

  setup do
    register_fake_chain!
    @family = families(:dylan_family)
    @salary = @family.categories.create!(name: "Salary", color: "#22c55e", lucide_icon: "banknote")
    @item = create_onchain_wallet_item(family: @family)
    @row = create_onchain_wallet_account(item: @item, asset: fake_native_asset(quantity: 100))
    @account = link_onchain_wallet_account!(@row)
    @security = Onchain::SecurityResolver.resolve(symbol: "FAKE", name: "Fake Coin")
    (0..200).each { |days| @security.prices.create!(date: days.days.ago.to_date, price: 2, currency: "USD") }
  end

  teardown { unregister_fake_chain! }

  test "a movement nobody has explained moves no money" do
    entry = receive("a", 3000)

    assert_nil movement(entry).treatment
    assert_equal [ entry.id ], OnchainMovement.unsorted(@family.accounts).pluck(:id)
    assert_equal 0, entry.amount
    assert_empty flows
  end

  test "a salary is income of its category, at the day's price, and leaves cash alone" do
    entry = receive("a", 3000)
    before = income

    movement(entry).choose!(treatment: "flow", category_id: @salary.id)

    flow = flows.sole
    assert_equal [ 6000, -6000, entry.date ], [ entry.reload.amount, flow.amount, flow.date ]
    assert_equal @salary, flow.entryable.category
    assert_equal 6000, income - before
    assert_empty OnchainMovement.unsorted(@family.accounts)
  end

  test "a payment is spending" do
    entry = receive("a", -50, name: "Shop")
    movement(entry).choose!(treatment: "flow", category_id: @salary.id)

    assert_equal [ -100, 100 ], [ entry.reload.amount, flows.sole.amount ]
    assert_equal "50 FAKE → Shop", flows.sole.name
  end

  test "the next sync keeps the choice, and a category set on the transaction itself" do
    entry = receive("a", 3000)
    movement(entry).choose!(treatment: "flow", category_id: @salary.id)
    other = @family.categories.create!(name: "Bonus", color: "#22c55e", lucide_icon: "gift")
    flows.sole.entryable.update!(category: other)

    2.times { process }
    OnchainWalletAccount::Processor.new(@row).repair_display_only_movements

    assert_equal 6000, entry.reload.amount
    assert_equal other, flows.sole.entryable.category
  end

  test "taking the choice back removes the income" do
    entry = receive("a", 3000)
    movement(entry).choose!(treatment: "flow", category_id: @salary.id)
    movement(entry.reload).choose!(treatment: "")

    assert_equal 0, entry.reload.amount
    assert_empty flows
    assert_nil movement(entry).treatment
  end

  test "always covers what is already there and what comes later, in the same direction only" do
    first, second = receive("a", 3000), receive("b", 3000, days: 40)
    sent_back = receive("c", -10)
    movement(first).choose!(treatment: "flow", category_id: @salary.id, always: true)

    later = receive("d", 5100, days: 0)

    assert_equal [ 6000, 6000, 10_200 ], [ first, second, later ].map { |entry| entry.reload.amount }
    assert_equal 0, sent_back.reload.amount
    assert_equal "rule", movement(later).data["by"]
  end

  test "one's own choice wins over the rule for the address" do
    first, second = receive("a", 3000), receive("b", 3000, days: 40)
    movement(second).choose!(treatment: "own")
    movement(first).choose!(treatment: "flow", category_id: @salary.id, always: true)

    assert_equal "own", movement(second.reload).treatment
    assert_equal 0, second.amount
  end

  test "a payment from a new address a month later is suggested, not decided" do
    movement(receive("a", 3000, days: 40)).choose!(treatment: "flow", category_id: @salary.id)

    similar = receive("b", 5100, days: 10, from: "0xnew")
    small = receive("c", 100, days: 10, from: "0xnew")
    soon = receive("d", 3000, days: 38, from: "0xnew")

    assert_nil movement(similar).treatment
    assert_equal @salary, movement(similar).suggested_category
    assert_nil movement(small).suggested_category
    assert_nil movement(soon).suggested_category
  end

  test "own wallets, the exchange and contracts are recognised" do
    create_onchain_wallet_account(item: @item, address: FAKE_ADDRESS_ALT)
    binance = BinanceItem.create!(family: @family, name: "Binance", api_key: "k", api_secret: "s")
    binance.binance_accounts.create!(name: "Binance", account_type: "combined", currency: "USD",
      raw_transactions_payload: { "chain" => { "0xhash-deposit" => "2026-10-12" } })

    assert_equal "own", movement(receive("own", -5, from: FAKE_ADDRESS_ALT)).treatment
    assert_equal "own", movement(receive("deposit", -5)).treatment
    assert_equal "exchange", movement(receive("swap", -5, contract: true, name: "Router")).treatment
    assert_nil movement(receive("multisig", 5, contract: true, name: "SafeProxy")).treatment
  end

  test "what becomes known later is recognised then" do
    entry = receive("a", -5, from: FAKE_ADDRESS_ALT)
    assert_nil movement(entry).treatment

    create_onchain_wallet_account(item: @item, address: FAKE_ADDRESS_ALT)
    OnchainMovement.settle_unsorted!(@family)

    assert_equal "own", movement(entry.reload).treatment
  end

  test "another family's category is not accepted" do
    entry = receive("a", 3000)
    foreign = families(:empty).categories.create!(name: "Foreign", color: "#22c55e", lucide_icon: "gift")

    assert_raises(ActiveRecord::RecordNotFound) { movement(entry).choose!(treatment: "flow", category_id: foreign.id) }
    assert_equal 0, entry.reload.amount
  end

  test "coins given to a person who sent money are neither spending nor income" do
    bank = bank_account
    coins, gas = receive("a", -50), receive("b", -5)
    money = bank_entry(bank, -112, name: "Mikhail O.")
    before = income
    payments = OnchainMovement::Payments.new(@family.accounts)

    assert_equal money, payments.likely_for(movement(coins))
    assert payments.for_all?(movement(coins), money)
    assert_equal [ gas.id ], movement(coins).companions.map { |other| other.entry.id }

    [ coins, gas ].each { |entry| movement(entry).choose!(treatment: "paid", payment: money) }

    assert_equal 112, before - income
    assert_equal [ 0, 0 ], [ coins, gas ].map { |entry| entry.reload.amount }
    assert_equal "funds_movement", money.entryable.reload.kind
    assert_equal({ coins.id => "50 FAKE", gas.id => "5 FAKE" }, OnchainMovement::Payments.notes(money.reload))
    assert_empty OnchainMovement.unsorted(@family.accounts)

    process
    assert_equal money, movement(coins.reload).payment

    movement(coins).choose!(treatment: "")
    assert_equal "funds_movement", money.entryable.reload.kind
    movement(gas.reload).choose!(treatment: "own")
    assert_equal [ "standard", {} ], [ money.entryable.reload.kind, money.entryable.extra ]
    assert_equal before, income
  end

  test "only money of a similar size, the other way and not taken is offered" do
    bank = bank_account
    coins = receive("a", -50)
    late = bank_entry(bank, -101, days: 1)
    bank_entry(bank, -101, days: 25)
    bank_entry(bank, -300)
    bank_entry(bank, 100)
    bank_entry(bank, -100).entryable.update!(kind: "funds_movement")
    payments = OnchainMovement::Payments.new(@family.accounts)

    assert_equal [ late ], payments.for(movement(coins))
    assert_nil payments.likely_for(movement(coins))
    assert_equal 3, payments.for(movement(coins), wide: true).size
  end

  test "a payment taken by one of two equal transfers is not pointed at for the other" do
    one, two = receive("a", -50), receive("b", -50)
    money = bank_entry(bank_account, -98)
    movement(one).choose!(treatment: "paid", payment: money)

    assert_nil OnchainMovement::Payments.new(@family.accounts).likely_for(movement(two))
  end

  test "cash is written down with the choice and goes with it" do
    cash = @family.accounts.create!(name: "Cash", balance: 0, currency: "USD", accountable: Depository.new(subtype: "cash"))
    coins = receive("a", -50)
    assert_equal [ cash ], OnchainMovement::Payments.new(@family.accounts).cash_accounts.to_a

    money = OnchainMovement::Payments.record_cash!(movement(coins), account: cash, amount: 95.to_d)
    movement(coins).choose!(treatment: "paid", payment: money)

    assert_equal [ -95, coins.date, "funds_movement" ], [ cash.entries.sole.amount, cash.entries.sole.date, cash.entries.sole.entryable.kind ]

    movement(coins.reload).choose!(treatment: "")
    assert_empty cash.entries.reload
  end

  test "a payment is never a rule for the address" do
    first, second = receive("a", -50), receive("b", -50, days: 40)
    movement(first).choose!(treatment: "paid", payment: bank_entry(bank_account, -100), always: true)

    assert_not movement(first).always?
    assert_nil movement(second.reload).treatment
  end

  test "coins borrowed and given back are a person's debt" do
    friend = Debt.person!(@family, "Alex")
    before = income
    movement(receive("a", 915)).choose!(treatment: "debt", tag: friend)
    back = receive("b", -325)
    movement(back).choose!(treatment: "debt", tag: friend)

    assert_equal before, income
    assert_equal({ "USD" => -1180 }, Debt.new(friend, @family.accounts).balances)

    process
    movement(back.reload).choose!(treatment: "")
    assert_equal({ "USD" => -1830 }, Debt.new(friend, @family.accounts).balances)
  end

  private
    def bank_account = @family.accounts.create!(name: "Bank", balance: 0, currency: "USD", accountable: Depository.new(subtype: "checking"))

    def bank_entry(account, amount, days: 10, name: "Person")
      account.entries.create!(date: days.days.ago.to_date, name: name, amount: amount, currency: "USD", entryable: Transaction.new)
    end

    def movement(entry) = OnchainMovement.new(entry)

    def receive(id, amount, days: 10, from: PAYER, contract: false, name: nil)
      facts = { "hash" => "0xhash-#{id}", "counterparty" => from, "name" => name, "contract" => contract }
      movements = Array(@row.raw_movements_payload&.dig("movements"))
      @row.update!(raw_movements_payload: { "movements" => movements + [
        { "external_id" => id, "symbol" => "FAKE", "amount" => amount.to_s, "date" => days.days.ago.to_date.to_s, "counterparty" => facts }
      ] })
      process
      @account.entries.find_by!(external_id: "onchain_#{@row.id}_#{id}")
    end

    def process = OnchainWalletAccount::Processor.new(@row.reload).process

    def flows = @account.entries.where("external_id LIKE '%_flow'")

    def income
      IncomeStatement.new(@family.reload).totals(date_range: 1.year.ago.to_date..Date.current).income_money.amount
    end
end
