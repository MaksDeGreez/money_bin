module Receipts
  # Marks the categories of the manual ground-truth records as reviewed by a person, except the receipts a
  # file lists (docs/domain.md, "Categories reviewed"). `bin/rails "receipts:mark_categories_reviewed[FILE]"`
  # calls it:
  #
  #   report = Receipts::MarkCategoriesReviewed.call("/path/to/categories_not_reviewed.txt", dry_run: false)
  #
  # FILE lists the receipts whose categories were NOT reviewed, by ingest id (`rcpt_000123`), one per line;
  # `#` starts a comment, blank lines are ignored, an id may appear twice. It must exist: an empty file means
  # every record was reviewed. It is read as UTF-8 (a byte-order mark and Windows line endings are fine). A
  # malformed line, a NUL byte, or an id without a `manual` record stops the task before anything is written.
  #
  # Then, in one database transaction with every manual record locked, each manual record is:
  # - not eligible when it has no categories (`categories_known` false) or its receipt has no ingest id (it
  #   cannot be listed, so the file cannot exclude it): never marked, left as it is;
  # - left cleared when listed: it has no mark afterwards (a mark it had is cleared now and counted);
  # - skipped when it already has the mark: its time stays;
  # - marked otherwise, with this run's time (one time for every record of the run).
  # There is no cutoff: a run marks whatever is unlisted at that moment, so a record labelled or saved again
  # after the review has to be listed if its categories were not reviewed. The report names the records it
  # marks that were saved after the file was last modified, so they can be checked.
  # Only `categories_reviewed_at` is written (`update_all`), so `updated_at`, which the export gives as
  # `saved_at`, stays; `categories_prefilled_by` and everything else are never touched. A dry run does
  # everything and rolls it back. The output is counts and ingest ids, never content; the SQL log is silenced
  # while it runs.
  class MarkCategoriesReviewed
    class Error < StandardError; end

    COMMENT = /#.*/
    # Line numbers named when a file has malformed lines; the rest are counted.
    BAD_LINES_SHOWN = 10

    Report = Struct.new(:dry_run, :total, :listed, :marked, :skipped, :left_cleared, :cleared_now, :not_eligible,
      :listed_not_eligible, :cleared_ids, :saved_after_list_ids, keyword_init: true) do
      def to_s
        [
          "Categories reviewed#{' (dry run)' if dry_run}: #{total} manual records, #{listed} receipts listed as not reviewed",
          "Listed: #{left_cleared} left without the mark (#{cleared_now} #{dry_run ? 'would be cleared' : 'cleared now'}), " \
            "#{listed_not_eligible} not eligible (no categories)",
          "Not listed: #{marked} #{dry_run ? 'would be marked' : 'marked'}, #{skipped} skipped (already marked), " \
            "#{not_eligible - listed_not_eligible} not eligible (no categories, or no ingest id)",
          *("#{dry_run ? 'Would clear' : 'Cleared now'}: #{cleared_ids.join(', ')}" if cleared_ids.any?),
          "Saved after the list was last changed: #{saved_after_list_ids.size}" \
            "#{" (#{saved_after_list_ids.join(', ')})" if saved_after_list_ids.any?}" \
            "#{'; marked as reviewed all the same: list them if they were not reviewed' if saved_after_list_ids.any?}",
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
      listed, list_changed_at = read_list
      report = nil
      quietly do
        # A savepoint of its own: inside a caller's transaction a dry run's rollback must still roll back.
        ReceiptGroundTruth.transaction(requires_new: true) do
          report = mark(listed, list_changed_at)
          raise ActiveRecord::Rollback if @dry_run
        end
      end
      @output.puts report
      report
    end

    private
      # The ingest ids the file lists, as a Set, and when the file was last modified. Read as UTF-8, a
      # byte-order mark tolerated; Windows line endings are fine. A NUL byte anywhere makes the file malformed
      # (stripping it away could turn a broken file into an empty list, which marks everything).
      def read_list
        raise Error, "Usage: a file listing the receipts whose categories were not reviewed is needed" if @file.blank?
        raise Error, "The file of receipts not reviewed does not exist or is not a file." unless File.file?(@file)

        content = File.read(@file, mode: "r:bom|utf-8")
        raise Error, "The file of receipts not reviewed is not UTF-8 text; nothing was written." unless content.valid_encoding?
        raise Error, "The file of receipts not reviewed contains a NUL byte; nothing was written." if content.include?("\0")

        ids = Set.new
        bad = []
        content.each_line.with_index(1) do |line, number|
          id = line.chomp.sub(COMMENT, "").strip
          next if id.empty?

          Receipt::INGEST_ID_FORMAT.match?(id) ? ids << id : bad << number
        end
        raise Error, "Not an ingest id (rcpt_ and at least six digits) on #{lines_text(bad)}; nothing was written." if bad.any?

        [ ids, File.mtime(@file) ]
      rescue Errno::EACCES, Errno::EISDIR
        raise Error, "The file of receipts not reviewed cannot be read."
      end

      def lines_text(numbers)
        shown = numbers.first(BAD_LINES_SHOWN).join(", ")
        rest = numbers.size - BAD_LINES_SHOWN
        rest.positive? ? "lines #{shown} and #{rest} more" : "line(s) #{shown}"
      end

      def mark(listed, list_changed_at)
        records = ReceiptGroundTruth.manual.lock.order(:id).to_a
        ingest_ids = Receipt.where(id: records.map(&:receipt_id)).pluck(:id, :ingest_id).to_h
        unknown = listed - records.filter_map { |record| ingest_ids[record.receipt_id] }
        if unknown.any?
          raise Error, "No manual ground-truth record for #{unknown.sort.join(', ')}; nothing was written."
        end

        groups = records.group_by do |record|
          ingest_id = ingest_ids[record.receipt_id]
          if ingest_id.nil? || !record.categories_known? then listed.include?(ingest_id) ? :listed_not_eligible : :not_eligible
          elsif listed.include?(ingest_id) then :listed
          elsif record.categories_reviewed? then :skipped
          else :to_mark
          end
        end
        groups.default = []

        cleared = groups[:listed].select(&:categories_reviewed?)
        ReceiptGroundTruth.where(id: cleared.map(&:id)).update_all(categories_reviewed_at: nil) if cleared.any?
        ReceiptGroundTruth.where(id: groups[:to_mark].map(&:id)).update_all(categories_reviewed_at: @now) if groups[:to_mark].any?

        ids = ->(list) { list.map { |record| ingest_ids[record.receipt_id] }.sort }
        Report.new(dry_run: @dry_run, total: records.size, listed: listed.size, marked: groups[:to_mark].size,
          skipped: groups[:skipped].size, left_cleared: groups[:listed].size, cleared_now: cleared.size,
          not_eligible: groups[:not_eligible].size + groups[:listed_not_eligible].size,
          listed_not_eligible: groups[:listed_not_eligible].size, cleared_ids: ids.(cleared),
          saved_after_list_ids: ids.(groups[:to_mark].select { |record| record.updated_at > list_changed_at }))
      end

      def quietly(&block)
        logger = ActiveRecord::Base.logger
        logger ? logger.silence(Logger::WARN, &block) : yield
      end
  end
end
