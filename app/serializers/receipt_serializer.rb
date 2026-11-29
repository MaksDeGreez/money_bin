# The JSON of receipts (docs/openapi.yaml, ReceiptSummary and Receipt). Photos are never in it: the API
# does not serve them. Nor does it carry the card digits, the QR code and its ground truth, or the ingest id:
# an agent reading the ledger needs none of them, and the card digits are the most sensitive of all.
#
# A new receipt column is one line in `common` (and one property in both schemas of docs/openapi.yaml).
#
# `category`, `suggested_category` and `confidence` are a card slip's own (a slip has no items and is
# booked as one line); they are null on any other receipt, also when a receipt that stopped being a slip
# still holds its old suggestion (Receipts::Review clears the category, not the suggestion). The
# associations are preloaded by ReceiptsQuery.
#
# `adjustment_amount` and `adjustment_kind` are the receipt's own discount or rounding (Receipt#adjustment):
# "0.00" and null when there is none. `items_total` stays the sum of the items; the total is items_total +
# adjustment_amount when everything was read.
module ReceiptSerializer
  module_function

  # A row of the list: `items_count` comes from ReceiptsQuery#page's select.
  def summary(receipt)
    common(receipt).merge(items_count: receipt.items_count)
  end

  # The receipt with its items (ReceiptsQuery::PRELOADS loaded).
  def call(receipt)
    items = receipt.items.to_a
    common(receipt).merge(
      items_count: items.size,
      items_total: JsonFormat.money(items.sum(BigDecimal("0"), &:amount)),
      items: items.map { |item| item(item) }
    )
  end

  def common(receipt)
    slip = receipt.card_slip?
    {
      id: receipt.id,
      status: receipt.status,
      kind: receipt.kind,
      incomplete: receipt.incomplete,
      merchant: receipt.merchant_name,
      issued_at: JsonFormat.time(receipt.issued_at),
      issued_on: JsonFormat.date(receipt.issued_at&.in_time_zone&.to_date),
      total: JsonFormat.money(receipt.total),
      currency: receipt.currency,
      transaction_id: receipt.transaction_id,
      category: slip ? CategorySerializer.reference(receipt.category) : nil,
      suggested_category: slip ? CategorySerializer.reference(receipt.suggested_category) : nil,
      confidence: slip && receipt.suggested_category_id ? receipt.suggested_category_confidence : nil,
      adjustment_amount: JsonFormat.money(receipt.adjustment),
      adjustment_kind: receipt.adjustment_kind
    }
  end

  def item(item)
    {
      id: item.id,
      position: item.position,
      name: item.name,
      quantity: JsonFormat.quantity(item.quantity),
      unit_price: JsonFormat.money(item.unit_price),
      amount: JsonFormat.money(item.amount),
      discount: JsonFormat.money(item.discount),
      category: CategorySerializer.reference(item.category),
      suggested_category: CategorySerializer.reference(item.suggested_category),
      confidence: item.confidence,
      accepted_by_user: item.accepted_by_user
    }
  end
end
