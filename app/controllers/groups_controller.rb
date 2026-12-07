class GroupsController < ApplicationController
  before_action :require_user
  before_action :find_group, only: [:show, :balances, :analytics, :edit, :update, :regenerate_invite, :add_known_members]
  before_action :require_owner, only: [:edit, :update, :regenerate_invite, :add_known_members]

  def index
    @groups = current_user.groups.order(:name, :id)
  end

  def show
    @members = @group.users.order(:name, :id)
    @total_expense_cents = @group.expenses.sum(:amount_cents).to_i
    @known_candidates = if @group.created_by_id == current_user.id
      @group.known_member_candidates_for(current_user)
    else
      []
    end
  end

  def balances
    @balance_result = BalanceCalculator.call(@group)
  end

  def analytics
    @category_totals = @group.expenses
      .joins(:category)
      .group("expenses.category_id", "categories.name")
      .order("categories.name", "expenses.category_id")
      .sum(:amount_cents)
    @total_expense_cents = @category_totals.values.sum
  end

  def new
    @group = Group.new
  end

  def create
    @group = current_user.created_groups.build(params.expect(group: [:name, :description]))

    if @group.save_with_owner_membership
      redirect_to @group, notice: "Группа создана", status: :see_other
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
  end

  def update
    if @group.update(params.expect(group: [:name]))
      redirect_to @group, notice: "Название группы обновлено", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end

  def join
    invite_code = params.permit(:invite_code)[:invite_code].to_s.strip
    group = Group.find_by(invite_code: invite_code)
    unless group
      flash.now[:alert] = "Группа с таким кодом приглашения не найдена"
      index
      return render :index, status: :unprocessable_content
    end

    group.add_member!(current_user)
    session.delete(:pending_invite_code)

    redirect_to group, status: :see_other
  end

  def regenerate_invite
    if @group.regenerate_invite_code!
      redirect_to @group, notice: "Ссылка и код приглашения обновлены. Старая ссылка больше не действует", status: :see_other
    else
      redirect_to @group, alert: @group.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def add_known_members
    requested_ids = Array(params[:user_ids]).map(&:to_i).select(&:positive?).uniq
    allowed_users = @group.known_member_candidates_for(current_user).map(&:user).index_by(&:id)
    selected_users = requested_ids.filter_map { |id| allowed_users[id] }

    if selected_users.empty?
      return redirect_to @group, alert: "Выберите хотя бы одного знакомого для добавления", status: :see_other
    end

    @group.with_lock do
      selected_users.each do |user|
        @group.group_memberships.find_or_create_by!(user: user) do |membership|
          membership.joined_at = Time.current
        end
      end
    end

    notice_text = if selected_users.size == 1
      "Участник #{selected_users.first.name} добавлен в группу"
    else
      "Добавлено участников: #{selected_users.size}"
    end
    redirect_to @group, notice: notice_text, status: :see_other
  end

  private

  def find_group
    @group = current_user.groups.find_by(id: params[:id])
    head :not_found unless @group
  end

  def require_owner
    head :forbidden unless @group.created_by_id == current_user.id
  end
end
