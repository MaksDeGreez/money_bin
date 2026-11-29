require "test_helper"

class Receipt::ReviewWarningsTest < ActiveSupport::TestCase
  # A receipt in memory with rows as the form sends them (text), so nothing is read from the database.
  def receipt_with(*rows, total: nil, adjustment: "0", kind: "fiscal")
    receipt = Receipt.new(kind:, total:, adjustment_amount: adjustment, adjustment_kind: (adjustment.to_s == "0" ? nil : "discount"),
      currency: "UAH")
    rows.each { |row| receipt.items.build({ name: "Item", discount: "0" }.merge(row)) }
    receipt
  end

  def warnings(receipt, items = receipt.items.to_a)
    Receipt::ReviewWarnings.new(receipt, items)
  end

  def rules(receipt)
    warnings(receipt).all.map { |warning| [ warning.index, warning.rule ] }
  end

  test "the stored corner receipt, whose lines add up, has no warning" do
    receipt = receipts(:corner_receipt)

    assert_not warnings(receipt).any?
    assert_empty warnings(receipt).for(0)
  end

  # --- Quantity × unit price ---------------------------------------------------------------------------

  test "a line whose quantity times unit price less its discount is not its amount" do
    receipt = receipt_with({ quantity: "2", unit_price: "30.00", discount: "5.00", amount: "60.00" },
      { quantity: "0.335", unit_price: "120.00", amount: "40.20" }, total: "100.20")

    assert_equal [ [ 0, :line_sum ] ], rules(receipt)
    assert_equal "Quantity × unit price − discount is 55.00, not the amount 60.00.", warnings(receipt).for(0).sole.message
    assert_empty warnings(receipt).for(1)
  end

  test "within a kopeck is no warning, and a kopeck and a half is one" do
    assert_empty rules(receipt_with({ quantity: "0.333", unit_price: "10.00", amount: "3.32" }))
    assert_empty rules(receipt_with({ quantity: "1", unit_price: "10.00", amount: "10.01" }))
    assert_equal [ [ 0, :line_sum ] ], rules(receipt_with({ quantity: "1", unit_price: "10.00", amount: "10.015" }))
  end

  test "the product is shown exactly, never rounded" do
    receipt = receipt_with({ quantity: "0.335", unit_price: "10.01", amount: "3.00" })

    assert_equal "Quantity × unit price − discount is 3.35335, not the amount 3.00.", warnings(receipt).all.sole.message
  end

  test "no quantity, no unit price, a blank or an unreadable value: no line-sum warning" do
    [
      { unit_price: "30.00", amount: "10.00" },
      { quantity: "2", amount: "10.00" },
      { quantity: "2", unit_price: "30.00", amount: "" },
      { quantity: "2", unit_price: "30,00", amount: "12,5.0" },
      { quantity: "2", unit_price: "30.00", discount: "abc", amount: "10.00" }
    ].each do |row|
      assert_empty rules(receipt_with(row)), row.inspect
    end
  end

  test "a comma is a decimal separator and a blank discount is 0, as the save reads them" do
    assert_empty rules(receipt_with({ quantity: "2", unit_price: "30,00", discount: "", amount: "60,00" }))
    assert_equal [ [ 0, :line_sum ] ], rules(receipt_with({ quantity: "2", unit_price: "30,00", discount: "", amount: "59,00" }))
  end

  # --- A discount summary on one line ------------------------------------------------------------------

  test "a discount about the other lines' discounts together, a few kopecks off" do
    receipt = receipt_with({ amount: "50.00", discount: "3.00" }, { amount: "40.00", discount: "2.00" },
      { amount: "30.00", discount: "5.05" }, total: "120.00")

    assert_equal [ [ 2, :summary_discount ] ], rules(receipt)
    assert_match "the other lines' discounts together (5.00)", warnings(receipt).for(2).sole.message
  end

  test "beyond 0.10 of the others, or the others summing to nothing, is no warning" do
    receipt = receipt_with({ amount: "50.00", discount: "3.00" }, { amount: "40.00", discount: "2.00" },
      { amount: "30.00", discount: "5.11" }, total: "120.00")
    assert_empty rules(receipt)

    lone = receipt_with({ amount: "50.00", discount: "3.00" }, { amount: "40.00" }, total: "90.00")
    assert_empty rules(lone), "a two-line receipt with one discount: the other line's discounts sum to 0"
  end

  test "small discounts near each other are no summary: the others must sum to more than 0.10 too" do
    assert_empty rules(receipt_with({ amount: "50.00", discount: "0.11" }, { amount: "40.00", discount: "0.01" }, total: "90.00"))
    assert_empty rules(receipt_with({ amount: "50.00", discount: "0.15" }, { amount: "40.00", discount: "0.07" }, total: "90.00"))
    assert_empty rules(receipt_with({ amount: "50.00", discount: "0.20" }, { amount: "40.00", discount: "0.10" }, total: "90.00"))
  end

  test "a returned deposit whose unit price has the wrong sign gets the line-sum warning" do
    receipt = receipt_with({ quantity: "1", unit_price: "2.00", amount: "-2.00" }, { quantity: "1", unit_price: "-2.50", amount: "-2.50" })

    assert_equal [ [ 0, :line_sum ] ], rules(receipt)
  end

  test "a two-line receipt with equal discounts warns on both lines" do
    receipt = receipt_with({ amount: "50.00", discount: "3.00" }, { amount: "40.00", discount: "3.00" }, total: "90.00")

    assert_equal [ [ 0, :summary_discount ], [ 1, :summary_discount ] ], rules(receipt)
  end

  test "a balanced receipt with small discounts has no warning" do
    receipt = receipt_with({ amount: "20.00", discount: "0.10" }, { amount: "30.00", discount: "0.10" },
      { amount: "10.00", discount: "0.05" }, total: "60.00")

    assert_empty rules(receipt)
  end

  test "a discount about the Difference when the Difference is beyond ±0.10" do
    receipt = receipt_with({ amount: "50.00" }, { amount: "40.00", discount: "7.50" }, total: "97.45")

    assert_equal [ [ 1, :summary_discount ] ], rules(receipt)
    assert_match "the Difference (7.45)", warnings(receipt).all.sole.message
  end

  test "the Difference counts the adjustment, and within ±0.10 it is no reason" do
    with_adjustment = receipt_with({ amount: "50.00" }, { amount: "40.00", discount: "7.50" }, total: "90.00", adjustment: "-7.50")
    assert_equal [ [ 1, :summary_discount ] ], rules(with_adjustment), "Difference 7.50"

    adjusted = receipt_with({ amount: "50.00" }, { amount: "40.00", discount: "7.50" }, total: "82.50", adjustment: "-7.50")
    assert_empty rules(adjusted), "Difference 0"

    small = receipt_with({ amount: "50.00" }, { amount: "40.00", discount: "0.15" }, total: "90.10")
    assert_empty rules(small), "a Difference of 0.10 is not beyond ±0.10"
  end

  test "no total, an unreadable amount or adjustment: no Difference to compare with" do
    assert_empty rules(receipt_with({ amount: "50.00" }, { amount: "40.00", discount: "7.50" }))
    assert_empty rules(receipt_with({ amount: "5x" }, { amount: "40.00", discount: "7.50" }, total: "97.50"))
    assert_empty rules(receipt_with({ amount: "50.00" }, { amount: "40.00", discount: "7.50" }, total: "97.50", adjustment: "-1,2.0"))
  end

  test "a discount of 0.10 or less is never a summary" do
    receipt = receipt_with({ amount: "50.00", discount: "0.05" }, { amount: "40.00", discount: "0.10" }, total: "90.20")

    assert_empty rules(receipt)
  end

  # --- Adjustment lines --------------------------------------------------------------------------------

  test "an item named exactly Округлення or Знижка" do
    receipt = receipt_with({ name: "Хліб", amount: "30.00" }, { name: "Округлення", amount: "0.04" }, { name: "Знижка", amount: "-0.04" },
      { name: "Знижка на хліб", amount: "1.00" }, { name: "округлення", amount: "1.00" }, total: "32.00")

    assert_equal [ [ 1, :adjustment_line ], [ 2, :adjustment_line ] ], rules(receipt)
    assert_equal "“Округлення” is not an item. A discount printed for one item goes in that item's Discount; a discount for " \
      "the whole receipt or a kopeck rounding goes in the adjustment below the items.", warnings(receipt).for(1).sole.message
  end

  # --- What is checked ---------------------------------------------------------------------------------

  test "the index is the row's place on the form, and a row marked for removal is not checked" do
    receipt = receipt_with({ name: "Округлення", amount: "0.04" }, { name: "Знижка", amount: "-0.04" })
    receipt.items.first.mark_for_destruction

    assert_equal [ [ 1, :adjustment_line ] ], rules(receipt)
  end

  test "a card slip has no items to check" do
    receipt = receipt_with({ name: "Округлення", quantity: "2", unit_price: "1.00", amount: "5.00" }, kind: "card_slip", total: "5.00")

    assert_not warnings(receipt).any?
  end

  test "one line can carry several warnings" do
    receipt = receipt_with({ name: "Знижка", quantity: "1", unit_price: "1.00", amount: "5.00" })

    assert_equal [ [ 0, :line_sum ], [ 0, :adjustment_line ] ], rules(receipt)
  end
end
