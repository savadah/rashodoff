require "test_helper"

class KnownMembersAndFullNameTest < ActionDispatch::IntegrationTest
  PASSWORD = "example-password"

  setup do
    @owner = User.create!(name: "Кирилл Морозов", email: "kirill@example.test", password: PASSWORD)
    @artem = User.create!(name: "Артём Соколов", email: "artem@example.test", password: PASSWORD)
    @maxim = User.create!(name: "Максим Волков", email: "maxim@example.test", password: PASSWORD)
    @stranger = User.create!(name: "Анна Смирнова", email: "stranger@example.test", password: PASSWORD)
  end

  test "registration with first_name and last_name combines into full name and validates both" do
    get register_path
    assert_response :success
    assert_select "input[name=?]", "user[first_name]"
    assert_select "input[name=?]", "user[last_name]"

    assert_no_difference "User.count" do
      post register_path, params: {
        user: {
          first_name: "Артём",
          last_name: "   ",
          email: "split1@example.test",
          password: PASSWORD,
          password_confirmation: PASSWORD
        }
      }
    end
    assert_response :unprocessable_content
    assert_select "[role=alert]", /Фамилия/

    assert_no_difference "User.count" do
      post register_path, params: {
        user: {
          first_name: "",
          last_name: "Петров",
          email: "split2@example.test",
          password: PASSWORD,
          password_confirmation: PASSWORD
        }
      }
    end
    assert_response :unprocessable_content
    assert_select "[role=alert]", /Имя/

    assert_difference "User.count", 1 do
      post register_path, params: {
        user: {
          first_name: " Артём ",
          last_name: " Петров ",
          email: "artem.petrov@example.test",
          password: PASSWORD,
          password_confirmation: PASSWORD
        }
      }
    end
    assert_response :see_other
    assert_equal "Артём Петров", User.find_by!(email: "artem.petrov@example.test").name
  end

  test "new account with no prior groups sees empty known members list" do
    fresh_group = create_group(@owner, name: "Первая группа")
    sign_in @owner

    get group_path(fresh_group)
    assert_response :success
    assert_select "#invite-panel-known .known-empty-title", "Список пуст"
    assert_select "#invite-panel-known form", count: 0
  end

  test "owner can add known members from previous groups and cannot spoof strangers" do
    past_group = create_group(@owner, name: "Шанхай 2026")
    past_group.add_member!(@artem)
    past_group.add_member!(@maxim)

    unrelated_group = create_group(@stranger, name: "Чужая поездка")
    assert unrelated_group.persisted?

    new_group = create_group(@owner, name: "Кафешка")
    sign_in @owner

    get group_path(new_group)
    assert_response :success
    assert_select "[data-known-tile]", count: 2
    assert_includes response.body, "Артём Соколов"
    assert_includes response.body, "Максим Волков"
    assert_includes response.body, "Шанхай 2026"
    refute_includes response.body, "Анна Смирнова"
    assert_select "dialog[data-known-confirm-dialog]", count: 1

    # Attempt to include both valid known users AND a forged stranger user_id
    assert_difference "GroupMembership.count", 2 do
      post add_known_members_group_path(new_group), params: {
        user_ids: [@artem.id, @maxim.id, @stranger.id]
      }
    end

    assert_response :see_other
    assert_redirected_to group_path(new_group)
    assert new_group.group_memberships.exists?(user_id: @artem.id)
    assert new_group.group_memberships.exists?(user_id: @maxim.id)
    refute new_group.group_memberships.exists?(user_id: @stranger.id)

    # Once all known users are added, the list becomes empty
    follow_redirect!
    assert_select ".members li", "Артём Соколов"
    assert_select ".members li", "Максим Волков"
    assert_select "#invite-panel-known .known-empty-title", "Список пуст"
  end

  test "empty selection does not add memberships and shows alert" do
    past_group = create_group(@owner, name: "Шанхай 2026")
    past_group.add_member!(@artem)
    new_group = create_group(@owner, name: "Кафешка")

    sign_in @owner
    assert_no_difference "GroupMembership.count" do
      post add_known_members_group_path(new_group), params: { user_ids: [] }
    end
    assert_response :see_other
    assert_redirected_to group_path(new_group)
  end

  test "only group owner can add known members" do
    past_group = create_group(@owner, name: "Шанхай 2026")
    past_group.add_member!(@artem)
    past_group.add_member!(@maxim)

    new_group = create_group(@owner, name: "Кафешка")
    new_group.add_member!(@artem)

    # Guest
    post add_known_members_group_path(new_group), params: { user_ids: [@maxim.id] }
    assert_redirected_to login_path

    # Non-owner member
    sign_in @artem
    assert_no_difference "GroupMembership.count" do
      post add_known_members_group_path(new_group), params: { user_ids: [@maxim.id] }
    end
    assert_response :forbidden
    delete logout_path

    # Outsider
    sign_in @stranger
    assert_no_difference "GroupMembership.count" do
      post add_known_members_group_path(new_group), params: { user_ids: [@maxim.id] }
    end
    assert_response :not_found
  end

  private

  def sign_in(user)
    post login_path, params: { session: { email: user.email, password: PASSWORD } }
    assert_response :see_other
    assert_redirected_to root_path
  end

  def create_group(owner, name:)
    Group.new(name: name, description: "Описание", created_by: owner).tap do |group|
      assert group.save_with_owner_membership, group.errors.full_messages.to_sentence
    end
  end
end
