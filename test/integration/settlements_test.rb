require "test_helper"

class SettlementsTest < ActionDispatch::IntegrationTest
  PASSWORD = "example-password"

  setup do
    @owner = User.create!(name: "Ольга", email: "stl_owner@example.test", password: PASSWORD)
    @debtor = User.create!(name: "Дмитрий", email: "stl_debtor@example.test", password: PASSWORD)
    @member = User.create!(name: "Ирина", email: "stl_member@example.test", password: PASSWORD)
    @outsider = User.create!(name: "Анна", email: "stl_outsider@example.test", password: PASSWORD)

    @group = create_group(@owner, name: "Поездка")
    @owner_membership = @group.group_memberships.find_by!(user: @owner)
    @debtor_membership = @group.group_memberships.create!(user: @debtor, joined_at: Time.current)
    @member_membership = @group.group_memberships.create!(user: @member, joined_at: Time.current)

    @other_group = create_group(@outsider, name: "Другая группа")
    @outsider_membership = @other_group.group_memberships.find_by!(user: @outsider)
    @owner_in_other_group = @other_group.group_memberships.create!(user: @owner, joined_at: Time.current)

    @other_category = Category.find_or_create_by!(name: "Другое")
  end

  test "guests cannot access any settlement routes" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "100,00",
      participants: [@debtor_membership.id]
    )
    settlement = @group.settlements.create!(
      from_membership: @debtor_membership,
      to_membership: @owner_membership,
      recorded_by_membership: @debtor_membership,
      amount_cents: 5_000,
      paid_at: Date.current
    )

    get group_settlements_path(@group)
    assert_redirected_to login_path
    get history_group_settlements_path(@group)
    assert_redirected_to login_path
    get new_group_settlement_path(@group)
    assert_redirected_to login_path
    get edit_group_settlement_path(@group, settlement)
    assert_redirected_to login_path

    assert_no_difference "Settlement.count" do
      post group_settlements_path(@group), params: {
        settlement: {
          from_membership_id: @debtor_membership.id,
          to_membership_id: @owner_membership.id,
          amount: "10,00",
          paid_at: "2026-11-23"
        }
      }
      assert_redirected_to login_path
      patch group_settlement_path(@group, settlement), params: { settlement: { amount: "20,00" } }
      assert_redirected_to login_path
      delete group_settlement_path(@group, settlement)
      assert_redirected_to login_path
    end
  end

  test "group page links to settlements and proposals expose explicit form links only to sender or owner" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "300,00",
      participants: [@owner_membership.id, @debtor_membership.id, @member_membership.id]
    )

    sign_in @debtor
    get group_path(@group)
    assert_response :success
    assert_select "a[href=?]", group_settlements_path(@group)

    assert_no_difference "Settlement.count" do
      get group_settlements_path(@group)
    end
    assert_response :success

    debtor_proposal_url = new_group_settlement_path(
      @group,
      from_membership_id: @debtor_membership.id,
      to_membership_id: @owner_membership.id,
      amount_cents: 10_000
    )
    member_proposal_url = new_group_settlement_path(
      @group,
      from_membership_id: @member_membership.id,
      to_membership_id: @owner_membership.id,
      amount_cents: 10_000
    )

    assert_select "section[aria-labelledby=proposed-settlements] tbody tr", count: 2
    assert_select "a[href=?]", debtor_proposal_url, count: 1
    assert_select "a[href=?]", member_proposal_url, count: 0

    get debtor_proposal_url
    assert_response :success
    assert_select "select[name='settlement[from_membership_id]']", count: 0
    assert_select "input[type=hidden][name='settlement[from_membership_id]'][value=?]", @debtor_membership.id.to_s
    assert_select "select[name='settlement[to_membership_id]'] option[selected][value=?]", @owner_membership.id.to_s
    assert_select "input[name='settlement[amount]'][value=?]", "100,00"

    # Regular member cannot prefill another sender via query tampering
    get member_proposal_url
    assert_response :success
    assert_select "input[type=hidden][name='settlement[from_membership_id]'][value=?]", @debtor_membership.id.to_s

    sign_out
    sign_in @owner
    get group_settlements_path(@group)
    assert_response :success
    assert_select "a[href=?]", debtor_proposal_url, count: 1
    assert_select "a[href=?]", member_proposal_url, count: 1

    get member_proposal_url
    assert_response :success
    assert_select "select[name='settlement[from_membership_id]'] option[selected][value=?]", @member_membership.id.to_s
    assert_select "select[name='settlement[to_membership_id]'] option[selected][value=?]", @owner_membership.id.to_s
    assert_select "input[name='settlement[amount]'][value=?]", "100,00"
  end

  test "sender records partial and full settlements while ignoring forged group and author params" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "200,00",
      participants: [@debtor_membership.id]
    )

    sign_in @debtor
    assert_difference "Settlement.count", 1 do
      post group_settlements_path(@group), params: {
        settlement: {
          from_membership_id: @debtor_membership.id,
          to_membership_id: @owner_membership.id,
          amount: "75,50",
          paid_at: "2026-11-20",
          notes: "Перевод на карту",
          group_id: @other_group.id,
          recorded_by_membership_id: @owner_membership.id,
          amount_cents: 1
        }
      }
    end

    assert_response :see_other
    assert_redirected_to group_settlements_path(@group)

    settlement = @group.settlements.order(:id).last
    assert_equal @group.id, settlement.group_id
    assert_equal @debtor_membership.id, settlement.from_membership_id
    assert_equal @owner_membership.id, settlement.to_membership_id
    assert_equal @debtor_membership.id, settlement.recorded_by_membership_id
    assert_equal 7_550, settlement.amount_cents
    assert_equal "Перевод на карту", settlement.notes

    balances = BalanceCalculator.call(@group).net_balances
    assert_equal 12_450, balances[@owner_membership.id]
    assert_equal(-12_450, balances[@debtor_membership.id])
    assert_equal 0, balances[@member_membership.id]

    follow_redirect!
    assert_response :success
    assert_includes response.body, "124,50 ₽"
    assert_select "section[aria-labelledby=settlement-history]", count: 0

    get history_group_settlements_path(@group)
    assert_response :success
    assert_select "section[aria-labelledby=proposed-settlements]", count: 0
    assert_select "section[aria-labelledby=settlement-history] tbody tr", count: 1 do |rows|
      row_text = rows.first.text
      assert_includes row_text, "20.11.2026"
      assert_includes row_text, @debtor.name
      assert_includes row_text, @owner.name
      assert_includes row_text, "75,50 ₽"
      assert_includes row_text, "Перевод на карту"
    end
    assert_select "a[href=?]", edit_group_settlement_path(@group, settlement)
    assert_select "form[action=?][data-confirm] input[name=_method][value=delete]",
      group_settlement_path(@group, settlement)

    assert_difference "Settlement.count", 1 do
      post group_settlements_path(@group), params: {
        settlement: {
          from_membership_id: @debtor_membership.id,
          to_membership_id: @owner_membership.id,
          amount: "124,50",
          paid_at: "2026-11-21",
          notes: "Остаток"
        }
      }
    end
    assert_response :see_other
    assert BalanceCalculator.call(@group).net_balances.values.all?(&:zero?)

    follow_redirect!
    assert_response :success
    assert_includes response.body, "Все балансы в группе закрыты"

    get history_group_settlements_path(@group)
    assert_response :success
    assert_select "section[aria-labelledby=settlement-history] tbody tr", count: 2
  end

  test "owner can record on behalf of another debtor while regular member gets 403" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "200,00",
      participants: [@debtor_membership.id, @member_membership.id]
    )

    sign_in @debtor
    assert_no_difference "Settlement.count" do
      post group_settlements_path(@group), params: {
        settlement: {
          from_membership_id: @member_membership.id,
          to_membership_id: @owner_membership.id,
          amount: "50,00",
          paid_at: "2026-11-22"
        }
      }
    end
    assert_response :forbidden

    sign_out
    sign_in @owner
    assert_difference "Settlement.count", 1 do
      post group_settlements_path(@group), params: {
        settlement: {
          from_membership_id: @debtor_membership.id,
          to_membership_id: @owner_membership.id,
          amount: "60,00",
          paid_at: "2026-11-22",
          notes: "Записал владелец"
        }
      }
    end
    assert_response :see_other

    settlement = @group.settlements.order(:id).last
    assert_equal @debtor_membership.id, settlement.from_membership_id
    assert_equal @owner_membership.id, settlement.to_membership_id
    assert_equal @owner_membership.id, settlement.recorded_by_membership_id
    assert_equal 6_000, settlement.amount_cents
  end

  test "invalid settlement inputs return 422 preserving entered amount" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "100,00",
      participants: [@debtor_membership.id]
    )

    sign_in @owner

    invalid_payloads = [
      { amount: "0" },
      { amount: "-10" },
      { amount: "10,123" },
      { amount: "150,00" },
      { from_membership_id: @debtor_membership.id, to_membership_id: @debtor_membership.id, amount: "10,00" },
      { from_membership_id: @member_membership.id, to_membership_id: @owner_membership.id, amount: "10,00" },
      { from_membership_id: @debtor_membership.id, to_membership_id: @member_membership.id, amount: "10,00" },
      { from_membership_id: @owner_in_other_group.id, to_membership_id: @owner_membership.id, amount: "10,00" },
      { from_membership_id: @debtor_membership.id, to_membership_id: @outsider_membership.id, amount: "10,00" },
      { paid_at: "", amount: "25,00" }
    ]

    invalid_payloads.each do |overrides|
      payload = {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "10,00",
        paid_at: "2026-11-23",
        notes: "Проверка"
      }.merge(overrides)

      assert_no_difference "Settlement.count" do
        post group_settlements_path(@group), params: { settlement: payload }
      end
      assert_response :unprocessable_content
      assert_select "[role=alert] li", minimum: 1
      assert_select "input[name='settlement[amount]'][value=?]", payload[:amount]
    end
  end

  test "only author or owner can edit and delete settlements with recalculation warnings and preserved author" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "300,00",
      participants: [@owner_membership.id, @debtor_membership.id, @member_membership.id]
    )

    sign_in @debtor
    post group_settlements_path(@group), params: {
      settlement: {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "40,00",
        paid_at: "2026-11-20",
        notes: "Первая часть"
      }
    }
    assert_response :see_other
    settlement = @group.settlements.order(:id).last

    # Regular member who is neither author nor owner cannot edit or delete
    sign_out
    sign_in @member
    get history_group_settlements_path(@group)
    assert_response :success
    assert_select "a[href=?]", edit_group_settlement_path(@group, settlement), count: 0
    assert_select "form[action=?] input[name=_method][value=delete]",
      group_settlement_path(@group, settlement), count: 0

    get edit_group_settlement_path(@group, settlement)
    assert_response :forbidden
    patch group_settlement_path(@group, settlement), params: {
      settlement: {
        from_membership_id: @member_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "10,00",
        paid_at: "2026-11-21"
      }
    }
    assert_response :forbidden
    assert_no_difference "Settlement.count" do
      delete group_settlement_path(@group, settlement)
    end
    assert_response :forbidden
    assert_equal 4_000, settlement.reload.amount_cents

    # Author can edit with recalculation warning and data-confirm; old amount excluded from limit check
    sign_out
    sign_in @debtor
    get edit_group_settlement_path(@group, settlement)
    assert_response :success
    assert_includes response.body, "балансы участников группы будут пересчитаны"
    assert_select "form[action=?][data-confirm]", group_settlement_path(@group, settlement), minimum: 2
    assert_select "input[name='settlement[amount]'][value=?]", "40,00"

    patch group_settlement_path(@group, settlement), params: {
      settlement: {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "120,00",
        paid_at: "2026-11-21",
        notes: "Слишком много"
      }
    }
    assert_response :unprocessable_content
    assert_select "[role=alert] li", minimum: 1
    assert_select "input[name='settlement[amount]'][value=?]", "120,00"
    assert_equal 4_000, settlement.reload.amount_cents

    # Regular author cannot reassign sender to another member
    patch group_settlement_path(@group, settlement), params: {
      settlement: {
        from_membership_id: @member_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "50,00",
        paid_at: "2026-11-21"
      }
    }
    assert_response :forbidden
    assert_equal @debtor_membership.id, settlement.reload.from_membership_id

    # Increasing from 40 to 90 works because old 40 is excluded from the 100 debt limit
    patch group_settlement_path(@group, settlement), params: {
      settlement: {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "90,00",
        paid_at: "2026-11-21",
        notes: "Уточнённая сумма"
      }
    }
    assert_response :see_other
    assert_equal 9_000, settlement.reload.amount_cents
    assert_equal "Уточнённая сумма", settlement.notes
    assert_equal(-1_000, BalanceCalculator.call(@group).net_balances[@debtor_membership.id])

    # Owner can edit another author's record, change sender, and original author stays unchanged
    sign_out
    sign_in @owner
    patch group_settlement_path(@group, settlement), params: {
      settlement: {
        from_membership_id: @member_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "50,00",
        paid_at: "2026-11-22",
        notes: "Исправлено владельцем",
        recorded_by_membership_id: @owner_membership.id,
        group_id: @other_group.id
      }
    }
    assert_response :see_other
    settlement.reload
    assert_equal @member_membership.id, settlement.from_membership_id
    assert_equal 5_000, settlement.amount_cents
    assert_equal @debtor_membership.id, settlement.recorded_by_membership_id
    assert_equal @group.id, settlement.group_id

    # Owner records a settlement on debtor's behalf; debtor is NOT the author and cannot edit/delete it
    post group_settlements_path(@group), params: {
      settlement: {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "20,00",
        paid_at: "2026-11-22"
      }
    }
    assert_response :see_other
    owner_recorded = @group.settlements.order(:id).last

    sign_out
    sign_in @debtor
    get edit_group_settlement_path(@group, owner_recorded)
    assert_response :forbidden
    patch group_settlement_path(@group, owner_recorded), params: {
      settlement: {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "10,00",
        paid_at: "2026-11-22"
      }
    }
    assert_response :forbidden
    assert_no_difference "Settlement.count" do
      delete group_settlement_path(@group, owner_recorded)
    end
    assert_response :forbidden

    # Owner deletes both settlements and balances return to original values
    sign_out
    sign_in @owner
    assert_difference "Settlement.count", -1 do
      delete group_settlement_path(@group, settlement)
    end
    assert_response :see_other
    assert_redirected_to history_group_settlements_path(@group)

    assert_difference "Settlement.count", -1 do
      delete group_settlement_path(@group, owner_recorded)
    end
    assert_response :see_other

    balances = BalanceCalculator.call(@group).net_balances
    assert_equal 20_000, balances[@owner_membership.id]
    assert_equal(-10_000, balances[@debtor_membership.id])
    assert_equal(-10_000, balances[@member_membership.id])
  end

  test "outsiders and cross-group URL tampering receive 404" do
    create_expense(
      group: @group,
      payer: @owner_membership,
      creator: @owner_membership,
      amount: "100,00",
      participants: [@debtor_membership.id]
    )
    settlement = @group.settlements.create!(
      from_membership: @debtor_membership,
      to_membership: @owner_membership,
      recorded_by_membership: @owner_membership,
      amount_cents: 5_000,
      paid_at: Date.current
    )

    sign_in @outsider
    get group_settlements_path(@group)
    assert_response :not_found
    get history_group_settlements_path(@group)
    assert_response :not_found
    get new_group_settlement_path(@group)
    assert_response :not_found
    post group_settlements_path(@group), params: { settlement: { amount: "10,00" } }
    assert_response :not_found
    get edit_group_settlement_path(@group, settlement)
    assert_response :not_found
    patch group_settlement_path(@group, settlement), params: { settlement: { amount: "10,00" } }
    assert_response :not_found
    delete group_settlement_path(@group, settlement)
    assert_response :not_found
    assert Settlement.exists?(settlement.id)

    # Member of both groups cannot access @group's settlement via @other_group's route
    sign_out
    sign_in @owner
    get edit_group_settlement_path(@other_group, settlement)
    assert_response :not_found
    patch group_settlement_path(@other_group, settlement), params: {
      settlement: {
        from_membership_id: @debtor_membership.id,
        to_membership_id: @owner_membership.id,
        amount: "10,00",
        paid_at: "2026-11-23"
      }
    }
    assert_response :not_found
    delete group_settlement_path(@other_group, settlement)
    assert_response :not_found
    assert Settlement.exists?(settlement.id)
  end

  test "index displays full proposal above BIGINT limit and clamps prefilled form amount with notice" do
    2.times do |index|
      expense = @group.expenses.create!(
        title: "Крупный расход #{index + 1}",
        expense_date: Date.current,
        category: @other_category,
        payer_membership: @owner_membership,
        created_by_membership: @owner_membership,
        split_method: "custom",
        amount_cents: 6_000_000_000_000_000_000
      )
      expense.expense_shares.create!(
        group_membership: @debtor_membership,
        amount_cents: 6_000_000_000_000_000_000
      )
    end

    full_amount = 12_000_000_000_000_000_000
    sign_in @debtor

    get group_settlements_path(@group)
    assert_response :success
    assert_includes response.body, "120 000 000 000 000 000,00 ₽"

    proposal_url = new_group_settlement_path(
      @group,
      from_membership_id: @debtor_membership.id,
      to_membership_id: @owner_membership.id,
      amount_cents: full_amount
    )
    assert_select "a[href=?]", proposal_url, count: 1

    get proposal_url
    assert_response :success
    assert_select "input[name='settlement[amount]'][value=?]",
      ExpenseSplitter.format_cents(ExpenseSplitter::MAX_AMOUNT_CENTS)
    assert_includes response.body, "120 000 000 000 000 000,00 ₽"
    assert_includes response.body, "частичной записи"
  end

  test "index shows BalanceCalculator error and does not render empty proposal plan when balances fail" do
    @group.expenses.create!(
      title: "Расход без долей",
      expense_date: Date.current,
      category: @other_category,
      payer_membership: @owner_membership,
      created_by_membership: @owner_membership,
      split_method: "equal",
      amount_cents: 10_000
    )

    sign_in @owner
    get group_settlements_path(@group)
    assert_response :success
    assert_select "section[aria-labelledby=proposed-settlements] [role=alert]",
      /сумма чистых балансов должна быть равна нулю/
    refute_includes response.body, "Все балансы в группе закрыты"
  end

  test "author editing notes after owner reassigns sender keeps actual sender, form display and balances" do
    anna = User.create!(name: "Анна", email: "anna_stage8@example.test", password: PASSWORD)
    boris = User.create!(name: "Борис", email: "boris_stage8@example.test", password: PASSWORD)
    vera = User.create!(name: "Вера", email: "vera_stage8@example.test", password: PASSWORD)

    group = create_group(anna, name: "Поездка с тремя")
    anna_m = group.group_memberships.find_by!(user: anna)
    boris_m = group.group_memberships.create!(user: boris, joined_at: Time.current)
    vera_m = group.group_memberships.create!(user: vera, joined_at: Time.current)

    create_expense(
      group: group,
      payer: anna_m,
      creator: anna_m,
      amount: "200,00",
      participants: [boris_m.id, vera_m.id]
    )

    # Step 1: Boris records 40,00 ₽ to Anna
    sign_in boris
    post group_settlements_path(group), params: {
      settlement: {
        from_membership_id: boris_m.id,
        to_membership_id: anna_m.id,
        amount: "40,00",
        paid_at: "2026-11-30"
      }
    }
    assert_response :see_other
    settlement = group.settlements.order(:id).last
    assert_equal [boris_m.id, anna_m.id, boris_m.id, 4_000],
      settlement.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents)

    # Boris opens edit form BEFORE owner changes sender (stale form scenario)
    get edit_group_settlement_path(group, settlement)
    assert_response :success
    assert_select "input[name='settlement[from_membership_id]']", count: 0

    # Step 2: Anna (owner) opens edit form (sees Boris selected), gets 422 preserving selection, then changes sender to Vera
    sign_out
    sign_in anna
    get edit_group_settlement_path(group, settlement)
    assert_response :success
    assert_select "select[name='settlement[from_membership_id]'] option[selected][value=?]", boris_m.id.to_s

    patch group_settlement_path(group, settlement), params: {
      settlement: {
        from_membership_id: vera_m.id,
        to_membership_id: anna_m.id,
        amount: "200,00",
        paid_at: "2026-11-30"
      }
    }
    assert_response :unprocessable_content
    assert_select "select[name='settlement[from_membership_id]'] option[selected][value=?]", vera_m.id.to_s

    patch group_settlement_path(group, settlement), params: {
      settlement: {
        from_membership_id: vera_m.id,
        to_membership_id: anna_m.id,
        amount: "40,00",
        paid_at: "2026-11-30"
      }
    }
    assert_response :see_other
    assert_equal [vera_m.id, anna_m.id, boris_m.id, 4_000],
      settlement.reload.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents)
    assert_equal [16_000, -10_000, -6_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)

    # Step 3: Boris opens edit form -> sees actual sender (Vera), no editable/hidden sender input
    sign_out
    sign_in boris
    get edit_group_settlement_path(group, settlement)
    assert_response :success
    assert_select "select[name='settlement[from_membership_id]']", count: 0
    assert_select "input[name='settlement[from_membership_id]']", count: 0
    assert_select ".field", /Отправитель.*Вера/m

    # Boris submits form (only updating notes, no from_membership_id param) -> keeps Vera and balances intact
    patch group_settlement_path(group, settlement), params: {
      settlement: {
        to_membership_id: anna_m.id,
        amount: "40,00",
        paid_at: "2026-11-30",
        notes: "Уточнение назначения перевода"
      }
    }
    assert_response :see_other
    assert_equal [vera_m.id, anna_m.id, boris_m.id, 4_000, "Уточнение назначения перевода"],
      settlement.reload.values_at(:from_membership_id, :to_membership_id, :recorded_by_membership_id, :amount_cents, :notes)
    assert_equal [16_000, -10_000, -6_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)

    # Stale/tampered PATCH with old sender (Boris) or non-scalar sender param is rejected with 403
    [boris_m.id, [boris_m.id]].each do |tampered_from|
      patch group_settlement_path(group, settlement), params: {
        settlement: {
          from_membership_id: tampered_from,
          to_membership_id: anna_m.id,
          amount: "40,00",
          paid_at: "2026-11-30",
          notes: "Попытка подмены"
        }
      }
      assert_response :forbidden
      assert_equal [vera_m.id, "Уточнение назначения перевода"],
        settlement.reload.values_at(:from_membership_id, :notes)
      assert_equal [16_000, -10_000, -6_000],
        BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)
    end

    # Invalid edit after sender change keeps actual sender Vera in re-rendered form (with no sender input) and in DB
    patch group_settlement_path(group, settlement), params: {
      settlement: {
        to_membership_id: anna_m.id,
        amount: "200,00",
        paid_at: "2026-11-30",
        notes: "Слишком много"
      }
    }
    assert_response :unprocessable_content
    assert_select "select[name='settlement[from_membership_id]']", count: 0
    assert_select "input[name='settlement[from_membership_id]']", count: 0
    assert_select ".field", /Отправитель.*Вера/m
    assert_equal [vera_m.id, 4_000, "Уточнение назначения перевода"],
      settlement.reload.values_at(:from_membership_id, :amount_cents, :notes)

    # Author deletes record after owner changed sender -> balances return to +200 / -100 / -100
    assert_difference "Settlement.count", -1 do
      delete group_settlement_path(group, settlement)
    end
    assert_response :see_other
    assert_equal [20_000, -10_000, -10_000],
      BalanceCalculator.call(group).net_balances.values_at(anna_m.id, boris_m.id, vera_m.id)
  end

  private

  def sign_in(user)
    post login_path, params: { session: { email: user.email, password: PASSWORD } }
    assert_response :see_other
  end

  def sign_out
    delete logout_path
    assert_response :see_other
  end

  def create_group(owner, name:)
    Group.new(name: name, description: "Описание", created_by: owner).tap do |group|
      assert group.save_with_owner_membership, group.errors.full_messages.to_sentence
    end
  end

  def create_expense(group:, payer:, creator:, amount:, participants:)
    expense = group.expenses.build(
      title: "Обед",
      expense_date: Date.current,
      category: @other_category,
      payer_membership: payer,
      created_by_membership: creator,
      split_method: "equal"
    )
    assert ExpenseSplitter.save_expense(
      expense: expense,
      amount_input: amount,
      participant_membership_ids: participants
    ), expense.errors.full_messages.to_sentence
    expense
  end
end
