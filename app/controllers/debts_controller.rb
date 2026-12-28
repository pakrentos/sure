# frozen_string_literal: true

class DebtsController < ApplicationController
  before_action :set_debt, only: %i[settle reopen]

  def index
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t(".title"), nil ] ]
    @debts = Debt.all(Current.family, accounts).sort_by { |debt| [ debt.settled? ? 1 : 0, debt.name ] }
    @loans = accounts.where(accountable_type: %w[OtherLiability Loan]).where.not(balance: 0).order(balance: :desc)
  end

  def create
    Debt.person!(Current.family, params[:name])
    redirect_to debts_path, status: :see_other
  rescue ArgumentError
    redirect_to debts_path, alert: t(".no_name"), status: :see_other
  end

  def settle
    @debt.settle!
    redirect_to debts_path, notice: t(".success", name: @debt.name), status: :see_other
  end

  def reopen
    @debt.reopen!
    redirect_to debts_path, status: :see_other
  end

  private
    def accounts
      Current.family.accounts.accessible_by(Current.user).visible
    end

    def set_debt
      @debt = Debt.new(Debt.tags(Current.family).find(params[:id]), accounts.writable_by(Current.user))
    end
end
