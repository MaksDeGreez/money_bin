require "test_helper"
require_relative "../../support/ml_service_stubs"

class Receipts::ApplyOcrTest < ActiveSupport::TestCase
  include MlServiceStubs

  def apply(receipt, result)
    Receipts::ApplyOcr.call(receipt, result)
  end

  def item_rows(receipt)
    receipt.items.reload.map do |item|
      [ item.position, item.name, item.quantity, item.unit_price, item.amount, item.discount ]
    end
  end

  test "stores the answer, fills the receipt and its items, and marks it extracted" do
    receipt = receipts(:new_receipt)
    result = ml_ocr_result

    assert_same receipt, apply(receipt, result)

    receipt.reload
    assert receipt.extracted?
    assert_equal result.body, receipt.ocr_raw
    assert_equal "stub-ocr", receipt.ocr_model_name
    assert_equal "0.1.0", receipt.ocr_model_version
    assert_equal "Sample Grocer", receipt.merchant_name
    assert_equal "3000000007", receipt.fiscal_number
    assert_equal "000451", receipt.receipt_number
    assert_equal Time.utc(2026, 9, 14, 7, 20), receipt.issued_at
    assert_equal BigDecimal("117.40"), receipt.total
    assert_equal "UAH", receipt.currency
    assert_equal [
      [ 1, "Oat milk 1 l", BigDecimal("1"), BigDecimal("54.90"), BigDecimal("54.90"), BigDecimal("0") ],
      [ 2, "Apples", BigDecimal("1.25"), BigDecimal("52"), BigDecimal("62.50"), BigDecimal("2.50") ]
    ], item_rows(receipt)
    assert receipt.items.all? { |item| item.amount.is_a?(BigDecimal) }
    assert receipt.items.none?(&:category_id)
  end

  test "amounts are parsed as decimals, never through floats" do
    receipt = receipts(:new_receipt)
    apply(receipt, ml_ocr_result(receipt: { total: "0.30", items: [
      { name: "A", quantity: "3", unit_price: "0.10", amount: "0.10", discount: "0.00" },
      { name: "B", quantity: "1", unit_price: "0.20", amount: "0.20", discount: "0.00" }
    ] }))

    assert_equal receipt.reload.total, receipt.items_total
  end

  test "null fields are stored as nil and an answer without items leaves none" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { merchant: nil, fiscal_number: nil, receipt_number: nil, issued_at: nil, items: [] }))

    receipt.reload
    assert receipt.extracted?
    assert_nil receipt.merchant_name
    assert_nil receipt.fiscal_number
    assert_nil receipt.receipt_number
    assert_nil receipt.issued_at
    assert_equal BigDecimal("117.40"), receipt.total
    assert_empty receipt.items
  end

  test "text is squished, a missing discount is zero, and a time without offset is Kyiv time" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { merchant: "  Sample   Grocer \n", currency: "uah", issued_at: "2026-09-14T10:20:00",
      items: [ { name: " Tea\tbags ", amount: "45.00" } ] }))

    receipt.reload
    assert_equal "Sample Grocer", receipt.merchant_name
    assert_equal "UAH", receipt.currency
    assert_equal Time.utc(2026, 9, 14, 7, 20), receipt.issued_at
    assert_equal [ [ 1, "Tea bags", nil, nil, BigDecimal("45"), BigDecimal("0") ] ], item_rows(receipt)
  end

  test "replaces the receipt's items" do
    receipt = receipts(:corner_receipt)
    old_ids = receipt.items.ids
    assert_equal 3, old_ids.size

    apply(receipt, ml_ocr_result)

    assert_equal [ "Oat milk 1 l", "Apples" ], receipt.items.reload.map(&:name)
    assert_not ReceiptItem.exists?(id: old_ids)
  end

  test "a new answer resets the adjustment: it belonged to the items it replaces" do
    receipt = receipts(:corner_receipt)
    receipt.update!(adjustment_amount: "-0.05", adjustment_kind: "rounding")

    apply(receipt, ml_ocr_result(receipt: { kind: "card_slip", items: [] }))

    assert_equal [ BigDecimal("0"), nil ], receipt.reload.values_at(:adjustment_amount, :adjustment_kind)
    assert receipt.card_slip?, "a slip may follow: it has no adjustment"
  end

  test "a result always moves the receipt's version, so a review form rendered before it cannot save over it" do
    receipt = receipts(:new_receipt)
    apply(receipt, ml_ocr_result)
    version = receipt.reload.lock_version

    apply(receipt, ml_ocr_result)

    assert_equal version + 1, receipt.reload.lock_version
  end

  test "applying the same answer twice gives the same rows" do
    receipt = receipts(:new_receipt)
    apply(receipt, ml_ocr_result)
    first = [ receipt.reload.attributes.except("updated_at", "lock_version"), item_rows(receipt) ]

    assert_no_difference -> { ReceiptItem.count } do
      apply(receipt, ml_ocr_result)
    end

    assert_equal first, [ receipt.reload.attributes.except("updated_at", "lock_version"), item_rows(receipt) ]
  end

  test "works on a failed receipt and on one stuck in processing" do
    %i[failed processing].each do |status|
      receipt = receipts(:new_receipt)
      receipt.update!(status:, ocr_raw: { "error" => { "code" => "ml_timeout", "message" => "Too slow." } })

      apply(receipt, ml_ocr_result)

      assert receipt.reload.extracted?
      assert_equal "stub", receipt.ocr_raw["backend"]
    end
  end

  test "a reviewed receipt is never changed" do
    receipt = receipts(:market_receipt)
    before = [ receipt.attributes, item_rows(receipt) ]

    assert_raises(Receipts::ApplyOcr::AlreadyReviewed) { apply(receipt, ml_ocr_result) }

    assert_equal before, [ receipt.reload.attributes, item_rows(receipt) ]
  end

  test "the status is checked on the locked row, not on a stale copy" do
    stale = Receipt.find(receipts(:corner_receipt).id)
    receipts(:corner_receipt).update_columns(status: "reviewed")

    assert_raises(Receipts::ApplyOcr::AlreadyReviewed) { apply(stale, ml_ocr_result) }
    assert_equal 3, stale.items.count
  end

  test "receipt fields the model refuses are stored as nil" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { issued_at: "yesterday", total: "1e14", currency: "EURO" }))

    receipt.reload
    assert receipt.extracted?
    assert_nil receipt.issued_at
    assert_nil receipt.total
    assert_nil receipt.currency
    assert_equal "Sample Grocer", receipt.merchant_name
  end

  test "item quantities and unit prices the model refuses are dropped, the item is kept" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { items: [
      { name: "Gift card", quantity: "0", unit_price: "1e14", amount: "500.00", discount: "0.00" },
      { name: "Bag", quantity: "about two", unit_price: "2.00", amount: "4.00", discount: "0.00" }
    ] }))

    assert_equal [
      [ 1, "Gift card", nil, nil, BigDecimal("500"), BigDecimal("0") ],
      [ 2, "Bag", nil, BigDecimal("2"), BigDecimal("4"), BigDecimal("0") ]
    ], item_rows(receipt)
  end

  test "an item the model still refuses is skipped, its position stays free, and the answer is kept" do
    receipt = receipts(:new_receipt)
    items = [
      { name: "Bread", quantity: "1", unit_price: "30.00", amount: "30.00", discount: "0.00" },
      { name: "  ", quantity: "1", unit_price: "10.00", amount: "10.00", discount: "0.00" },
      { name: "Smudged", quantity: "1", unit_price: "5.00", amount: "5,00", discount: "0.00" },
      { name: "Coupon", quantity: "1", unit_price: "5.00", amount: "5.00", discount: "-1.00" },
      { name: "Cheese", quantity: "1", unit_price: "80.00", amount: "80.00", discount: "0.00" }
    ]

    apply(receipt, result = ml_ocr_result(receipt: { items: }))

    receipt.reload
    assert receipt.extracted?
    assert_equal [ [ 1, "Bread" ], [ 5, "Cheese" ] ], receipt.items.map { |item| [ item.position, item.name ] }
    assert_equal result.body, receipt.ocr_raw
    assert_equal 5, receipt.ocr_raw.dig("receipt", "items").size
    assert_equal "Cheese", receipt.ocr_raw.dig("receipt", "items", 4, "name")
  end

  test "money with more than two decimal places counts as unreadable, never rounded" do
    receipt = receipts(:new_receipt)
    items = [
      { name: "Tea", quantity: "1.0005", unit_price: "45.005", amount: "45.00", discount: "0.00" },
      { name: "Cheese", quantity: "1", unit_price: "80.00", amount: "80.005", discount: "0.00" },
      { name: "Coffee", quantity: "1", unit_price: "90.00", amount: "89.99", discount: "0.011" },
      { name: "Bread", quantity: "0.125", unit_price: "30.00", amount: "3.75", discount: "0.00" }
    ]

    apply(receipt, result = ml_ocr_result(receipt: { total: "117.405", items: }))

    receipt.reload
    assert_nil receipt.total
    assert_equal [
      [ 1, "Tea", nil, nil, BigDecimal("45"), BigDecimal("0") ],
      [ 4, "Bread", BigDecimal("0.125"), BigDecimal("30"), BigDecimal("3.75"), BigDecimal("0") ]
    ], item_rows(receipt)
    assert_equal result.body, receipt.ocr_raw
  end

  test "values of the wrong JSON type are treated as missing" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { merchant: 42, issued_at: 1_700_000_000, total: 117.4, items: [
      { name: "Water", quantity: 2, unit_price: 12.5, amount: 25, discount: nil }
    ] }))

    receipt.reload
    assert_nil receipt.merchant_name
    assert_nil receipt.issued_at
    assert_nil receipt.total, "a float total is not trusted"
    assert_equal [ [ 1, "Water", BigDecimal("2"), nil, BigDecimal("25"), BigDecimal("0") ] ], item_rows(receipt)
  end

  test "a failure rolls everything back" do
    receipt = receipts(:corner_receipt)
    result = ml_ocr_result
    # The first item is stored, then reading the second one fails.
    items = Object.new
    items.define_singleton_method(:each_with_index) do |&block|
      block.call(result.receipt["items"].first, 0)
      raise IOError, "boom"
    end
    broken = result.with(receipt: result.receipt.merge("items" => items))

    assert_raises(IOError) { apply(receipt, broken) }

    receipt.reload
    assert receipt.extracted?
    assert_equal "Corner Shop", receipt.merchant_name
    assert_equal 3, receipt.items.count
  end

  test "kind and card digits are stored when the answer carries valid values" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { kind: " Card_Slip ", card_last4: " 4242 " }))

    receipt.reload
    assert_equal [ "card_slip", "4242" ], [ receipt.kind, receipt.card_last4 ]
  end

  test "a kind or card digits that are not valid store nil" do
    [ [ "invoice", "42" ], [ 1, 4242 ], [ nil, nil ], [ "", "12345" ], [ "fiscal ", "١٢٣٤" ] ].each do |kind, card_last4|
      receipt = receipts(:corner_receipt)
      receipt.update_columns(kind: "card_slip", card_last4: "1111", status: "processing")

      apply(receipt, ml_ocr_result(receipt: { kind:, card_last4: }))

      receipt.reload
      assert receipt.extracted?, [ kind, card_last4 ].inspect
      if kind == "fiscal "
        assert_equal "fiscal", receipt.kind
      else
        assert_nil receipt.kind, kind.inspect
      end
      assert_nil receipt.card_last4, card_last4.inspect
    end
  end

  test "an answer without the kind and card keys still works and stores nil for them" do
    receipt = receipts(:corner_receipt)
    result = ml_ocr_result
    assert_not result.receipt.key?("kind")

    apply(receipt, result)

    receipt.reload
    assert receipt.extracted?
    assert_nil receipt.kind
    assert_nil receipt.card_last4
    assert_equal "Sample Grocer", receipt.merchant_name
  end

  test "an answer with a null total and currency is stored" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { total: nil, currency: nil }))

    receipt.reload
    assert receipt.extracted?
    assert_nil receipt.total
    assert_nil receipt.currency
    assert_equal 2, receipt.items.count
    assert receipt.items_match_total?, "an unknown total is no mismatch"
  end

  test "items with a null quantity and unit price are kept" do
    receipt = receipts(:new_receipt)

    apply(receipt, ml_ocr_result(receipt: { items: [ { name: "Bread", quantity: nil, unit_price: nil, amount: "32.50", discount: nil } ] }))

    assert_equal [ [ 1, "Bread", nil, nil, BigDecimal("32.50"), BigDecimal("0") ] ], item_rows(receipt)
  end

  test "OCR never writes the QR ground truth, the ingest fields, or the incomplete flag" do
    receipt = receipts(:market_receipt)
    receipt.update_columns(status: "processing", transaction_id: nil, incomplete: true)
    kept = %w[qr_payload qr_issued_at qr_total qr_fiscal_number qr_receipt_number ingest_id batch incomplete sha256]
    before = receipt.reload.attributes.slice(*kept)

    apply(receipt, ml_ocr_result(receipt: { total: "1.00", issued_at: "2020-01-01T00:00:00+02:00", fiscal_number: "1", receipt_number: "2",
      qr_total: "9.99", incomplete: false, ingest_id: "rcpt_999999", batch: "other" }))

    receipt.reload
    assert_equal BigDecimal("1.00"), receipt.total
    assert_equal before, receipt.attributes.slice(*kept)
  end
  test "stores the prompt version and clears what filled the form before: a fill from the tax-service record, the categoriser" do
    receipt = receipts(:corner_receipt)
    receipt.update_columns(filled_from: "dps_xml", categoriser_model_name: "invented-categoriser", ocr_prompt_version: "old",
      suggested_category_id: categories(:cafes).id, suggested_category_confidence: 0.5,
      categorised_at: 1.hour.ago, categoriser_error: "ml_timeout")

    apply(receipt, ml_ocr_result(prompt_version: " p-1a2b "))
    receipt.reload
    assert_equal "p-1a2b", receipt.ocr_prompt_version
    assert_nil receipt.filled_from
    assert_nil receipt.categoriser_model_name
    assert_nil receipt.suggested_category_id, "a slip's own suggestion goes with its categoriser"
    assert_nil receipt.suggested_category_confidence
    assert_nil receipt.categorised_at, "the new items are not categorised yet"
    assert_nil receipt.categoriser_error, "an earlier failure is not the new items'"

    apply(receipt, ml_ocr_result(prompt_version: nil))
    assert_nil receipt.reload.ocr_prompt_version, "the stub sends none"
  end
end
