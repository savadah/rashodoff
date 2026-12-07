class SettlementsController < ApplicationController
  before_action :require_user
  before_action :find_group
  before_action :find_settlement, only: [:edit]
  before_action :require_manage_permission, only: [:edit]

  helper_method :owner?, :can_record_transfer?, :can_manage_settlement?

  def index
    @balance_result = BalanceCalculator.call(@group)
    @settlement_plan = if @balance_result.error.nil?
      SettlementCalculator.call(@balance_result.net_balances)
    end
    @member_names_by_membership_id = @balance_result.balances.to_h do |balance|
      [balance.membership_id, balance.name]
    end
  end

  def history
    @settlements = @group.settlements
      .includes(from_membership: :user, to_membership: :user, recorded_by_membership: :user)
      .order(paid_at: :desc, id: :desc)
  end

  def new
    load_form_collections
    from_membership_id = prefilled_from_membership_id
    to_membership_id = prefilled_to_membership_id(from_membership_id)

    @settlement = @group.settlements.build(
      from_membership_id: from_membership_id,
      to_membership_id: to_membership_id,
      paid_at: Date.current
    )
    extract_prefilled_amount_input
  end

  def create
    extract_amount_input
    result = settlement_recorder.create(
      attributes: settlement_attributes,
      amount_input: @amount_input
    )

    case result.status
    when :ok
      redirect_to group_settlements_path(@group), notice: "Перевод записан", status: :see_other
    when :invalid
      @settlement = result.settlement
      load_form_collections
      render :new, status: :unprocessable_content
    when :forbidden
      head :forbidden
    when :not_found
      head :not_found
    else
      head :unprocessable_content
    end
  end

  def edit
    load_form_collections
    @amount_input = ExpenseSplitter.format_cents(@settlement.amount_cents)
  end

  def update
    extract_amount_input
    result = settlement_recorder.update(
      id: params[:id],
      attributes: settlement_attributes,
      amount_input: @amount_input
    )

    case result.status
    when :ok
      redirect_to history_group_settlements_path(@group), notice: "Перевод обновлён", status: :see_other
    when :invalid
      @settlement = result.settlement
      load_form_collections
      render :edit, status: :unprocessable_content
    when :forbidden
      head :forbidden
    when :not_found
      head :not_found
    else
      head :unprocessable_content
    end
  end

  def destroy
    result = settlement_recorder.destroy(id: params[:id])

    case result.status
    when :ok
      redirect_to history_group_settlements_path(@group), notice: "Перевод удалён", status: :see_other
    when :forbidden
      head :forbidden
    when :not_found
      head :not_found
    when :invalid
      message = result.settlement&.errors&.full_messages&.to_sentence.presence || "Не удалось удалить перевод"
      redirect_to history_group_settlements_path(@group), alert: message, status: :see_other
    else
      head :unprocessable_content
    end
  end

  private

  def find_group
    @group = current_user.groups.find_by(id: params[:group_id])
    return head :not_found unless @group

    @current_membership = @group.group_memberships.find_by!(user: current_user)
  end

  def find_settlement
    @settlement = @group.settlements
      .includes(from_membership: :user, to_membership: :user, recorded_by_membership: :user)
      .find_by(id: params[:id])
    head :not_found unless @settlement
  end

  def require_manage_permission
    head :forbidden unless can_manage_settlement?(@settlement)
  end

  def owner?
    @group.created_by_id == current_user.id
  end

  def can_record_transfer?(from_membership_id)
    owner? || from_membership_id == @current_membership.id
  end

  def can_manage_settlement?(settlement)
    owner? || settlement.recorded_by_membership_id == @current_membership.id
  end

  def settlement_recorder
    SettlementRecorder.new(group: @group, actor_membership: @current_membership)
  end

  def load_form_collections
    @memberships = @group.group_memberships
      .includes(:user)
      .joins(:user)
      .order("users.name ASC, group_memberships.id ASC")
      .to_a
    @memberships_by_id = @memberships.index_by(&:id)
  end

  def settlement_attributes
    raw_settlement = params[:settlement]
    return {} unless raw_settlement.is_a?(ActionController::Parameters)

    permitted = raw_settlement.permit(:from_membership_id, :to_membership_id, :paid_at, :notes).to_h
    if raw_settlement.key?(:from_membership_id) && !permitted.key?("from_membership_id")
      permitted["from_membership_id"] = ""
    end
    permitted
  end

  def extract_amount_input
    raw_settlement = params[:settlement]
    raw_settlement = {} unless raw_settlement.is_a?(ActionController::Parameters) || raw_settlement.is_a?(Hash)

    raw_amount = raw_settlement[:amount]
    @amount_input = raw_amount.is_a?(String) || raw_amount.is_a?(Integer) ? raw_amount.to_s : ""
  end

  def parse_positive_integer(raw_value)
    str = raw_value.to_s.strip
    return nil if str.length > 40 || !/\A[1-9]\d*\z/.match?(str)

    str.to_i
  end

  def prefilled_from_membership_id
    return @current_membership.id unless owner?

    requested_id = parse_positive_integer(params[:from_membership_id])
    return requested_id if requested_id && @memberships_by_id.key?(requested_id)

    @current_membership.id
  end

  def prefilled_to_membership_id(from_membership_id)
    requested_id = parse_positive_integer(params[:to_membership_id])
    return nil unless requested_id && @memberships_by_id.key?(requested_id)
    return nil if requested_id == from_membership_id

    requested_id
  end

  def extract_prefilled_amount_input
    @proposal_full_amount_cents = nil
    @amount_input = ""

    raw_cents = parse_positive_integer(params[:amount_cents])
    return unless raw_cents

    if raw_cents > ExpenseSplitter::MAX_AMOUNT_CENTS
      @proposal_full_amount_cents = raw_cents
      @amount_input = ExpenseSplitter.format_cents(ExpenseSplitter::MAX_AMOUNT_CENTS)
    else
      @amount_input = ExpenseSplitter.format_cents(raw_cents)
    end
  end
end
