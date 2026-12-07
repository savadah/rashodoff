require "test_helper"

class GroupAnalyticsTest < ActionDispatch::IntegrationTest
  PASSWORD = "example-password"

  setup do
    @owner = User.create!(name: "Анна", email: "analytics-owner@example.test", password: PASSWORD)
    @other = User.create!(name: "Борис", email: "analytics-other@example.test", password: PASSWORD)
    @group = create_group(@owner, "Поездка")
    @payer = @group.group_memberships.find_by!(user: @owner)
    @participant = @group.group_memberships.create!(user: @other, joined_at: Time.current)
    @food = Category.find_or_create_by!(name: "Продукты")
    @transport = Category.find_or_create_by!(name: "Транспорт")
  end

  test "shows the group total and category totals without other groups or transfers" do
    expense(@group, @payer, @participant, @transport, 120_000, date: Date.new(2025, 1, 15))
    expense(@group, @payer, @participant, @transport, 30_001, date: Date.new(2027, 12, 31))
    expense(@group, @payer, @participant, @food, 9_999, date: Date.new(2026, 6, 1))
    other_group = create_group(@owner, "Другая поездка")
    other_payer = other_group.group_memberships.find_by!(user: @owner)
    expense(other_group, other_payer, other_payer, @transport, 90_000)

    payment = SettlementRecorder.new(group: @group, actor_membership: @participant).create(
      attributes: { from_membership_id: @participant.id, to_membership_id: @payer.id, paid_at: Date.current },
      amount_input: "200"
    )
    assert_equal :ok, payment.status
    sign_in(@owner)

    get group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 1 600,00 ₽"
    assert_select "a[href=?]", analytics_group_path(@group), text: "Аналитика"

    get analytics_group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 1 600,00 ₽"
    assert_select "tbody tr", count: 2 do |rows|
      assert_equal [["Продукты", "99,99 ₽"], ["Транспорт", "1 500,01 ₽"]],
        rows.map { |row| row.element_children.map(&:text) }
    end
    assert_select "a[href=?]", balances_group_path(@group)
    assert_select "a[href=?]", history_group_settlements_path(@group)

    # Independent of expense dates and creation order
    reordered_group = create_group(@owner, "Другой порядок")
    reordered_payer = reordered_group.group_memberships.find_by!(user: @owner)
    reordered_participant = reordered_group.group_memberships.create!(user: @other, joined_at: Time.current)
    expense(reordered_group, reordered_payer, reordered_participant, @food, 9_999, date: Date.new(2028, 3, 10))
    expense(reordered_group, reordered_payer, reordered_participant, @transport, 30_001, date: Date.new(2024, 2, 2))
    expense(reordered_group, reordered_payer, reordered_participant, @transport, 120_000, date: Date.new(2026, 11, 1))

    get analytics_group_path(reordered_group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 1 600,00 ₽"
    assert_select "tbody tr", count: 2 do |rows|
      assert_equal [["Продукты", "99,99 ₽"], ["Транспорт", "1 500,01 ₽"]],
        rows.map { |row| row.element_children.map(&:text) }
    end
  end

  test "takes exact category and group totals above the range of a single BIGINT without Float rounding" do
    expense(@group, @payer, @participant, @food, 9_223_372_036_854_775_807)
    expense(@group, @payer, @participant, @food, 2)
    expense(@group, @payer, @participant, @transport, 3)
    sign_in(@owner)
    food_total = "92 233 720 368 547 758,09 ₽"
    group_total = "92 233 720 368 547 758,12 ₽"

    get group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: #{group_total}"
    get analytics_group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: #{group_total}"
    assert_select "tbody tr", count: 2 do |rows|
      assert_equal [["Продукты", food_total], ["Транспорт", "0,03 ₽"]],
        rows.map { |row| row.element_children.map(&:text) }
    end
  end

  test "shows an empty total to a group member and rejects guests and outsiders" do
    get analytics_group_path(@group)
    assert_redirected_to login_path

    inaccessible = create_group(@owner, "Закрытая группа")
    inaccessible_payer = inaccessible.group_memberships.find_by!(user: @owner)
    expense(inaccessible, inaccessible_payer, inaccessible_payer, @transport, 77_700)

    sign_in(@other)
    get analytics_group_path(inaccessible)
    assert_response :not_found
    refute_includes response.body, "777,00"
    refute_includes response.body, "Транспорт"

    get group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 0,00 ₽"

    get analytics_group_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 0,00 ₽"
    assert_select "p", text: "В этой группе пока нет расходов."
    assert_select "table", count: 0
  end

  test "renders shared group navigation with a single active tab and separated page content" do
    saved_expense = expense(@group, @payer, @participant, @food, 5_000)
    payment = SettlementRecorder.new(group: @group, actor_membership: @participant).create(
      attributes: { from_membership_id: @participant.id, to_membership_id: @payer.id, paid_at: Date.current },
      amount_input: "20"
    )
    assert_equal :ok, payment.status
    sign_in(@owner)

    expected_hrefs = [
      root_path,
      group_path(@group),
      group_expenses_path(@group),
      balances_group_path(@group),
      group_settlements_path(@group),
      history_group_settlements_path(@group),
      analytics_group_path(@group)
    ]

    [
      [group_path(@group), group_path(@group), true],
      [edit_group_path(@group), group_path(@group), false],
      [group_expenses_path(@group), group_expenses_path(@group), true],
      [new_group_expense_path(@group), group_expenses_path(@group), false],
      [group_expense_path(@group, saved_expense), group_expenses_path(@group), false],
      [edit_group_expense_path(@group, saved_expense), group_expenses_path(@group), false],
      [balances_group_path(@group), balances_group_path(@group), true],
      [group_settlements_path(@group), group_settlements_path(@group), true],
      [new_group_settlement_path(@group), group_settlements_path(@group), false],
      [history_group_settlements_path(@group), history_group_settlements_path(@group), true],
      [edit_group_settlement_path(@group, payment.settlement), history_group_settlements_path(@group), false],
      [analytics_group_path(@group), analytics_group_path(@group), true]
    ].each do |path, active_href, exact_page|
      get path
      assert_response :success
      expected_hrefs.each do |href|
        assert_select "nav.group-nav a[href=?]", href, count: 1
      end
      assert_select "nav.group-nav a.group-nav-active", count: 1
      assert_select "nav.group-nav a.button.group-nav-active:not(.secondary)[href=?]", active_href, count: 1
      assert_select "nav.group-nav a.button.secondary[href=?]", root_path, count: 1
      if exact_page
        assert_select "nav.group-nav a[aria-current=page][href=?]", active_href, count: 1
      else
        assert_select "nav.group-nav a[aria-current=page]", count: 0
      end
    end

    # Each main tab renders only its own section
    get group_path(@group)
    assert_select "#group-about", count: 1
    assert_select "#group-balances", count: 0
    assert_select "table", count: 0

    get balances_group_path(@group)
    assert_select "#group-balances", count: 1
    assert_select "#group-about", count: 0
    assert_select "#proposed-settlements", count: 0

    get group_settlements_path(@group)
    assert_select "#proposed-settlements", count: 1
    assert_select "#settlement-history", count: 0

    get history_group_settlements_path(@group)
    assert_select "#settlement-history", count: 1
    assert_select "#proposed-settlements", count: 0

    get analytics_group_path(@group)
    assert_select "#analytics-expenses", count: 1
    assert_select "#group-balances", count: 0
  end

  test "shows balance calculation error on balances page without rendering an empty table" do
    @group.expenses.create!(
      title: "Расход без долей",
      expense_date: Date.current,
      category: @food,
      payer_membership: @payer,
      created_by_membership: @payer,
      split_method: "equal",
      amount_cents: 10_000
    )
    sign_in(@owner)

    get balances_group_path(@group)
    assert_response :success
    assert_select "nav.group-nav a.button.group-nav-active:not(.secondary)[href=?]", balances_group_path(@group), count: 1
    assert_select "section[aria-labelledby=group-balances] [role=alert]", /сумма чистых балансов должна быть равна нулю/
    assert_select "table", count: 0
  end

  test "preserves the single active navigation tab after 422 validation errors" do
    saved_expense = expense(@group, @payer, @participant, @food, 10_000)
    payment = SettlementRecorder.new(group: @group, actor_membership: @participant).create(
      attributes: { from_membership_id: @participant.id, to_membership_id: @payer.id, paid_at: Date.current },
      amount_input: "20"
    )
    assert_equal :ok, payment.status
    sign_in(@owner)

    patch group_path(@group), params: { group: { name: "" } }
    assert_response :unprocessable_content
    assert_single_active_tab(group_path(@group))

    post group_expenses_path(@group), params: {
      expense: {
        title: "Ошибочный",
        amount: "0",
        expense_date: Date.current,
        category_id: @food.id,
        payer_membership_id: @payer.id,
        split_method: "equal",
        participant_membership_ids: [@participant.id]
      }
    }
    assert_response :unprocessable_content
    assert_single_active_tab(group_expenses_path(@group))

    patch group_expense_path(@group, saved_expense), params: {
      expense: {
        title: "",
        amount: "100,00",
        expense_date: Date.current,
        category_id: @food.id,
        payer_membership_id: @payer.id,
        split_method: "equal",
        participant_membership_ids: [@participant.id]
      }
    }
    assert_response :unprocessable_content
    assert_single_active_tab(group_expenses_path(@group))

    post group_settlements_path(@group), params: {
      settlement: {
        from_membership_id: @participant.id,
        to_membership_id: @payer.id,
        amount: "0",
        paid_at: Date.current
      }
    }
    assert_response :unprocessable_content
    assert_single_active_tab(group_settlements_path(@group))

    patch group_settlement_path(@group, payment.settlement), params: {
      settlement: {
        from_membership_id: @participant.id,
        to_membership_id: @payer.id,
        amount: "999999",
        paid_at: Date.current
      }
    }
    assert_response :unprocessable_content
    assert_single_active_tab(history_group_settlements_path(@group))
  end

  test "renders empty states for expenses and settlement history and returns 404 for unknown groups" do
    sign_in(@other)

    get group_expenses_path(@group)
    assert_response :success
    assert_select "p", text: "Всего расходов: 0,00 ₽"
    assert_select "p", text: "В этой группе пока нет расходов."
    assert_select "table", count: 0

    get history_group_settlements_path(@group)
    assert_response :success
    assert_select "p", text: "В этой группе пока не записано ни одного фактического перевода."
    assert_select "table", count: 0

    [
      balances_group_path(999_999),
      analytics_group_path(999_999),
      history_group_settlements_path(999_999)
    ].each do |missing_path|
      get missing_path
      assert_response :not_found
    end
  end

  test "renders the theme switcher on the login and group pages" do
    get login_path
    assert_theme_switcher

    sign_in(@owner)
    get group_path(@group)
    assert_theme_switcher
  end

  private

  def assert_theme_switcher
    assert_response :success
    assert_select "html[data-theme=minimal][data-color-scheme=light]", count: 1
    assert_select ".settings-menu button.settings-trigger[aria-label=?][aria-controls=appearance-menu][aria-expanded=false]",
      "Настройки оформления", count: 1
    assert_select "#appearance-menu[hidden] .color-scheme-switcher[role=group]", count: 1 do
      assert_select "button[data-color-scheme-choice=light][aria-pressed=true]", text: "Светлая", count: 1
      assert_select "button[data-color-scheme-choice=dark][aria-pressed=false]", text: "Тёмная", count: 1
    end
    assert_select "#appearance-menu[hidden] .theme-switcher[role=group]", count: 1 do
      assert_select "button[data-theme-choice=minimal][aria-pressed=true]", text: "Минимализм", count: 1
      assert_select "button[data-theme-choice=glass][aria-pressed=false]", text: "Стекло", count: 1
    end
  end

  def assert_single_active_tab(active_href)
    assert_select "nav.group-nav a.group-nav-active", count: 1
    assert_select "nav.group-nav a.button.group-nav-active:not(.secondary)[href=?]", active_href, count: 1
    assert_select "nav.group-nav a.button.secondary[href=?]", root_path, count: 1
    assert_select "nav.group-nav a[aria-current=page]", count: 0
  end

  def create_group(user, name)
    group = Group.new(created_by: user, name: name)
    assert group.save_with_owner_membership
    group
  end

  def sign_in(user)
    post login_path, params: { session: { email: user.email, password: PASSWORD } }
    assert_response :see_other
  end

  def expense(group, payer, participant, category, cents, date: Date.current)
    expense = group.expenses.build(title: "Расход", category: category, expense_date: date,
      split_method: "equal", payer_membership: payer, created_by_membership: payer)
    assert ExpenseSplitter.save_expense(expense: expense,
      amount_input: ExpenseSplitter.format_cents(cents), participant_membership_ids: [participant.id])
    expense
  end
end
