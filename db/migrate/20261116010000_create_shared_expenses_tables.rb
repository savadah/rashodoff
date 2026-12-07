class CreateSharedExpensesTables < ActiveRecord::Migration[8.1]
  def change
    create_table :users do |t|
      t.string :name, null: false
      t.string :email, null: false
      t.string :password_digest, null: false
      t.timestamps

      t.index :email, unique: true
      t.check_constraint "email = lower(email)", name: "users_email_lowercase"
    end

    create_table :groups do |t|
      t.string :name, null: false
      t.text :description
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.string :invite_code, null: false
      t.timestamps

      t.index :invite_code, unique: true
    end

    create_table :group_memberships do |t|
      t.references :group, null: false, foreign_key: true, index: false
      t.references :user, null: false, foreign_key: true
      t.datetime :joined_at, null: false

      t.index %i[group_id user_id], unique: true
    end

    create_table :categories do |t|
      t.string :name, null: false
      t.timestamps

      t.index :name, unique: true
    end

    create_table :expenses do |t|
      t.references :group, null: false, foreign_key: true, index: false
      t.references :payer_membership, null: false, foreign_key: { to_table: :group_memberships }
      t.references :created_by_membership, null: false, foreign_key: { to_table: :group_memberships }
      t.references :category, null: false, foreign_key: true
      t.string :title, null: false
      t.bigint :amount_cents, null: false
      t.date :expense_date, null: false
      t.string :split_method, null: false
      t.text :notes
      t.timestamps

      t.index %i[group_id expense_date]
      t.check_constraint "amount_cents > 0", name: "expenses_positive_amount"
      t.check_constraint "split_method IN ('equal', 'custom')", name: "expenses_valid_split_method"
    end

    create_table :expense_shares do |t|
      t.references :expense, null: false, foreign_key: true, index: false
      t.references :group_membership, null: false, foreign_key: true
      t.bigint :amount_cents, null: false

      t.index %i[expense_id group_membership_id], unique: true
      t.check_constraint "amount_cents >= 0", name: "expense_shares_nonnegative_amount"
    end

    create_table :settlements do |t|
      t.references :group, null: false, foreign_key: true, index: false
      t.references :from_membership, null: false, foreign_key: { to_table: :group_memberships }
      t.references :to_membership, null: false, foreign_key: { to_table: :group_memberships }
      t.references :recorded_by_membership, null: false, foreign_key: { to_table: :group_memberships }
      t.bigint :amount_cents, null: false
      t.datetime :paid_at, null: false
      t.text :notes
      t.timestamps

      t.index %i[group_id paid_at]
      t.check_constraint "amount_cents > 0", name: "settlements_positive_amount"
      t.check_constraint "from_membership_id <> to_membership_id", name: "settlements_distinct_memberships"
    end
  end
end
