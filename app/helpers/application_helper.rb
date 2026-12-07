module ApplicationHelper
  def format_rubles(amount_cents)
    raise ArgumentError, "amount_cents must be an Integer" unless amount_cents.is_a?(Integer)

    sign = amount_cents < 0 ? "−" : ""
    rubles, kopecks = amount_cents.abs.divmod(100)
    grouped_rubles = rubles.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\1 ').reverse
    format("%s%s,%02d ₽", sign, grouped_rubles, kopecks)
  end

  def split_method_label(split_method)
    case split_method.to_s
    when "equal" then "Поровну"
    when "custom" then "По суммам"
    else split_method.to_s
    end
  end

  def format_date(date)
    date&.strftime("%d.%m.%Y")
  end
end
