require "test_helper"

class BalanceCalculatorTest < ActiveSupport::TestCase
  setup do
    @alice, @boris, @vera, @gleb = %w[alice boris vera gleb].map do |name|
      User.create!(name: name.capitalize, email: "balance-#{name}@example.test", password: "example-password")
    end
    @group = Group.new(name: "Балансы", created_by: @alice)
    assert @group.save_with_owner_membership
    @a = @group.group_memberships.find_by!(user: @alice)
    @b, @v, @g = [@boris, @vera, @gleb].map do |user|
      @group.group_memberships.create!(user: user, joined_at: Time.current)
    end
    @category = Category.find_or_create_by!(name: "Другое")
  end

  test "includes members without expenses or settlements" do
    result = BalanceCalculator.call(@group)

    assert_nil result.error
    assert_equal [@a, @b, @v, @g].index_with { 0 }.transform_keys(&:id), result.net_balances
    assert_equal [[0, 0, 0, 0]] * 4, components(result)
  end

  test "calculates all four components and ignores another group's records" do
    add_expense(@group, @a, "10,00", [@b, @v])
    add_expense(@group, @b, "6,01", [@a, @b, @v])
    @group.settlements.create!(
      from_membership: @v, to_membership: @a, recorded_by_membership: @a, amount_cents: 125, paid_at: Date.current
    )
    other = Group.new(name: "Другая группа", created_by: @alice)
    assert other.save_with_owner_membership
    other_a = other.group_memberships.find_by!(user: @alice)
    other_b = other.group_memberships.create!(user: @boris, joined_at: Time.current)
    add_expense(other, other_a, "100,00", [other_b])
    other.settlements.create!(
      from_membership: other_b, to_membership: other_a, recorded_by_membership: other_b,
      amount_cents: 250, paid_at: Date.current
    )

    result = BalanceCalculator.call(@group)

    assert_nil result.error
    assert_equal [[1000, 201, 0, 125], [601, 700, 0, 0], [0, 700, 125, 0], [0, 0, 0, 0]], components(result)
    assert_equal({ @a.id => 674, @b.id => -99, @v.id => -575, @g.id => 0 }, result.net_balances)
    assert_equal 0, result.net_balances.values.sum

    assert_no_difference "Settlement.count" do
      plan = SettlementCalculator.call(result.net_balances)

      assert_nil plan.error
      assert_equal [[@b.id, @a.id, 99], [@v.id, @a.id, 575]],
        plan.transfers.map { |transfer| [transfer.from_membership_id, transfer.to_membership_id, transfer.amount_cents] }
    end
  end

  test "returns an error when stored shares do not close the group balance" do
    expense = add_expense(@group, @a, "1,00", [@b])
    expense.expense_shares.first.update!(amount_cents: 99)

    result = BalanceCalculator.call(@group)

    assert_match(/сумма чистых балансов должна быть равна нулю/, result.error)
    assert_empty result.balances
  end

  test "sums amounts beyond the range of a single BIGINT without losing cents" do
    add_expense(@group, @a, "92233720368547758,07", [@b])
    add_expense(@group, @a, "0,01", [@b])

    result = BalanceCalculator.call(@group)

    assert_nil result.error
    assert_equal 9_223_372_036_854_775_808, result.net_balances.fetch(@a.id)
    assert_equal(-9_223_372_036_854_775_808, result.net_balances.fetch(@b.id))
  end

  private

  def components(result)
    result.balances.map { |row| [row.paid_cents, row.share_cents, row.sent_cents, row.received_cents] }
  end

  def add_expense(group, payer, amount, participants)
    expense = group.expenses.build(
      title: "Контрольный расход", payer_membership: payer, created_by_membership: payer,
      expense_date: Date.current, category: @category, split_method: "equal"
    )
    assert ExpenseSplitter.save_expense(
      expense: expense, amount_input: amount, participant_membership_ids: participants.map(&:id)
    )
    expense
  end
end
