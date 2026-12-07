class SettlementRecorder
  Result = Data.define(:settlement, :status)
  EDITABLE_ATTRIBUTES = %i[from_membership_id to_membership_id paid_at notes].freeze
  private_constant :EDITABLE_ATTRIBUTES

  def initialize(group:, actor_membership:)
    @group = group
    @actor = actor_membership
  end

  def create(attributes:, amount_input:)
    with_group_lock do
      settlement = @group.settlements.build(recorded_by_membership: @actor)
      save(settlement, attributes, amount_input, creating: true)
    end
  end

  def update(id:, attributes:, amount_input:)
    change_existing(id) { |settlement| save(settlement, attributes, amount_input, creating: false) }
  end

  def destroy(id:)
    change_existing(id) do |settlement|
      status = settlement.destroy ? :ok : :invalid
      Result.new(settlement, status)
    end
  end

  private

  def with_group_lock
    @group.with_lock do
      if @actor&.persisted? && (@actor = @group.group_memberships.find_by(id: @actor.id))
        yield
      else
        Result.new(nil, :not_found)
      end
    end
  rescue ActiveRecord::RecordNotFound
    Result.new(nil, :not_found)
  end

  def change_existing(id)
    with_group_lock do
      settlement = @group.settlements.lock.find(id)
      if owner? || settlement.recorded_by_membership_id == @actor.id
        yield settlement
      else
        Result.new(settlement, :forbidden)
      end
    end
  end

  def owner?
    @group.created_by_id == @actor.user_id
  end

  def save(settlement, attributes, amount_input, creating:)
    attrs = attributes.to_h.symbolize_keys.slice(*EDITABLE_ATTRIBUTES)
    if creating
      settlement.assign_attributes(attrs)
      sender_id = settlement.from_membership_id
      unless owner? || sender_id.nil? || sender_id == @actor.id
        return Result.new(settlement, :forbidden)
      end
    else
      if !owner? && attrs.key?(:from_membership_id)
        requested_sender = attrs.delete(:from_membership_id)
        unless requested_sender.to_s.strip == settlement.from_membership_id.to_s
          return Result.new(settlement, :forbidden)
        end
      end
      settlement.assign_attributes(attrs)
    end

    amount = ExpenseSplitter.parse_rubles_to_cents(amount_input)
    settlement.amount_cents = amount.cents
    settlement.valid?
    unless amount.valid?
      settlement.errors.delete(:amount_cents)
      settlement.errors.add(:amount_cents, amount.error)
    end
    return Result.new(settlement, :invalid) if settlement.errors.any?

    balance = ApplicationRecord.uncached do
      BalanceCalculator.call(@group, excluding_settlement_id: settlement.id)
    end
    if balance.error
      settlement.errors.add(:base, balance.error)
      return Result.new(settlement, :invalid)
    end

    current = balance.net_balances
    debt = -current.fetch(settlement.from_membership_id)
    claim = current.fetch(settlement.to_membership_id)
    if debt <= 0
      settlement.errors.add(:base, "У отправителя нет долга.")
    elsif claim <= 0
      settlement.errors.add(:base, "Получателю сейчас ничего не должны.")
    elsif settlement.amount_cents > [debt, claim].min
      settlement.errors.add(:base, "Сумма перевода превышает долг отправителя или требование получателя.")
    end
    return Result.new(settlement, :invalid) if settlement.errors.any?

    Result.new(settlement, settlement.save ? :ok : :invalid)
  end
end
