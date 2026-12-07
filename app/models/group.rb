class Group < ApplicationRecord
  KnownCandidate = Data.define(:user, :group_label)

  belongs_to :created_by, class_name: "User", inverse_of: :created_groups

  has_many :group_memberships
  has_many :users, through: :group_memberships
  has_many :expenses
  has_many :settlements

  validates :name, presence: true
  validates :invite_code, presence: true, uniqueness: true

  def save_with_owner_membership
    5.times do
      self.invite_code = generate_invite_code

      begin
        self.class.transaction(requires_new: true) do
          save!
          group_memberships.create!(user: created_by, joined_at: Time.current)
        end
        return true
      rescue ActiveRecord::RecordInvalid => error
        unless error.record.equal?(self)
          errors.add(:base, "Не удалось добавить владельца в участники группы")
          return false
        end
        return false unless errors.of_kind?(:invite_code, :taken)
      rescue ActiveRecord::RecordNotUnique => error
        constraint = error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
        raise unless constraint == "index_groups_on_invite_code"
      end
    end

    errors.add(:base, "Не удалось создать код приглашения. Попробуйте ещё раз")
    false
  end

  def add_member!(user)
    with_lock do
      group_memberships.find_or_create_by!(user: user) do |membership|
        membership.joined_at = Time.current
      end
    end
  end

  def known_member_candidates_for(owner_user)
    other_group_ids = owner_user.group_memberships.where.not(group_id: id).pluck(:group_id)
    return [] if other_group_ids.empty?

    existing_user_ids = group_memberships.pluck(:user_id)
    memberships = GroupMembership
      .includes(:user, :group)
      .where(group_id: other_group_ids)
      .where.not(user_id: existing_user_ids + [owner_user.id])

    grouped = memberships.group_by(&:user)
    grouped.map do |candidate_user, user_memberships|
      group_names = user_memberships.map { |membership| membership.group.name }.uniq.sort
      label = if group_names.size > 1
        "#{group_names.first} и ещё #{group_names.size - 1}"
      else
        group_names.first
      end
      KnownCandidate.new(user: candidate_user, group_label: label)
    end.sort_by { |candidate| [candidate.user.name.downcase, candidate.user.id] }
  end

  def regenerate_invite_code!
    previous_code = invite_code
    5.times do
      candidate = generate_invite_code
      next if candidate == previous_code

      self.invite_code = candidate
      begin
        save!
        return true
      rescue ActiveRecord::RecordInvalid => error
        return false unless errors.of_kind?(:invite_code, :taken)
      rescue ActiveRecord::RecordNotUnique => error
        constraint = error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
        raise unless constraint == "index_groups_on_invite_code"
      end
    end

    errors.add(:base, "Не удалось обновить ссылку приглашения. Попробуйте ещё раз")
    false
  end

  private

  def generate_invite_code
    SecureRandom.urlsafe_base64(24)
  end
end
