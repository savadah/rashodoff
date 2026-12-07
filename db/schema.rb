# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_11_16_010000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "categories", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_categories_on_name", unique: true
  end

  create_table "expense_shares", force: :cascade do |t|
    t.bigint "expense_id", null: false
    t.bigint "group_membership_id", null: false
    t.bigint "amount_cents", null: false
    t.index ["expense_id", "group_membership_id"], name: "index_expense_shares_on_expense_id_and_group_membership_id", unique: true
    t.index ["group_membership_id"], name: "index_expense_shares_on_group_membership_id"
    t.check_constraint "amount_cents >= 0", name: "expense_shares_nonnegative_amount"
  end

  create_table "expenses", force: :cascade do |t|
    t.bigint "group_id", null: false
    t.bigint "payer_membership_id", null: false
    t.bigint "created_by_membership_id", null: false
    t.bigint "category_id", null: false
    t.string "title", null: false
    t.bigint "amount_cents", null: false
    t.date "expense_date", null: false
    t.string "split_method", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_id"], name: "index_expenses_on_category_id"
    t.index ["created_by_membership_id"], name: "index_expenses_on_created_by_membership_id"
    t.index ["group_id", "expense_date"], name: "index_expenses_on_group_id_and_expense_date"
    t.index ["payer_membership_id"], name: "index_expenses_on_payer_membership_id"
    t.check_constraint "amount_cents > 0", name: "expenses_positive_amount"
    t.check_constraint "split_method::text = ANY (ARRAY['equal'::character varying, 'custom'::character varying]::text[])", name: "expenses_valid_split_method"
  end

  create_table "group_memberships", force: :cascade do |t|
    t.bigint "group_id", null: false
    t.bigint "user_id", null: false
    t.datetime "joined_at", null: false
    t.index ["group_id", "user_id"], name: "index_group_memberships_on_group_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_group_memberships_on_user_id"
  end

  create_table "groups", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.bigint "created_by_id", null: false
    t.string "invite_code", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_groups_on_created_by_id"
    t.index ["invite_code"], name: "index_groups_on_invite_code", unique: true
  end

  create_table "settlements", force: :cascade do |t|
    t.bigint "group_id", null: false
    t.bigint "from_membership_id", null: false
    t.bigint "to_membership_id", null: false
    t.bigint "recorded_by_membership_id", null: false
    t.bigint "amount_cents", null: false
    t.datetime "paid_at", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["from_membership_id"], name: "index_settlements_on_from_membership_id"
    t.index ["group_id", "paid_at"], name: "index_settlements_on_group_id_and_paid_at"
    t.index ["recorded_by_membership_id"], name: "index_settlements_on_recorded_by_membership_id"
    t.index ["to_membership_id"], name: "index_settlements_on_to_membership_id"
    t.check_constraint "amount_cents > 0", name: "settlements_positive_amount"
    t.check_constraint "from_membership_id <> to_membership_id", name: "settlements_distinct_memberships"
  end

  create_table "users", force: :cascade do |t|
    t.string "name", null: false
    t.string "email", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.check_constraint "email::text = lower(email::text)", name: "users_email_lowercase"
  end

  add_foreign_key "expense_shares", "expenses"
  add_foreign_key "expense_shares", "group_memberships"
  add_foreign_key "expenses", "categories"
  add_foreign_key "expenses", "group_memberships", column: "created_by_membership_id"
  add_foreign_key "expenses", "group_memberships", column: "payer_membership_id"
  add_foreign_key "expenses", "groups"
  add_foreign_key "group_memberships", "groups"
  add_foreign_key "group_memberships", "users"
  add_foreign_key "groups", "users", column: "created_by_id"
  add_foreign_key "settlements", "group_memberships", column: "from_membership_id"
  add_foreign_key "settlements", "group_memberships", column: "recorded_by_membership_id"
  add_foreign_key "settlements", "group_memberships", column: "to_membership_id"
  add_foreign_key "settlements", "groups"
end
