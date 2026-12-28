# frozen_string_literal: true

# What each transfer of coins was for: one at a time from its badge, or all the
# unsorted ones on a page.
class OnchainMovementsController < ApplicationController
  PAGE_LIMIT = 200

  before_action :set_movement, only: %i[edit update]

  def index
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t(".title"), nil ] ]
    @all = params[:all].present?
    scope = @all ? OnchainMovement.entries(accounts) : unsorted
    @movements = scope.includes(:account, entryable: :security).limit(PAGE_LIMIT).map { |entry| OnchainMovement.new(entry) }
    @unsorted_count = unsorted.count
  end

  def edit
    @unsorted_count = unsorted.count
  end

  def update
    return unless require_account_permission!(@movement.entry.account)

    choose(@movement, params.require(:movement))
    redirect_back_or_to account_path(@movement.entry.account), notice: t(".success"), status: :see_other
  end

  def update_all
    choices = params.fetch(:movements, {}).to_unsafe_h.select { |_id, choice| choice["choice"].present? }
    entries = OnchainMovement.entries(accounts.writable_by(Current.user)).where(id: choices.keys).includes(:account, :entryable).index_by(&:id)

    entries.each { |id, entry| choose(OnchainMovement.new(entry), choices.fetch(id)) }
    redirect_to onchain_movements_path(all: params[:all].presence), notice: t(".success", count: entries.size), status: :see_other
  end

  private
    def set_movement
      @movement = OnchainMovement.new(OnchainMovement.entries(accounts).find(params[:id]))
    end

    def accounts
      Current.family.accounts.accessible_by(Current.user).visible
    end

    def unsorted
      OnchainMovement.unsorted(accounts, dust: OnchainMovement.dust_for(Current.family))
    end

    # "own", "exchange", "flow" or "flow:<category id>".
    def choose(movement, choice)
      treatment, category_id = choice[:choice].to_s.split(":", 2)
      movement.choose!(treatment: treatment, category_id: category_id, always: choice[:always] == "1")
      movement.entry.account.sync_later
    end
end
