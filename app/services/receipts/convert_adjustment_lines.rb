module Receipts
  # Turns a receipt's rounding or discount typed as an item line into the receipt's adjustment (docs/domain.md,
  # "Converting adjustment lines"; docs/decisions/0020-receipt-adjustment.md). Before the adjustment existed, a
  # rounding or a discount of the whole receipt could only be entered as an item named "Округлення" (rounding) or
  # "Знижка" (discount), in the receipt's items and in its manual ground truth.
  #
  #   report = Receipts::ConvertAdjustmentLines.call("/path/outside/git", dry_run: false, output: $stdout)
  #
  # For every receipt with an item named exactly one of NAMES in its items or in a ground-truth record, one
  # database transaction (a savepoint inside the dry run's), taking the locks in the review form's order (the
  # receipt row, then its manual record) and reading both again under them:
  # - The receipt copy: the line is deleted and the receipt gets the amount and kind through the model, so its
  #   `lock_version` moves and an open review form goes stale instead of writing the line back.
  # - The ground-truth copy (the `manual` record): the line is removed from the document, the two adjustment keys
  #   set, and the record stored as schema version 3 once the new document is valid. Only `document` and
  #   `schema_version` are written: what pre-filled it, its categories, its check and `updated_at` stay as they
  #   are. This is the one change to a manual record that is not a person saving it again.
  # - A line whose amount is exactly zero is removed and sets no adjustment.
  # - The whole receipt is refused (both copies left as they are, the reason reported) when either copy breaks a
  #   rule about the line: a card slip, more than one such line, an amount that is null or unreadable, a quantity,
  #   a unit price or a non-zero discount on the line, an adjustment already there, no other item left, a rounding
  #   beyond ±0.10, a discount that is not negative; or when the converted copy is not valid.
  # - Only the receipt copy is skipped (the ground truth is still converted) when the receipt is booked, not
  #   `extracted`, or has OCR queued, running or held in a batch.
  # - A `dps_xml` record with such a line is reported and never changed. Copies whose amounts or kinds differ are
  #   each converted by their own values, and the difference is reported.
  # - A name that is not exactly one of NAMES but has the same ItemName.key (another case, punctuation, look-alike
  #   letters) is never converted: such receipts are listed apart as near misses, for a person to look at.
  #
  # The report (`adjustment-conversion-<UTC time>-<random>[-dry-run].txt` in REPORT_DIR, outside every git
  # repository, mode 0600) is created under that final name before any receipt is touched. Each receipt's line is
  # written and flushed to it before that receipt's transaction commits, and a second line, "done", once the
  # transaction has returned: a line without its "done" is a receipt that was not changed, or whose outcome is
  # not known. Nothing removes the file, so a run that stops partway leaves the record of what it did (and says
  # it did not finish). The console gets counts and
  # receipt ids only. Active Record's SQL log is silenced while it runs (the documents hold item names). A second
  # run changes nothing: what was converted has no line left, and the receipts it skipped, refused or only
  # reported are found and reported again, unchanged.
  class ConvertAdjustmentLines
    NAMES = Receipt::ADJUSTMENT_LINE_NAMES
    OUTCOMES = {
      converted: "converted",
      record_only: "ground truth converted, the receipt copy skipped (booked, not extracted, or OCR queued)",
      receipt_skipped: "receipt copy skipped, nothing to convert in the record",
      refused: "refused (both copies left as they are)",
      tax_record_only: "only a tax-service record has the line (never changed)",
      gone: "no longer had such a line when its turn came (changed meanwhile; nothing done)",
      failed: "failed"
    }.freeze
    LISTED = %i[record_only receipt_skipped refused tax_record_only gone failed].freeze
    # The last line of a report whose run stopped partway.
    UNFINISHED = "The run did not finish: a receipt above whose line is followed by its \"done\" line was done " \
      "(and committed unless it was a dry run); one without it was not changed, or its outcome is not known: " \
      "look at it; the others were not touched.".freeze

    class Error < StandardError; end
    # The receipt cannot be converted; both copies stay as they are.
    class Refused < StandardError; end

    # What one copy holds: the line's kind and amount (nil kind: a zero line, removed without an adjustment), and
    # where the line is in the list.
    Line = Data.define(:kind, :amount, :index)

    Report = Struct.new(:dry_run, :counts, :ids, :near_misses, :path) do
      def count(outcome, receipt_id)
        counts[outcome] += 1
        ids[outcome] << receipt_id
      end

      def [](outcome) = counts.fetch(outcome)
      def failed? = counts[:failed].positive?

      # Counts and receipt ids only: no amount, no name.
      def summary
        head = "Adjustment line conversion#{' (dry run)' if dry_run}: " \
          "#{OUTCOMES.map { |outcome, label| "#{counts[outcome]} #{label}" }.join(', ')}"
        listed = LISTED.filter_map { |outcome| "#{outcome}: #{ids[outcome].join(', ')}" if ids[outcome].any? }
        misses = "Near misses (a name like an adjustment line, not exactly one, never converted): #{near_misses.size}"
        misses += " (#{near_misses.keys.join(', ')})" if near_misses.any?
        [ head, *listed, misses, footer ].join("\n")
      end

      def footer
        if dry_run then "Dry run: everything was rolled back, nothing was written."
        elsif failed? then "Done with failures: the other receipts were committed."
        else "Done: every receipt was committed."
        end
      end
    end

    def self.call(report_dir, dry_run: false, output: $stdout, now: Time.current)
      new(report_dir, dry_run:, output:, now:).call
    end

    def initialize(report_dir, dry_run: false, output: $stdout, now: Time.current)
      @report_dir = report_dir.to_s
      @dry_run = dry_run
      @output = output
      @now = now
    end

    def call
      path = report_path
      file = open_report(path)
      report = Report.new(@dry_run, OUTCOMES.keys.index_with { 0 }, OUTCOMES.keys.index_with { [] }, {}, path)
      finished = false
      changed = []
      begin
        write(file, "Adjustment line conversion#{' (dry run)' if @dry_run}, started #{@now.utc.iso8601}")
        changed = quietly do
          report.near_misses.replace(near_misses)
          write_near_misses(file, report.near_misses)
          write(file, "Receipts:")
          @dry_run ? rolled_back { convert_all(file, report) } : convert_all(file, report)
        end
        write(file, report.summary)
        finished = true
      ensure
        unless finished
          begin
            write(file, UNFINISHED)
          rescue StandardError
            # The file cannot take more; what was written stays.
          end
        end
        file.close
      end
      # The open pages of the receipts whose rows changed refresh (Receipts::LiveUpdate).
      changed.each { |id| LiveUpdate.changed(Receipt.find(id)) } unless @dry_run
      @output.puts report.summary
      @output.puts "Report: #{File.basename(path)}"
      report
    end

    private
      # The folder is resolved once, checked, created, and the report's unique name chosen in it, before anything
      # is read or written.
      def report_path
        raise Error, "Usage: a folder for the report is needed" if @report_dir.blank?

        dir = PrivateFolder.resolve(@report_dir)
        if PrivateFolder.inside_git_repository?(dir)
          raise Error, "The report folder is inside a git repository; choose one outside it (the report lists amounts)."
        end

        PrivateFolder.create(dir)
        raise Error, "The report folder is not a folder." unless dir.directory?

        name = "adjustment-conversion-#{@now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}#{'-dry-run' if @dry_run}.txt"
        dir.join(name).to_s
      rescue PrivateFolder::Unresolvable, SystemCallError
        raise Error, "The report folder cannot be used (it cannot be created, or a link on its path points nowhere)."
      end

      def open_report(path)
        PrivateFolder.create_file(path)
      rescue SystemCallError
        raise Error, "The report file cannot be created in the report folder; nothing was converted."
      end

      # Written and flushed at once: a receipt's line reaches the file before its transaction commits, and its
      # "done" line only after the transaction has returned.
      def write(file, text)
        file.puts(text)
        file.flush
        file.fsync
      end

      def convert_all(file, report)
        changed = []
        candidate_ids.each do |id|
          outcome = receipt_changed = nil
          begin
            Receipt.transaction(requires_new: true) do
              outcome, text, receipt_changed = convert(id)
              write(file, "receipt #{id}: #{text}")
            end
          rescue Refused => error
            record_outcome(file, report, :refused, id, "refused, #{error.message}")
            next
          rescue StandardError => error
            record_outcome(file, report, :failed, id, "failed, #{describe(error)}")
            next
          end
          # Counted, and said to be done, only once the transaction has returned.
          record_outcome(file, report, outcome, id, "done")
          changed << id if receipt_changed
        end
        changed
      end

      def record_outcome(file, report, outcome, id, text)
        write(file, "receipt #{id}: #{text}")
        report.count(outcome, id)
      end

      # Receipts with such a line in their items or in a ground-truth record, in id order.
      def candidate_ids
        names = NAMES.keys
        in_items = ReceiptItem.where(name: names).distinct.pluck(:receipt_id)
        in_records = ReceiptGroundTruth
          .where("jsonb_path_exists(document, CAST(:path AS jsonpath), CAST(:vars AS jsonb))",
            path: "$.items[*] ? (@.name == $a || @.name == $b)", vars: { a: names[0], b: names[1] }.to_json)
          .distinct.pluck(:receipt_id)
        (in_items + in_records).uniq.sort
      end

      # Receipts with a name that has the key of one of NAMES but is not exactly it, by receipt id: where each is.
      def near_misses
        keys = NAMES.keys.map { |name| ItemName.key(name) }
        found = Hash.new { |hash, id| hash[id] = [] }
        ReceiptItem.where(name_key: keys).where.not(name: NAMES.keys).order(:receipt_id, :position)
          .pluck(:receipt_id, :name).each { |id, name| found[id] << "an item of the receipt is named #{name.inspect}" }
        ReceiptGroundTruth.order(:receipt_id, :source).select(:receipt_id, :source, :document).each do |record|
          Array(record.document.is_a?(Hash) ? record.document["items"] : nil).each do |row|
            name = row["name"] if row.is_a?(Hash)
            next unless name.is_a?(String) && !NAMES.key?(name) && keys.include?(ItemName.key(name))

            found[record.receipt_id] << "an item of its #{record.source} record is named #{name.inspect}"
          end
        end
        found.sort.to_h
      end

      def write_near_misses(file, misses)
        write(file, "Near misses (a name like an adjustment line, not exactly one; never converted): #{misses.size}")
        misses.each { |id, places| write(file, "receipt #{id}: #{places.join('; ')}") }
      end

      # One receipt under its locks. Returns [outcome, report text, whether the receipt row changed].
      def convert(id)
        receipt = Receipt.lock.find(id)
        record = ReceiptGroundTruth.lock.find_by(receipt_id: id, source: :manual)
        tax_record = ReceiptGroundTruth.find_by(receipt_id: id, source: :dps_xml)
        items = receipt.items.reload.to_a

        receipt_line = examine("the receipt", items.map { |item| receipt_row(item) }, adjusted: !receipt.adjustment.zero?,
          slip: receipt.card_slip?)
        document = record&.current_document
        record_line = (examine("the ground truth", document["items"].map { |row| document_row(row) },
          adjusted: adjusted?(document), slip: document["kind"] == "card_slip") if record)
        notes = []
        notes << "the tax-service record has such a line too (never changed)" if tax_line?(tax_record)

        if receipt_line.nil? && record_line.nil?
          if tax_line?(tax_record)
            return [ :tax_record_only, "only the tax-service record has an adjustment line; nothing changed", false ]
          end
          # Found by the scan, changed before its turn came (a save removed the line).
          return [ :gone, "no adjustment line any more; nothing changed", false ]
        end

        moved = []
        skip = receipt_line && receipt_skip_reason(receipt)
        if receipt_line && !skip
          convert_receipt(receipt, items[receipt_line.index], receipt_line)
          moved << "receipt copy #{describe_line(receipt_line)}"
        end
        if record_line
          convert_record(record, document, record_line)
          moved << "ground truth #{describe_line(record_line)}"
        end
        notes.unshift("the receipt copy was skipped (#{skip})") if skip
        notes.unshift("nothing to convert in the record") if skip && !record_line
        notes << "the two copies differ" if receipt_line && record_line && !same_line?(receipt_line, record_line)

        text = [ moved.any? ? "moved #{moved.join('; ')}" : "nothing moved", *notes ].join("; ")
        outcome = if !skip then :converted
        elsif record_line then :record_only
        else :receipt_skipped
        end
        [ outcome, text, receipt_line.present? && !skip ]
      end

      # Whether the ground-truth copy already has an adjustment: its amount read as a decimal (an unreadable one
      # counts as one, so the receipt is refused rather than guessed at).
      def adjusted?(document)
        amount = decimal(document["adjustment_amount"])
        amount.nil? || !amount.zero?
      end

      # The line of one copy (a Line, nil when it has none), or Refused with the rule it breaks. A card slip is
      # refused first, whatever its line says: a slip has no items, so a line on one is not for this task to judge.
      def examine(copy, rows, adjusted:, slip:)
        indexes = rows.each_index.select { |index| NAMES.key?(rows[index][:name]) }
        return nil if indexes.empty?
        raise Refused, "#{copy} is a card slip, which has no adjustment" if slip
        raise Refused, "#{copy} has more than one adjustment line" if indexes.size > 1

        index = indexes.first
        row = rows[index]
        kind = NAMES.fetch(row[:name])
        amount = row[:amount]
        raise Refused, "the line's amount in #{copy} is null or unreadable" unless amount.is_a?(BigDecimal)
        raise Refused, "the line in #{copy} has a quantity, a unit price or a discount" if row[:extra]
        raise Refused, "#{copy} already has an adjustment" if adjusted
        raise Refused, "#{copy} would have no item left" if rows.size == 1
        return Line.new(kind: nil, amount:, index:) if amount.zero?
        if kind == "rounding" && amount.abs > Receipt::ROUNDING_LIMIT
          raise Refused, "the rounding in #{copy} is beyond ±0.10"
        end
        raise Refused, "the discount in #{copy} is not negative" if kind == "discount" && !amount.negative?

        Line.new(kind:, amount:, index:)
      end

      def receipt_row(item)
        extra = !item.quantity.nil? || !item.unit_price.nil? || !(item.discount || 0).zero?
        { name: item.name, amount: item.amount, extra: }
      end

      def document_row(row)
        return { name: nil, amount: nil, extra: false } unless row.is_a?(Hash)

        discount = row["discount"]
        extra = !row["quantity"].nil? || !row["unit_price"].nil? || !(discount.nil? || decimal(discount)&.zero?)
        { name: row["name"], amount: decimal(row["amount"]), extra: }
      end

      # A money string as a BigDecimal, nil when it is not one.
      def decimal(text)
        BigDecimal(text) if text.is_a?(String) && ReceiptGroundTruth::Document::MONEY.match?(text)
      end

      def tax_line?(record)
        return false unless record

        Array(record.current_document["items"]).any? { |row| row.is_a?(Hash) && NAMES.key?(row["name"]) }
      end

      def receipt_skip_reason(receipt)
        if receipt.reviewed? then "booked"
        elsif !receipt.extracted? then "not extracted"
        elsif receipt.ocr_pending? || receipt.in_ocr_batch? then "OCR queued or held in a batch"
        end
      end

      # Through the model: its rules apply and `lock_version` moves.
      def convert_receipt(receipt, item, line)
        receipt.items.find { |candidate| candidate.id == item.id }.mark_for_destruction
        receipt.assign_attributes(adjustment_amount: line.kind ? line.amount : 0, adjustment_kind: line.kind,
          updated_at: Time.current)
        receipt.save!
      rescue ActiveRecord::RecordInvalid => error
        raise Refused, "the receipt copy would not be valid (#{error.record.errors.attribute_names.join(', ')})"
      end

      # Only the document and its version are written: every other column, `updated_at` included, stays.
      def convert_record(record, document, line)
        items = document["items"].dup
        items.delete_at(line.index)
        amount = line.kind ? ReceiptGroundTruth::Document.decimal_string(line.amount, 2) : ReceiptGroundTruth::Document::NO_ADJUSTMENT
        converted = document.merge("adjustment_amount" => amount, "adjustment_kind" => line.kind, "items" => items)
        record.assign_attributes(document: converted, schema_version: ReceiptGroundTruth::Document::CURRENT_VERSION)
        unless record.valid?
          raise Refused, "the converted ground truth would not be valid (#{record.errors.full_messages.to_sentence})"
        end

        record.update_columns(document: converted, schema_version: record.schema_version)
      end

      def same_line?(one, other)
        one.kind == other.kind && one.amount == other.amount
      end

      def describe_line(line)
        line.kind ? "#{line.kind} #{line.amount.to_s('F')}" : "a zero line removed"
      end

      # Runs the block in a transaction that is rolled back; returns nothing changed.
      def rolled_back
        Receipt.transaction(requires_new: true) do
          yield
          raise ActiveRecord::Rollback
        end
        []
      end

      def quietly(&block)
        logger = ActiveRecord::Base.logger
        logger ? logger.silence(Logger::WARN, &block) : yield
      end

      # Names what was refused, never the refused value.
      def describe(error)
        case error
        when ActiveRecord::RecordInvalid then "refused: #{error.record.errors.attribute_names.join(', ')}"
        else error.class.name
        end
      end
  end
end
