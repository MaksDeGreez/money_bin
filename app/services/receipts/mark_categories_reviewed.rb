module Receipts
  # Marks the categories of the manual ground-truth records as reviewed by a person, except the receipts a
  # file lists (docs/domain.md, "Categories reviewed"). `bin/rails "receipts:mark_categories_reviewed[FILE]"`
  # calls it:
  #
  #   report = Receipts::MarkCategoriesReviewed.call("/path/to/categories_not_reviewed.txt", dry_run: false)
  #
  # FILE lists the receipts whose categories were NOT reviewed, by ingest id (`rcpt_000123`), one per line;
  # `#` starts a comment, blank lines are ignored, an id may appear twice. It must exist: an empty file means
  # every record was reviewed. A malformed line, or an id without a `manual` record, stops the task before
  # anything is written.
  #
  # Then, in one database transaction with every manual record locked, each manual record is:
  # - not eligible when it has no categories (`categories_known` false) or its receipt has no ingest id (it
  #   cannot be listed, so the file cannot exclude it): never marked, left as it is;
  # - left cleared when listed: it has no mark afterwards (a mark it had is cleared now and counted);
  # - skipped when it already has the mark: its time stays;
  # - marked otherwise, with this run's time (one time for every record of the run).
  # Only `categories_reviewed_at` is written (`update_all`), so `updated_at`, which the export gives as
  # `saved_at`, stays; `categories_prefilled_by` and everything else are never touched. A dry run does
  # everything and rolls it back. The output is counts and ingest ids, never content; the SQL log is silenced
  # while it runs.
  class MarkCategoriesReviewed
    class Error < StandardError; end

    COMMENT = /#.*\z/

    Report = Struct.new(:dry_run, :listed, :marked, :skipped, :left_cleared, :cleared_now, :not_eligible, :cleared_ids,
      keyword_init: true) do
      def to_s
        [
          "Categories reviewed#{' (dry run)' if dry_run}: #{listed} receipts listed as not reviewed",
          "Manual records: #{marked} marked, #{skipped} skipped (already marked), #{left_cleared} left without the mark " \
            "(listed; #{cleared_now} cleared now), #{not_eligible} not eligible (no categories, or no ingest id)",
          *("Cleared now: #{cleared_ids.join(', ')}" if cleared_ids.any?),
          dry_run ? "Dry run: everything was rolled back, nothing was written." : "Done."
        ].join("\n")
      end
    end

    def self.call(file, dry_run: false, output: $stdout, now: Time.current)
      new(file, dry_run:, output:, now:).call
    end

    def initialize(file, dry_run: false, output: $stdout, now: Time.current)
      @file = file.to_s
      @dry_run = dry_run
      @output = output
      @now = now
    end

    def call
      listed = read_list
      report = nil
      quietly do
        ReceiptGroundTruth.transaction do
          report = mark(listed)
          raise ActiveRecord::Rollback if @dry_run
        end
      end
      @output.puts report
      report
    end

    private
      # The ingest ids the file lists, as a Set.
      def read_list
        raise Error, "Usage: a file listing the receipts whose categories were not reviewed is needed" if @file.blank?
        raise Error, "The file of receipts not reviewed does not exist or is not a file." unless File.file?(@file)

        ids = Set.new
        bad = []
        File.foreach(@file, chomp: true).with_index(1) do |line, number|
          id = line.sub(COMMENT, "").strip
          next if id.empty?

          Receipt::INGEST_ID_FORMAT.match?(id) ? ids << id : bad << number
        end
        raise Error, "Not an ingest id (rcpt_ and at least six digits) on line(s) #{bad.join(', ')}; nothing was written." if bad.any?

        ids
      rescue Errno::EACCES, Errno::EISDIR
        raise Error, "The file of receipts not reviewed cannot be read."
      rescue ArgumentError
        raise Error, "The file of receipts not reviewed is not UTF-8 text."
      end

      def mark(listed)
        records = ReceiptGroundTruth.manual.lock.order(:id).to_a
        ingest_ids = Receipt.where(id: records.map(&:receipt_id)).pluck(:id, :ingest_id).to_h
        unknown = listed - records.filter_map { |record| ingest_ids[record.receipt_id] }
        if unknown.any?
          raise Error, "No manual ground-truth record for #{unknown.sort.join(', ')}; nothing was written."
        end

        groups = records.group_by do |record|
          ingest_id = ingest_ids[record.receipt_id]
          if ingest_id.nil? || !record.categories_known? then :not_eligible
          elsif listed.include?(ingest_id) then :listed
          elsif record.categories_reviewed? then :skipped
          else :to_mark
          end
        end
        groups.default = []

        cleared = groups[:listed].select(&:categories_reviewed?)
        ReceiptGroundTruth.where(id: cleared.map(&:id)).update_all(categories_reviewed_at: nil) if cleared.any?
        ReceiptGroundTruth.where(id: groups[:to_mark].map(&:id)).update_all(categories_reviewed_at: @now) if groups[:to_mark].any?

        Report.new(dry_run: @dry_run, listed: listed.size, marked: groups[:to_mark].size, skipped: groups[:skipped].size,
          left_cleared: groups[:listed].size, cleared_now: cleared.size, not_eligible: groups[:not_eligible].size,
          cleared_ids: cleared.map { |record| ingest_ids[record.receipt_id] }.sort)
      end

      def quietly(&block)
        logger = ActiveRecord::Base.logger
        logger ? logger.silence(Logger::WARN, &block) : yield
      end
  end
end
