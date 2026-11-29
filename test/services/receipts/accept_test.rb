require "test_helper"

class Receipts::AcceptTest < ActiveSupport::TestCase
  def accept(receipt, **options)
    Receipts::Accept.call(receipt, **options)
  end

  def line_summary(transaction)
    transaction.lines.reload.map { |line| [ line.category&.slug, line.amount ] }
  end

  test "books a new expense with one line per category" do
    receipt = receipts(:corner_receipt)
    transaction = nil

    assert_difference -> { Transaction.count }, 1 do
      transaction = accept(receipt, account: accounts(:card_uah))
    end

    assert_equal BigDecimal("-152.50"), transaction.amount
    assert_equal accounts(:card_uah), transaction.account
    assert transaction.from_receipt?
    assert_equal Date.new(2026, 10, 8), transaction.occurred_on
    assert_equal receipt.issued_at, transaction.occurred_at
    assert_equal "Corner Shop", transaction.merchant
    # Water 60.00 and the deposit -2.50 are groceries; the sandwich has only a suggestion.
    assert_equal [ [ "groceries/groceries", BigDecimal("-57.50") ], [ nil, BigDecimal("-95.00") ] ], line_summary(transaction)
    assert transaction.needs_review?
    assert receipt.reload.reviewed?
    assert_equal transaction, receipt.ledger_transaction
  end

  test "a suggested category is not used until it is copied to category" do
    transaction = accept(receipts(:corner_receipt), account: accounts(:card_uah))

    assert_nil transaction.lines.find_by(amount: BigDecimal("-95")).category
  end

  test "the transaction is confirmed when every line has a category" do
    receipt_items(:corner_sandwich).update!(category: categories(:takeaway))

    transaction = accept(receipts(:corner_receipt), account: accounts(:card_uah))

    assert transaction.confirmed?
    assert_equal [ [ "groceries/groceries", BigDecimal("-57.50") ], [ "eating-out/takeaway-fast-food", BigDecimal("-95.00") ] ],
      line_summary(transaction)
  end

  test "items that do not sum to the printed total are booked, but need review" do
    receipt = receipts(:corner_receipt)
    receipt_items(:corner_sandwich).update!(category: categories(:takeaway))
    receipt.update!(total: "160.00") # OCR skipped a 7.50 line

    transaction = accept(receipt, account: accounts(:card_uah))

    assert_equal BigDecimal("-152.50"), transaction.amount
    assert transaction.needs_review?
    assert_equal BigDecimal("7.50"), receipt.reload.total_difference
    assert_not receipt.items_match_total?
  end

  test "an unknown total does not hold up a categorised receipt" do
    receipt = receipts(:corner_receipt)
    receipt_items(:corner_sandwich).update!(category: categories(:takeaway))
    receipt.update!(total: nil)

    assert accept(receipt, account: accounts(:card_uah)).confirmed?
    assert_nil receipt.total_difference
    assert receipt.items_match_total?
  end

  test "a new expense books the items with the adjustment spread over its lines" do
    receipt = receipts(:corner_receipt)
    receipt.update!(total: "150.00", adjustment_amount: "-2.50", adjustment_kind: "discount")

    transaction = accept(receipt, account: accounts(:card_uah))

    assert_equal BigDecimal("-150.00"), transaction.amount
    # 2.50 over 57.50 and 95.00: 0.94 and 1.55 toward zero, the kopeck left to the larger line.
    assert_equal [ [ "groceries/groceries", BigDecimal("-56.56") ], [ nil, BigDecimal("-93.44") ] ], line_summary(transaction)
    assert_equal [ "a line has no category" ], Receipts::Accept.review_reasons(receipt.reload, transaction.lines.map { |line| { category_id: line.category_id } })
  end

  test "the printed total is compared with the items and the adjustment" do
    receipt = receipts(:corner_receipt)
    receipt_items(:corner_sandwich).update!(category: categories(:takeaway))
    receipt.update!(adjustment_amount: "-2.50", adjustment_kind: "discount")

    transaction = accept(receipt, account: accounts(:card_uah))

    assert transaction.needs_review?
    assert_equal [ "the items with the adjustment sum to 150.0, not to the printed total 152.5" ],
      Receipts::Accept.review_reasons(receipt.reload, [ { category_id: 1 } ])
  end

  test "accepting again spreads the adjustment and must still match the booked amount" do
    receipt = receipts(:market_receipt)
    receipt_items(:market_soap).update!(amount: "250.05")
    receipt.update!(adjustment_amount: "-0.05", adjustment_kind: "rounding")

    transaction = accept(receipt)

    # 0.05 over 1000.40 and 250.05: 4 and 0 kopecks, the kopeck left to the larger line.
    assert_equal [ [ "groceries/groceries", BigDecimal("-1000.35") ], [ "household-shopping/household-supplies", BigDecimal("-250.05") ] ],
      line_summary(transaction)
    assert_equal BigDecimal("-1250.40"), transaction.amount

    receipt.update!(adjustment_amount: "-0.10")
    error = assert_raises(Receipts::Accept::TotalMismatch) { accept(receipt) }
    assert_equal "the items with the adjustment sum to 1250.35 but the transaction amount is -1250.4", error.message
  end

  test "an adjustment that would take a line below zero is refused and books nothing" do
    receipt = receipts(:corner_receipt)
    receipt_items(:corner_water).update!(amount: "0.01", unit_price: nil, quantity: nil)
    receipt_items(:corner_sandwich).update!(amount: "0.01", category: categories(:takeaway))
    receipt_items(:corner_deposit).update!(amount: "0.01", unit_price: nil, category: categories(:cafes))
    receipt.update!(total: "0.01", adjustment_amount: "-0.02", adjustment_kind: "discount")

    error = assert_no_difference("Transaction.count") do
      assert_raises(Receipts::Accept::AdjustmentNotSpreadable) { accept(receipt, account: accounts(:card_uah)) }
    end
    assert_equal "the receipt's discount of -0.02 cannot be spread over its lines: the adjustment would take a line below zero",
      error.message
    assert receipt.reload.extracted?
  end

  test "accepting again with a total that differs moves the transaction to needs_review" do
    receipt = receipts(:market_receipt)
    receipt.update!(total: "1300.40")

    assert accept(receipt).needs_review?
  end

  test "accepting a receipt whose transaction is a draft ends the draft" do
    transactions(:market_split).update!(status: :draft)

    assert accept(receipts(:market_receipt)).confirmed?
  end

  test "a category whose items are a refund gives a line of the opposite sign" do
    receipt_items(:corner_deposit).update!(category: categories(:household_supplies))

    transaction = accept(receipts(:corner_receipt), account: accounts(:card_uah))

    assert_includes line_summary(transaction), [ "household-shopping/household-supplies", BigDecimal("2.50") ]
    assert_equal transaction.amount, transaction.lines.sum(:amount)
  end

  test "a category whose items sum to zero adds no line" do
    receipts(:corner_receipt).items.create!(position: 4, name: "Free bag", amount: 0, category: categories(:household_supplies))

    transaction = accept(receipts(:corner_receipt), account: accounts(:card_uah))

    assert_equal 2, transaction.lines.count
  end

  test "accepting twice gives the same result" do
    receipt = receipts(:corner_receipt)
    first = accept(receipt, account: accounts(:card_uah))
    before = line_summary(first)

    second = nil
    assert_no_difference [ "Transaction.count", "TransactionLine.count" ] do
      second = accept(receipt.reload)
    end

    assert_equal first, second
    assert_equal before, line_summary(second)
  end

  test "accepting a linked receipt again replaces the lines" do
    receipt = receipts(:market_receipt)
    receipt_items(:market_soap).update!(category: categories(:groceries))

    transaction = accept(receipt)

    assert_equal transactions(:market_split), transaction
    assert_equal [ [ "groceries/groceries", BigDecimal("-1250.40") ] ], line_summary(transaction)
    assert transaction.confirmed?
  end

  test "accepting again works after the transaction was edited elsewhere" do
    receipt = receipts(:market_receipt)
    receipt.ledger_transaction # an old copy in the association cache
    Transaction.find(transactions(:market_split).id).update!(comment: "Edited in another tab")

    transaction = accept(receipt)

    assert_equal "Edited in another tab", transaction.comment
    assert_equal 2, transaction.lock_version
  end

  test "lines on a linked income carry its positive sign" do
    # Booked from a receipt before booking records existed (Accept no longer links an income).
    refund = Transaction.create!(account: accounts(:card_uah), amount: "152.50", occurred_on: Date.new(2026, 10, 9), source: :receipt,
                                 lines_attributes: [ { amount: "152.50" } ])
    receipt = receipts(:corner_receipt)
    receipt.update!(ledger_transaction: refund)

    accept(receipt)

    assert_equal [ [ "groceries/groceries", BigDecimal("57.50") ], [ nil, BigDecimal("95.00") ] ], line_summary(refund)
    assert refund.reload.needs_review?
  end

  test "a linked receipt whose items do not match the amount changes nothing" do
    receipt = receipts(:market_receipt)
    receipt.update_column(:status, "extracted")
    receipt_items(:market_soap).update!(amount: "200.00")
    before = line_summary(transactions(:market_split))

    error = assert_raises(Receipts::Accept::TotalMismatch) { accept(receipt) }

    assert_equal BigDecimal("1200.40"), error.items_total
    assert_equal BigDecimal("-1250.40"), error.transaction_amount
    assert_equal "the items sum to 1200.4 but the transaction amount is -1250.4", error.message
    assert_equal before, line_summary(transactions(:market_split))
    assert receipt.reload.extracted?
  end

  test "a linked receipt refuses a different account" do
    error = assert_raises(Receipts::Accept::AccountMismatch) { accept(receipts(:market_receipt), account: accounts(:cash_uah)) }
    assert_equal "the receipt is already booked on Everyday card, not on Cash wallet", error.message
    assert accept(receipts(:market_receipt), account: accounts(:card_uah))
  end

  test "a receipt linked to a transfer leg is refused" do
    receipt = receipts(:corner_receipt)
    receipt.update_column(:transaction_id, transactions(:withdrawal_out).id)

    error = assert_raises(Receipts::Accept::NotAcceptable) { accept(receipt) }
    assert_equal "the receipt is linked to a transfer leg", error.message
  end

  test "a receipt without a transaction needs an account" do
    assert_no_difference -> { Transaction.count } do
      assert_raises(Receipts::Accept::AccountRequired) { accept(receipts(:corner_receipt)) }
    end
    assert receipts(:corner_receipt).reload.extracted?
  end

  test "the receipt currency must be the account currency" do
    error = assert_raises(Receipts::Accept::CurrencyMismatch) { accept(receipts(:corner_receipt), account: accounts(:savings_usd)) }
    assert_equal "the receipt is in UAH but Savings USD is in USD", error.message
  end

  test "an unknown receipt currency books on any account" do
    receipts(:corner_receipt).update!(currency: nil)

    assert_equal accounts(:savings_usd), accept(receipts(:corner_receipt), account: accounts(:savings_usd)).account
  end

  test "occurred_on is the Kyiv date of issued_at" do
    receipt = receipts(:corner_receipt)
    receipt.update!(issued_at: Time.utc(2026, 10, 8, 22, 30)) # 01:30 on 9 October in Kyiv

    assert_equal Date.new(2026, 10, 9), accept(receipt, account: accounts(:card_uah)).occurred_on
  end

  test "occurred_on is today when issued_at is unknown" do
    receipt = receipts(:corner_receipt)
    receipt.update!(issued_at: nil)

    travel_to Time.utc(2026, 11, 1, 22, 30) do # already 2 November in Kyiv
      transaction = accept(receipt, account: accounts(:card_uah))

      assert_equal Date.new(2026, 11, 2), transaction.occurred_on
      assert_nil transaction.occurred_at
    end
  end

  test "receipts without an OCR result are refused" do
    %w[uploaded processing failed].each do |status|
      receipt = receipts(:corner_receipt)
      receipt.update_column(:status, status)

      error = assert_raises(Receipts::Accept::NotAcceptable, status) { accept(receipt, account: accounts(:card_uah)) }
      assert_equal "a receipt in status #{status} cannot be accepted (it must be extracted or reviewed)", error.message
    end
  end

  test "a receipt with no items is refused" do
    receipt = receipts(:new_receipt)
    receipt.update_column(:status, "extracted")

    error = assert_raises(Receipts::Accept::NotAcceptable) { accept(receipt, account: accounts(:card_uah)) }
    assert_equal "the receipt has no items", error.message
  end

  test "items that sum to zero or less cannot be booked as an expense" do
    receipt = receipts(:corner_receipt)
    receipt.items.where.not(id: receipt_items(:corner_deposit)).delete_all

    error = assert_raises(Receipts::Accept::NothingToBook) { accept(receipt, account: accounts(:card_uah)) }
    assert_equal "the items sum to -2.5, so there is no expense to book", error.message
  end

  test "a new expense gets the payee named on the receipt, created when it is new" do
    transaction = nil

    assert_difference -> { Payee.count }, 1 do
      transaction = accept(receipts(:corner_receipt), account: accounts(:card_uah))
    end

    assert_equal "Corner Shop", transaction.reload.payee.name
  end

  test "an existing payee with the same normalised name is reused" do
    receipts(:corner_receipt).update!(merchant_name: "  EXAMPLE   market ")

    assert_no_difference -> { Payee.count } do
      assert_equal payees(:example_market), accept(receipts(:corner_receipt), account: accounts(:card_uah)).payee
    end
  end

  test "a blank merchant name creates no payee" do
    [ nil, "", "   " ].each do |merchant_name|
      receipt = receipts(:corner_receipt)
      receipt.update!(merchant_name:)
      receipt.ledger_transaction&.destroy!

      assert_no_difference -> { Payee.count }, merchant_name.inspect do
        assert_nil accept(receipt.reload, account: accounts(:card_uah)).payee
      end
    end
  end

  test "accepting twice creates one payee" do
    receipt = receipts(:corner_receipt)

    assert_difference -> { Payee.count }, 1 do
      accept(receipt, account: accounts(:card_uah))
      accept(receipt.reload)
    end
  end

  test "a linked transaction keeps the payee it already has" do
    transactions(:market_split).update!(payee: payees(:corner_cafe))

    assert_no_difference -> { Payee.count } do
      assert_equal payees(:corner_cafe), accept(receipts(:market_receipt)).reload.payee
    end
  end

  test "a linked transaction without a payee gets the receipt's one" do
    transactions(:market_split).update!(payee: nil)

    assert_equal payees(:example_market), accept(receipts(:market_receipt)).reload.payee
  end

  test "a failed acceptance creates no payee" do
    receipt = receipts(:corner_receipt)
    # The receipt loses its photo, so saving it as reviewed fails after the payee and the transaction exist.
    ActiveStorage::Attachment.where(record: receipt).delete_all

    assert_no_difference [ "Payee.count", "Transaction.count" ] do
      assert_raises(ActiveRecord::RecordInvalid) { accept(receipt.reload, account: accounts(:card_uah)) }
    end
  end

  test "every refusal is a Receipts::Accept::Error" do
    [ Receipts::Accept::NotAcceptable, Receipts::Accept::AccountRequired, Receipts::Accept::CurrencyMismatch,
      Receipts::Accept::NothingToBook, Receipts::Accept::TotalMismatch, Receipts::Accept::AccountMismatch,
      Receipts::Accept::NotLinkable, Receipts::Accept::AlreadyLinked, Receipts::Accept::TransactionChanged,
      Receipts::Accept::LinkGone ].each do |error|
      assert_operator error, :<, Receipts::Accept::Error
    end
  end

  # --- Card slips -------------------------------------------------------------------------------------------

  def slip(category: nil, total: "640.00")
    receipt = receipts(:corner_receipt)
    receipt.items.delete_all
    receipt.update!(kind: :card_slip, card_last4: "4242", total:, category:)
    receipt.reload
  end

  test "a card slip is booked as one line: its total in its category" do
    transaction = accept(slip(category: categories(:cafes)), account: accounts(:card_uah))

    assert_equal BigDecimal("-640.00"), transaction.amount
    assert_equal [ [ "eating-out/cafes-bars-restaurants", BigDecimal("-640.00") ] ], line_summary(transaction)
    assert transaction.confirmed?
    assert receipts(:corner_receipt).reload.reviewed?
  end

  test "a card slip without a category is booked with an uncategorised line and needs review" do
    receipt = slip
    transaction = accept(receipt, account: accounts(:card_uah))

    assert_equal [ [ nil, BigDecimal("-640.00") ] ], line_summary(transaction)
    assert transaction.needs_review?
    assert_equal [ "a line has no category" ], Receipts::Accept.review_reasons(receipt, transaction.lines.map { |line| { category_id: line.category_id } })
  end

  test "a card slip with items is refused and books nothing" do
    receipt = receipts(:corner_receipt)
    receipt.update!(kind: :card_slip)

    assert_no_difference -> { Transaction.count } do
      error = assert_raises(Receipts::Accept::NotAcceptable) { accept(receipt, account: accounts(:card_uah)) }
      assert_equal "a card slip is booked from its total, but this one has 3 item(s): remove them or make it a fiscal receipt", error.message
    end
    assert receipt.reload.extracted?
  end

  test "a card slip without a total, or with a total of zero or less, is refused" do
    assert_raises(Receipts::Accept::NotAcceptable) { accept(slip(total: nil), account: accounts(:card_uah)) }
    error = assert_raises(Receipts::Accept::NothingToBook) { accept(slip(total: "0"), account: accounts(:card_uah)) }
    assert_equal "the slip's total is 0.0, so there is no expense to book", error.message
  end

  test "a card slip accepted again keeps its amount and takes a new category" do
    receipt = slip(category: categories(:cafes))
    transaction = accept(receipt, account: accounts(:card_uah))
    receipt.update!(category: categories(:takeaway))

    assert_equal transaction, accept(receipt.reload)
    assert_equal [ [ "eating-out/takeaway-fast-food", BigDecimal("-640.00") ] ], line_summary(transaction)

    receipt.update!(total: "650.00")
    error = assert_raises(Receipts::Accept::TotalMismatch) { accept(receipt.reload) }
    assert_equal "the slip's total is 650.0 but the transaction amount is -640.0", error.message
  end

  test "a printed total is not compared with items for a slip" do
    assert_empty Receipts::Accept.review_reasons(slip(category: categories(:cafes)), [ { category_id: 1 } ])
  end
end
