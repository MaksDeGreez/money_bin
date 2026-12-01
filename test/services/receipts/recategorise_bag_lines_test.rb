require "test_helper"
require "rake"
require "tmpdir"

class Receipts::RecategoriseBagLinesTest < ActiveSupport::TestCase
  TARGET = "household-shopping/household-supplies".freeze
  GROCERIES = "groceries/groceries".freeze
  BAG = "Пакет майка".freeze
  NOW = Time.utc(2026, 12, 1, 12, 0, 0)

  setup do
    @root = Dir.mktmpdir("bag-lines-test")
    @receipt = receipts(:corner_receipt)
    @receipt.ground_truths.delete_all
  end
  teardown { FileUtils.remove_entry(@root) if File.directory?(@root) }

  def run_task(dry_run: false, dir: File.join(@root, "reports"))
    @output = StringIO.new
    Receipts::RecategoriseBagLines.call(dir, dry_run:, output: @output, now: NOW).tap { |report| @path = report.path }
  end

  def report_text
    File.read(@path)
  end

  def add_item(receipt = @receipt, name: BAG, amount: "3.00", category: categories(:groceries), **attributes)
    position = receipt.items.maximum(:position).to_i + 1
    receipt.items.create!(position:, name:, amount: BigDecimal(amount), discount: 0, category:, **attributes)
  end

  def item_row(name, amount, category: GROCERIES)
    { "name" => name, "quantity" => nil, "unit_price" => nil, "amount" => amount, "discount" => "0.00", "category_slug" => category }
  end

  # A version 2 manual record with categories: two invented items plus `extra` rows.
  def add_record(extra: [ item_row(BAG, "3.00") ], receipt: @receipt, version: 2)
    rows = [ item_row("Sparkling water", "60.00"), item_row("Sandwich", "95.00", category: "eating-out/takeaway-fast-food") ]
    doc = ReceiptGroundTruth::Document.blank(version).merge("kind" => "fiscal", "merchant" => "Corner Shop", "total" => "158.00",
      "currency" => "UAH", "items" => rows + extra)
    receipt.ground_truths.create!(source: :manual, schema_version: version, items_known: true, categories_known: true,
      prefilled_by: "stub-ocr", prefilled_model_version: "0.1.0", prefilled_prompt_version: "p1",
      categories_prefilled_by: "invented-categoriser", categories_reviewed_at: Time.utc(2026, 11, 20, 7, 30),
      document: doc, created_at: 3.days.ago, updated_at: 2.days.ago)
  end

  def manual(receipt = @receipt)
    ReceiptGroundTruth.manual.find_by(receipt_id: receipt.id)
  end

  test "the name rule: the first word begins with пакет, on its letters, in any case, look-alike letters folded" do
    bag = ->(name) { Receipts::RecategoriseBagLines.bag_line?(name) }
    [ "Пакет", "пакети", "ПАКЕТ майка", "Пакет-майка", "Пакетмайка", "  пакет 30x40", "Пакет,", "ПAKET майка" ].each do |name|
      assert bag.(name), name
    end
    assert bag.("ПAKET майка"), "Latin A, K, E and T read as the Cyrillic letters"
    [ "Пластівці вівсяні пакет", "Чай 20 пакетиків", "Майка", "Пак", "", nil ].each do |name|
      assert_not bag.(name), name.inspect
    end
    assert Receipts::RecategoriseBagLines.near_miss?("Пластівці вівсяні пакет")
    assert Receipts::RecategoriseBagLines.near_miss?("Чай 20 пакетиків")
    assert_not Receipts::RecategoriseBagLines.near_miss?("Пакет майка"), "a bag line is not a near miss"
    assert_not Receipts::RecategoriseBagLines.near_miss?("Rye bread")
  end

  test "corrects both copies, only the bag lines' category, keeping the record's other columns and the review mark" do
    item = add_item
    record = add_record
    other_items = @receipt.items.where.not(id: item.id).map(&:attributes)
    item_before = item.attributes
    record_before = record.reload.attributes
    other_record = receipt_ground_truths(:market_dps).attributes
    version = @receipt.reload.lock_version
    receipt_before = @receipt.attributes

    report = run_task

    assert_equal [ 1, 1, 2 ], [ report[:records], report[:copies], report.changed ]
    assert_equal({ GROCERIES => 2 }, report.changed_from)

    item.reload
    assert_equal categories(:household_supplies), item.category
    assert_equal item_before.except("category_id", "updated_at"), item.attributes.except("category_id", "updated_at"),
      "the suggestion, its confidence and source, and accepted_by_user stay"
    assert_equal other_items, @receipt.items.where.not(id: item.id).map(&:attributes)

    @receipt.reload
    assert_equal version + 1, @receipt.lock_version, "an open review form goes stale"
    assert_equal receipt_before.except("lock_version", "updated_at"), @receipt.attributes.except("lock_version", "updated_at")

    record.reload
    assert_equal record_before.except("document"), record.attributes.except("document"),
      "schema version, pre-fill, review mark, check and updated_at stay"
    assert_equal record_before["document"]["items"][0, 2], record.document["items"][0, 2]
    assert_equal item_row(BAG, "3.00", category: TARGET), record.document["items"][2]
    assert_equal record_before["document"].except("items"), record.document.except("items")
    assert_equal 2, record.schema_version
    assert record.categories_reviewed?
    assert record.valid?
    assert_equal other_record, receipt_ground_truths(:market_dps).reload.attributes, "a tax-service record is never touched"
  end

  test "a version 3 record stays version 3, and a record without categories is left as it is" do
    add_record(version: 3)
    assert_equal 1, run_task[:records]
    assert_equal [ 3, TARGET ], [ manual.schema_version, manual.document["items"][2]["category_slug"] ]

    other = receipts(:failed_receipt)
    rows = [ item_row(BAG, "2.00", category: nil) ]
    record = other.ground_truths.create!(source: :manual, schema_version: 2, items_known: true, categories_known: false,
      prefilled_by: ReceiptGroundTruth::PREFILLED_BY_HAND, document: ReceiptGroundTruth::Document.blank(2).merge("items" => rows))
    before = record.reload.attributes

    report = run_task
    assert_equal [ 0, 1 ], [ report[:records], report[:uncategorised] ]
    assert_equal before, record.reload.attributes
  end

  test "a line already under Household supplies is already right, and a second run changes nothing" do
    add_item(category: categories(:household_supplies))
    add_record(extra: [ item_row(BAG, "3.00", category: TARGET), item_row("Пакет", "2.00") ])

    first = run_task
    assert_equal [ 3, 2, 1 ], [ first[:record_lines] + first[:receipt_lines], first[:right], first.changed ]

    record = manual.attributes
    receipt = @receipt.reload.attributes
    items = @receipt.items.map(&:attributes)
    again = run_task
    assert_equal [ 0, 3, 0, 0 ], [ again.changed, again[:right], again[:records], again[:copies] ]
    assert_includes @output.string, "Done: nothing needed changing."
    assert_equal record, manual.attributes
    assert_equal receipt, @receipt.reload.attributes
    assert_equal items, @receipt.items.reload.map(&:attributes)
  end

  test "a line without a category is left as it is" do
    item = add_item(category: nil)
    report = run_task
    assert_equal [ 1, 0 ], [ report[:uncategorised], report.changed ]
    assert_nil item.reload.category_id
  end

  test "a booked, not extracted or OCR-busy receipt keeps its own copy; its ground truth is corrected" do
    {
      "booked" => { status: "reviewed" },
      "not extracted" => { status: "failed" },
      "OCR queued or held in a batch" => { ocr_requested_at: Time.current }
    }.each do |reason, state|
      ReceiptItem.where(receipt_id: @receipt.id).where.not(position: 1..3).delete_all
      @receipt.ground_truths.delete_all
      @receipt.update_columns(status: "extracted", ocr_requested_at: nil)
      item = add_item
      add_record
      @receipt.update_columns(state)
      version = @receipt.reload.lock_version

      report = run_task
      assert_equal [ 1, 0, 1 ], [ report[:records], report[:copies], report[:left] ], reason
      assert_equal [ @receipt.id ], report.skipped[reason], reason
      assert_equal categories(:groceries), item.reload.category, reason
      assert_equal version, @receipt.reload.lock_version, reason
      assert_equal TARGET, manual.document["items"][2]["category_slug"], reason
      assert_includes report_text, "receipt copy skipped (#{reason})"
      assert_includes @output.string, "#{reason} 1 (#{@receipt.id})"
    end
  end

  test "an extracted receipt without a manual record gets its own copy corrected, and the summary counts it" do
    item = add_item
    version = @receipt.reload.lock_version

    report = run_task
    assert_equal [ 0, 1, 1 ], [ report[:records], report[:copies], report.changed ]
    assert_equal [ @receipt.id ], report.ids[:without_record]
    assert_equal categories(:household_supplies), item.reload.category
    assert_equal version + 1, @receipt.reload.lock_version
    summary = "1 receipt copies changed (#{@receipt.id}), of which 1 receipt(s) without a manual record (#{@receipt.id})"
    assert_includes @output.string, summary
    assert_includes report_text, summary
    assert_includes report_text, "receipt #{@receipt.id}: receipt copy (the receipt has no manual record): "
  end

  test "a receipt that would not be valid keeps its own copy exactly as it was; its ground truth is corrected" do
    item = add_item
    add_record
    receipt_before = @receipt.reload.attributes
    items_before = @receipt.items.map(&:attributes)
    target_id = @receipt.id
    original_lock = Receipt.method(:lock)
    invalid_lock = lambda do |*args|
      original_lock.call(*args).tap do |relation|
        relation.define_singleton_method(:find) do |id|
          super(id).tap do |receipt|
            next unless receipt.id == target_id

            receipt.define_singleton_method(:valid?) do |*|
              errors.add(:base, "invented failure")
              false
            end
          end
        end
      end
    end

    report = with_singleton_method(Receipt, :lock, invalid_lock) { run_task }
    assert_equal [ 1, 0, 1 ], [ report[:records], report[:copies], report[:left] ]
    assert_equal [ @receipt.id ], report.skipped["not valid"]
    assert_equal receipt_before, @receipt.reload.attributes
    assert_equal items_before, @receipt.items.reload.map(&:attributes)
    assert_equal categories(:groceries), item.reload.category
    assert_equal TARGET, manual.document["items"][2]["category_slug"]
    assert_includes report_text, "receipt copy skipped (not valid)"
    assert_includes @output.string, "not valid 1 (#{@receipt.id})"
  end

  test "a booked receipt's items are found and kept even when it has no ground truth" do
    market = receipts(:market_receipt)
    item = add_item(market)
    report = run_task
    assert_equal [ market.id ], report.skipped["booked"]
    assert_equal categories(:groceries), item.reload.category
  end

  test "a dry run does everything and keeps nothing" do
    item = add_item
    add_record
    record = manual.attributes
    receipt = @receipt.reload.attributes

    report = run_task(dry_run: true)
    assert_equal 2, report.changed
    assert @path.end_with?("-dry-run.txt")
    assert_includes report_text, "(dry run)"
    assert_includes @output.string, "Dry run: everything was rolled back"
    assert_equal record, manual.attributes
    assert_equal receipt, @receipt.reload.attributes
    assert_equal categories(:groceries), item.reload.category
  end

  test "a missing target category stops everything before anything is written" do
    add_item
    add_record
    Category.where(slug: TARGET).update_all(slug: "household-shopping/something-else")

    error = assert_raises(Receipts::RecategoriseBagLines::Error) { run_task }
    assert_match(/does not exist/, error.message)
    assert_not File.exist?(File.join(@root, "reports"))
    assert_equal GROCERIES, manual.document["items"][2]["category_slug"]
  end

  test "near misses are listed in the report and never changed" do
    near = add_item(name: "Пластівці вівсяні пакет")
    add_record(extra: [ item_row("Чай 20 пакетиків", "40.00") ])
    record = manual.attributes

    report = run_task
    assert_equal [ @receipt.id ], report.near_misses.keys
    assert_equal 0, report.changed
    assert_includes report_text, "an item of the receipt is named \"Пластівці вівсяні пакет\""
    assert_includes report_text, "an item of its manual record is named \"Чай 20 пакетиків\""
    assert_includes @output.string, "Near misses (the bag word later in the name, never changed): 1 (#{@receipt.id})"
    assert_equal categories(:groceries), near.reload.category
    assert_equal record, manual.attributes
  end

  test "a record that would not be valid refuses the receipt and leaves both copies as they were" do
    item = add_item
    record = add_record
    document = record.document.merge("items" => record.document["items"] + [ item_row("Invented tea", nil).merge("amount" => 10.0) ])
    record.update_columns(document:)
    record_before = record.reload.attributes
    receipt_before = @receipt.reload.attributes

    report = run_task
    assert_equal [ @receipt.id ], report.ids[:refused]
    assert_equal record_before, record.reload.attributes
    assert_equal receipt_before, @receipt.reload.attributes
    assert_equal categories(:groceries), item.reload.category
  end

  test "the console holds counts, slugs and receipt ids only; the report file is private and lists the changes" do
    add_item
    add_record
    run_task

    assert_no_match(/Пакет|майка|Corner Shop|Sandwich|3\.00/i, @output.string)
    assert_includes @output.string, "2 changed"
    assert_includes @output.string, "Changed by the old category: #{GROCERIES} 2"
    assert_match(/bag-lines-20261201T120000Z-[0-9a-f]{6}\.txt\z/, @path)
    assert_equal 0o600, File.stat(@path).mode & 0o777
    assert_equal 0o700, File.stat(File.join(@root, "reports")).mode & 0o777
    assert_includes report_text, "receipt #{@receipt.id}: ground truth: \"#{BAG}\" #{GROCERIES} -> #{TARGET}; " \
      "receipt copy: \"#{BAG}\" #{GROCERIES} -> #{TARGET}"
    assert_includes report_text, "receipt #{@receipt.id}: done"
  end

  test "refuses a report folder inside a git repository, before anything is written" do
    add_item
    Dir.mkdir(File.join(@root, ".git"))
    error = assert_raises(Receipts::RecategoriseBagLines::Error) { run_task(dir: File.join(@root, "nested")) }
    assert_match(/inside a git repository/, error.message)
    assert_not File.exist?(File.join(@root, "nested"))
    assert_equal categories(:groceries), @receipt.items.last.category
  end

  test "an error on one receipt is reported as failed and the task exits with status 1" do
    add_item
    with_singleton_method(Receipt, :lock, ->(*) { raise IOError, "a disk went away" }) do
      report = run_task
      assert_equal [ @receipt.id ], report.ids[:failed]
      assert_includes report_text, "receipt #{@receipt.id}: failed, IOError"

      Rails.application.load_tasks if Rake::Task.tasks.none? { |task| task.name == "receipts:recategorise_bag_lines" }
      task = Rake::Task["receipts:recategorise_bag_lines"]
      exit = assert_raises(SystemExit) do
        capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [ File.join(@root, "reports") ])) }
      end
      assert_equal 1, exit.status
    end
  end

  test "the rake task needs a folder outside git and prints no item name" do
    add_item
    add_record
    Rails.application.load_tasks if Rake::Task.tasks.none? { |task| task.name == "receipts:recategorise_bag_lines" }
    task = Rake::Task["receipts:recategorise_bag_lines"]
    assert_raises(SystemExit) { capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [])) } }
    assert_raises(SystemExit) { capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [ Rails.root.join("tmp").to_s ])) } }

    out, = capture_io { task.execute(Rake::TaskArguments.new([ :report_dir ], [ File.join(@root, "reports") ])) }
    assert_includes out, "Bag line recategorisation, target #{TARGET}: 1 receipts examined, 2 bag lines found"
    assert_no_match(/Пакет|майка|Corner Shop/i, out)
    assert_equal TARGET, manual.document["items"][2]["category_slug"]
  end
end
