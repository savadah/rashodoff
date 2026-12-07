require "test_helper"
require "timeout"

class SettlementConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    token = SecureRandom.hex(8)
    @users = %w[owner debtor].map do |role|
      User.create!(name: role, email: "race-#{token}-#{role}@example.test", password: "example-password")
    end
    @group = Group.new(name: "Проверка блокировок #{token}", created_by: @users.first)
    assert @group.save_with_owner_membership
    @owner = @group.group_memberships.find_by!(user: @users.first)
    @debtor = @group.group_memberships.create!(user: @users.last, joined_at: Time.current)
    @category = Category.create!(name: "Проверка блокировок #{token}")
    @expense = @group.expenses.build(
      title: "Расход", expense_date: Date.current, category: @category, split_method: "equal",
      payer_membership: @owner, created_by_membership: @owner
    )
    assert save_expense(@expense, "10")
  end

  teardown do
    ApplicationRecord.transaction do
      if @group&.persisted?
        @group.settlements.each(&:destroy!)
        @group.expenses.each(&:destroy!)
        @group.group_memberships.each(&:destroy!)
        @group.destroy!
      end
      @category&.destroy!
      @users&.each(&:destroy!)
    end
  end

  test "a waiting payment uses the remaining debt instead of writing a second excess payment" do
    statuses = overlap(-> { record("7").status }, -> { record("7").status })

    assert_equal [:ok, :invalid], statuses
    assert_equal [700], @group.settlements.pluck(:amount_cents)
    assert_equal [-300, 300], balances
  end

  test "a waiting payment can use the exact remaining debt" do
    statuses = overlap(-> { record("4").status }, -> { record("6").status })

    assert_equal [:ok, :ok], statuses
    assert_equal [400, 600], @group.settlements.order(:id).pluck(:amount_cents)
    assert_equal [0, 0], balances
  end

  test "edit and delete serialize without resurrecting a deleted payment" do
    settlement_id = record("4").settlement.id
    edit = -> { recorder.update(id: settlement_id, attributes: { notes: "Исправлено" }, amount_input: "8").status }
    delete = -> { recorder.destroy(id: settlement_id).status }

    assert_equal [:ok, :ok], overlap(edit, delete)
    assert_empty @group.settlements.reload
    assert_equal [-1000, 1000], balances

    settlement_id = record("4").settlement.id
    assert_equal [:ok, :not_found], overlap(delete, edit)
    assert_empty @group.settlements.reload
    assert_equal [-1000, 1000], balances
  end

  test "an expense edit and a payment share the same group lock in both orders" do
    edit = -> { save_expense(Expense.find(@expense.id), "4") }
    pay = -> { record("7").status }

    assert_equal [true, :invalid], overlap(edit, pay)
    assert_empty @group.settlements.reload
    assert_equal [-400, 400], balances
    assert_equal [400, 400], [@expense.reload.amount_cents, @expense.expense_shares.sum(:amount_cents)]

    assert save_expense(@expense, "10")
    assert_equal [:ok, true], overlap(pay, edit)
    assert_equal [700], @group.settlements.pluck(:amount_cents)
    assert_equal [300, -300], balances
    assert_equal [400, 400], [@expense.reload.amount_cents, @expense.expense_shares.sum(:amount_cents)]
  end

  test "concurrent owner sender reassignment is not reverted by a waiting author edit" do
    vera_user = User.create!(name: "vera", email: "race-#{SecureRandom.hex(6)}-vera@example.test", password: "example-password")
    @users << vera_user
    vera = @group.group_memberships.create!(user: vera_user, joined_at: Time.current)

    assert ExpenseSplitter.save_expense(
      expense: @expense, amount_input: "200,00", participant_membership_ids: [@debtor.id, vera.id]
    )
    settlement = SettlementRecorder.new(group: @group, actor_membership: @debtor).create(
      attributes: { from_membership_id: @debtor.id, to_membership_id: @owner.id, paid_at: Date.current },
      amount_input: "40,00"
    ).settlement

    owner_reassign = lambda do
      SettlementRecorder.new(group: Group.find(@group.id), actor_membership: @owner).update(
        id: settlement.id,
        attributes: { from_membership_id: vera.id, to_membership_id: @owner.id, paid_at: Date.current },
        amount_input: "40,00"
      ).status
    end
    author_edit_notes = lambda do
      SettlementRecorder.new(group: Group.find(@group.id), actor_membership: @debtor).update(
        id: settlement.id,
        attributes: { to_membership_id: @owner.id, paid_at: Date.current, notes: "Уточнение назначения перевода" },
        amount_input: "40,00"
      ).status
    end

    assert_equal [:ok, :ok], overlap(owner_reassign, author_edit_notes)
    assert_equal [vera.id, @owner.id, @debtor.id, 4_000, "Уточнение назначения перевода"],
      settlement.reload.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents, :notes)
    assert_equal [16_000, -10_000, -6_000],
      BalanceCalculator.call(@group).net_balances.values_at(@owner.id, @debtor.id, vera.id)

    # Second concurrent run starts with Boris (@debtor) as actual sender before owner reassigns Boris -> Vera
    second_settlement = SettlementRecorder.new(group: @group, actor_membership: @debtor).create(
      attributes: { from_membership_id: @debtor.id, to_membership_id: @owner.id, paid_at: Date.current },
      amount_input: "30,00"
    ).settlement
    assert_equal @debtor.id, second_settlement.reload.from_membership_id

    owner_reassign_second = lambda do
      SettlementRecorder.new(group: Group.find(@group.id), actor_membership: @owner).update(
        id: second_settlement.id,
        attributes: { from_membership_id: vera.id, to_membership_id: @owner.id, paid_at: Date.current },
        amount_input: "30,00"
      ).status
    end
    stale_sender_edit = lambda do
      SettlementRecorder.new(group: Group.find(@group.id), actor_membership: @debtor).update(
        id: second_settlement.id,
        attributes: { from_membership_id: @debtor.id, to_membership_id: @owner.id, paid_at: Date.current, notes: "Устаревшее" },
        amount_input: "30,00"
      ).status
    end
    assert_equal [:ok, :forbidden], overlap(owner_reassign_second, stale_sender_edit)
    assert_equal [vera.id, nil],
      second_settlement.reload.values_at(:from_membership_id, :notes)
    assert_equal [13_000, -10_000, -3_000],
      BalanceCalculator.call(@group).net_balances.values_at(@owner.id, @debtor.id, vera.id)
  end

  private

  def overlap(first, second)
    ready = Queue.new
    first_result = nil
    worker = nil
    @group.with_lock do
      worker = Thread.new do
        Rails.application.executor.wrap do
          ApplicationRecord.with_connection do |connection|
            ready << Integer(connection.select_value("SELECT pg_backend_pid()"))
            second.call
          end
        end
      end
      pid = Timeout.timeout(8) { ready.pop }
      ApplicationRecord.uncached do
        Timeout.timeout(8) do
          until ApplicationRecord.connection.select_value("SELECT cardinality(pg_blocking_pids(#{pid})) > 0")
            raise "Second operation completed without waiting on PostgreSQL" unless worker.alive?

            sleep 0.02
          end
        end
      end
      first_result = first.call
    end
    [first_result, Timeout.timeout(8) { worker.value }]
  ensure
    worker&.join(8)
  end

  def recorder
    SettlementRecorder.new(group: Group.find(@group.id), actor_membership: @debtor)
  end

  def record(amount)
    recorder.create(
      attributes: { from_membership_id: @debtor.id, to_membership_id: @owner.id, paid_at: Date.current },
      amount_input: amount
    )
  end

  def save_expense(expense, amount)
    ExpenseSplitter.save_expense(expense: expense, amount_input: amount, participant_membership_ids: [@debtor.id])
  end

  def balances
    BalanceCalculator.call(@group).net_balances.values_at(@debtor.id, @owner.id)
  end
end
