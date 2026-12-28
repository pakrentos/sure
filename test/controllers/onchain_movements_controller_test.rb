# frozen_string_literal: true

require "test_helper"

class OnchainMovementsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @family = @user.family
    @salary = @family.categories.create!(name: "Crypto salary", color: "#22c55e", lucide_icon: "banknote")
    @account = @family.accounts.create!(name: "Wallet", balance: 0, currency: "USD", accountable: Crypto.new(subtype: "wallet"), owner: @user)
    @security = Security.create!(ticker: "CRYPTO:FAKE", name: "Fake")
    @entry = movement("a", 3000)
  end

  test "lists what is unsorted, without dust, and everything on request" do
    movement("dust", 0.1)
    movement("sorted", 40, treatment: "own")

    get onchain_movements_path
    assert_response :success
    assert_select "select[name^=movements]", 1

    get onchain_movements_path(all: 1)
    assert_select "select[name^=movements]", 3
  end

  test "sorts one from its dialog" do
    get edit_onchain_movement_path(@entry)
    assert_response :success
    assert_select "option[value='flow:#{@salary.id}']"

    patch onchain_movement_path(@entry), params: { movement: { choice: "flow:#{@salary.id}", always: "1" } }

    assert_redirected_to account_path(@account)
    chosen = OnchainMovement.new(@entry.reload)
    assert_equal [ @salary, true, 6000 ], [ chosen.category, chosen.always?, @entry.amount ]
  end

  test "sorts many at once and leaves blank ones alone" do
    other, blank = movement("b", 10), movement("c", 10)

    patch update_all_onchain_movements_path, params: { movements: {
      @entry.id => { choice: "flow:#{@salary.id}" }, other.id => { choice: "exchange" }, blank.id => { choice: "" }
    } }

    assert_redirected_to onchain_movements_path
    assert_equal [ "flow", "exchange", nil ], [ @entry, other, blank ].map { |entry| OnchainMovement.new(entry.reload).treatment }
  end

  test "the account's activity offers the badge in place of the trade label" do
    get account_path(@account)

    assert_response :success
    assert_select "a[href='#{edit_onchain_movement_path(@entry)}']"
  end

  test "another family's movement is not found" do
    sign_in users(:empty)

    get edit_onchain_movement_path(@entry)
    assert_response :not_found
  end

  test "links coins and what went with them to the money a person sent" do
    coins, gas = movement("sent", -50), movement("gas", -5)
    bank = @family.accounts.create!(name: "Bank", balance: 0, currency: "USD", accountable: Depository.new, owner: @user)
    money = bank.entries.create!(date: 3.days.ago.to_date, name: "Mikhail O.", amount: -112, currency: "USD", entryable: Transaction.new)

    get edit_onchain_movement_path(coins)
    assert_select "option[value='paid:#{money.id}'][selected]"
    assert_select "input[name='movement[together]'][checked]"

    patch onchain_movement_path(coins), params: { movement: { choice: "paid:#{money.id}", together: "1", always: "1" } }

    assert_equal [ money, money ], [ coins, gas ].map { |entry| OnchainMovement.new(entry.reload).payment }
    get edit_onchain_movement_path(coins, wide: 1)
    assert_response :success
    get transactions_path
    # jsonb keeps the two in the order of their ids.
    assert_select "a[href^='/onchain_movements/']", text: /\A(50 FAKE \+ 5 FAKE|5 FAKE \+ 50 FAKE)\z/
  end

  test "writes down cash, and asks for the amount when it is missing" do
    coins = movement("sent", -50)
    cash = @family.accounts.create!(name: "Cash", balance: 0, currency: "USD", accountable: Depository.new(subtype: "cash"), owner: @user)

    patch onchain_movement_path(coins), params: { movement: { choice: "cash", cash_account_id: cash.id, cash_amount: "" } }
    assert flash[:alert].present?
    patch onchain_movement_path(coins), params: { movement: { choice: "cash", cash_account_id: "", cash_amount: "100" } }
    assert flash[:alert].present?
    assert_empty cash.entries

    patch onchain_movement_path(coins), params: { movement: { choice: "cash", cash_account_id: cash.id, cash_amount: "86 000,50" } }
    assert_equal(-86_000.5, cash.entries.sole.amount)
    assert_equal cash.entries.sole, OnchainMovement.new(coins.reload).payment
  end

  test "does not take a payment from another family" do
    foreign = families(:empty).accounts.create!(name: "Bank", balance: 0, currency: "USD", accountable: Depository.new)
    money = foreign.entries.create!(date: 3.days.ago.to_date, name: "X", amount: -100, currency: "USD", entryable: Transaction.new)

    patch onchain_movement_path(movement("sent", -50)), params: { movement: { choice: "paid:#{money.id}" } }
    assert_response :not_found
    assert_equal "standard", money.entryable.reload.kind
  end

  private
    def movement(id, quantity, treatment: nil)
      @account.entries.create!(
        date: 3.days.ago.to_date, name: "Received #{quantity} FAKE", amount: 0, currency: "USD", source: "onchain_wallet", external_id: "onchain_x_#{id}",
        entryable: Trade.new(security: @security, qty: quantity, price: 2, currency: "USD", investment_activity_label: "Transfer",
          extra: { "onchain" => { "hash" => "0x#{id}", "counterparty" => "0xpayer", "treatment" => treatment }.compact })
      )
    end
end
