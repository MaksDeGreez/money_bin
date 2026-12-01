# Loads the receipt set made by the receipt ingest tool from the folder DIR (docs/domain.md, "Receipt load").
# The work is done by ReceiptLoad::Runner; this task only reads the arguments and sets the exit status:
# 1 when the verification fails or a receipt could not be written.
namespace :receipts do
  desc "Load the receipts of a receipt ingest folder DIR (DRY_RUN=1 does everything, prints the counts, then rolls back)"
  task :load, [ :dir ] => :environment do |_task, args|
    abort "Usage: bin/rails \"receipts:load[DIR]\" (DRY_RUN=1 for a dry run)" if args[:dir].blank?

    report = ReceiptLoad::Runner.call(args[:dir], dry_run: ENV["DRY_RUN"] == "1")
    exit 1 if report.failed?
  rescue ReceiptLoad::Error => error
    abort error.message
  end
end

# Imports item-level ground truth from receipt files a person saved by hand from the tax service's receipt
# page (docs/domain.md, "Receipt ground truth"). Reads local files only; never fetches anything. The work is
# done by GroundTruthImport::Runner; exit status 1 when a file could not be written.
namespace :receipts do
  desc "Import receipt ground truth from the saved receipt files rcpt_NNNNNN.xml in DIR (DRY_RUN=1 rolls back)"
  task :import_ground_truth_xml, [ :dir ] => :environment do |_task, args|
    abort "Usage: bin/rails \"receipts:import_ground_truth_xml[DIR]\" (DRY_RUN=1 for a dry run)" if args[:dir].blank?

    report = GroundTruthImport::Runner.call(args[:dir], dry_run: ENV["DRY_RUN"] == "1")
    exit 1 if report.failed?
  rescue GroundTruthImport::Error => error
    abort error.message
  end

  desc "Write the receipt ground-truth records to OUT_DIR/ground_truth.jsonl for the OCR evaluation (outside git)"
  task :export_ground_truth, [ :out_dir ] => :environment do |_task, args|
    abort "Usage: bin/rails \"receipts:export_ground_truth[OUT_DIR]\"" if args[:out_dir].blank?

    GroundTruthExport.call(args[:out_dir])
  rescue GroundTruthExport::Error => error
    abort error.message
  end
end

# Marks the categories of the manual ground-truth records as reviewed, except the receipts FILE lists
# (docs/domain.md, "Categories reviewed"). A run marks whatever is unlisted at that moment: a record saved or
# labelled after the review must be listed if its categories were not reviewed (the report names the marked
# records saved after FILE last changed). The work is done by Receipts::MarkCategoriesReviewed.
namespace :receipts do
  desc "Mark manual ground-truth categories as reviewed, except the ingest ids listed in FILE (DRY_RUN=1 rolls back). " \
    "It marks whatever is unlisted now: list a record saved or labelled after the review whose categories were not reviewed"
  task :mark_categories_reviewed, [ :file ] => :environment do |_task, args|
    file = args[:file].presence || File.expand_path("~/Documents/money_bin_data/eval/categories_not_reviewed.txt")
    Receipts::MarkCategoriesReviewed.call(file, dry_run: ENV["DRY_RUN"] == "1")
  rescue Receipts::MarkCategoriesReviewed::Error => error
    abort error.message
  end
end

# Turns rounding and discount lines ("Округлення", "Знижка") typed as items into the receipt's adjustment, in the
# receipts and their manual ground truth (docs/domain.md, "Converting adjustment lines"). The work is done by
# Receipts::ConvertAdjustmentLines; REPORT_DIR (outside git) gets the report file. Exit status 1 when a receipt
# failed.
namespace :receipts do
  desc "Convert rounding and discount item lines into receipt adjustments; report in REPORT_DIR (DRY_RUN=1 rolls back)"
  task :convert_adjustment_lines, [ :report_dir ] => :environment do |_task, args|
    abort "Usage: bin/rails \"receipts:convert_adjustment_lines[REPORT_DIR]\" (DRY_RUN=1 for a dry run)" if args[:report_dir].blank?

    report = Receipts::ConvertAdjustmentLines.call(args[:report_dir], dry_run: ENV["DRY_RUN"] == "1")
    exit 1 if report.failed?
  rescue Receipts::ConvertAdjustmentLines::Error => error
    abort error.message
  end
end

# Puts shop and packing bag lines (an item whose first word begins with "пакет") under Household supplies, in the
# manual ground truth and in the receipts' own items, keeping each record's "categories reviewed" mark
# (docs/domain.md, "Recategorising bag lines"). The work is done by Receipts::RecategoriseBagLines; REPORT_DIR
# (outside git) gets the report file. Exit status 1 when a receipt failed.
namespace :receipts do
  desc "Move bag item lines to Household supplies in the manual ground truth and the receipts; report in REPORT_DIR (DRY_RUN=1 rolls back)"
  task :recategorise_bag_lines, [ :report_dir ] => :environment do |_task, args|
    abort "Usage: bin/rails \"receipts:recategorise_bag_lines[REPORT_DIR]\" (DRY_RUN=1 for a dry run)" if args[:report_dir].blank?

    report = Receipts::RecategoriseBagLines.call(args[:report_dir], dry_run: ENV["DRY_RUN"] == "1")
    exit 1 if report.failed?
  rescue Receipts::RecategoriseBagLines::Error => error
    abort error.message
  end
end
