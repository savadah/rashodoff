class ExpenseShare < ApplicationRecord
  belongs_to :expense
  belongs_to :group_membership

  validates :amount_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :group_membership_id, uniqueness: { scope: :expense_id }
  validate :membership_belongs_to_expense_group

  private

  def membership_belongs_to_expense_group
    if expense && group_membership && group_membership.group != expense.group
      errors.add(:group_membership, :invalid, message: "должен относиться к группе расхода")
    end
  end
end
