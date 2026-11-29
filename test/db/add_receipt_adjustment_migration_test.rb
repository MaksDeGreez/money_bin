require "test_helper"
require Rails.root.join("db/migrate/20261129130000_add_receipt_adjustment").to_s

# The rollback of the receipt adjustment refuses while anything depends on it. Each run is inside a savepoint
# that is rolled back (PostgreSQL rolls DDL back too), so the test database keeps its schema.
class AddReceiptAdjustmentMigrationTest < ActiveSupport::TestCase
  def roll_back
    migration = AddReceiptAdjustment.new
    migration.verbose = false
    ActiveRecord::Base.transaction(requires_new: true) do
      migration.migrate(:down)
      yield if block_given?
      raise ActiveRecord::Rollback
    end
  end

  test "rolling back refuses while a receipt has an adjustment" do
    receipts(:corner_receipt).update_columns(adjustment_amount: BigDecimal("-0.05"), adjustment_kind: "rounding")
    error = assert_raises(ActiveRecord::IrreversibleMigration) { roll_back }
    assert_includes error.message, "receipts with an adjustment exist"
    assert ActiveRecord::Base.connection.column_exists?(:receipts, :adjustment_amount)
  end

  test "rolling back refuses while a ground-truth record of schema version 3 exists" do
    receipts(:corner_receipt).ground_truths.delete_all
    receipts(:corner_receipt).ground_truths.create!(source: :manual, schema_version: 3, items_known: true,
      prefilled_by: ReceiptGroundTruth::PREFILLED_BY_HAND, document: ReceiptGroundTruth::Document.blank.merge("kind" => "fiscal"))
    error = assert_raises(ActiveRecord::IrreversibleMigration) { roll_back }
    assert_includes error.message, "ground-truth records of schema version 3 exist"
  end

  test "with neither, the columns and their checks go" do
    roll_back do
      assert_not ActiveRecord::Base.connection.column_exists?(:receipts, :adjustment_amount)
      assert_not ActiveRecord::Base.connection.column_exists?(:receipts, :adjustment_kind)
      locks = ActiveRecord::Base.connection.select_rows(<<~SQL).group_by(&:first).transform_values { |rows| rows.map(&:last) }
        SELECT relation::regclass::text, mode FROM pg_locks
        WHERE pid = pg_backend_pid() AND relation IN ('receipts'::regclass, 'receipt_ground_truths'::regclass)
      SQL
      assert_includes locks.fetch("receipts"), "AccessExclusiveLock", "a save of a receipt waits until the rollback ends"
      assert_includes locks.fetch("receipt_ground_truths"), "ShareRowExclusiveLock",
        "writes to the ground truth wait until the rollback ends"
    end
    assert ActiveRecord::Base.connection.column_exists?(:receipts, :adjustment_amount), "the savepoint brought them back"
  end
end
