module Receipts
  # What the one-off correction tasks over receipts and their manual ground truth share
  # (Receipts::ConvertAdjustmentLines, Receipts::RecategoriseBagLines): the private report file, written and
  # flushed line by line; the dry run's rollback; the silenced SQL log; and which receipts may have their own
  # copy written. An including class defines `Error`, `@report_dir`, `@dry_run` and `@now`, and the two
  # constants REPORT_PREFIX (the report's file name before its time) and REPORT_HOLDS (what the report lists,
  # for the refusal of a folder inside git).
  module CorrectionRun
    private
      # The folder is resolved once, checked, created, and the report's unique name chosen in it, before anything
      # is read or written.
      def report_path
        raise self.class::Error, "Usage: a folder for the report is needed" if @report_dir.blank?

        dir = PrivateFolder.resolve(@report_dir)
        if PrivateFolder.inside_git_repository?(dir)
          raise self.class::Error,
            "The report folder is inside a git repository; choose one outside it (the report lists #{self.class::REPORT_HOLDS})."
        end

        PrivateFolder.create(dir)
        raise self.class::Error, "The report folder is not a folder." unless dir.directory?

        name = "#{self.class::REPORT_PREFIX}-#{@now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}" \
          "#{'-dry-run' if @dry_run}.txt"
        dir.join(name).to_s
      rescue PrivateFolder::Unresolvable, SystemCallError
        raise self.class::Error, "The report folder cannot be used (it cannot be created, or a link on its path points nowhere)."
      end

      def open_report(path)
        PrivateFolder.create_file(path)
      rescue SystemCallError
        raise self.class::Error, "The report file cannot be created in the report folder; nothing was changed."
      end

      # Written and flushed at once: a receipt's line reaches the file before its transaction commits, and its
      # "done" line only after the transaction has returned.
      def write(file, text)
        file.puts(text)
        file.flush
        file.fsync
      end

      # Why the receipt's own copy is left as it is, nil when it may be written: a booked receipt changes only
      # through "Accept again", and OCR is about to replace the items of a receipt that is not `extracted` or
      # has OCR queued, running or held in a batch.
      def receipt_skip_reason(receipt)
        if receipt.reviewed? then "booked"
        elsif !receipt.extracted? then "not extracted"
        elsif receipt.ocr_pending? || receipt.in_ocr_batch? then "OCR queued or held in a batch"
        end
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
  end
end
