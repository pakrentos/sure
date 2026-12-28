# frozen_string_literal: true

# Whose money a transaction really was: a refund or a friend's part of a
# purchase, a purchase shared with others, or a debt.
class PaybacksController < ApplicationController
  before_action :set_entry

  def edit
    @people = Debt.tags(Current.family)
    @person = Debt.of(@entry)

    if @entry.amount.negative?
      @current = Payback.purchase_of(@entry)
      @purchases = Payback.purchases_for(@entry, accounts, wide: params[:wide].present?)
      @selected = accounts_entries.find_by(id: params[:purchase_id]) || @current
      @purchases = [ @selected, *@purchases ].compact.uniq
      render :income
    else
      @payback = Payback.new(@entry)
      @repayments = @payback.available? ? @payback.repayments_offered(accounts) : []
      render :spending
    end
  end

  def update
    return unless require_account_permission!(@entry.account, redirect_path: transactions_path)

    Entry.transaction { @entry.amount.negative? ? explain_income : explain_spending }
    @entry.sync_account_later
    redirect_back_or_to transactions_path, notice: t(".success"), status: :see_other
  rescue Payback::Error, ArgumentError, Entry::SplitPartTransferredError
    redirect_back_or_to transactions_path, alert: t(".failed"), status: :see_other
  end

  private
    def set_entry
      @entry = Current.accessible_entries.where(entryable_type: "Transaction").find(params[:transaction_id])
      @entry = @entry.parent_entry if @entry.split_child?
    end

    def accounts
      Current.family.accounts.writable_by(Current.user).visible
    end

    def accounts_entries
      Entry.where(account_id: accounts.select(:id))
    end

    def choice
      @choice ||= params.require(:payback)
    end

    def person
      Debt.person!(Current.family, choice[:person])
    end

    def explain_income
      kind, id = choice[:choice].to_s.split(":", 2)
      purchase = Payback.purchase_of(@entry)

      if kind == "purchase"
        Debt.unmark!(@entry) if Debt.of(@entry)
        Payback.new(accounts_entries.find(id)).attach!(@entry)
      else
        Payback.new(purchase).detach!(@entry) if purchase
        kind == "debt" ? Debt.mark!(@entry, person) : (Debt.unmark!(@entry) if Debt.of(@entry))
      end
    end

    def explain_spending
      payback = Payback.new(@entry)
      debt = choice[:choice] == "debt"
      Debt.unmark!(@entry) if Debt.of(@entry) && !debt

      if payback.available?
        settle_repayments(payback, debt ? [] : Array(choice[:repayment_ids]).compact_blank)
        payback.share!(choice[:choice] == "share" ? shares(payback) : {})
      end
      Debt.mark!(@entry.reload, person) if debt
    end

    def settle_repayments(payback, ids)
      current = payback.repayments.to_a
      current.reject { |entry| ids.include?(entry.id) }.each { |entry| payback.detach!(entry) }
      accounts_entries.where(id: ids - current.map(&:id)).each { |entry| payback.attach!(entry) }
    end

    def shares(payback)
      rows = choice[:shares].to_unsafe_h.values.select { |row| row["name"].present? }
      raise ArgumentError, "Nobody to share with" if rows.empty?

      payback.even_out(rows.to_h { |row| [ Debt.person!(Current.family, row["name"]).id, amount(row["amount"]) ] })
    end

    def amount(text)
      text.to_s.gsub(/[[:space:]]/, "").tr(",", ".").presence&.to_d
    end
end
