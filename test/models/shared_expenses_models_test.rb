require "test_helper"

class SharedExpensesModelsTest < ActiveSupport::TestCase
  setup do
    @alice = User.create!(name: "Алиса", email: "alice@example.test", password_digest: "test-digest")
    @bob = User.create!(name: "Борис", email: "bob@example.test", password_digest: "test-digest")
    @group = Group.create!(name: "Поездка", created_by: @alice, invite_code: "trip")
    @other_group = Group.create!(name: "Покупки", created_by: @bob, invite_code: "shopping")
    @payer = @group.group_memberships.create!(user: @alice, joined_at: Time.current)
    @participant = @group.group_memberships.create!(user: @bob, joined_at: Time.current)
    @outsider = @other_group.group_memberships.create!(user: @bob, joined_at: Time.current)
    @category = Category.create!(name: "Тестовая категория")
    @expense = @group.expenses.create!(
      category: @category, payer_membership: @payer, created_by_membership: @participant,
      title: "Билеты", amount_cents: 3_000_000_000, expense_date: Date.current, split_method: "equal"
    )
  end

  test "normalizes email on write and lookup and validates unique email" do
    user = User.create!(name: "Анна", email: "  Anna@Example.Test ", password_digest: "test-digest")

    assert_equal "anna@example.test", user.reload.email
    assert_equal user, User.find_by!(email: "ANNA@example.test")
    assert_invalid_attribute user.dup, :email
    assert_invalid_attribute User.new(name: "Анна", email: "anna2@example.test"), :password
  end

  test "links owners and members to groups and rejects duplicate invitation codes and memberships" do
    assert_equal @alice, @group.created_by
    assert_equal [@group], @alice.created_groups.to_a
    assert_equal [@alice, @bob].sort, @group.users.sort
    assert_equal [@group, @other_group].sort, @bob.groups.sort
    assert_invalid_attribute @group.dup, :invite_code
    assert_invalid_attribute @participant.dup, :user_id
  end

  test "expense validates amount, split method and every associated membership" do
    assert_equal 3_000_000_000, @expense.reload.amount_cents
    assert_equal @category, @expense.category
    assert_equal @payer, @expense.payer_membership
    assert_equal @participant, @expense.created_by_membership

    [0, -1, "1.5"].each do |amount|
      assert_invalid_attribute @expense.dup.tap { |expense| expense.amount_cents = amount }, :amount_cents
    end
    assert_invalid_attribute @expense.dup.tap { |expense| expense.split_method = "percent" }, :split_method
    assert_invalid_attribute @expense.dup.tap { |expense| expense.category = nil }, :category
    %i[payer_membership created_by_membership].each do |association|
      expense = @expense.dup
      expense.public_send("#{association}=", @outsider)
      assert_invalid_attribute expense, association
    end
  end

  test "permits zero shares with distinct participants from the expense group" do
    share = @expense.expense_shares.create!(group_membership: @participant, amount_cents: 0)
    assert_equal 0, share.reload.amount_cents
    assert_equal [share], @participant.expense_shares.to_a
    assert_invalid_attribute share.dup, :group_membership_id
    assert_invalid_attribute share.dup.tap { |row| row.amount_cents = -1 }, :amount_cents
    assert_invalid_attribute share.dup.tap { |row| row.group_membership = @outsider }, :group_membership
  end

  test "settlement validates amount, distinct parties and every associated membership" do
    settlement = @group.settlements.create!(
      from_membership: @participant, to_membership: @payer, recorded_by_membership: @payer,
      amount_cents: 3_000_000_000, paid_at: Time.current
    )
    assert_equal 3_000_000_000, settlement.reload.amount_cents
    assert_equal @payer, settlement.recorded_by_membership
    assert_invalid_attribute settlement.dup.tap { |row| row.to_membership = @participant }, :to_membership
    [0, -1, "1.5"].each do |amount|
      assert_invalid_attribute settlement.dup.tap { |row| row.amount_cents = amount }, :amount_cents
    end
    %i[from_membership to_membership recorded_by_membership].each do |association|
      row = settlement.dup
      row.public_send("#{association}=", @outsider)
      assert_invalid_attribute row, association
    end
  end

  test "category names are unique and seeds can run twice without duplicates" do
    assert_invalid_attribute @category.dup, :name
    names = ["Продукты", "Транспорт", "Жильё", "Кафе и рестораны", "Развлечения", "Другое"]

    load Rails.root.join("db/seeds.rb")
    first_ids = Category.where(name: names).order(:id).ids
    load Rails.root.join("db/seeds.rb")

    assert_equal names.sort, Category.where(name: names).pluck(:name).sort
    assert_equal first_ids, Category.where(name: names).order(:id).ids
  end

  test "rejects moving an existing membership and preserves its financial history" do
    share, settlement = create_financial_history

    assert_rejected_update @payer, { group: @other_group }, :group_id, @expense, share, settlement
  end

  test "rejects replacing the user of an existing membership and preserves its financial history" do
    share, settlement = create_financial_history
    new_user = User.create!(name: "Вера", email: "vera@example.test", password_digest: "test-digest")

    assert_rejected_update @payer, { user: new_user }, :user_id, @expense, share, settlement
  end

  test "rejects moving an expense with shares even after reassigning payer and creator" do
    share, settlement = create_financial_history
    other_payer = @other_group.group_memberships.create!(user: @alice, joined_at: Time.current)

    assert_rejected_update @expense, {
      group: @other_group, payer_membership: other_payer, created_by_membership: @outsider
    }, :group_id, share, settlement
  end

  test "rejects moving a settlement even after reassigning all participants" do
    share, settlement = create_financial_history
    other_payer = @other_group.group_memberships.create!(user: @alice, joined_at: Time.current)

    assert_rejected_update settlement, {
      group: @other_group, from_membership: @outsider, to_membership: other_payer,
      recorded_by_membership: other_payer
    }, :group_id, @expense, share
  end

  test "allows creating financial records and editing allowed fields within the original group" do
    share, settlement = create_financial_history

    joined_at = Time.current.change(usec: 0) - 1.day
    @payer.update!(joined_at: joined_at)
    @expense.update!(title: "Новые билеты", payer_membership: @participant, amount_cents: 200)
    share.update!(amount_cents: 200)
    settlement.update!(amount_cents: 50, notes: "Исправлена сумма")

    assert_equal [@group.id, @alice.id, joined_at], @payer.reload.values_at(:group_id, :user_id, :joined_at)
    assert_equal [@group.id, @participant.id, "Новые билеты", 200],
      @expense.reload.values_at(:group_id, :payer_membership_id, :title, :amount_cents)
    assert_equal [@expense.id, @payer.id, 200], share.reload.values_at(:expense_id, :group_membership_id, :amount_cents)
    assert_equal [@group.id, 50, "Исправлена сумма"], settlement.reload.values_at(:group_id, :amount_cents, :notes)
  end

  test "PostgreSQL enforces uniqueness even when Active Record validations are bypassed" do
    share = @expense.expense_shares.create!(group_membership: @participant, amount_cents: 0)

    [@alice, @group, @participant, @category, share].each do |record|
      assert_raises(ActiveRecord::RecordNotUnique) do
        in_savepoint { record.class.insert_all!([record.attributes.except("id")]) }
      end
    end
  end

  test "PostgreSQL rejects missing references and required values" do
    assert_raises(ActiveRecord::InvalidForeignKey) do
      in_savepoint { @expense.update_column(:payer_membership_id, GroupMembership.maximum(:id) + 1) }
    end
    assert_raises(ActiveRecord::NotNullViolation) do
      in_savepoint { @expense.update_column(:category_id, nil) }
    end
  end

  test "PostgreSQL check constraints reject invalid values when model validations are bypassed" do
    share = @expense.expense_shares.create!(group_membership: @participant, amount_cents: 0)
    settlement = @group.settlements.create!(
      from_membership: @participant, to_membership: @payer, recorded_by_membership: @participant,
      amount_cents: 100, paid_at: Time.current
    )

    assert_check_violation { User.where(id: @alice.id).update_all("email = 'UPPER@example.test'") }
    assert_check_violation { @expense.update_column(:amount_cents, 0) }
    assert_check_violation { @expense.update_column(:split_method, "percent") }
    assert_check_violation { share.update_column(:amount_cents, -1) }
    assert_check_violation { settlement.update_column(:amount_cents, 0) }
    assert_check_violation { settlement.update_column(:to_membership_id, @participant.id) }
  end

  private

  def create_financial_history
    share = @expense.expense_shares.create!(group_membership: @payer, amount_cents: @expense.amount_cents)
    settlement = @group.settlements.create!(
      from_membership: @participant, to_membership: @payer, recorded_by_membership: @payer,
      amount_cents: 100, paid_at: Time.current
    )
    [share, settlement]
  end

  def assert_rejected_update(record, changes, attribute, *related_records)
    snapshots = [record, *related_records].to_h { |row| [row, row.reload.attributes] }

    assert_not record.update(changes)
    assert_equal [attribute], record.errors.attribute_names
    snapshots.each { |row, snapshot| assert_equal snapshot, row.reload.attributes }
  end

  def assert_invalid_attribute(record, attribute)
    assert_not record.valid?
    assert record.errors.include?(attribute), record.errors.full_messages.to_sentence
  end

  def in_savepoint(&block)
    ApplicationRecord.transaction(requires_new: true, &block)
  end

  def assert_check_violation(&block)
    error = assert_raises(ActiveRecord::StatementInvalid) { in_savepoint(&block) }
    assert_instance_of PG::CheckViolation, error.cause
  end
end
