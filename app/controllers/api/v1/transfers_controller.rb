# frozen_string_literal: true

class Api::V1::TransfersController < Api::V1::BaseController
  include Pagy::Backend
  include Api::V1::TransferDecisionFiltering
  include Api::V1::TransactionLookup

  before_action :ensure_read_scope, only: %i[index show]
  before_action :ensure_write_scope, only: :create
  before_action :set_transfer, only: :show

  def index
    transfers_query = apply_transfer_decision_filters(transfers_scope, status_model: Transfer).order(created_at: :desc)
    @per_page = safe_per_page_param

    @pagy, @transfers = pagy(
      transfers_query,
      page: safe_page_param,
      limit: @per_page
    )

    render :index
  rescue Api::V1::TransferDecisionFiltering::InvalidFilterError => e
    render_validation_error(e.message)
  end

  def show
    render :show
  end

  # Links two transactions the client knows to be the two sides of one movement,
  # such as an importer that sees both in the bank's own data. Repeating the
  # request returns the same transfer.
  #
  # A pending match is only Sure's guess, so one that pairs either side with
  # something else gives way. A confirmed one does not.
  def create
    sides = %i[transaction_id counterpart_transaction_id].map do |key|
      load_accessible_transaction(params.dig(:transfer, key))
      return if performed?
      return unless require_api_account_permission!(@entry.account, :write, resource: "transaction")

      @transaction
    end

    existing = Transfer.where(inflow_transaction: sides).or(Transfer.where(outflow_transaction: sides)).to_a
    @transfer = existing.find { |transfer| [ transfer.inflow_transaction_id, transfer.outflow_transaction_id ].sort == sides.map(&:id).sort }
    return render(:show) if @transfer&.confirmed?

    Transfer.transaction do
      (existing - [ @transfer ]).select(&:pending?).each(&:reject!)

      if @transfer
        @transfer.confirm!
        @transfer.sync_account_later
      else
        transaction, counterpart = Transaction.where(id: sides.map(&:id)).to_a
        raise Transfer::Matcher::Error.new(:same_transaction, "A transfer needs two different transactions.") if counterpart.nil?

        @transfer = Transfer::Matcher.new(transaction).match_with!(counterpart)
      end
    end

    render :show, status: :created
  rescue Transfer::Matcher::Error => e
    render_validation_error(e.message)
  end

  private

    def ensure_write_scope
      authorize_scope!(:write)
    end

    def set_transfer
      raise ActiveRecord::RecordNotFound unless valid_uuid?(params[:id])

      @transfer = transfers_scope.find(params[:id])
    end

    def transfers_scope
      transfer_decision_scope(Transfer)
    end
end
