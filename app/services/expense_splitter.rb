class ExpenseSplitter
  MAX_AMOUNT_CENTS = 9_223_372_036_854_775_807
  VALID_SPLIT_METHODS = %w[equal custom].freeze
  RUBLES_FORMAT = /\A(\d+)(?:[.,](\d{1,2}))?\z/
  TOO_MANY_DECIMALS_FORMAT = /\A\d+[.,]\d{3,}\z/
  INTEGER_ID_FORMAT = /\A\d+\z/

  ParseResult = Data.define(:cents, :error) do
    def valid?
      error.nil?
    end
  end

  SplitResult = Data.define(:shares, :errors) do
    def valid?
      errors.empty?
    end
  end

  def self.parse_rubles_to_cents(raw_value, allow_zero: false)
    if raw_value.is_a?(Float)
      return ParseResult.new(cents: nil, error: "должна передаваться строкой без использования Float")
    end

    str = raw_value.to_s.strip
    return ParseResult.new(cents: nil, error: "нужно указать") if str.empty?

    if str.start_with?("-")
      message = allow_zero ? "не может быть отрицательной" : "должна быть больше 0"
      return ParseResult.new(cents: nil, error: message)
    end

    if TOO_MANY_DECIMALS_FORMAT.match?(str)
      return ParseResult.new(cents: nil, error: "должна содержать не более двух знаков после запятой")
    end

    match = RUBLES_FORMAT.match(str)
    unless match
      return ParseResult.new(cents: nil, error: "должна быть указана в рублях (например, 250,50)")
    end

    rubles = match[1].to_i
    kopecks = (match[2] || "").ljust(2, "0").to_i
    cents = rubles * 100 + kopecks

    if cents > MAX_AMOUNT_CENTS
      return ParseResult.new(cents: nil, error: "превышает допустимое значение")
    end

    if !allow_zero && cents <= 0
      return ParseResult.new(cents: nil, error: "должна быть больше 0")
    end

    ParseResult.new(cents: cents, error: nil)
  end

  def self.format_cents(cents, separator: ",")
    raise ArgumentError, "amount must be an Integer" unless cents.is_a?(Integer)

    sign = cents < 0 ? "-" : ""
    rubles, kopecks = cents.abs.divmod(100)
    format("%s%d%s%02d", sign, rubles, separator, kopecks)
  end

  def self.calculate(...)
    new(...).calculate
  end

  def self.save_expense(expense:, amount_input:, participant_membership_ids: [], custom_share_inputs: {})
    amount_parse = parse_rubles_to_cents(amount_input, allow_zero: false)
    expense.amount_cents = amount_parse.valid? ? amount_parse.cents : nil

    split_result = new(
      group: expense.group,
      amount_cents: amount_parse.valid? ? amount_parse.cents : nil,
      split_method: expense.split_method,
      participant_membership_ids: participant_membership_ids,
      custom_share_inputs: custom_share_inputs,
      check_total_amount: amount_parse.valid?
    ).calculate

    expense.valid?

    unless amount_parse.valid?
      expense.errors.delete(:amount_cents)
      expense.errors.add(:amount_cents, amount_parse.error)
    end

    split_result.errors.each do |message|
      next if expense.errors.include?(:split_method) && message == "Указан недопустимый способ распределения"

      expense.errors.add(:base, message)
    end

    return false if expense.errors.any?

    save_atomically(expense, split_result.shares)
  end

  def self.save_atomically(expense, shares)
    saved = false
    updating = expense.persisted?

    Expense.transaction(requires_new: true) do
      expense.group&.lock!
      if updating
        current_expense = Expense.lock.find(expense.id)
        # Rails compares changes with the loaded copy. Compare split fields with the locked row too.
        expense.amount_cents_will_change! if expense.amount_cents != current_expense.amount_cents
        expense.split_method_will_change! if expense.split_method != current_expense.split_method
      end

      expense.save!
      expense.expense_shares.delete_all if updating

      shares.each do |share|
        expense.expense_shares.create!(
          group_membership_id: share[:group_membership_id],
          amount_cents: share[:amount_cents]
        )
      end

      saved_shares = ExpenseShare.where(expense_id: expense.id)
      saved_sum = saved_shares.sum(:amount_cents)
      saved_count = saved_shares.count
      saved_amount = Expense.where(id: expense.id).pick(:amount_cents)
      if saved_amount != expense.amount_cents || saved_sum != saved_amount || saved_count != shares.size || saved_count.zero?
        expense.errors.add(:base, "Сумма долей должна точно совпадать с суммой расхода")
        raise ActiveRecord::Rollback
      end

      saved = true
    end

    saved
  rescue ActiveRecord::RecordInvalid => error
    unless error.record.equal?(expense)
      error.record.errors.full_messages.each do |message|
        expense.errors.add(:base, message)
      end
    end
    false
  rescue ActiveRecord::RecordNotUnique
    expense.errors.add(:base, "Участники распределения не должны повторяться")
    false
  end

  def initialize(
    group:,
    amount_cents:,
    split_method:,
    participant_membership_ids: [],
    custom_shares: nil,
    custom_share_inputs: nil,
    check_total_amount: true
  )
    @group = group
    @amount_cents = amount_cents
    @split_method = split_method.to_s
    @participant_membership_ids = participant_membership_ids
    @custom_shares = custom_shares
    @custom_share_inputs = custom_share_inputs
    @check_total_amount = check_total_amount
  end

  def calculate
    errors = []

    if @group.nil?
      errors << "Группа не указана"
      return SplitResult.new(shares: [], errors: errors)
    end

    if @check_total_amount
      validate_amount_cents(errors)
    end

    unless VALID_SPLIT_METHODS.include?(@split_method)
      errors << "Указан недопустимый способ распределения"
      return SplitResult.new(shares: [], errors: errors)
    end

    case @split_method
    when "equal"
      calculate_equal(errors)
    when "custom"
      calculate_custom(errors)
    end
  end

  private

  def validate_amount_cents(errors)
    if !@amount_cents.is_a?(Integer) || @amount_cents <= 0
      errors << "Сумма расхода должна быть целым положительным числом копеек"
    elsif @amount_cents > MAX_AMOUNT_CENTS
      errors << "Сумма расхода превышает допустимое значение"
    end
  end

  def group_memberships_by_id
    @group_memberships_by_id ||= @group.group_memberships.includes(:user).index_by(&:id)
  end

  def parse_membership_id(raw_id)
    return raw_id.id if raw_id.is_a?(GroupMembership)
    return raw_id if raw_id.is_a?(Integer) && raw_id > 0

    str = raw_id.to_s.strip
    return str.to_i if INTEGER_ID_FORMAT.match?(str) && str.to_i > 0

    nil
  end

  def extract_participant_ids(raw_list, errors)
    cleaned = Array(raw_list).reject { |item| item.nil? || (item.is_a?(String) && item.strip.empty?) }
    if cleaned.empty?
      errors << "Выберите хотя бы одного участника распределения"
      return []
    end

    parsed_ids = []
    invalid_id_found = false

    cleaned.each do |item|
      id = parse_membership_id(item)
      if id.nil?
        invalid_id_found = true
      else
        parsed_ids << id
      end
    end

    if invalid_id_found
      errors << "Указан некорректный участник распределения"
    end

    if parsed_ids.size != parsed_ids.uniq.size
      errors << "Участники распределения не должны повторяться"
    end

    foreign_ids = parsed_ids.uniq.reject { |id| group_memberships_by_id.key?(id) }
    if foreign_ids.any?
      errors << "Все участники распределения должны состоять в этой группе"
    end

    parsed_ids.uniq.select { |id| group_memberships_by_id.key?(id) }
  end

  def calculate_equal(errors)
    valid_ids = extract_participant_ids(@participant_membership_ids, errors)
    return SplitResult.new(shares: [], errors: errors) if errors.any? || !@check_total_amount

    sorted_ids = valid_ids.sort
    base_share, remainder = @amount_cents.divmod(sorted_ids.size)

    shares = sorted_ids.each_with_index.map do |membership_id, index|
      {
        group_membership_id: membership_id,
        amount_cents: base_share + (index < remainder ? 1 : 0)
      }
    end

    SplitResult.new(shares: shares, errors: [])
  end

  def calculate_custom(errors)
    if @custom_shares.is_a?(Array)
      return calculate_custom_from_array(@custom_shares, errors)
    end

    if !@custom_shares.nil? && Array(@participant_membership_ids).reject(&:blank?).empty? && @custom_shares.is_a?(Hash)
      return calculate_custom_from_cents_hash(@custom_shares, errors)
    end

    valid_ids = extract_participant_ids(@participant_membership_ids, errors)

    if @custom_share_inputs.is_a?(Hash)
      validate_custom_input_keys(@custom_share_inputs, errors)
      return calculate_custom_from_inputs(valid_ids, @custom_share_inputs, errors)
    elsif @custom_shares.is_a?(Hash)
      validate_custom_input_keys(@custom_shares, errors)
      return calculate_custom_from_selected_cents(valid_ids, @custom_shares, errors)
    else
      errors << "Укажите доли для выбранных участников"
      return SplitResult.new(shares: [], errors: errors)
    end
  end

  def validate_custom_input_keys(raw_hash, errors)
    raw_hash.each do |raw_key, raw_value|
      next if raw_value.nil? || (raw_value.is_a?(String) && raw_value.strip.empty?)

      id = parse_membership_id(raw_key)
      if id.nil? || !group_memberships_by_id.key?(id)
        errors << "Все участники распределения должны состоять в этой группе"
        break
      end
    end
  end

  def calculate_custom_from_array(entries, errors)
    if entries.empty?
      errors << "Выберите хотя бы одного участника распределения"
      return SplitResult.new(shares: [], errors: errors)
    end

    seen_ids = {}
    shares = []

    entries.each do |entry|
      raw_id = entry[:group_membership_id] || entry["group_membership_id"]
      raw_amount = entry.key?(:amount_cents) ? entry[:amount_cents] : entry["amount_cents"]

      id = parse_membership_id(raw_id)
      if id.nil? || !group_memberships_by_id.key?(id)
        errors << "Все участники распределения должны состоять в этой группе"
        next
      end

      if seen_ids[id]
        errors << "Участники распределения не должны повторяться"
        next
      end
      seen_ids[id] = true

      unless valid_nonnegative_cents?(raw_amount)
        errors << "Доля участника #{member_label(id)} не может быть отрицательной и должна быть целым числом копеек"
        next
      end

      shares << { group_membership_id: id, amount_cents: raw_amount }
    end

    finalize_custom_shares(shares, errors)
  end

  def calculate_custom_from_cents_hash(hash, errors)
    if hash.empty?
      errors << "Выберите хотя бы одного участника распределения"
      return SplitResult.new(shares: [], errors: errors)
    end

    entries = hash.map { |raw_id, amount_cents| { group_membership_id: raw_id, amount_cents: amount_cents } }
    calculate_custom_from_array(entries, errors)
  end

  def calculate_custom_from_selected_cents(valid_ids, hash, errors)
    normalized = {}
    hash.each do |raw_key, value|
      id = parse_membership_id(raw_key)
      normalized[id] = value if id
    end

    shares = []
    valid_ids.sort.each do |id|
      unless normalized.key?(id)
        errors << "Укажите долю для участника #{member_label(id)}"
        next
      end

      raw_amount = normalized[id]
      unless valid_nonnegative_cents?(raw_amount)
        errors << "Доля участника #{member_label(id)} не может быть отрицательной и должна быть целым числом копеек"
        next
      end

      shares << { group_membership_id: id, amount_cents: raw_amount }
    end

    finalize_custom_shares(shares, errors)
  end

  def calculate_custom_from_inputs(valid_ids, raw_inputs, errors)
    normalized = {}
    raw_inputs.each do |raw_key, value|
      id = parse_membership_id(raw_key)
      normalized[id] = value if id
    end

    shares = []
    valid_ids.sort.each do |id|
      raw_value = normalized[id]
      parsed = self.class.parse_rubles_to_cents(raw_value, allow_zero: true)

      if parsed.valid?
        shares << { group_membership_id: id, amount_cents: parsed.cents }
      else
        errors << "Доля участника #{member_label(id)}: #{parsed.error}"
      end
    end

    finalize_custom_shares(shares, errors)
  end

  def finalize_custom_shares(shares, errors)
    errors.uniq!
    return SplitResult.new(shares: [], errors: errors) if errors.any? || !@check_total_amount

    total_shares = shares.sum { |share| share[:amount_cents] }
    if total_shares != @amount_cents
      errors << "Сумма долей (#{self.class.format_cents(total_shares)} ₽) должна точно совпадать с суммой расхода (#{self.class.format_cents(@amount_cents)} ₽)"
      return SplitResult.new(shares: [], errors: errors)
    end

    sorted_shares = shares.sort_by { |share| share[:group_membership_id] }
    SplitResult.new(shares: sorted_shares, errors: [])
  end

  def valid_nonnegative_cents?(value)
    value.is_a?(Integer) && value >= 0 && value <= MAX_AMOUNT_CENTS
  end

  def member_label(membership_id)
    membership = group_memberships_by_id[membership_id]
    membership&.user&.name || "##{membership_id}"
  end
end
