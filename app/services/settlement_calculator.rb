class SettlementCalculator
  Transfer = Data.define(:from_membership_id, :to_membership_id, :amount_cents)

  Result = Data.define(:transfers, :error) do
    def valid?
      error.nil?
    end
  end

  EMPTY_TRANSFERS = [].freeze
  private_constant :EMPTY_TRANSFERS

  def self.call(balances)
    new(balances).call
  end

  def initialize(balances)
    @balances = balances
  end

  def call
    unless @balances.is_a?(Hash)
      return failure("Некорректный формат входных балансов: ожидается Hash")
    end

    debtors = []
    creditors = []

    @balances.each do |membership_id, net_cents|
      unless membership_id.is_a?(Integer) && membership_id > 0
        return failure("Идентификатор участника должен быть положительным целым числом")
      end

      unless net_cents.is_a?(Integer)
        return failure("Баланс участника должен быть целым числом копеек")
      end

      next if net_cents.zero?

      if net_cents < 0
        debtors << [membership_id, -net_cents]
      else
        creditors << [membership_id, net_cents]
      end
    end

    total_debt = debtors.sum { |_, amount| amount }
    total_credit = creditors.sum { |_, amount| amount }

    if total_debt != total_credit
      return failure(
        "Нарушен инвариант балансов: сумма долгов (#{total_debt} коп.) не равна сумме положительных балансов (#{total_credit} коп.)"
      )
    end

    return Result.new(transfers: EMPTY_TRANSFERS, error: nil) if debtors.empty?

    debtors.sort_by!(&:first)
    creditors.sort_by!(&:first)

    transfers = build_transfers(debtors, creditors)
    Result.new(transfers: transfers.freeze, error: nil)
  end

  private

  def build_transfers(debtors, creditors)
    transfers = []
    debtor_index = 0
    creditor_index = 0

    while debtor_index < debtors.length && creditor_index < creditors.length
      debtor = debtors[debtor_index]
      creditor = creditors[creditor_index]

      amount_cents = debtor[1] < creditor[1] ? debtor[1] : creditor[1]
      transfers << Transfer.new(
        from_membership_id: debtor[0],
        to_membership_id: creditor[0],
        amount_cents: amount_cents
      )

      debtor[1] -= amount_cents
      creditor[1] -= amount_cents

      debtor_index += 1 if debtor[1].zero?
      creditor_index += 1 if creditor[1].zero?
    end

    transfers
  end

  def failure(message)
    Result.new(transfers: EMPTY_TRANSFERS, error: message)
  end
end
