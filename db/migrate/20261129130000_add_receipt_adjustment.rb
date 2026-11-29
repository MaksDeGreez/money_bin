# A receipt-level adjustment (docs/decisions/0020-receipt-adjustment.md, docs/domain.md "Receipt adjustment"): what
# the receipt adds to or takes off the sum of its items as a whole, so that total = items + adjustment.
#
# - adjustment_amount: one signed amount, 0 when there is none (never null, so every sum can add it).
# - adjustment_kind: `discount` (a reduction of the whole receipt, always negative) or `rounding` (the register
#   rounding the total to a coin, within ±0.10); null exactly when the amount is 0.
# - A card slip has no items, so nothing to adjust: its amount is 0.
class AddReceiptAdjustment < ActiveRecord::Migration[8.1]
  def up
    change_table :receipts, bulk: true do |t|
      t.decimal :adjustment_amount, precision: 15, scale: 2, null: false, default: 0
      t.string :adjustment_kind
      t.check_constraint "adjustment_kind IS NULL OR adjustment_kind IN ('discount', 'rounding')",
        name: "receipts_adjustment_kind_allowed"
      t.check_constraint "(adjustment_amount = 0) = (adjustment_kind IS NULL)", name: "receipts_adjustment_kind_with_amount"
      t.check_constraint "adjustment_kind IS DISTINCT FROM 'rounding' OR adjustment_amount BETWEEN -0.10 AND 0.10",
        name: "receipts_adjustment_rounding_range"
      t.check_constraint "adjustment_kind IS DISTINCT FROM 'discount' OR adjustment_amount < 0",
        name: "receipts_adjustment_discount_negative"
      t.check_constraint "kind IS DISTINCT FROM 'card_slip' OR adjustment_amount = 0", name: "receipts_adjustment_not_on_slip"
    end
  end

  # The code before this change knows neither the columns nor ground-truth documents of schema version 3: going
  # back would drop the adjustments (and the receipts would no longer sum to their totals) and leave version 3
  # records it calls invalid, so it stops instead. Both tables are locked first, inside the migration's
  # transaction, so a save made while it runs cannot slip in between the checks and the column drop: `receipts`
  # with the lock the column drop needs anyway (taken up front, it waits for a save in progress instead of
  # deadlocking with it later), then the ground truth against writes, in the order a review save locks them.
  def down
    execute "LOCK TABLE receipts IN ACCESS EXCLUSIVE MODE"
    execute "LOCK TABLE receipt_ground_truths IN SHARE ROW EXCLUSIVE MODE"
    if select_value("SELECT COUNT(*) FROM receipts WHERE adjustment_amount <> 0").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "receipts with an adjustment exist"
    end
    if select_value("SELECT COUNT(*) FROM receipt_ground_truths WHERE schema_version >= 3").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "ground-truth records of schema version 3 exist"
    end

    change_table :receipts, bulk: true do |t|
      t.remove_check_constraint name: "receipts_adjustment_not_on_slip"
      t.remove_check_constraint name: "receipts_adjustment_discount_negative"
      t.remove_check_constraint name: "receipts_adjustment_rounding_range"
      t.remove_check_constraint name: "receipts_adjustment_kind_with_amount"
      t.remove_check_constraint name: "receipts_adjustment_kind_allowed"
      t.remove :adjustment_amount, :adjustment_kind
    end
  end
end
