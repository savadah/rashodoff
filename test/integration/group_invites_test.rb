require "test_helper"

class GroupInvitesTest < ActionDispatch::IntegrationTest
  PASSWORD = "example-password"

  setup do
    @owner = User.create!(name: "Кирилл", email: "kirill@example.test", password: PASSWORD)
    @friend = User.create!(name: "Артём", email: "artem@example.test", password: PASSWORD)
    @outsider = User.create!(name: "Анна", email: "anna@example.test", password: PASSWORD)
    @group = Group.new(name: "Шанхай 2026", description: "Поездка вчетвером", created_by: @owner)
    assert @group.save_with_owner_membership
  end

  test "guest opens invite link sees group name registers and lands directly in the group" do
    get group_invite_path(@group.invite_code)
    assert_response :success
    assert_select "h1", "Шанхай 2026"
    assert_select "a[href=?]", register_path
    assert_select "a[href=?]", login_path
    refute_includes response.body, "Поездка вчетвером"
    assert_equal @group.invite_code, request.session[:pending_invite_code]

    get register_path
    assert_response :success
    assert_includes response.body, "Шанхай 2026"

    anonymous_session_id = request.session.id.public_id

    assert_difference ["User.count", "GroupMembership.count"], 1 do
      post register_path, params: {
        user: {
          name: "Новый друг",
          email: "newfriend@example.test",
          password: PASSWORD,
          password_confirmation: PASSWORD
        }
      }
    end

    assert_response :see_other
    assert_redirected_to group_path(@group)
    refute_equal anonymous_session_id, request.session.id.public_id
    assert_nil request.session[:pending_invite_code]

    follow_redirect!
    assert_response :success
    assert_select "h1", "Шанхай 2026"
    assert_select ".members li", "Новый друг"
  end

  test "guest opens invite link signs in and automatically joins the group" do
    get group_invite_path(@group.invite_code)
    assert_response :success
    assert_select "h1", "Шанхай 2026"

    get login_path
    assert_response :success
    assert_includes response.body, "Шанхай 2026"

    assert_difference "GroupMembership.count", 1 do
      post login_path, params: { session: { email: @friend.email, password: PASSWORD } }
    end

    assert_response :see_other
    assert_redirected_to group_path(@group)
    assert_nil request.session[:pending_invite_code]
    assert @group.group_memberships.exists?(user_id: @friend.id)
  end

  test "signed in non-member confirms joining via POST and GET does not mutate membership" do
    sign_in @friend

    assert_no_difference "GroupMembership.count" do
      get group_invite_path(@group.invite_code)
    end
    assert_response :success
    assert_select "h1", "Шанхай 2026"
    assert_select "form[action=?]", group_invite_path(@group.invite_code)

    assert_difference "GroupMembership.count", 1 do
      post group_invite_path(@group.invite_code)
    end
    assert_response :see_other
    assert_redirected_to group_path(@group)

    # Visiting the invite link again as an existing member redirects straight to the group
    assert_no_difference "GroupMembership.count" do
      get group_invite_path(@group.invite_code)
    end
    assert_response :see_other
    assert_redirected_to group_path(@group)
  end

  test "invalid invite link returns not found and does not create memberships" do
    assert_no_difference "GroupMembership.count" do
      get group_invite_path("nonexistent-code")
    end
    assert_response :not_found
    assert_select "h1", "Приглашение недействительно"

    sign_in @friend
    assert_no_difference "GroupMembership.count" do
      post group_invite_path("nonexistent-code")
    end
    assert_response :not_found
  end

  test "owner can regenerate invite link invalidating old code while keeping existing members" do
    @group.add_member!(@friend)
    old_code = @group.invite_code

    sign_in @owner
    get group_path(@group)
    assert_response :success
    assert_includes response.body, group_invite_url(old_code)
    assert_select "form[action=?]", regenerate_invite_group_path(@group)

    post regenerate_invite_group_path(@group)
    assert_response :see_other
    assert_redirected_to group_path(@group)

    new_code = @group.reload.invite_code
    refute_equal old_code, new_code
    assert_match(/\A[A-Za-z0-9_-]{32}\z/, new_code)
    assert @group.group_memberships.exists?(user_id: @friend.id)

    delete logout_path

    # Old invite link no longer works
    get group_invite_path(old_code)
    assert_response :not_found

    # New invite link works cleanly
    get group_invite_path(new_code)
    assert_response :success
    assert_select "h1", "Шанхай 2026"
  end

  test "regenerating invite before guest completes registration does not join invalidated group" do
    get group_invite_path(@group.invite_code)
    assert_response :success

    # Owner regenerates the code in the meantime
    assert @group.regenerate_invite_code!

    assert_difference "User.count", 1 do
      assert_no_difference "GroupMembership.count" do
        post register_path, params: {
          user: {
            name: "Поздний гость",
            email: "late@example.test",
            password: PASSWORD,
            password_confirmation: PASSWORD
          }
        }
      end
    end

    assert_response :see_other
    assert_redirected_to root_path
  end

  test "only group owner can regenerate invite link" do
    @group.add_member!(@friend)
    original_code = @group.invite_code

    # Guest
    post regenerate_invite_group_path(@group)
    assert_redirected_to login_path
    assert_equal original_code, @group.reload.invite_code

    # Non-owner member
    sign_in @friend
    post regenerate_invite_group_path(@group)
    assert_response :forbidden
    assert_equal original_code, @group.reload.invite_code
    delete logout_path

    # Outsider
    sign_in @outsider
    post regenerate_invite_group_path(@group)
    assert_response :not_found
    assert_equal original_code, @group.reload.invite_code
  end

  private

  def sign_in(user)
    post login_path, params: { session: { email: user.email, password: PASSWORD } }
    assert_response :see_other
    assert_redirected_to root_path
  end
end
