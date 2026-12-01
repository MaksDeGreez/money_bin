module Receipts
  # Puts every shop or packing bag line under Household supplies, the category the owner's rule gives bags, in the
  # manual ground truth and in the receipt's own items (docs/domain.md, "Recategorising bag lines";
  # docs/decisions/0022-ground-truth-category-rule-correction.md). A check of the labels after the first
  # evaluation found bag lines saved under other categories, mostly Groceries.
  #
  #   report = Receipts::RecategoriseBagLines.call("/path/outside/git", dry_run: false, output: $stdout)
  #
  # A bag line is an item whose name's first word, compared on its letters only, in lower case and with Latin
  # look-alike letters read as the Cyrillic ones (as ItemName.key does), begins with "пакет": "Пакет", "Пакети",
  # "ПАКЕТ майка", "Пакет-майка". A name with "пакет" further on is a near miss: listed in the report, never
  # changed. The rule is about the first word only, so it misses a bag named otherwise ("Еко-пакет", "П/е пакет",
  # a name that starts with a code) and matches a first word that is not a bag ("Пакетований чай"): whoever runs
  # it reads every changed line and every near miss in the dry run's report before the real run.
  #
  # For every receipt with a bag line in its items or in its manual record, one database transaction (a savepoint
  # inside the dry run's), taking the locks in the review form's order (the receipt row, then its manual record)
  # and reading both again under them. Each copy is judged by its own item names:
  # - The ground-truth copy (the `manual` record with categories): the matched items' `category_slug` becomes the
  #   target's. Only `document` is written (update_columns), in the version it is stored in: `schema_version`,
  #   `categories_reviewed_at`, `categories_prefilled_by`, `prefilled_by`, the check and `updated_at` stay. The
  #   mark is kept because this applies a written rule to a named kind of line; it is not a new judgement of the
  #   record. A record without categories (or of version 1) has none to correct.
  # - The receipt copy: the matched items' `category` only (never the suggestion, its confidence or source, or
  #   `accepted_by_user`), saved through the receipt so its `lock_version` moves and an open review form goes
  #   stale instead of writing the old category back. It is skipped (the record still corrected) when the receipt
  #   is booked, not `extracted`, or has OCR queued, running or held in a batch, as the adjustment conversion
  #   does; and when the receipt would not be valid. A skipped copy keeps the old category, so it differs from
  #   its record. A receipt without a manual record has its copy corrected too; the summary counts those apart.
  # - A line already under the target is already right; a line with no category is left as it is (a category
  #   is a person's choice, and this task only moves one already made).
  # - A `dps_xml` record carries no categories and is never touched; transactions, payees, OCR and QR columns,
  #   the status and every other category are never written.
  #
  # The report (`bag-lines-<UTC time>-<random>[-dry-run].txt` in REPORT_DIR, outside every git repository, mode
  # 0600, item names in it) is created under that final name before any receipt is touched; each receipt's
  # lines are flushed before its transaction commits, and a "done" line follows once it has returned. The
  # console gets counts, category slugs and receipt ids only. A second run changes nothing.
  class RecategoriseBagLines
    include CorrectionRun

    TARGET_SLUG = "household-shopping/household-supplies".freeze
    PREFIX = "пакет".freeze
    REPORT_PREFIX = "bag-lines"
    REPORT_HOLDS = "item names"
    SKIP_REASONS = [ "booked", "not extracted", "OCR queued or held in a batch", "not valid" ].freeze
    UNFINISHED = "The run did not finish: a receipt above whose lines are followed by its \"done\" line was done " \
      "(and committed unless it was a dry run); one without it was not changed, or its outcome is not known: " \
      "look at it; the others were not touched.".freeze

    class Error < StandardError; end
    # The receipt cannot be corrected; both copies stay as they are.
    class Refused < StandardError; end

    # What one receipt's transaction did, counted only once it has returned.
    Result = Data.define(:record_lines, :receipt_lines, :right, :uncategorised, :changed, :left, :record_changed,
      :receipt_changed, :without_record, :skip)

    Report = Struct.new(:dry_run, :counts, :changed_from, :skipped, :ids, :near_misses, :path) do
      def add(id, result)
        counts[:receipts] += 1
        counts[:record_lines] += result.record_lines
        counts[:receipt_lines] += result.receipt_lines
        counts[:right] += result.right
        counts[:uncategorised] += result.uncategorised
        counts[:left] += result.left
        result.changed.each { |slug| changed_from[slug] += 1 }
        if result.record_changed
          counts[:records] += 1
          ids[:records] << id
        end
        if result.receipt_changed
          counts[:copies] += 1
          ids[:copies] << id
          ids[:without_record] << id if result.without_record
        end
        skipped[result.skip] << id if result.skip
      end

      def fail(id, outcome)
        counts[:receipts] += 1
        ids[outcome] << id
      end

      def [](key) = counts[key]
      def changed = changed_from.values.sum
      def failed? = ids[:failed].any?

      # Counts, category slugs and receipt ids only: no name, no amount.
      def summary
        head = "Bag line recategorisation#{' (dry run)' if dry_run}, target #{TARGET_SLUG}: " \
          "#{counts[:receipts]} receipts examined, " \
          "#{counts[:record_lines] + counts[:receipt_lines]} bag lines found " \
          "(#{counts[:record_lines]} in ground-truth records, #{counts[:receipt_lines]} in receipt copies), " \
          "#{counts[:right]} already right, #{changed} changed, " \
          "#{counts[:left]} left in skipped receipt copies, #{counts[:uncategorised]} without a category (left as they are)"
        by_slug = "Changed by the old category: #{changed_from.any? ? changed_from.sort.map { |slug, n| "#{slug} #{n}" }.join(', ') : 'none'}"
        copies = "#{counts[:records]} ground-truth records changed#{list(ids[:records])}, " \
          "#{counts[:copies]} receipt copies changed#{list(ids[:copies])}, " \
          "of which #{ids[:without_record].size} receipt(s) without a manual record#{list(ids[:without_record])}"
        skips = "Receipt copies skipped: " + SKIP_REASONS.map { |reason| "#{reason} #{skipped[reason].size}#{list(skipped[reason])}" }.join(", ")
        problems = %i[refused failed].map { |outcome| "#{outcome} #{ids[outcome].size}#{list(ids[outcome])}" }.join(", ")
        misses = "Near misses (the bag word later in the name, never changed): #{near_misses.size}#{list(near_misses.keys)}"
        [ head, by_slug, copies, skips, "Receipts not corrected: #{problems}", misses, footer ].join("\n")
      end

      def list(receipt_ids)
        receipt_ids.any? ? " (#{receipt_ids.join(', ')})" : ""
      end

      def footer
        if dry_run then "Dry run: everything was rolled back, nothing was written."
        elsif failed? then "Done with failures: the other receipts were committed."
        elsif changed.zero? then "Done: nothing needed changing."
        else "Done: every receipt was committed."
        end
      end
    end

    # Whether `name` is a bag line: the first word's letters begin with "пакет".
    def self.bag_line?(name)
      first = name.to_s.unicode_normalize(:nfkc).split.first
      letters(first).start_with?(PREFIX)
    end

    # Whether `name` mentions "пакет" anywhere (its ItemName.key) without being a bag line.
    def self.near_miss?(name)
      !bag_line?(name) && letters(name).include?(PREFIX)
    end

    def self.letters(text)
      ItemName.key(text).gsub(/\p{N}/, "")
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
      @target = Category.find_by(slug: TARGET_SLUG)
      raise Error, "The category #{TARGET_SLUG} does not exist; nothing was changed." if @target.nil? || @target.group?

      path = report_path
      file = open_report(path)
      report = Report.new(@dry_run, Hash.new(0), Hash.new(0), Hash.new { |hash, key| hash[key] = [] },
        Hash.new { |hash, key| hash[key] = [] }, {}, path)
      finished = false
      changed = []
      begin
        write(file, "Bag line recategorisation#{' (dry run)' if @dry_run} to #{TARGET_SLUG}, started #{@now.utc.iso8601}")
        changed = quietly do
          report.near_misses.replace(near_misses)
          write_near_misses(file, report.near_misses)
          write(file, "Receipts:")
          @dry_run ? rolled_back { correct_all(file, report) } : correct_all(file, report)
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
      def correct_all(file, report)
        changed = []
        candidate_ids.each do |id|
          result = nil
          begin
            Receipt.transaction(requires_new: true) do
              result, text = correct(id)
              write(file, "receipt #{id}: #{text}")
            end
          rescue Refused => error
            write(file, "receipt #{id}: refused, #{error.message}")
            report.fail(id, :refused)
            next
          rescue StandardError => error
            write(file, "receipt #{id}: failed, #{error.class.name}")
            report.fail(id, :failed)
            next
          end
          # Counted, and said to be done, only once the transaction has returned.
          write(file, "receipt #{id}: done")
          report.add(id, result)
          changed << id if result.receipt_changed
        end
        changed
      end

      # Receipts with a bag line in their items or in their manual record, in id order. The scan is wide (every
      # name whose key holds "пакет"); `correct` judges each name again under the locks.
      def candidate_ids
        in_items = ReceiptItem.where("name_key LIKE ?", "%#{PREFIX}%").pluck(:receipt_id, :name)
          .filter_map { |id, name| id if self.class.bag_line?(name) }
        in_records = manual_names.filter_map { |id, _source, name| id if self.class.bag_line?(name) }
        (in_items + in_records).uniq.sort
      end

      # [receipt id, source, item name] for every item of every manual record.
      def manual_names
        ReceiptGroundTruth.manual.order(:receipt_id).select(:receipt_id, :source, :document).flat_map do |record|
          record.items.filter_map { |row| [ record.receipt_id, record.source, row["name"] ] if row.is_a?(Hash) && row["name"].is_a?(String) }
        end
      end

      # Receipts with a name that holds "пакет" but does not begin with it, by receipt id: where each is.
      def near_misses
        found = Hash.new { |hash, id| hash[id] = [] }
        ReceiptItem.where("name_key LIKE ?", "%#{PREFIX}%").order(:receipt_id, :position).pluck(:receipt_id, :name).each do |id, name|
          found[id] << "an item of the receipt is named #{name.inspect}" if self.class.near_miss?(name)
        end
        manual_names.each do |id, source, name|
          found[id] << "an item of its #{source} record is named #{name.inspect}" if self.class.near_miss?(name)
        end
        found.sort.to_h
      end

      def write_near_misses(file, misses)
        write(file, "Near misses (\"#{PREFIX}\" later in the name; never changed): #{misses.size}")
        misses.each { |id, places| write(file, "receipt #{id}: #{places.join('; ')}") }
      end

      # One receipt under its locks. Returns [Result, report text].
      def correct(id)
        receipt = Receipt.lock.find(id)
        record = ReceiptGroundTruth.lock.find_by(receipt_id: id, source: :manual)
        notes = []
        right = uncategorised = left = 0
        changed = []

        record_lines = 0
        record_changed = false
        if record
          rows = record.items.each_index.select { |index| bag_row?(record.items[index]) }
          record_lines = rows.size
          if rows.any? && !(record.categories_known? && record.schema_version >= 2)
            uncategorised += rows.size
            notes << "ground truth: #{rows.size} bag line(s) without categories, left as they are"
          elsif rows.any?
            wrong = rows.reject { |index| record.items[index]["category_slug"] == TARGET_SLUG }
            right += rows.size - wrong.size
            if wrong.any?
              notes << "ground truth: #{wrong.map { |index| describe(record.items[index]['name'], record.items[index]['category_slug']) }.join(', ')}"
              changed.concat(wrong.map { |index| record.items[index]["category_slug"].to_s })
              correct_record(record, wrong)
              record_changed = true
            end
          end
        end

        items = receipt.items.to_a.select { |item| self.class.bag_line?(item.name) }
        receipt_lines = items.size
        uncategorised += items.count { |item| item.category_id.nil? }
        wrong = items.select { |item| item.category_id && item.category_id != @target.id }
        right += items.count { |item| item.category_id == @target.id }
        old_slugs = wrong.map { |item| item.category&.slug.to_s }
        skip = wrong.any? ? receipt_skip_reason(receipt) : nil
        descriptions = wrong.map { |item| describe(item.name, item.category&.slug) }
        skip ||= correct_receipt(receipt, wrong) if wrong.any?
        if skip
          left += wrong.size
          notes << "receipt copy skipped (#{skip}), #{wrong.size} bag line(s) left as they are"
        elsif wrong.any?
          notes << "receipt copy#{' (the receipt has no manual record)' if record.nil?}: #{descriptions.join(', ')}"
          changed.concat(old_slugs)
        end
        notes << "nothing to change" if notes.empty?

        result = Result.new(record_lines:, receipt_lines:, right:, uncategorised:, changed:, left:, record_changed:,
          receipt_changed: wrong.any? && skip.nil?, without_record: record.nil?, skip:)
        [ result, notes.join("; ") ]
      end

      def bag_row?(row)
        row.is_a?(Hash) && row["name"].is_a?(String) && self.class.bag_line?(row["name"])
      end

      def describe(name, slug)
        "#{name.inspect} #{slug || 'no category'} -> #{TARGET_SLUG}"
      end

      # Only `document` is written, in its stored version: every other column, `updated_at` included, stays.
      def correct_record(record, indexes)
        document = record.document.deep_dup
        indexes.each { |index| document["items"][index]["category_slug"] = TARGET_SLUG }
        record.document = document
        unless record.valid?
          raise Refused, "the corrected ground truth would not be valid (#{record.errors.full_messages.to_sentence})"
        end

        record.update_columns(document:)
      end

      # Through the receipt: the items' rules apply and `lock_version` moves. Returns nil, or "not valid" when the
      # receipt cannot be saved (nothing is written then).
      def correct_receipt(receipt, items)
        Receipt.transaction(requires_new: true) do
          items.each { |item| item.category = @target }
          receipt.updated_at = Time.current
          receipt.save!
        end
        nil
      rescue ActiveRecord::RecordInvalid
        items.each(&:restore_attributes)
        "not valid"
      end
  end
end
