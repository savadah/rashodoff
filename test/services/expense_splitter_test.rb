require "test_helper"

class ExpenseSplitterTest < ActiveSupport::TestCase
  setup do
    @alice = User.create!(name: "Алиса", email: "splitter_alice@example.test", password: "example-password")
    @bob = User.create!(name: "Борис", email: "splitter_bob@example.test", password: "example-password")
    @clara = User.create!(name: "Клара", email: "splitter_clara@example.test", password: "example-password")
    @outsider_user = User.create!(name: "Олег", email: "splitter_oleg@example.test", password: "example-password")

    @group = Group.create!(name: "Поездка", created_by: @alice, invite_code: "splitter-trip")
    @other_group = Group.create!(name: "Другая группа", created_by: @outsider_user, invite_code: "splitter-other")

    @m1 = @group.group_memberships.create!(user: @alice, joined_at: Time.current)
    @m2 = @group.group_memberships.create!(user: @bob, joined_at: Time.current)
    @m3 = @group.group_memberships.create!(user: @clara, joined_at: Time.current)
    @foreign_membership = @other_group.group_memberships.create!(user: @outsider_user, joined_at: Time.current)

    @category = Category.find_or_create_by!(name: "Другое")
  end

  test "parse_rubles_to_cents parses integer and decimal strings without Float" do
    cases = {
      "250" => 25_000,
      "250,5" => 25_050,
      "250.50" => 25_050,
      " 10,05 " => 1_005,
      "0.01" => 1,
      "30000000,00" => 3_000_000_000
    }

    cases.each do |raw, expected|
      result = ExpenseSplitter.parse_rubles_to_cents(raw)
      assert result.valid?, "Expected #{raw.inspect} to parse cleanly, got: #{result.error}"
      assert_kind_of Integer, result.cents
      assert_equal expected, result.cents
    end

    zero_disallowed = ExpenseSplitter.parse_rubles_to_cents("0,00")
    refute zero_disallowed.valid?

    zero_allowed = ExpenseSplitter.parse_rubles_to_cents("0,00", allow_zero: true)
    assert zero_allowed.valid?
    assert_equal 0, zero_allowed.cents
  end

  test "parse_rubles_to_cents rejects invalid formats negatives floats and overflow" do
    invalid_values = [
      "", "   ", "-1", "-0,01", "10.123", "10,999", "abc", "10.", ".50",
      "10.5.5", 10.5, "99999999999999999999"
    ]

    invalid_values.each do |raw|
      result = ExpenseSplitter.parse_rubles_to_cents(raw, allow_zero: true)
      refute result.valid?, "Expected #{raw.inspect} to be rejected"
      assert_nil result.cents
      assert result.error.present?
    end
  end

  test "equal split distributes remainder kopecks deterministically by ascending membership id" do
    # Pass participants in unsorted order to confirm sorting by membership.id
    result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 1000,
      split_method: "equal",
      participant_membership_ids: [@m3.id, @m1.id, @m2.id]
    )

    assert result.valid?, result.errors.join("; ")
    assert_equal [
      { group_membership_id: @m1.id, amount_cents: 334 },
      { group_membership_id: @m2.id, amount_cents: 333 },
      { group_membership_id: @m3.id, amount_cents: 333 }
    ], result.shares
    assert_equal 1000, result.shares.sum { |s| s[:amount_cents] }

    # Remainder of 2 kopecks across 3 members -> +1 to first two
    result_two = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 1001,
      split_method: "equal",
      participant_membership_ids: [@m2.id, @m3.id, @m1.id]
    )
    assert result_two.valid?
    assert_equal [334, 334, 333], result_two.shares.map { |s| s[:amount_cents] }

    # Amount smaller than participant count gives 1, 1, 0
    small_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 2,
      split_method: "equal",
      participant_membership_ids: [@m3.id, @m1.id, @m2.id]
    )
    assert small_result.valid?
    assert_equal [1, 1, 0], small_result.shares.map { |s| s[:amount_cents] }
    assert_equal 2, small_result.shares.sum { |s| s[:amount_cents] }
  end

  test "equal split rejects empty participants duplicates foreign members and invalid amounts" do
    assert_not ExpenseSplitter.calculate(
      group: @group, amount_cents: 1000, split_method: "equal", participant_membership_ids: []
    ).valid?

    dup_result = ExpenseSplitter.calculate(
      group: @group, amount_cents: 1000, split_method: "equal", participant_membership_ids: [@m1.id, @m1.id]
    )
    refute dup_result.valid?
    assert_includes dup_result.errors, "Участники распределения не должны повторяться"

    foreign_result = ExpenseSplitter.calculate(
      group: @group, amount_cents: 1000, split_method: "equal", participant_membership_ids: [@m1.id, @foreign_membership.id]
    )
    refute foreign_result.valid?
    assert_includes foreign_result.errors, "Все участники распределения должны состоять в этой группе"

    [0, -100, 10.5, "1000"].each do |bad_amount|
      refute ExpenseSplitter.calculate(
        group: @group, amount_cents: bad_amount, split_method: "equal", participant_membership_ids: [@m1.id]
      ).valid?
    end
  end

  test "custom split validates exact sum allows zero shares and rejects negatives duplicates and foreign members" do
    valid_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 100_000,
      split_method: "custom",
      participant_membership_ids: [@m2.id, @m3.id],
      custom_share_inputs: { @m2.id.to_s => "600,50", @m3.id.to_s => "399,50" }
    )
    assert valid_result.valid?, valid_result.errors.join("; ")
    assert_equal [
      { group_membership_id: @m2.id, amount_cents: 60_050 },
      { group_membership_id: @m3.id, amount_cents: 39_950 }
    ], valid_result.shares

    zero_share_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 50_000,
      split_method: "custom",
      participant_membership_ids: [@m1.id, @m2.id],
      custom_share_inputs: { @m1.id.to_s => "500", @m2.id.to_s => "0" }
    )
    assert zero_share_result.valid?, zero_share_result.errors.join("; ")
    assert_equal [50_000, 0], zero_share_result.shares.map { |s| s[:amount_cents] }

    mismatch_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 100_000,
      split_method: "custom",
      participant_membership_ids: [@m1.id, @m2.id],
      custom_share_inputs: { @m1.id.to_s => "600", @m2.id.to_s => "399,99" }
    )
    refute mismatch_result.valid?
    assert mismatch_result.errors.any? { |e| e.include?("должна точно совпадать") }

    negative_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 100_000,
      split_method: "custom",
      participant_membership_ids: [@m1.id, @m2.id],
      custom_share_inputs: { @m1.id.to_s => "1100", @m2.id.to_s => "-100" }
    )
    refute negative_result.valid?

    dup_array_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 1000,
      split_method: "custom",
      custom_shares: [
        { group_membership_id: @m1.id, amount_cents: 500 },
        { group_membership_id: @m1.id, amount_cents: 500 }
      ]
    )
    refute dup_array_result.valid?
    assert_includes dup_array_result.errors, "Участники распределения не должны повторяться"

    foreign_custom_key_result = ExpenseSplitter.calculate(
      group: @group,
      amount_cents: 100_000,
      split_method: "custom",
      participant_membership_ids: [@m1.id],
      custom_share_inputs: { @m1.id.to_s => "1000", @foreign_membership.id.to_s => "10" }
    )
    refute foreign_custom_key_result.valid?
    assert_includes foreign_custom_key_result.errors, "Все участники распределения должны состоять в этой группе"
  end

  test "save_expense saves expense and shares atomically and allows payer outside participants" do
    expense = @group.expenses.build(
      title: "Ужин",
      expense_date: Date.current,
      category: @category,
      payer_membership: @m1,
      created_by_membership: @m1,
      split_method: "equal",
      notes: "Оплатила Алиса за Бориса и Клару"
    )

    assert_difference -> { Expense.count } => 1, -> { ExpenseShare.count } => 2 do
      assert ExpenseSplitter.save_expense(
        expense: expense,
        amount_input: "10,01",
        participant_membership_ids: [@m3.id, @m2.id]
      )
    end

    shares = expense.reload.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)
    assert_equal [[@m2.id, 501], [@m3.id, 500]], shares
    assert_equal expense.amount_cents, shares.sum(&:last)
    refute_includes shares.map(&:first), @m1.id
  end

  test "save_expense rolls back expense creation completely if a share fails to save" do
    expense = @group.expenses.build(
      title: "Откат создания",
      expense_date: Date.current,
      category: @category,
      payer_membership: @m1,
      created_by_membership: @m1,
      split_method: "equal"
    )

    calls = 0
    expense.expense_shares.define_singleton_method(:create!) do |**attrs|
      calls += 1
      raise ActiveRecord::RecordInvalid.new(ExpenseShare.new) if calls == 2

      super(**attrs)
    end

    assert_no_difference ["Expense.count", "ExpenseShare.count"] do
      refute ExpenseSplitter.save_expense(
        expense: expense,
        amount_input: "100,00",
        participant_membership_ids: [@m1.id, @m2.id]
      )
    end

    assert expense.new_record?
  end

  test "save_expense rolls back expense update and preserves old shares if a new share fails" do
    expense = @group.expenses.build(
      title: "Исходный расход",
      expense_date: Date.current,
      category: @category,
      payer_membership: @m1,
      created_by_membership: @m1,
      split_method: "equal"
    )
    assert ExpenseSplitter.save_expense(
      expense: expense,
      amount_input: "100,00",
      participant_membership_ids: [@m1.id, @m2.id]
    )
    original_shares = expense.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)

    expense.assign_attributes(title: "Обновлённый расход", split_method: "custom")
    calls = 0
    expense.expense_shares.define_singleton_method(:create!) do |**attrs|
      calls += 1
      raise ActiveRecord::RecordInvalid.new(ExpenseShare.new) if calls == 2

      super(**attrs)
    end

    refute ExpenseSplitter.save_expense(
      expense: expense,
      amount_input: "200,00",
      participant_membership_ids: [@m2.id, @m3.id],
      custom_share_inputs: { @m2.id.to_s => "120,00", @m3.id.to_s => "80,00" }
    )

    expense.reload
    assert_equal "Исходный расход", expense.title
    assert_equal 10_000, expense.amount_cents
    assert_equal "equal", expense.split_method
    assert_equal original_shares, expense.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)
  end

  test "save_expense keeps the submitted split consistent after another instance changes it" do
    expense = @group.expenses.build(
      title: "Исходный расход",
      expense_date: Date.current,
      category: @category,
      payer_membership: @m1,
      created_by_membership: @m1,
      split_method: "equal"
    )
    participants = [@m3.id, @m1.id, @m2.id]
    assert ExpenseSplitter.save_expense(expense: expense, amount_input: "10,00", participant_membership_ids: participants)
    concurrent_expense = Expense.find(expense.id)

    expense.split_method = "custom"
    assert ExpenseSplitter.save_expense(
      expense: expense,
      amount_input: "20,00",
      participant_membership_ids: participants,
      custom_share_inputs: { @m1.id.to_s => "12,00", @m2.id.to_s => "5,00", @m3.id.to_s => "3,00" }
    )
    assert_equal [2000, "custom"], expense.reload.attributes.values_at("amount_cents", "split_method")

    assert ExpenseSplitter.save_expense(
      expense: concurrent_expense,
      amount_input: "10,00",
      participant_membership_ids: [@m3.id, @m1.id]
    ), concurrent_expense.errors.full_messages.to_sentence

    expense.reload
    assert_equal ["Исходный расход", 1000, "equal"], expense.attributes.values_at("title", "amount_cents", "split_method")
    assert_equal [[@m1.id, 500], [@m3.id, 500]],
      expense.expense_shares.order(:group_membership_id).pluck(:group_membership_id, :amount_cents)
    assert_equal expense.amount_cents, expense.expense_shares.sum(:amount_cents)
    assert_equal @m1.id, expense.created_by_membership_id
  end

  test "save_expense rejects foreign payer or creator without creating records" do
    [@foreign_membership].each do |foreign|
      bad_payer = @group.expenses.build(
        title: "Чужой плательщик",
        expense_date: Date.current,
        category: @category,
        payer_membership: foreign,
        created_by_membership: @m1,
        split_method: "equal"
      )
      assert_no_difference ["Expense.count", "ExpenseShare.count"] do
        refute ExpenseSplitter.save_expense(
          expense: bad_payer,
          amount_input: "50,00",
          participant_membership_ids: [@m1.id]
        )
      end
      assert bad_payer.errors.include?(:payer_membership)

      bad_creator = @group.expenses.build(
        title: "Чужой автор",
        expense_date: Date.current,
        category: @category,
        payer_membership: @m1,
        created_by_membership: foreign,
        split_method: "equal"
      )
      assert_no_difference ["Expense.count", "ExpenseShare.count"] do
        refute ExpenseSplitter.save_expense(
          expense: bad_creator,
          amount_input: "50,00",
          participant_membership_ids: [@m1.id]
        )
      end
      assert bad_creator.errors.include?(:created_by_membership)
    end
  end
end
