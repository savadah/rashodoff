require "test_helper"

class GroupCreationTest < ActiveSupport::TestCase
  setup do
    @owner = User.create!(name: "Нина", email: "nina@example.test", password: "example-password")
  end

  test "a duplicate invite code is retried and the owner membership is saved once" do
    Group.create!(created_by: @owner, name: "Существующая группа", invite_code: "collision")
    group = Group.new(created_by: @owner, name: "Новая группа")
    codes = ["collision", "fresh-code"]
    group.define_singleton_method(:generate_invite_code) { codes.shift }

    assert_difference ["Group.count", "GroupMembership.count"], 1 do
      assert group.save_with_owner_membership
    end
    assert_equal "fresh-code", group.reload.invite_code
    assert_equal [@owner], group.users.to_a
  end

  test "failure to save the owner membership rolls back group creation" do
    group = Group.new(created_by: @owner, name: "Новая группа")
    group.group_memberships.define_singleton_method(:create!) do |**|
      raise ActiveRecord::RecordInvalid.new(GroupMembership.new)
    end

    assert_no_difference ["Group.count", "GroupMembership.count"] do
      refute group.save_with_owner_membership
    end
    assert group.new_record?
    assert group.errors[:base].present?
  end

  test "a conflict at the database unique index is retried after rollback" do
    Group.create!(created_by: @owner, name: "Существующая группа", invite_code: "collision")
    group = Group.new(created_by: @owner, name: "Новая группа")
    codes = ["collision", "fresh-code"]
    group.define_singleton_method(:generate_invite_code) { codes.shift }
    # Skip only this test object's validation to simulate another insert after validation.
    group.define_singleton_method(:save!) { super(validate: false) }

    assert_difference ["Group.count", "GroupMembership.count"], 1 do
      assert group.save_with_owner_membership
    end
    assert_equal "fresh-code", group.reload.invite_code
    assert_equal [@owner], group.users.to_a
  end
end
