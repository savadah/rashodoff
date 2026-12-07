class User < ApplicationRecord
  has_secure_password

  attr_accessor :first_name, :last_name, :require_full_name

  has_many :created_groups, class_name: "Group", foreign_key: :created_by_id, inverse_of: :created_by
  has_many :group_memberships
  has_many :groups, through: :group_memberships

  normalizes :email, with: ->(email) { email.strip.downcase }

  before_validation :combine_full_name, if: :require_full_name

  validates :name, presence: true, unless: :require_full_name
  validate :validate_full_name_parts, if: :require_full_name
  validates :email, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :password, length: { minimum: 8 }, allow_nil: true

  def initials
    parts = name.to_s.squish.split(/\s+/)
    if parts.size >= 2
      "#{parts[0][0]}#{parts[1][0]}".upcase
    else
      parts.first.to_s[0, 2].upcase
    end
  end

  private

  def combine_full_name
    self.first_name = first_name.to_s.strip
    self.last_name = last_name.to_s.strip
    combined = [first_name, last_name].reject(&:blank?).join(" ")
    self.name = combined if combined.present?
  end

  def validate_full_name_parts
    errors.add(:first_name, :blank) if first_name.blank?
    errors.add(:last_name, :blank) if last_name.blank?
  end
end
