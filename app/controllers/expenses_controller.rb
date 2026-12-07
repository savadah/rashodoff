class ExpensesController < ApplicationController
  before_action :require_user
  before_action :find_group
  before_action :find_expense, only: [:show, :edit, :update, :destroy]
  before_action :require_manage_permission, only: [:edit, :update, :destroy]

  helper_method :can_manage_expense?

  def index
    @expenses = @group.expenses
      .includes(:category, payer_membership: :user, created_by_membership: :user)
      .order(expense_date: :desc, id: :desc)
    @total_expense_cents = @expenses.sum(&:amount_cents)
  end

  def show
    @shares = @expense.expense_shares
      .includes(group_membership: :user)
      .order(:group_membership_id)
  end

  def new
    load_form_collections
    @expense = @group.expenses.build(
      expense_date: Date.current,
      split_method: "equal",
      payer_membership: @current_membership,
      category: default_category
    )
    @amount_input = ""
    @selected_participant_ids = @memberships.map(&:id)
    @custom_share_inputs = {}
  end

  def create
    load_form_collections
    @expense = @group.expenses.build(expense_params)
    @expense.created_by_membership = @current_membership
    extract_split_form_inputs

    if ExpenseSplitter.save_expense(
      expense: @expense,
      amount_input: @amount_input,
      participant_membership_ids: @raw_participant_ids,
      custom_share_inputs: @custom_share_inputs
    )
      redirect_to group_expense_path(@group, @expense), notice: "Расход добавлен", status: :see_other
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
    load_form_collections
    @amount_input = ExpenseSplitter.format_cents(@expense.amount_cents)
    shares = @expense.expense_shares.order(:group_membership_id).to_a
    @selected_participant_ids = shares.map(&:group_membership_id)
    @custom_share_inputs = shares.each_with_object({}) do |share, hash|
      hash[share.group_membership_id.to_s] = ExpenseSplitter.format_cents(share.amount_cents)
    end
  end

  def update
    load_form_collections
    extract_split_form_inputs

    saved = @group.with_lock do
      @expense.lock!
      @expense.assign_attributes(expense_params)
      ExpenseSplitter.save_expense(
        expense: @expense,
        amount_input: @amount_input,
        participant_membership_ids: @raw_participant_ids,
        custom_share_inputs: @custom_share_inputs
      )
    end

    if saved
      redirect_to group_expense_path(@group, @expense), notice: "Расход обновлён", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def destroy
    @group.with_lock do
      @expense.lock!
      @expense.destroy!
    end

    redirect_to group_expenses_path(@group), notice: "Расход удалён", status: :see_other
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  private

  def find_group
    @group = current_user.groups.find_by(id: params[:group_id])
    return head :not_found unless @group

    @current_membership = @group.group_memberships.find_by!(user: current_user)
  end

  def find_expense
    @expense = @group.expenses
      .includes(:category, payer_membership: :user, created_by_membership: :user)
      .find_by(id: params[:id])
    head :not_found unless @expense
  end

  def require_manage_permission
    head :forbidden unless can_manage_expense?(@expense)
  end

  def can_manage_expense?(expense)
    @group.created_by_id == current_user.id ||
      expense.created_by_membership_id == @current_membership.id
  end

  def load_form_collections
    @categories = Category.order(:id).to_a
    @memberships = @group.group_memberships
      .includes(:user)
      .joins(:user)
      .order("users.name ASC, group_memberships.id ASC")
      .to_a
  end

  def default_category
    @categories.find { |category| category.name == "Другое" } || @categories.first
  end

  def expense_params
    params.expect(expense: [:title, :expense_date, :category_id, :payer_membership_id, :split_method, :notes])
  end

  def extract_split_form_inputs
    raw_expense = params[:expense]
    raw_expense = {} unless raw_expense.is_a?(ActionController::Parameters) || raw_expense.is_a?(Hash)

    raw_amount = raw_expense[:amount]
    @amount_input = raw_amount.is_a?(String) || raw_amount.is_a?(Integer) ? raw_amount.to_s : ""

    raw_participants = raw_expense[:participant_membership_ids]
    @raw_participant_ids = if raw_participants.is_a?(Array)
      raw_participants.select { |item| item.is_a?(String) || item.is_a?(Integer) }
    else
      []
    end
    @selected_participant_ids = @raw_participant_ids
      .map(&:to_s)
      .select { |id| /\A\d+\z/.match?(id) }
      .map(&:to_i)

    raw_custom = raw_expense[:custom_shares]
    @custom_share_inputs = {}
    if raw_custom.is_a?(ActionController::Parameters) || raw_custom.is_a?(Hash)
      custom_hash = raw_custom.is_a?(ActionController::Parameters) ? raw_custom.to_unsafe_h : raw_custom
      custom_hash.each do |key, value|
        next unless value.is_a?(String) || value.is_a?(Integer)

        @custom_share_inputs[key.to_s] = value.to_s
      end
    end
  end
end
