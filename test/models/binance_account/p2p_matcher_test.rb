# frozen_string_literal: true

require "test_helper"

class BinanceAccount::P2pMatcherTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @binance = @family.accounts.create!(name: "Binance", balance: 0, currency: "USD", accountable: Crypto.new(subtype: "exchange"))
    @bank = @family.accounts.create!(name: "Bank", balance: 0, currency: "GEL", accountable: Depository.new)
  end

  test "a sale paid to the bank a day later and rounded up is one movement" do
    receipt, payment = sell(2579.79), pay(2580, days: 1)

    match!

    transfer = payment.reload.transfer
    assert transfer.confirmed?
    assert_equal receipt, transfer.outflow_transaction
    assert_equal %w[funds_movement funds_movement], [ receipt, payment ].map { |side| side.reload.kind }
  end

  test "the closest amount wins, and each side is used once" do
    first, second = sell(3000), sell(3000, days: 1)
    exact, exact_later, near = pay(3000), pay(3000, days: 1), pay(2999.5)

    match!

    assert_equal [ first, second ].to_set, [ exact, exact_later ].map { |side| side.reload.transfer.outflow_transaction }.to_set
    assert_nil near.reload.transfer
  end

  test "another amount, currency, day or an excluded payment is left alone" do
    sell(3000)
    others = [ pay(2990), pay(3000, days: 5), pay(3000, currency: "EUR"), pay(3000, excluded: true) ]

    match!

    assert others.all? { |side| side.reload.transfer.nil? && side.kind == "standard" }
  end

  test "a sale is not spending even without a bank to match" do
    receipt = Transaction.find(sell(3000).id).tap { |side| side.update!(kind: "standard") }

    match!

    assert_equal "funds_movement", receipt.reload.kind
  end

  test "confirms the pending guess, and what the user rejected stays rejected" do
    receipt, payment = sell(3000), pay(3000)
    guess = Transfer.create!(inflow_transaction: payment, outflow_transaction: receipt)
    match!
    assert guess.reload.confirmed?

    other_receipt, other_payment = sell(700), pay(700)
    Transfer.create!(inflow_transaction: other_payment, outflow_transaction: other_receipt).reject!
    match!
    assert_nil other_payment.reload.transfer
  end

  test "buying links the other way round" do
    funding = entry(@binance, -500, source: "binance", external_id: "binance_p2p_buy_funding")
    payment = pay(-500)

    match!

    assert_equal funding, payment.reload.transfer.inflow_transaction
  end

  private
    def match! = BinanceAccount::P2pMatcher.new(@family).match!

    def sell(amount, days: 0)
      @orders = @orders.to_i + 1
      entry(@binance, amount, days: days, source: "binance", external_id: "binance_p2p_#{@orders}_funding")
    end

    def pay(amount, **) = entry(@bank, -amount, **)

    def entry(account, amount, days: 0, currency: "GEL", **attributes)
      account.entries.create!(date: Date.new(2026, 10, 1) + days, name: "P2P", amount: amount, currency: currency, entryable: Transaction.new, **attributes).entryable
    end
end
