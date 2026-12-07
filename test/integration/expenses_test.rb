require "test_helper"

class ExpensesTest < ActionDispatch::IntegrationTest
  PASSWORD = "example-password"

  setup do
    @owner = User.create!(name: "Ольга", email: "exp_owner@example.test", password: PASSWORD)
    @creator = User.create!(name: "Дмитрий", email: "exp_creator@example.test", password: PASSWORD)
    @member = User.create!(name: "Ирина", email: "exp_member@example.test", password: PASSWORD)
    @outsider = User.create!(name: "Анна", email: "exp_outsider@example.test", password: PASSWORD)

    @group = create_group(@owner, name: "Отпуск")
    @owner_membership = @group.group_memberships.find_by!(user: @owner)
    @creator_membership = @group.group_memberships.create!(user: @creator, joined_at: Time.current)
    @member_membership = @group.group_memberships.create!(user: @member, joined_at: Time.current)

    @other_group = create_group(@outsider, name: "Соседняя группа")
    @outsider_membership = @other_group.group_memberships.find_by!(user: @outsider)
    @owner_in_other_group = @other_group.group_memberships.create!(user: @owner, joined_at: Time.current)

    @food_category = Category.find_or_create_by!(name: "Продукты")
    @other_category = Category.find_or_create_by!(name: "Другое")
  end

  test "guests cannot access any expense routes" do
    expense = create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "100,00",
      participants: [@owner_membership.id, @creator_membership.id]
    )

    get group_expenses_path(@group)
    assert_redirected_to login_path
    get group_expense_path(@group, expense)
    assert_redirected_to login_path
    get new_group_expense_path(@group)
    assert_redirected_to login_path
    get edit_group_expense_path(@group, expense)
    assert_redirected_to login_path

    assert_no_difference ["Expense.count", "ExpenseShare.count"] do
      post group_expenses_path(@group), params: { expense: { title: "Гость", amount: "10" } }
      assert_redirected_to login_path
      patch group_expense_path(@group, expense), params: { expense: { title: "Правка" } }
      assert_redirected_to login_path
      delete group_expense_path(@group, expense)
      assert_redirected_to login_path
    end
  end

  test "member creates equal expense with remainder distribution and views list and details" do
    sign_in @creator

    get new_group_expense_path(@group)
    assert_response :success
    assert_select "select[name='expense[category_id]'] option[selected][value=?]", @other_category.id.to_s

    assert_difference -> { Expense.count } => 1, -> { ExpenseShare.count } => 3 do
      post group_expenses_path(@group), params: {
        expense: {
          title: "Кофе на троих",
          amount: "10,00",
          expense_date: "2026-11-20",
          category_id: @food_category.id,
          payer_membership_id: @owner_membership.id,
          created_by_membership_id: @owner_membership.id, # must be ignored
          group_id: @other_group.id, # must be ignored
          split_method: "equal",
          participant_membership_ids: [@member_membership.id, @owner_membership.id, @creator_membership.id],
          notes: "В аэропорту"
        }
      }
    end

    expense = Expense.find_by!(title: "Кофе на троих")
    assert_response :see_other
    assert_redirected_to group_expense_path(@group, expense)

    assert_equal @group.id, expense.group_id
    assert_equal @creator_membership.id, expense.created_by_membership_id
    assert_equal @owner_membership.id, expense.payer_membership_id
    assert_equal 1000, expense.amount_cents
    assert_equal "equal", expense.split_method

    shares = expense.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)
    assert_equal [
      [@owner_membership.id, 334],
      [@creator_membership.id, 333],
      [@member_membership.id, 333]
    ], shares

    follow_redirect!
    assert_response :success
    assert_select "h1", "Кофе на троих"
    assert_includes response.body, "10,00 ₽"
    assert_includes response.body, "3,34 ₽"
    assert_includes response.body, "3,33 ₽"
    assert_includes response.body, "В аэропорту"
    assert_select "a[href=?]", edit_group_expense_path(@group, expense)
    assert_select "form[action=?] input[name=_method][value=delete]", group_expense_path(@group, expense)

    get group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 10,00 ₽"
    assert_select "a[href=?]", group_expense_path(@group, expense), count: 0

    get group_expenses_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 10,00 ₽"
    assert_select "a[href=?]", group_expense_path(@group, expense), "Кофе на троих"
  end

  test "member creates custom expense where payer is not among participants" do
    sign_in @owner

    assert_difference -> { Expense.count } => 1, -> { ExpenseShare.count } => 2 do
      post group_expenses_path(@group), params: {
        expense: {
          title: "Билеты для друзей",
          amount: "1250.50",
          expense_date: "2026-11-21",
          category_id: @other_category.id,
          payer_membership_id: @owner_membership.id,
          split_method: "custom",
          participant_membership_ids: [@creator_membership.id.to_s, @member_membership.id.to_s],
          custom_shares: {
            @owner_membership.id.to_s => "",
            @creator_membership.id.to_s => "1250,50",
            @member_membership.id.to_s => "0"
          }
        }
      }
    end

    expense = Expense.find_by!(title: "Билеты для друзей")
    assert_response :see_other
    assert_equal 125_050, expense.amount_cents
    shares = expense.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)
    assert_equal [[@creator_membership.id, 125_050], [@member_membership.id, 0]], shares
  end

  test "invalid expense inputs and cross-group memberships are rejected without partial saves" do
    sign_in @owner

    invalid_payloads = [
      { title: "Нулевая", amount: "0", split_method: "equal", participant_membership_ids: [@owner_membership.id] },
      { title: "Отрицательная", amount: "-50", split_method: "equal", participant_membership_ids: [@owner_membership.id] },
      { title: "Три знака", amount: "10,123", split_method: "equal", participant_membership_ids: [@owner_membership.id] },
      { title: "Без участников", amount: "100", split_method: "equal", participant_membership_ids: [] },
      { title: "Дубли", amount: "100", split_method: "equal", participant_membership_ids: [@owner_membership.id, @owner_membership.id] },
      {
        title: "Неверная сумма долей",
        amount: "100",
        split_method: "custom",
        participant_membership_ids: [@owner_membership.id, @creator_membership.id],
        custom_shares: { @owner_membership.id.to_s => "60", @creator_membership.id.to_s => "30" }
      },
      {
        title: "Отрицательная доля",
        amount: "100",
        split_method: "custom",
        participant_membership_ids: [@owner_membership.id, @creator_membership.id],
        custom_shares: { @owner_membership.id.to_s => "110", @creator_membership.id.to_s => "-10" }
      },
      {
        title: "Чужой плательщик",
        amount: "100",
        payer_membership_id: @owner_in_other_group.id,
        split_method: "equal",
        participant_membership_ids: [@owner_membership.id]
      },
      {
        title: "Чужой участник",
        amount: "100",
        split_method: "equal",
        participant_membership_ids: [@owner_membership.id, @owner_in_other_group.id]
      },
      {
        title: "Чужой ключ custom_shares",
        amount: "100",
        split_method: "custom",
        participant_membership_ids: [@owner_membership.id],
        custom_shares: { @owner_membership.id.to_s => "100", @outsider_membership.id.to_s => "50" }
      }
    ]

    invalid_payloads.each do |overrides|
      payload = {
        title: "Проверка",
        amount: "100,00",
        expense_date: "2026-11-22",
        category_id: @other_category.id,
        payer_membership_id: @owner_membership.id,
        split_method: "equal",
        participant_membership_ids: [@owner_membership.id]
      }.merge(overrides)

      assert_no_difference ["Expense.count", "ExpenseShare.count"], "Payload should fail: #{overrides[:title]}" do
        post group_expenses_path(@group), params: { expense: payload }
      end
      assert_response :unprocessable_content
      assert_select "[role=alert] li", minimum: 1
    end
  end

  test "only creator or group owner can edit and delete expenses while preserving settlements" do
    expense = create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @creator_membership,
      amount: "300,00",
      participants: [@owner_membership.id, @creator_membership.id, @member_membership.id]
    )
    settlement = @group.settlements.create!(
      from_membership: @creator_membership,
      to_membership: @owner_membership,
      recorded_by_membership: @creator_membership,
      amount_cents: 10_000,
      paid_at: Time.current
    )

    # Regular member (not creator, not owner) can view, cannot edit or delete
    sign_in @member
    get group_expense_path(@group, expense)
    assert_response :success
    assert_select "a[href=?]", edit_group_expense_path(@group, expense), count: 0
    assert_select "form[action=?] input[name=_method][value=delete]", group_expense_path(@group, expense), count: 0

    get edit_group_expense_path(@group, expense)
    assert_response :forbidden
    patch group_expense_path(@group, expense), params: {
      expense: { title: "Запрещённая правка", amount: "100", expense_date: Date.current, category_id: @other_category.id, payer_membership_id: @member_membership.id, split_method: "equal", participant_membership_ids: [@member_membership.id] }
    }
    assert_response :forbidden
    assert_no_difference ["Expense.count", "ExpenseShare.count"] do
      delete group_expense_path(@group, expense)
    end
    assert_response :forbidden
    assert_equal "Обед", expense.reload.title

    # Creator can edit (with warning displayed) and invalid edit preserves original DB state
    sign_out
    sign_in @creator
    get edit_group_expense_path(@group, expense)
    assert_response :success
    assert_includes response.body, "взаиморасчёты будут пересчитаны"

    patch group_expense_path(@group, expense), params: {
      expense: {
        title: "Ошибочное обновление",
        amount: "200,00",
        expense_date: "2026-11-22",
        category_id: @food_category.id,
        payer_membership_id: @creator_membership.id,
        split_method: "custom",
        participant_membership_ids: [@creator_membership.id, @member_membership.id],
        custom_shares: { @creator_membership.id.to_s => "100", @member_membership.id.to_s => "50" }
      }
    }
    assert_response :unprocessable_content
    assert_equal "Обед", expense.reload.title
    assert_equal 30_000, expense.amount_cents
    assert_equal 3, expense.expense_shares.count

    patch group_expense_path(@group, expense), params: {
      expense: {
        title: "Обед обновлённый",
        amount: "200,00",
        expense_date: "2026-11-22",
        category_id: @food_category.id,
        payer_membership_id: @creator_membership.id,
        split_method: "custom",
        participant_membership_ids: [@creator_membership.id, @member_membership.id],
        custom_shares: { @creator_membership.id.to_s => "120,00", @member_membership.id.to_s => "80,00" }
      }
    }
    assert_response :see_other
    expense.reload
    assert_equal "Обед обновлённый", expense.title
    assert_equal 20_000, expense.amount_cents
    assert_equal "custom", expense.split_method
    assert_equal [[@creator_membership.id, 12_000], [@member_membership.id, 8_000]],
      expense.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)
    assert Settlement.exists?(settlement.id)

    # Group owner can edit and delete another member's expense, keeping created_by_membership intact
    sign_out
    sign_in @owner
    patch group_expense_path(@group, expense), params: {
      expense: {
        title: "Обед проверен владельцем",
        amount: "200,00",
        expense_date: "2026-11-22",
        category_id: @food_category.id,
        payer_membership_id: @owner_membership.id,
        created_by_membership_id: @owner_membership.id, # must remain original creator
        split_method: "equal",
        participant_membership_ids: [@owner_membership.id, @member_membership.id]
      }
    }
    assert_response :see_other
    assert_equal @creator_membership.id, expense.reload.created_by_membership_id
    assert_equal "Обед проверен владельцем", expense.title

    assert_difference -> { Expense.count } => -1, -> { ExpenseShare.count } => -2, -> { Settlement.count } => 0 do
      delete group_expense_path(@group, expense)
    end
    assert_response :see_other
    assert_redirected_to group_expenses_path(@group)
    assert Settlement.exists?(settlement.id)

    # Creator can also delete their own expense while preserving settlements
    own_expense = create_expense(
      group: @group,
      payer: @creator_membership,
      creator: @creator_membership,
      amount: "150,00",
      participants: [@creator_membership.id, @member_membership.id]
    )
    sign_out
    sign_in @creator
    assert_difference -> { Expense.count } => -1, -> { ExpenseShare.count } => -2, -> { Settlement.count } => 0 do
      delete group_expense_path(@group, own_expense)
    end
    assert_response :see_other
    assert_redirected_to group_expenses_path(@group)
    assert Settlement.exists?(settlement.id)
  end

  test "outsiders and cross-group URL tampering receive 404" do
    expense = create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "50,00",
      participants: [@owner_membership.id]
    )

    # Outsider not in @group
    sign_in @outsider
    get group_expenses_path(@group)
    assert_response :not_found
    get group_expense_path(@group, expense)
    assert_response :not_found
    get new_group_expense_path(@group)
    assert_response :not_found
    post group_expenses_path(@group), params: { expense: { title: "Вторжение", amount: "10" } }
    assert_response :not_found
    get edit_group_expense_path(@group, expense)
    assert_response :not_found
    patch group_expense_path(@group, expense), params: { expense: { title: "Вторжение" } }
    assert_response :not_found
    delete group_expense_path(@group, expense)
    assert_response :not_found
    assert Expense.exists?(expense.id)

    # User who is member of BOTH groups cannot access @group's expense via @other_group's route
    sign_out
    sign_in @owner
    get group_expense_path(@other_group, expense)
    assert_response :not_found
    get edit_group_expense_path(@other_group, expense)
    assert_response :not_found
    patch group_expense_path(@other_group, expense), params: { expense: { title: "Подмена группы" } }
    assert_response :not_found
    delete group_expense_path(@other_group, expense)
    assert_response :not_found
    assert Expense.exists?(expense.id)
  end

  private

  def sign_in(user)
    post login_path, params: { session: { email: user.email, password: PASSWORD } }
    assert_response :see_other
  end

  def sign_out
    delete logout_path
    assert_response :see_other
  end

  def create_group(owner, name:)
    Group.new(name: name, description: "Описание", created_by: owner).tap do |group|
      assert group.save_with_owner_membership, group.errors.full_messages.to_sentence
    end
  end

  def create_expense(group:, payer:, creator:, amount:, participants:)
    expense = group.expenses.build(
      title: "Обед",
      expense_date: Date.current,
      category: @other_category,
      payer_membership: payer,
      created_by_membership: creator,
      split_method: "equal"
    )
    assert ExpenseSplitter.save_expense(
      expense: expense,
      amount_input: amount,
      participant_membership_ids: participants
    ), expense.errors.full_messages.to_sentence
    expense
  end
end
