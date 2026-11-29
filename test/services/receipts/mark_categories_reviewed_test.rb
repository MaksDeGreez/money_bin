require "test_helper"
require "rake"
require "tmpdir"

# `receipts:mark_categories_reviewed`: every manual record with categories is marked as reviewed, except the
# receipts the file lists (docs/domain.md, "Categories reviewed"). Invented records only.
class Receipts::MarkCategoriesReviewedTest < ActiveSupport::TestCase
  NOW = Time.zone.parse("2026-11-29 10:00:00")
  EARLIER = Time.zone.parse("2026-11-20 09:30:00")

  setup do
    @root = Dir.mktmpdir("categories-reviewed-test")
    # The fixture's manual record has no categories and its receipt no ingest id: not eligible.
    @without = receipt_ground_truths(:corner_manual)
    @market = manual_record(receipts(:market_receipt))
    @failed = manual_record(receipts(:failed_receipt))
    @unnumbered = manual_record(receipts(:new_receipt))
  end

  teardown { FileUtils.remove_entry(@root) if File.directory?(@root) }

  def manual_record(receipt, **attributes)
    document = ReceiptGroundTruth::Document.blank(2).merge("kind" => "fiscal", "total" => "10.00",
      "items" => [ { "name" => "Invented tea", "quantity" => "1.000", "unit_price" => "10.00", "amount" => "10.00",
                     "discount" => "0.00", "category_slug" => "groceries/groceries" } ])
    ReceiptGroundTruth.create!(receipt:, source: :manual, schema_version: 2, items_known: true, categories_known: true,
      prefilled_by: "stub-ocr", categories_prefilled_by: "invented-categoriser", document:, **attributes)
  end

  def list(text)
    File.join(@root, "not_reviewed.txt").tap { |path| File.binwrite(path, text) }
  end

  def run_task(file, dry_run: false)
    @output = StringIO.new
    Receipts::MarkCategoriesReviewed.call(file, dry_run:, output: @output, now: NOW)
  end

  def reviewed_at(record)
    record.reload.categories_reviewed_at
  end

  test "an empty file marks every eligible record with the run's time, and only the flag column" do
    before = [ @market, @failed ].map { |record| record.reload.attributes.except("categories_reviewed_at") }

    report = run_task(list(""))

    assert_equal [ NOW, NOW ], [ reviewed_at(@market), reviewed_at(@failed) ]
    assert_equal before, [ @market, @failed ].map { |record| record.reload.attributes.except("categories_reviewed_at") },
      "updated_at (the export's saved_at), categories_prefilled_by and the rest stay"
    assert_nil reviewed_at(@without), "no categories"
    assert_nil reviewed_at(@unnumbered), "no ingest id: the file could not have listed it"
    assert_equal [ 4, 2, 0, 0, 0, 2 ],
      [ report.total, report.marked, report.skipped, report.left_cleared, report.cleared_now, report.not_eligible ]
    assert_includes @output.string, "4 manual records, 0 receipts listed as not reviewed"
    assert_includes @output.string, "Listed: 0 left without the mark (0 cleared now), 0 not eligible (no categories)"
    assert_includes @output.string, "Not listed: 2 marked, 0 skipped (already marked), 2 not eligible (no categories, or no ingest id)"
  end

  test "a listed record is left without the mark; one that had it is cleared and named" do
    @market.update_columns(categories_reviewed_at: EARLIER)

    report = run_task(list("# not reviewed yet\nrcpt_000041   # changed my mind\n\n  rcpt_000041\n"))

    assert_nil reviewed_at(@market)
    assert_equal NOW, reviewed_at(@failed)
    assert_equal [ 1, 1, 1, 1 ], [ report.listed, report.marked, report.left_cleared, report.cleared_now ]
    assert_includes @output.string, "Cleared now: rcpt_000041"
    assert_no_match(/Invented tea/, @output.string, "never content")
  end

  test "a repeat run marks nothing again: an earlier mark keeps its time" do
    @market.update_columns(categories_reviewed_at: EARLIER)
    run_task(list(""))
    assert_equal [ EARLIER, NOW ], [ reviewed_at(@market), reviewed_at(@failed) ]

    report = Receipts::MarkCategoriesReviewed.call(list(""), output: StringIO.new, now: NOW + 1.day)
    assert_equal [ EARLIER, NOW ], [ reviewed_at(@market), reviewed_at(@failed) ]
    assert_equal [ 0, 2 ], [ report.marked, report.skipped ]
  end

  test "a dry run counts everything, says what it would do and writes nothing" do
    @market.update_columns(categories_reviewed_at: EARLIER)
    report = run_task(list("rcpt_000041\n"), dry_run: true)
    assert_equal [ 1, 1, 1 ], [ report.marked, report.left_cleared, report.cleared_now ]
    assert_equal [ EARLIER, nil ], [ reviewed_at(@market), reviewed_at(@failed) ]
    assert_includes @output.string, "Listed: 1 left without the mark (1 would be cleared)"
    assert_includes @output.string, "Not listed: 1 would be marked"
    assert_includes @output.string, "Would clear: rcpt_000041"
    assert_no_match(/Cleared now/, @output.string)
    assert_match(/\(dry run\).*rolled back, nothing was written/m, @output.string)
  end

  test "a dry run inside a caller's transaction still rolls back" do
    ReceiptGroundTruth.transaction do
      run_task(list(""), dry_run: true)
      assert_nil reviewed_at(@failed), "a joined transaction would have swallowed the rollback"
    end
    assert_nil reviewed_at(@failed)
  end

  test "the report names the records it marks that were saved after the list last changed" do
    path = list("")
    File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, path)
    @market.update_columns(updated_at: 2.hours.ago)

    report = run_task(path, dry_run: true)
    assert_equal [ "rcpt_000042" ], report.saved_after_list_ids
    assert_includes @output.string, "Saved after the list was last changed: 1 (rcpt_000042); marked as reviewed all the same"

    report = run_task(path)
    assert_equal [ NOW, NOW ], [ reviewed_at(@market), reviewed_at(@failed) ], "no cutoff: the owner's rule marks both"
    assert_equal [ "rcpt_000042" ], report.saved_after_list_ids

    File.utime(1.hour.from_now.to_time, 1.hour.from_now.to_time, path)
    @market.update_columns(categories_reviewed_at: nil)
    run_task(path)
    assert_includes @output.string, "Saved after the list was last changed: 0\n"
  end

  test "a listed record without categories stays not eligible" do
    @failed.update!(categories_known: false, categories_prefilled_by: nil,
      document: @failed.document.merge("items" => @failed.items.map { |item| item.merge("category_slug" => nil) }))
    report = run_task(list("rcpt_000042\n"))
    assert_nil reviewed_at(@failed)
    assert_equal [ 1, 0, 1, 3 ], [ report.marked, report.left_cleared, report.listed_not_eligible, report.not_eligible ]
    assert_includes @output.string, "1 receipts listed as not reviewed"
    assert_includes @output.string, "Listed: 0 left without the mark (0 cleared now), 1 not eligible (no categories)"
    assert_includes @output.string, "Not listed: 1 marked, 0 skipped (already marked), 2 not eligible"
  end

  test "the file must exist; an empty path is refused" do
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(File.join(@root, "missing.txt")) }
    assert_match(/does not exist/, error.message)
    assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task("") }
    assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(@root) }
    assert_nil reviewed_at(@market)
  end

  test "a malformed line stops the task before anything is written, naming the line" do
    @market.update_columns(categories_reviewed_at: EARLIER)
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("rcpt_000042\nrcpt_41\n")) }
    assert_match(/line\(s\) 2; nothing was written/, error.message)
    assert_equal [ EARLIER, nil ], [ reviewed_at(@market), reviewed_at(@failed) ]
  end

  test "an id without a manual record stops the task before anything is written" do
    @market.update_columns(categories_reviewed_at: EARLIER)
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("rcpt_000042\nrcpt_000999\n")) }
    assert_match(/No manual ground-truth record for rcpt_000999; nothing was written/, error.message)
    assert_equal [ EARLIER, nil ], [ reviewed_at(@market), reviewed_at(@failed) ]

    @market.destroy!
    assert receipts(:market_receipt).ground_truths.dps_xml.exists?
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("rcpt_000041\n")) }
    assert_match(/No manual ground-truth record for rcpt_000041/, error.message, "a tax-service record is not a manual one")
    assert_nil reviewed_at(@failed)
  end

  test "a file that is not UTF-8 text is refused" do
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("rcpt_000041\n\xFF\xFE\n".b)) }
    assert_match(/not UTF-8/, error.message)
  end

  test "a NUL byte anywhere makes the file malformed: a NUL-only file is not an empty list" do
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("\0\0\0")) }
    assert_match(/NUL byte; nothing was written/, error.message)
    assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("rcpt_000041\0\n")) }
    assert_nil reviewed_at(@failed)
  end

  test "a byte-order mark and Windows line endings are fine" do
    report = run_task(list("\xEF\xBB\xBFrcpt_000041\r\n# a comment\r\nrcpt_000042\r\n".b))
    assert_equal 2, report.listed
    assert_equal [ nil, nil ], [ reviewed_at(@market), reviewed_at(@failed) ]
  end

  test "many malformed lines: the first ten are named, the rest counted" do
    error = assert_raises(Receipts::MarkCategoriesReviewed::Error) { run_task(list("bad\n" * 14)) }
    assert_includes error.message, "on lines 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 and 4 more; nothing was written"
  end

  test "the rake task reports through the service and aborts on a refused file" do
    Rails.application.load_tasks if Rake::Task.tasks.none? { |task| task.name == "receipts:mark_categories_reviewed" }
    task = Rake::Task["receipts:mark_categories_reviewed"]

    assert_raises(SystemExit) { capture_io { task.execute(Rake::TaskArguments.new([ :file ], [ File.join(@root, "missing.txt") ])) } }
    assert_nil reviewed_at(@market)

    out, = capture_io { task.execute(Rake::TaskArguments.new([ :file ], [ list("") ])) }
    assert_match(/2 marked/, out)
    assert reviewed_at(@market)
  end
end
