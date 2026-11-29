# `receipt_ground_truths.categories_reviewed_at`: when a person confirmed that the categories of a manual
# record are their own choice, checked again after saving (docs/domain.md, "Categories reviewed"). Only a
# manual record with categories can carry it. Nothing is filled here: the mark is set by
# `receipts:mark_categories_reviewed`, and `categories_prefilled_by` stays as it is.
class AddCategoriesReviewedAtToReceiptGroundTruths < ActiveRecord::Migration[8.1]
  def change
    add_column :receipt_ground_truths, :categories_reviewed_at, :timestamptz
    add_check_constraint :receipt_ground_truths,
      "categories_reviewed_at IS NULL OR (source = 'manual' AND categories_known)",
      name: "receipt_ground_truths_categories_reviewed_manual"
  end
end
