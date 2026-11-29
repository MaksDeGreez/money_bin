class ReceiptGroundTruth
  # Whether a manual record's "categories reviewed" mark (`categories_reviewed_at`) survives a replacement
  # (docs/domain.md, "Categories reviewed"). The mark says a person confirmed the categories as their own; it
  # stays unless a category changed on a real item:
  #
  #   ReceiptGroundTruth::CategoriesReview.kept?(stored_document, new_document, categories_known: true)
  #
  # - a new item with a category, or another category on an item, clears it. Items are compared by name and
  #   `category_slug` as multisets (two equal lines are two items), so a renamed item is a new item;
  # - a slip's own category that differs clears it, and so do categories that are no longer known;
  # - removed items, header fields and amounts never clear it, and neither do the adjustment lines
  #   (ADJUSTMENT_NAMES, named exactly so): a rounding or a discount line is not an item a categoriser
  #   reads, and moving it off the item list is no change of a category.
  #
  # Both documents are of the current version (ReceiptGroundTruth#current_document, Snapshot.document).
  module CategoriesReview
    # The lines a receipt prints for a rounding and a discount, not items (Receipt::ADJUSTMENT_LINE_NAMES).
    ADJUSTMENT_NAMES = Receipt::ADJUSTMENT_LINE_NAMES.keys.freeze

    module_function

    def kept?(stored_document, new_document, categories_known:)
      return false unless categories_known
      return false unless stored_document["category_slug"] == new_document["category_slug"]

      available = real_items(stored_document).tally
      real_items(new_document).all? do |key|
        next false unless available[key].to_i.positive?

        available[key] -= 1
        true
      end
    end

    # [name, category_slug] of each item that is not an adjustment line.
    def real_items(document)
      Array(document["items"]).reject { |item| ADJUSTMENT_NAMES.include?(item["name"]) }
        .map { |item| [ item["name"], item["category_slug"] ] }
    end
  end
end
