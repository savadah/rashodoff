class BalanceCalculator
  Balance = Data.define(:membership_id, :name, :paid_cents, :share_cents, :sent_cents, :received_cents) do
    def net_cents
      paid_cents - share_cents + sent_cents - received_cents
    end
  end

  Result = Data.define(:balances, :error) do
    def net_balances
      balances.to_h { |balance| [balance.membership_id, balance.net_cents] }
    end
  end

  # Read every component from the same PostgreSQL snapshot, even during expense edits.
  QUERY = <<~SQL.freeze
    WITH movements AS (
      SELECT payer_membership_id AS membership_id, amount_cents AS paid, 0 AS share, 0 AS sent, 0 AS received
      FROM expenses WHERE group_id = :group_id
      UNION ALL
      SELECT expense_shares.group_membership_id, 0, expense_shares.amount_cents, 0, 0
      FROM expense_shares
      INNER JOIN expenses ON expenses.id = expense_shares.expense_id
      WHERE expenses.group_id = :group_id
      UNION ALL
      SELECT from_membership_id, 0, 0, amount_cents, 0
      FROM settlements WHERE group_id = :group_id
        AND (:excluded_settlement_id IS NULL OR id <> :excluded_settlement_id)
      UNION ALL
      SELECT to_membership_id, 0, 0, 0, amount_cents
      FROM settlements WHERE group_id = :group_id
        AND (:excluded_settlement_id IS NULL OR id <> :excluded_settlement_id)
    ),
    totals AS (
      SELECT membership_id, SUM(paid) AS paid, SUM(share) AS share,
             SUM(sent) AS sent, SUM(received) AS received
      FROM movements
      GROUP BY membership_id
    )
    SELECT group_memberships.id, users.name, COALESCE(totals.paid, 0),
           COALESCE(totals.share, 0), COALESCE(totals.sent, 0), COALESCE(totals.received, 0)
    FROM group_memberships
    INNER JOIN users ON users.id = group_memberships.user_id
    LEFT JOIN totals ON totals.membership_id = group_memberships.id
    WHERE group_memberships.group_id = :group_id
    ORDER BY group_memberships.id
  SQL
  private_constant :QUERY

  def self.call(group, excluding_settlement_id: nil)
    query = ApplicationRecord.sanitize_sql_array(
      [QUERY, { group_id: group.id, excluded_settlement_id: excluding_settlement_id }]
    )
    rows = ApplicationRecord.with_connection { |connection| connection.select_rows(query, "Group balances") }
    balances = rows.map do |id, name, paid, share, sent, received|
      Balance.new(id, name, paid.to_i, share.to_i, sent.to_i, received.to_i)
    end

    if balances.sum(&:net_cents).zero?
      Result.new(balances, nil)
    else
      Result.new([], "Не удалось рассчитать баланс группы: сумма чистых балансов должна быть равна нулю.")
    end
  end
end
