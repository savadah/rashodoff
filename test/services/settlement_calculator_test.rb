require "test_helper"
require "bigdecimal"

class SettlementCalculatorTest < ActiveSupport::TestCase
  test "returns empty valid plan for empty balances and already settled balances" do
    empty_result = SettlementCalculator.call({})
    assert empty_result.valid?
    assert_nil empty_result.error
    assert_equal [], empty_result.transfers

    settled_result = SettlementCalculator.call({ 1 => 0, 2 => 0, 3 => 0 })
    assert settled_result.valid?
    assert_nil settled_result.error
    assert_equal [], settled_result.transfers
  end

  test "preserves exact kopeck precision including remainders and large bigint amounts" do
    # 10,00 ₽ (1000 коп.) оплачены участником 1 на троих (доли 334, 333, 333):
    # чистые балансы: 1 => +666, 2 => -333, 3 => -333
    remainder_balances = { 3 => -333, 1 => 666, 2 => -333 }
    remainder_result = SettlementCalculator.call(remainder_balances)

    assert remainder_result.valid?, remainder_result.error
    assert_nil remainder_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 2, to_membership_id: 1, amount_cents: 333),
      SettlementCalculator::Transfer.new(from_membership_id: 3, to_membership_id: 1, amount_cents: 333)
    ], remainder_result.transfers
    assert_closes_all_balances(remainder_balances, remainder_result)

    # Точность до 1 копейки
    one_kopeck_balances = { 40 => 2, 20 => -2, 30 => 1, 10 => -1 }
    one_kopeck_result = SettlementCalculator.call(one_kopeck_balances)
    assert one_kopeck_result.valid?, one_kopeck_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 10, to_membership_id: 30, amount_cents: 1),
      SettlementCalculator::Transfer.new(from_membership_id: 20, to_membership_id: 40, amount_cents: 2)
    ], one_kopeck_result.transfers
    assert_closes_all_balances(one_kopeck_balances, one_kopeck_result)

    # Крупные суммы выше предела одного BIGINT без Float и потери точности
    large_balances = {
      101 => 9_223_372_036_854_775_808,
      102 => -4_611_686_018_427_387_904,
      103 => -4_611_686_018_427_387_904
    }
    large_result = SettlementCalculator.call(large_balances)
    assert large_result.valid?, large_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 102, to_membership_id: 101, amount_cents: 4_611_686_018_427_387_904),
      SettlementCalculator::Transfer.new(from_membership_id: 103, to_membership_id: 101, amount_cents: 4_611_686_018_427_387_904)
    ], large_result.transfers
    assert_closes_all_balances(large_balances, large_result)
  end

  test "covers single debtor paying multiple creditors and control example with partial settlement" do
    # Один должник закрывает долг перед тремя кредиторами с остатком копеек
    one_to_many = { 10 => -1000, 8 => 333, 2 => 334, 5 => 333 }
    one_to_many_result = SettlementCalculator.call(one_to_many)
    assert one_to_many_result.valid?, one_to_many_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 10, to_membership_id: 2, amount_cents: 334),
      SettlementCalculator::Transfer.new(from_membership_id: 10, to_membership_id: 5, amount_cents: 333),
      SettlementCalculator::Transfer.new(from_membership_id: 10, to_membership_id: 8, amount_cents: 333)
    ], one_to_many_result.transfers
    assert_closes_all_balances(one_to_many, one_to_many_result)

    # Ручной контрольный пример после расходов (10,00 ₽ и 6,01 ₽) и частичного перевода 1,25 ₽:
    # балансы: 1 => +674, 2 => -99, 3 => -575, 4 => 0
    control_balances = { 4 => 0, 3 => -575, 1 => 674, 2 => -99 }
    control_result = SettlementCalculator.call(control_balances)
    assert control_result.valid?, control_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 2, to_membership_id: 1, amount_cents: 99),
      SettlementCalculator::Transfer.new(from_membership_id: 3, to_membership_id: 1, amount_cents: 575)
    ], control_result.transfers
    assert_closes_all_balances(control_balances, control_result)
  end

  test "matches multiple debtors and creditors deterministically by ascending membership_id and ignores zeros" do
    # Должники по возрастанию id: 2 (-300), 5 (-700)
    # Кредиторы по возрастанию id: 4 (+600), 8 (+400)
    # Нулевые участники 1 и 9 должны быть отброшены
    balances = {
      9 => 0,
      5 => -700,
      8 => 400,
      1 => 0,
      4 => 600,
      2 => -300
    }

    result = SettlementCalculator.call(balances)
    assert result.valid?, result.error
    assert_nil result.error

    expected = [
      SettlementCalculator::Transfer.new(from_membership_id: 2, to_membership_id: 4, amount_cents: 300),
      SettlementCalculator::Transfer.new(from_membership_id: 5, to_membership_id: 4, amount_cents: 300),
      SettlementCalculator::Transfer.new(from_membership_id: 5, to_membership_id: 8, amount_cents: 400)
    ]
    assert_equal expected, result.transfers
    assert_closes_all_balances(balances, result)

    # Любой другой порядок ключей даёт идентичный детерминированный план
    [
      balances.to_a.reverse.to_h,
      balances.sort_by { |id, _| id }.to_h,
      balances.sort_by { |_, amount| amount }.to_h,
      balances.sort_by { |_, amount| -amount }.to_h
    ].each do |reordered_balances|
      reordered_result = SettlementCalculator.call(reordered_balances)
      assert reordered_result.valid?, reordered_result.error
      assert_equal expected, reordered_result.transfers
    end
  end

  test "advances both debtor and creditor when their remaining amounts match exactly and closes complex groups" do
    exact_match_balances = {
      4 => 350,
      2 => -350,
      3 => 500,
      1 => -500
    }
    exact_result = SettlementCalculator.call(exact_match_balances)
    assert exact_result.valid?, exact_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 1, to_membership_id: 3, amount_cents: 500),
      SettlementCalculator::Transfer.new(from_membership_id: 2, to_membership_id: 4, amount_cents: 350)
    ], exact_result.transfers
    assert_closes_all_balances(exact_match_balances, exact_result)

    # 3 должника и 3 кредитора + нулевой участник
    # Должники: 1 (-125), 3 (-475), 6 (-400) => сумма 1000
    # Кредиторы: 2 (+300), 5 (+250), 7 (+450) => сумма 1000
    complex_balances = {
      7 => 450,
      6 => -400,
      5 => 250,
      4 => 0,
      3 => -475,
      2 => 300,
      1 => -125
    }
    complex_result = SettlementCalculator.call(complex_balances)
    assert complex_result.valid?, complex_result.error
    assert_equal [
      SettlementCalculator::Transfer.new(from_membership_id: 1, to_membership_id: 2, amount_cents: 125),
      SettlementCalculator::Transfer.new(from_membership_id: 3, to_membership_id: 2, amount_cents: 175),
      SettlementCalculator::Transfer.new(from_membership_id: 3, to_membership_id: 5, amount_cents: 250),
      SettlementCalculator::Transfer.new(from_membership_id: 3, to_membership_id: 7, amount_cents: 50),
      SettlementCalculator::Transfer.new(from_membership_id: 6, to_membership_id: 7, amount_cents: 400)
    ], complex_result.transfers
    assert_closes_all_balances(complex_balances, complex_result)
  end

  test "returns empty plan and clear Russian error when balance invariant is violated" do
    imbalanced_cases = [
      { 1 => -500, 2 => 499 },
      { 1 => -500, 2 => 501 },
      { 1 => -100, 2 => -200 },
      { 1 => 250 },
      { 1 => -100, 2 => 50, 3 => 49 }
    ]

    imbalanced_cases.each do |balances|
      result = SettlementCalculator.call(balances)
      refute result.valid?, "Expected imbalance error for #{balances.inspect}"
      assert_equal [], result.transfers
      assert_kind_of String, result.error
      assert_match(/инвариант|сумма долгов/i, result.error)
    end
  end

  test "rejects invalid input types without raising exceptions" do
    invalid_inputs = [
      nil,
      [],
      "invalid",
      123,
      { "1" => -100, "2" => 100 },
      { 0 => -100, 1 => 100 },
      { -1 => -100, 2 => 100 },
      { 1.5 => -100, 2 => 100 },
      { 1 => -100.0, 2 => 100.0 },
      { 1 => 0.0 },
      { 1 => "-100", 2 => "100" },
      { 0 => 0 },
      { "1" => 0 },
      { nil => 0 },
      { 1 => true, 2 => false },
      { 1 => Rational(0) },
      { 1 => nil, 2 => 0 },
      { 1 => BigDecimal("-100"), 2 => BigDecimal("100") }
    ]

    invalid_inputs.each do |bad_input|
      result = SettlementCalculator.call(bad_input)
      refute result.valid?, "Expected error for invalid input #{bad_input.inspect}"
      assert_equal [], result.transfers
      assert_kind_of String, result.error
      refute_empty result.error
    end
  end

  test "does not mutate input hash and does not query database" do
    original = { 5 => -700, 2 => -300, 8 => 400, 4 => 600, 1 => 0 }
    snapshot = original.dup
    frozen_input = original.dup.freeze

    queries = []
    callback = lambda do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA"

      queries << payload[:sql]
    end

    result = nil
    frozen_result = nil

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      result = SettlementCalculator.call(original)
      frozen_result = SettlementCalculator.call(frozen_input)
    end

    assert_equal snapshot, original
    assert result.valid?
    assert result.transfers.frozen?
    assert_equal result.transfers, frozen_result.transfers
    assert_equal [], queries, "SettlementCalculator must not execute database queries"
  end

  private

  def assert_closes_all_balances(balances, result)
    remaining = balances.dup
    non_zero_debtors = balances.count { |_, amount| amount < 0 }
    non_zero_creditors = balances.count { |_, amount| amount > 0 }

    result.transfers.each do |transfer|
      assert_kind_of Integer, transfer.from_membership_id
      assert_kind_of Integer, transfer.to_membership_id
      assert_kind_of Integer, transfer.amount_cents
      assert_operator transfer.amount_cents, :>, 0
      refute_equal transfer.from_membership_id, transfer.to_membership_id
      assert_operator balances.fetch(transfer.from_membership_id), :<, 0
      assert_operator balances.fetch(transfer.to_membership_id), :>, 0

      remaining[transfer.from_membership_id] += transfer.amount_cents
      remaining[transfer.to_membership_id] -= transfer.amount_cents
    end

    remaining.each do |membership_id, final_balance|
      assert_equal 0, final_balance, "Expected balance of membership #{membership_id} to be closed"
    end

    total_transferred = result.transfers.sum(&:amount_cents)
    expected_total = balances.values.select(&:positive?).sum
    assert_equal expected_total, total_transferred

    if non_zero_debtors > 0 && non_zero_creditors > 0
      assert_operator result.transfers.size, :<=, non_zero_debtors + non_zero_creditors - 1
    end
  end
end
