class Expense < ApplicationRecord
  belongs_to :group
  belongs_to :category
  belongs_to :payer_membership, class_name: "GroupMembership"
  belongs_to :created_by_membership, class_name: "GroupMembership"

  has_many :expense_shares, dependent: :destroy

  validates :title, :expense_date, presence: true
  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  validates :split_method, inclusion: { in: %w[equal custom] }
  validate :memberships_belong_to_group
  validate :group_cannot_change, on: :update

  private

  def group_cannot_change
    errors.add(:group_id, "нельзя изменить после создания расхода") if will_save_change_to_group_id?
  end

  def memberships_belong_to_group
    %i[payer_membership created_by_membership].each do |association|
      membership = public_send(association)
      if membership && membership.group != group
        errors.add(association, :invalid, message: "должен относиться к группе расхода")
      end
    end
  end
end
