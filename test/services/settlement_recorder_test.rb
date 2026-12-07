require "test_helper"

class SettlementRecorderTest < ActiveSupport::TestCase
  setup do
    @users = %w[owner debtor other outsider].map do |role|
      User.create!(name: role, email: "recorder-#{role}@example.test", password: "example-password")
    end
    @group = Group.new(name: "Взаиморасчёты", created_by: @users.first)
    assert @group.save_with_owner_membership
    @owner = @group.group_memberships.find_by!(user: @users.first)
    @debtor, @other = @users[1..2].map { |user| @group.group_memberships.create!(user: user, joined_at: Time.current) }
    outsider_group = Group.new(name: "Другая группа", created_by: @users.last)
    assert outsider_group.save_with_owner_membership
    @outsider = outsider_group.group_memberships.find_by!(user: @users.last)
    category = Category.find_or_create_by!(name: "Другое")
    @expense = @group.expenses.build(
      title: "Расход", expense_date: Date.current, category: category, split_method: "equal",
      payer_membership: @owner, created_by_membership: @owner
    )
    assert ExpenseSplitter.save_expense(expense: @expense, amount_input: "10", participant_membership_ids: [@debtor.id])
  end

  test "records partial and full payments by the sender or owner and keeps the real author" do
    assert_equal :not_found, create_as(@outsider, "1").status
    assert_equal :forbidden, create_as(@other, "1").status
    first = create_as(@debtor, "4", recorded_by_membership_id: @other.id)
    assert_equal :ok, first.status
    assert_equal [400, @debtor.id], first.settlement.values_at(:amount_cents, :recorded_by_membership_id)
    assert_equal [-600, 600], balances
    second = create_as(@owner, "6")
    assert_equal :ok, second.status
    assert_equal @owner.id, second.settlement.recorded_by_membership_id
    assert_equal [0, 0], balances
    assert_equal :forbidden, recorder(@debtor).update(id: second.settlement.id, attributes: {}, amount_input: "6").status
    assert_equal :forbidden, recorder(@debtor).destroy(id: second.settlement.id).status
    assert_no_difference "Settlement.count" do
      result = create_as(@debtor, "0,01")
      assert_equal :invalid, result.status
      assert_includes result.settlement.errors[:base], "У отправителя нет долга."
    end
  end

  test "rejects invalid amounts, cross-group parties, self transfers and amount above either side" do
    assert_no_difference "Settlement.count" do
      %w[0 -1 0,001 abc 92233720368547758,08 10,01].each do |input|
        assert_equal :invalid, create_as(@debtor, input).status
      end
      assert_equal :invalid, create_as(@debtor, "1", to_membership_id: @outsider.id).status
      assert_equal :invalid, create_as(@debtor, "1", to_membership_id: @debtor.id).status
      assert_equal :invalid, create_as(@debtor, "1", paid_at: "not-a-date").status

      second_expense = @group.expenses.build(
        title: "Второй расход", expense_date: Date.current, category: @expense.category, split_method: "equal",
        payer_membership: @other, created_by_membership: @other
      )
      assert ExpenseSplitter.save_expense(expense: second_expense, amount_input: "5", participant_membership_ids: [@debtor.id])
      assert_equal :invalid, create_as(@debtor, "10,01").status
    end
  end

  test "updates against the balance without the old payment and restricts editing and deletion" do
    settlement = create_as(@debtor, "4").settlement
    assert_equal :forbidden, recorder(@other).update(id: settlement.id, attributes: {}, amount_input: "8").status
    assert_equal :forbidden, recorder(@other).destroy(id: settlement.id).status
    assert_equal :invalid, recorder(@owner).update(id: settlement.id, attributes: { notes: "Bad" }, amount_input: "11").status
    assert_equal [400, nil], settlement.reload.values_at(:amount_cents, :notes)

    assert_equal :ok, recorder(@owner).update(id: settlement.id,
      attributes: { notes: "Исправлено", recorded_by_membership_id: @owner.id }, amount_input: "8").status
    assert_equal [800, "Исправлено", @debtor.id], settlement.reload.values_at(:amount_cents, :notes, :recorded_by_membership_id)
    assert_equal [-200, 200], balances
    assert_equal :ok, recorder(@debtor).destroy(id: settlement.id).status
    assert_equal [-1000, 1000], balances
    assert_equal :not_found, recorder(@owner).destroy(id: settlement.id).status
  end

  test "checks sender permissions before validating an unauthorised request" do
    settlement = create_as(@debtor, "4").settlement
    saved_attributes = settlement.attributes

    assert_no_difference "Settlement.count" do
      assert_equal :forbidden, create_as(@other, "0", paid_at: "").status
      assert_equal :forbidden, create_as(@other, "1", to_membership_id: @outsider.id).status
      assert_equal :forbidden, recorder(@debtor).update(
        id: settlement.id, attributes: { from_membership_id: @other.id, paid_at: "" }, amount_input: "0"
      ).status
      assert_equal :invalid, create_as(@debtor, "1", from_membership_id: "").status
    end
    assert_equal saved_attributes, settlement.reload.attributes
  end

  test "rejects a transfer date beyond the PostgreSQL timestamp range" do
    assert_no_difference "Settlement.count" do
      result = create_as(@debtor, "1", paid_at: "999999-01-01")
      assert_equal :invalid, result.status
      assert result.settlement.errors[:paid_at].any?
    end
  end

  test "records separate payments when an aggregate balance exceeds BIGINT" do
    assert ExpenseSplitter.save_expense(
      expense: @expense, amount_input: "92233720368547758,07", participant_membership_ids: [@debtor.id]
    )
    remainder = @group.expenses.build(
      title: "Остаток", expense_date: Date.current, category: @expense.category, split_method: "equal",
      payer_membership: @owner, created_by_membership: @owner
    )
    assert ExpenseSplitter.save_expense(
      expense: remainder, amount_input: "0,01", participant_membership_ids: [@debtor.id]
    )

    assert_equal [-9_223_372_036_854_775_808, 9_223_372_036_854_775_808], balances
    first = create_as(@debtor, "92233720368547758,07")
    assert_equal :ok, first.status
    assert_equal 9_223_372_036_854_775_807, first.settlement.reload.amount_cents
    assert_equal [-1, 1], balances
    assert_equal :ok, create_as(@debtor, "0,01").status
    assert_equal [0, 0], balances
  end

  test "preserves a balance error and does not write a transfer" do
    settlement = create_as(@debtor, "4").settlement
    @expense.expense_shares.first.update!(amount_cents: 999)
    before = settlement.attributes

    assert_no_difference "Settlement.count" do
      [create_as(@debtor, "1"), recorder(@debtor).update(id: settlement.id, attributes: { notes: "New" }, amount_input: "5")].each do |result|
        assert_equal :invalid, result.status
        assert_match(/сумма чистых балансов должна быть равна нулю/, result.settlement.errors[:base].join)
      end
    end
    assert_equal before, settlement.reload.attributes
  end

  test "author keeps editing and deleting rights after owner changes sender without reverting sender" do
    anna = User.create!(name: "Анна", email: "anna-repro@example.test", password: "example-password")
    boris = User.create!(name: "Борис", email: "boris-repro@example.test", password: "example-password")
    vera = User.create!(name: "Вера", email: "vera-repro@example.test", password: "example-password")
    group = Group.new(name: "Смена отправителя", created_by: anna)
    assert group.save_with_owner_membership
    anna_m = group.group_memberships.find_by!(user: anna)
    boris_m = group.group_memberships.create!(user: boris, joined_at: Time.current)
    vera_m = group.group_memberships.create!(user: vera, joined_at: Time.current)

    expense = group.expenses.build(
      title: "Общий расход", expense_date: Date.current, category: @expense.category, split_method: "equal",
      payer_membership: anna_m, created_by_membership: anna_m
    )
    assert ExpenseSplitter.save_expense(
      expense: expense, amount_input: "200,00", participant_membership_ids: [boris_m.id, vera_m.id]
    )
    assert_equal [20_000, -10_000, -10_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)

    # Step 1: Boris records 40,00 ₽ to Anna
    created = SettlementRecorder.new(group: group, actor_membership: boris_m).create(
      attributes: { from_membership_id: boris_m.id, to_membership_id: anna_m.id, paid_at: Date.current },
      amount_input: "40,00"
    )
    assert_equal :ok, created.status
    settlement = created.settlement
    assert_equal [boris_m.id, anna_m.id, boris_m.id, 4_000],
      settlement.reload.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents)

    # Step 2: Anna (owner) changes sender from Boris to Vera
    reassigned = SettlementRecorder.new(group: group, actor_membership: anna_m).update(
      id: settlement.id,
      attributes: { from_membership_id: vera_m.id, to_membership_id: anna_m.id, paid_at: Date.current },
      amount_input: "40,00"
    )
    assert_equal :ok, reassigned.status
    assert_equal [vera_m.id, anna_m.id, boris_m.id, 4_000],
      settlement.reload.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents)
    assert_equal [16_000, -10_000, -6_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)

    # Step 3: Boris (author) updates only notes (omitting from_membership_id) -> succeeds, Vera stays sender
    edited = SettlementRecorder.new(group: group, actor_membership: boris_m).update(
      id: settlement.id,
      attributes: { to_membership_id: anna_m.id, paid_at: Date.current, notes: "Уточнение назначения перевода" },
      amount_input: "40,00"
    )
    assert_equal :ok, edited.status
    assert_equal [vera_m.id, anna_m.id, boris_m.id, 4_000, "Уточнение назначения перевода"],
      settlement.reload.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents, :notes)
    assert_equal [16_000, -10_000, -6_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)

    # Attempting to overwrite sender back to Boris (or blank) is rejected with :forbidden without modifying DB
    [boris_m.id, anna_m.id, ""].each do |tampered_sender|
      rejected = SettlementRecorder.new(group: group, actor_membership: boris_m).update(
        id: settlement.id,
        attributes: { from_membership_id: tampered_sender, to_membership_id: anna_m.id, paid_at: Date.current, notes: "Подмена" },
        amount_input: "40,00"
      )
      assert_equal :forbidden, rejected.status
      assert_equal [vera_m.id, "Уточнение назначения перевода"], settlement.reload.values_at(:from_membership_id, :notes)
    end

    # Invalid edit after sender change preserves DB state
    invalid = SettlementRecorder.new(group: group, actor_membership: boris_m).update(
      id: settlement.id,
      attributes: { to_membership_id: anna_m.id, paid_at: Date.current, notes: "Превышение" },
      amount_input: "150,00"
    )
    assert_equal :invalid, invalid.status
    assert_equal [vera_m.id, 4_000, "Уточнение назначения перевода"],
      settlement.reload.values_at(:from_membership_id, :amount_cents, :notes)

    # Author can delete the record after owner changed sender, restoring initial balances
    deleted = SettlementRecorder.new(group: group, actor_membership: boris_m).destroy(id: settlement.id)
    assert_equal :ok, deleted.status
    assert_not Settlement.exists?(settlement.id)
    assert_equal [20_000, -10_000, -10_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)
  end

  private

  def create_as(actor, amount, **changes)
    attributes = { from_membership_id: @debtor.id, to_membership_id: @owner.id, paid_at: Date.current }
    recorder(actor).create(attributes: attributes.merge(changes), amount_input: amount)
  end

  def recorder(actor)
    SettlementRecorder.new(group: @group, actor_membership: actor)
  end

  def balances
    BalanceCalculator.call(@group).net_balances.values_at(@debtor.id, @owner.id)
  end
end
