require "test_helper"
require "rake"
require "tmpdir"

class Receipts::ConvertAdjustmentLinesTest < ActiveSupport::TestCase
  ROUNDING = "Округлення".freeze
  DISCOUNT = "Знижка".freeze
  NOW = Time.utc(2026, 11, 29, 12, 0, 0)

  setup do
    @root = Dir.mktmpdir("adjustment-conversion-test")
    @receipt = receipts(:corner_receipt)
    @receipt.ground_truths.delete_all
  end
  teardown { FileUtils.remove_entry(@root) if File.directory?(@root) }

  def convert(dry_run: false, dir: File.join(@root, "reports"))
    @output = StringIO.new
    Receipts::ConvertAdjustmentLines.call(dir, dry_run:, output: @output, now: NOW)
  end

  def report_text(dry_run: false)
    File.read(File.join(@root, "reports", "adjustment-conversion-20261129T120000Z#{'-dry-run' if dry_run}.txt"))
  end

  def add_line(receipt = @receipt, name: ROUNDING, amount: "-0.03", **attributes)
    position = receipt.items.maximum(:position).to_i + 1
    receipt.items.create!(position:, name:, amount: BigDecimal(amount), discount: 0, **attributes)
  end

  def item_row(name, amount, category: "groceries/groceries", **overrides)
    { "name" => name, "quantity" => nil, "unit_price" => nil, "amount" => amount, "discount" => "0.00",
      "category_slug" => category }.merge(overrides.transform_keys(&:to_s))
  end

  # A version 2 manual record of the corner receipt, its items as stored plus `extra` rows.
  def add_record(extra: [ item_row(ROUNDING, "-0.03") ], receipt: @receipt, **document)
    rows = [ item_row("Sparkling water", "60.00"), item_row("Sandwich", "95.00", category: "eating-out/takeaway-fast-food") ]
    doc = ReceiptGroundTruth::Document.blank(2).merge("kind" => "fiscal", "merchant" => "Corner Shop", "total" => "152.47",
      "currency" => "UAH", "items" => rows + extra).merge(document.transform_keys(&:to_s))
    receipt.ground_truths.create!(source: :manual, schema_version: 2, items_known: true, categories_known: true,
      prefilled_by: "stub-ocr", prefilled_model_version: "0.1.0", prefilled_prompt_version: "p1",
      categories_prefilled_by: "invented-categoriser", document: doc, created_at: 3.days.ago, updated_at: 2.days.ago)
  end

  def manual(receipt = @receipt)
    ReceiptGroundTruth.manual.find_by(receipt_id: receipt.id)
  end

  test "moves a rounding line of both copies into the receipt's adjustment, keeping the record's other columns" do
    line = add_line
    record = add_record
    before = record.attributes.except("document", "schema_version")
    other = receipt_ground_truths(:market_dps).attributes
    version = @receipt.reload.lock_version

    report = convert

    assert_equal 1, report[:converted]
    @receipt.reload
    assert_not ReceiptItem.exists?(line.id)
    assert_equal [ BigDecimal("-0.03"), "rounding" ], [ @receipt.adjustment_amount, @receipt.adjustment_kind ]
    assert_operator @receipt.lock_version, :>, version, "an open review form goes stale"
    assert_equal 3, @receipt.items.count, "the other items stay"

    record.reload
    assert_equal 3, record.schema_version
    assert_equal [ "-0.03", "rounding" ], record.document.values_at("adjustment_amount", "adjustment_kind")
    assert_equal [ "Sparkling water", "Sandwich" ], record.document["items"].pluck("name")
    assert_equal before, record.attributes.except("document", "schema_version"), "pre-fill, categories, check and updated_at stay"
    assert record.valid?
    assert_equal other, receipt_ground_truths(:market_dps).reload.attributes, "no other record is touched"
  end

  test "a discount is converted, and a zero line is removed without an adjustment" do
    add_line(name: DISCOUNT, amount: "-5.00")
    add_record(extra: [ item_row(DISCOUNT, "-5.00") ])
    other = receipts(:failed_receipt)
    other.update_columns(status: "extracted")
    other.items.create!(position: 1, name: "Invented bread", amount: BigDecimal("20.00"), discount: 0)
    add_line(other, amount: "0.00")

    assert_equal 2, convert[:converted]
    assert_equal [ BigDecimal("-5.00"), "discount" ], @receipt.reload.values_at(:adjustment_amount, :adjustment_kind)
    assert_equal [ "-5.00", "discount" ], manual.document.values_at("adjustment_amount", "adjustment_kind")
    other.reload
    assert_equal [ BigDecimal("0"), nil ], [ other.adjustment_amount, other.adjustment_kind ]
    assert_equal [ "Invented bread" ], other.items.pluck(:name)
    assert_includes report_text, "receipt #{other.id}: moved receipt copy a zero line removed"
  end

  test "every rule broken by the line in either copy refuses the whole receipt and leaves both copies as they were" do
    cases = {
      "two lines" => -> { add_line; add_line(name: DISCOUNT, amount: "-1.00"); add_record },
      "a rounding beyond 0.10" => -> { add_line(amount: "-0.11"); add_record(extra: [ item_row(ROUNDING, "-0.11") ]) },
      "a discount that is not negative" => -> { add_line(name: DISCOUNT, amount: "1.00"); add_record(extra: [ item_row(DISCOUNT, "1.00") ]) },
      "a null amount in the record" => -> { add_line; add_record(extra: [ item_row(ROUNDING, nil) ]) },
      "a quantity on the line" => -> { add_line(quantity: BigDecimal("1")); add_record },
      "a unit price in the record" => -> { add_line; add_record(extra: [ item_row(ROUNDING, "-0.03", unit_price: "-0.03") ]) },
      "a discount on the line" => -> { add_line; add_record(extra: [ item_row(ROUNDING, "-0.03", discount: "1.00") ]) },
      "an adjustment already there" => -> {
        add_line
        @receipt.update!(adjustment_amount: BigDecimal("-0.02"), adjustment_kind: "rounding")
        add_record
      },
      "no other item left" => -> {
        add_line
        record = add_record
        document = record.document.merge("items" => [ item_row(ROUNDING, "-0.03") ])
        record.update_columns(document:)
      }
    }
    cases.each do |name, arrange|
      ReceiptItem.where(receipt_id: @receipt.id).where.not(position: 1..3).delete_all
      @receipt.ground_truths.delete_all
      @receipt.update_columns(adjustment_amount: 0, adjustment_kind: nil)
      arrange.call
      receipt_before = @receipt.reload.attributes
      items_before = @receipt.items.map(&:attributes)
      record_before = manual.attributes

      report = convert
      assert_equal 1, report[:refused], name
      assert_equal receipt_before, @receipt.reload.attributes, name
      assert_equal items_before, @receipt.items.reload.map(&:attributes), name
      assert_equal record_before, manual.attributes, name
      assert_match(/receipt #{@receipt.id}: refused, /, report_text, name)
    end
  end

  test "a booked receipt keeps its line; its ground truth is still converted" do
    market = receipts(:market_receipt)
    market.ground_truths.manual.delete_all
    line = add_line(market, amount: "-0.04")
    rows = [ item_row("Rye bread", "40.40"), item_row(ROUNDING, "-0.04") ]
    record = market.ground_truths.create!(source: :manual, schema_version: 2, items_known: true, categories_known: true,
      prefilled_by: ReceiptGroundTruth::PREFILLED_BY_HAND,
      document: ReceiptGroundTruth::Document.blank(2).merge("kind" => "fiscal", "items" => rows))
    version = market.reload.lock_version

    report = convert

    assert_equal 1, report[:receipt_skipped]
    assert ReceiptItem.exists?(line.id)
    assert_equal version, market.reload.lock_version
    assert_equal [ BigDecimal("0"), nil ], [ market.adjustment_amount, market.adjustment_kind ]
    assert_equal [ "-0.04", "rounding" ], record.reload.document.values_at("adjustment_amount", "adjustment_kind")
    assert_includes report_text, "the receipt copy was skipped (booked)"
    assert_includes @output.string, "receipt_skipped: #{market.id}"
  end

  test "a receipt with OCR queued keeps its line" do
    add_line
    add_record
    @receipt.update_columns(ocr_requested_at: Time.current)

    assert_equal 1, convert[:receipt_skipped]
    assert_equal 4, @receipt.items.count
    assert_equal 3, manual.schema_version
    assert_includes report_text, "OCR queued or held in a batch"
  end

  test "copies that differ are each converted by their own values, and the difference is noted" do
    add_line(amount: "-0.02")
    add_record(extra: [ item_row(ROUNDING, "-0.03") ])

    convert
    assert_equal BigDecimal("-0.02"), @receipt.reload.adjustment_amount
    assert_equal "-0.03", manual.document["adjustment_amount"]
    assert_includes report_text, "the two copies differ"
  end

  test "a tax-service record with such a line is reported and never changed" do
    record = receipt_ground_truths(:market_dps)
    document = record.document.merge("items" => record.document["items"] + [
      { "name" => ROUNDING, "quantity" => nil, "unit_price" => nil, "amount" => "-0.01", "discount" => "0.00" } ])
    record.update_columns(document:)
    before = record.reload.attributes

    report = convert
    assert_equal 1, report[:tax_record_only]
    assert_equal before, record.reload.attributes
  end

  test "a dry run does everything and keeps nothing; a second run finds nothing left" do
    add_line
    add_record

    report = convert(dry_run: true)
    assert_equal 1, report[:converted]
    assert_equal 4, @receipt.items.count
    assert_equal 2, manual.schema_version
    assert_includes report_text(dry_run: true), "(dry run)"
    assert_includes @output.string, "Dry run: everything was rolled back"

    assert_equal 1, convert[:converted]
    record = manual.attributes
    receipt = @receipt.reload.attributes
    again = convert
    assert_equal 0, again.counts.values.sum
    assert_equal record, manual.attributes
    assert_equal receipt, @receipt.reload.attributes
  end

  test "the console says counts and receipt ids only; the report file is private" do
    add_line
    add_record
    convert

    assert_no_match(/#{ROUNDING}|0\.03|Corner Shop|Sandwich/, @output.string)
    assert_match(/1 converted/, @output.string)
    path = File.join(@root, "reports", "adjustment-conversion-20261129T120000Z.txt")
    assert_equal 0o600, File.stat(path).mode & 0o777
    assert_equal 0o700, File.stat(File.join(@root, "reports")).mode & 0o777
    assert_includes report_text, "receipt #{@receipt.id}: moved receipt copy rounding -0.03; ground truth rounding -0.03"
  end

  test "refuses a report folder inside a git repository or none, before anything is written" do
    add_line
    Dir.mkdir(File.join(@root, ".git"))
    error = assert_raises(Receipts::ConvertAdjustmentLines::Error) { convert(dir: File.join(@root, "nested")) }
    assert_match(/inside a git repository/, error.message)
    assert_raises(Receipts::ConvertAdjustmentLines::Error) { convert(dir: "") }
    assert_not File.exist?(File.join(@root, "nested"))
    assert_equal 4, @receipt.items.count
  end

  test "the rake task needs a folder" do
    Rails.application.load_tasks if Rake::Task.tasks.none? { |task| task.name == "receipts:convert_adjustment_lines" }
    task = Rake::Task["receipts:convert_adjustment_lines"]
    assert_raises(SystemExit) { capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [])) } }
    assert_raises(SystemExit) { capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [ Rails.root.join("tmp").to_s ])) } }

    out, = capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [ File.join(@root, "reports") ])) }
    assert_includes out, "Adjustment line conversion: 0 converted"
  end
end
