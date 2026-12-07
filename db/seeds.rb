category_names = ["Продукты", "Транспорт", "Жильё", "Кафе и рестораны", "Развлечения", "Другое"]
Category.insert_all(category_names.map { |name| { name: name } }, unique_by: :name)
