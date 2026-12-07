require "test_helper"

class AccountsAndGroupsTest < ActionDispatch::IntegrationTest
  PASSWORD = "example-password"

  setup do
    @owner = User.create!(name: "Ольга", email: "owner@example.test", password: PASSWORD)
    @member = User.create!(name: "Дмитрий", email: "member@example.test", password: PASSWORD)
    @outsider = User.create!(name: "Анна", email: "outsider@example.test", password: PASSWORD)
  end

  test "registration hashes the password and starts a session" do
    get register_path
    assert_response :success
    assert_select "form[action=?]", register_path

    assert_difference "User.count", 1 do
      post register_path, params: { user: registration(email: "New@Example.Test", password_digest: "forged") }
    end

    assert_response :see_other
    user = User.find_by!(email: "new@example.test")
    assert_equal user.id, request.session[:user_id]
    refute_includes [PASSWORD, "forged"], user.password_digest
    assert_equal user, user.authenticate(PASSWORD)
    follow_redirect!
    assert_select "h1", "Мои группы"
  end

  test "registration rejects duplicate normalized email short passwords and mismatched confirmation" do
    [
      { email: " OWNER@Example.Test " },
      { password: "short", password_confirmation: "short" },
      { password: "a" * 73, password_confirmation: "a" * 73 },
      { password_confirmation: "different" }
    ].each do |invalid|
      assert_no_difference "User.count" do
        post register_path, params: { user: registration(**invalid) }
      end
      assert_response :unprocessable_content
      assert_select "[role=alert] li", minimum: 1
      assert_nil request.session[:user_id]
    end
  end

  test "login accepts normalized email and logout ends access to private pages" do
    get root_path
    anonymous_session_id = request.session.id.public_id
    get login_path
    assert_response :success
    assert_select "form[action=?]", login_path

    sign_in @owner, email: " OWNER@EXAMPLE.TEST "
    assert_equal @owner.id, request.session[:user_id]
    refute_equal anonymous_session_id, request.session.id.public_id
    follow_redirect!
    assert_select "h1", "Мои группы"
    assert_select "form[action=?] input[name=_method][value=delete]", logout_path

    delete logout_path
    assert_response :see_other
    assert_redirected_to login_path
    assert_nil request.session[:user_id]
    get root_path
    assert_redirected_to login_path
  end

  test "incorrect and unknown credentials do not start a session" do
    [
      { email: @owner.email, password: "wrong-password" },
      { email: "unknown@example.test", password: PASSWORD }
    ].each do |credentials|
      post login_path, params: { session: credentials }
      assert_response :unprocessable_content
      assert_select "[role=alert]", "Неверный email или пароль"
      assert_nil request.session[:user_id]
    end
  end

  test "login rejects an overlong password even when its bcrypt prefix matches" do
    password = "a" * 72
    @owner.update!(password: password)

    post login_path, params: { session: { email: @owner.email, password: password + "b" } }

    assert_response :unprocessable_content
    assert_nil request.session[:user_id]
  end

  test "guests cannot list view create join or rename groups" do
    group = create_group(@owner)
    get root_path
    assert_redirected_to login_path
    get group_path(group)
    assert_redirected_to login_path
    get balances_group_path(group)
    assert_redirected_to login_path
    get new_group_path
    assert_redirected_to login_path
    get edit_group_path(group)
    assert_redirected_to login_path

    assert_no_difference ["Group.count", "GroupMembership.count"] do
      post groups_path, params: { group: { name: "Чужая группа" } }
      assert_redirected_to login_path
      post join_groups_path, params: { invite_code: group.invite_code }
      assert_redirected_to login_path
    end

    patch group_path(group), params: { group: { name: "Чужое имя" } }
    assert_redirected_to login_path
    assert_equal "Поездка", group.reload.name
  end

  test "creating a group adds the signed in owner and generates a code server side" do
    sign_in @owner
    get new_group_path
    assert_response :success

    assert_difference ["Group.count", "GroupMembership.count"], 1 do
      post groups_path, params: {
        group: { name: "Дача", description: "Расходы на поездку", created_by_id: @outsider.id, invite_code: "forged" }
      }
    end

    group = Group.find_by!(name: "Дача")
    assert_response :see_other
    assert_redirected_to group_path(group)
    assert_equal @owner, group.created_by
    assert_equal [@owner], group.users.to_a
    assert group.group_memberships.first.joined_at.present?
    assert_match(/\A[A-Za-z0-9_-]{32}\z/, group.invite_code)
    refute_equal group.invite_code, create_group(@owner, name: "Вторая группа").invite_code
    follow_redirect!
    assert_select "code", group.invite_code
    assert_select ".members li", @owner.name
  end

  test "invalid group creation has no partial owner membership" do
    sign_in @owner

    assert_no_difference ["Group.count", "GroupMembership.count"] do
      post groups_path, params: { group: { name: "" } }
    end

    assert_response :unprocessable_content
    assert_select "[role=alert] li", minimum: 1
  end

  test "joining by code adds one membership and hides the code and rename link from members" do
    group = create_group(@owner)
    sign_in @member

    assert_difference "GroupMembership.count", 1 do
      post join_groups_path, params: { invite_code: " #{group.invite_code} " }
    end
    assert_response :see_other
    assert_redirected_to group_path(group)
    follow_redirect!
    assert_select ".members li", @member.name
    assert_select ".members li", @owner.name
    refute_includes response.body, group.invite_code
    assert_select "a[href=?]", edit_group_path(group), count: 0

    assert_no_difference "GroupMembership.count" do
      post join_groups_path, params: { invite_code: group.invite_code }
    end
    assert_redirected_to group_path(group)
  end

  test "invalid codes do not create memberships" do
    sign_in @member
    assert_no_difference "GroupMembership.count" do
      post join_groups_path, params: { invite_code: "invalid-code" }
    end
    assert_response :unprocessable_content
    assert_select "[role=alert]", "Группа с таким кодом приглашения не найдена"
  end

  test "outsiders see only their groups and cannot access or rename another group" do
    private_group = create_group(@owner)
    own_group = create_group(@outsider, name: "Моя группа")
    sign_in @outsider

    get root_path
    assert_response :success
    assert_select "a[href=?]", group_path(own_group)
    assert_select "a[href=?]", group_path(private_group), count: 0
    get group_path(private_group)
    assert_response :not_found
    refute_includes response.body, private_group.invite_code
    get balances_group_path(private_group)
    assert_response :not_found
    get edit_group_path(private_group)
    assert_response :not_found
    patch group_path(private_group), params: { group: { name: "Чужое имя" } }
    assert_response :not_found
    assert_equal "Поездка", private_group.reload.name
  end

  test "members see the four balance components and signed totals on the balances page" do
    group = create_group(@owner)
    owner_membership = group.group_memberships.find_by!(user: @owner)
    member_membership = group.group_memberships.create!(user: @member, joined_at: Time.current)
    expense = group.expenses.build(
      title: "Билеты", expense_date: Date.current, split_method: "equal",
      category: Category.find_or_create_by!(name: "Другое"),
      payer_membership: owner_membership, created_by_membership: owner_membership
    )
    assert ExpenseSplitter.save_expense(
      expense: expense, amount_input: "10,00", participant_membership_ids: [member_membership.id]
    )
    group.settlements.create!(
      from_membership: member_membership, to_membership: owner_membership,
      recorded_by_membership: member_membership, amount_cents: 200, paid_at: Date.current
    )
    sign_in @member

    get balances_group_path(group)

    assert_response :success
    assert_select "section[aria-labelledby=group-balances] tbody tr", count: 2 do |rows|
      assert_equal ["Ольга", "10,00 ₽", "0,00 ₽", "0,00 ₽", "2,00 ₽", "+8,00 ₽"],
        rows[0].element_children.map(&:text)
      assert_equal ["Дмитрий", "0,00 ₽", "10,00 ₽", "2,00 ₽", "0,00 ₽", "−8,00 ₽"],
        rows[1].element_children.map(&:text)
    end
  end

  test "members cannot rename groups and owners can change only the name" do
    group = create_group(@owner)
    group.group_memberships.create!(user: @member, joined_at: Time.current)
    sign_in @member

    get edit_group_path(group)
    assert_response :forbidden
    patch group_path(group), params: { group: { name: "Попытка" } }
    assert_response :forbidden
    assert_equal "Поездка", group.reload.name

    delete logout_path
    sign_in @owner
    get edit_group_path(group)
    assert_response :success
    original_code = group.invite_code

    patch group_path(group), params: { group: { name: "", description: "Попытка" } }
    assert_response :unprocessable_content
    assert_select "[role=alert] li", minimum: 1

    patch group_path(group), params: {
      group: { name: "Летняя поездка", invite_code: "forged", description: "Попытка", created_by_id: @member.id }
    }
    assert_response :see_other
    assert_equal ["Летняя поездка", original_code, "Описание", @owner.id],
      group.reload.values_at(:name, :invite_code, :description, :created_by_id)
  end

  private

  def registration(**overrides)
    { name: "Новый пользователь", email: "new@example.test", password: PASSWORD, password_confirmation: PASSWORD }
      .merge(overrides)
  end

  def sign_in(user, email: user.email)
    post login_path, params: { session: { email: email, password: PASSWORD } }
    assert_response :see_other
    assert_redirected_to root_path
  end

  def create_group(owner, name: "Поездка")
    Group.new(name: name, description: "Описание", created_by: owner).tap do |group|
      assert group.save_with_owner_membership, group.errors.full_messages.to_sentence
    end
  end
end
