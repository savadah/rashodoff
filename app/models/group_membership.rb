class GroupMembership < ApplicationRecord
  belongs_to :group
  belongs_to :user

  has_many :expense_shares

  validates :joined_at, presence: true
  validates :user_id, uniqueness: { scope: :group_id }
  validate :membership_identity_cannot_change, on: :update

  private

  def membership_identity_cannot_change
    errors.add(:group_id, "нельзя изменить после создания членства") if will_save_change_to_group_id?
    errors.add(:user_id, "нельзя изменить после создания членства") if will_save_change_to_user_id?
  end
end
