class Settlement < ApplicationRecord
  belongs_to :group
  belongs_to :from_membership, class_name: "GroupMembership"
  belongs_to :to_membership, class_name: "GroupMembership"
  belongs_to :recorded_by_membership, class_name: "GroupMembership"

  validates :paid_at, presence: true
  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  validate :paid_at_in_database_range
  validate :memberships_belong_to_group
  validate :recipient_differs_from_sender
  validate :group_cannot_change, on: :update

  private

  def paid_at_in_database_range
    # PostgreSQL timestamp supports 4713 BC (astronomical year -4712) through 294276 AD.
    return if paid_at.nil? || (-4_712..294_276).cover?(paid_at.utc.year)

    errors.add(:paid_at, "вне допустимого диапазона дат")
  end

  def group_cannot_change
    errors.add(:group_id, "нельзя изменить после создания перевода") if will_save_change_to_group_id?
  end

  def memberships_belong_to_group
    %i[from_membership to_membership recorded_by_membership].each do |association|
      membership = public_send(association)
      if membership && membership.group != group
        errors.add(association, :invalid, message: "должен относиться к группе перевода")
      end
    end
  end

  def recipient_differs_from_sender
    if from_membership && from_membership == to_membership
      errors.add(:to_membership, :invalid, message: "должен отличаться от отправителя")
    end
  end
end
