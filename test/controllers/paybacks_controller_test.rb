# frozen_string_literal: true

require "test_helper"

class PaybacksControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @family = @user.family
    @account = @family.accounts.create!(name: "Card", balance: 0, currency: "USD", accountable: Depository.new, owner: @user)
    @dinner = entry("Dinner", 900)
    @ann = entry("Ann", -200)
  end

  test "a repayment is linked to its purchase from its dialog" do
    get edit_transaction_payback_path(@ann)
    assert_response :success
    assert_select "option[value='purchase:#{@dinner.id}']"

    save @ann, choice: "purchase:#{@dinner.id}"
    assert_equal @dinner, Payback.purchase_of(@ann.reload)

    get transactions_path
    assert_response :success
    get entry_path(@ann)
    assert_response :success

    save @ann, choice: ""
    assert_not @ann.reload.excluded?
    assert_not @dinner.reload.split_parent?
  end

  test "a purchase dropped on is chosen in the dialog" do
    get edit_transaction_payback_path(@ann, purchase_id: @dinner.id)
    assert_select "option[value='purchase:#{@dinner.id}'][selected]"
  end

  test "a purchase is shared equally, and takes several repayments" do
    get edit_transaction_payback_path(@dinner)
    assert_response :success
    assert_select "input[value='#{@ann.id}']"

    save @dinner, choice: "share", shares: { 0 => { name: "Bob", amount: "" }, 1 => { name: "Eve", amount: "100,50" }, 2 => { name: "", amount: "" } }, repayment_ids: [ @ann.id ]

    payback = Payback.new(@dinner.reload)
    assert_equal [ 100.5, 399.75 ], payback.shares.values.sort
    assert_equal 199.75, payback.own

    get edit_transaction_payback_path(@dinner.child_entries.first)
    assert_response :success
    assert_select "option[value=share][selected]"

    save @dinner, choice: ""
    assert_not @dinner.reload.split_parent?
    assert_not @ann.reload.excluded?
  end

  test "a debt is marked, listed, and settled" do
    save @ann, choice: "debt", person: "Ann"
    save @dinner, choice: "debt", person: "Ann"

    get debts_path
    assert_response :success
    assert_select "summary", /Owes me \$700/

    tag = @family.tags.find_by!(name: "Долг: Ann")
    patch settle_debt_path(tag)
    get debts_path
    assert_select "summary", /Even/

    patch reopen_debt_path(tag)
    assert_equal({ "USD" => 700 }, Debt.new(tag, @family.accounts).balances)
  end

  test "what cannot be saved is refused whole" do
    save @dinner, choice: "share", shares: { 0 => { name: "Bob", amount: "9000" } }, repayment_ids: [ @ann.id ]

    assert flash[:alert].present?
    assert_not @ann.reload.excluded?
    assert_empty @family.tags.where(name: "Долг: Bob")
  end

  test "another family's transaction is not found" do
    foreign = families(:empty).accounts.create!(name: "X", balance: 0, currency: "USD", accountable: Depository.new)
    other = foreign.entries.create!(name: "X", amount: 300, date: Date.current, currency: "USD", entryable: Transaction.new)

    get edit_transaction_payback_path(other)
    assert_response :not_found
    save @ann, choice: "purchase:#{other.id}"
    assert_response :not_found
  end

  private
    def save(entry, **choice) = patch(transaction_payback_path(entry), params: { payback: choice })

    def entry(name, amount)
      @account.entries.create!(name: name, amount: amount, date: 2.days.ago.to_date, currency: "USD", entryable: Transaction.new)
    end
end
