# What looks wrong in the review form's items, as warnings that never block a save, an accept or "Save as ground
# truth" (docs/domain.md, "Review", "The line checks"). Computed from the values the form shows: the saved ones on a
# fresh page, the typed ones after a refused save (read as typed, through MoneyInput).
#
#   warnings = Receipt::ReviewWarnings.new(receipt, items) # items: the form's rows, in order
#   warnings.any?
#   warnings.all         # => [Warning(index:, item:, rule:, message:)], by row
#   warnings.for(index)  # the warnings of the row at that index of `items`
#
# Rules, in BigDecimal only:
# - :line_sum: a line with a quantity and a unit price where |quantity × unit_price − discount − amount| > 0.01.
# - :summary_discount: a line whose discount is more than 0.10 and within 0.10 of the other lines' discounts
#   together (that sum positive), or within 0.10 of the Difference when the Difference is beyond ±0.10. A receipt's
#   printed discount summary differs from the per-line discounts by a few kopecks, so equality would miss it.
# - :adjustment_line: an item named exactly one of Receipt::ADJUSTMENT_LINE_NAMES.
#
# The Difference is the form's, from the values as typed (the total minus the items and the adjustment). A blank or
# unreadable value gives no warning for the rule that needs it; a blank discount is 0, as the save stores it. Rows
# marked for removal are left out, and a card slip has no items to check.
class Receipt::ReviewWarnings
  Warning = Data.define(:index, :item, :rule, :message)

  LINE_TOLERANCE = BigDecimal("0.01")
  DISCOUNT_TOLERANCE = BigDecimal("0.10")
  ADJUSTMENT_LINE_MESSAGE = "A discount printed for one item goes in that item's Discount; a discount for the whole " \
    "receipt or a kopeck rounding goes in the adjustment below the items.".freeze

  def initialize(receipt, items = receipt.items.to_a)
    @receipt = receipt
    @rows = items.each_with_index.reject { |item, _| item.marked_for_destruction? }
  end

  def any?
    all.any?
  end

  def all
    @all ||= @receipt.card_slip? ? [] : @rows.flat_map { |item, index| row_warnings(item, index) }
  end

  def for(index)
    all.select { |warning| warning.index == index }
  end

  private
    def row_warnings(item, index)
      [ line_sum(item), summary_discount(item, index), adjustment_line(item) ].compact
        .map { |rule, message| Warning.new(index:, item:, rule:, message:) }
    end

    def line_sum(item)
      quantity, unit_price, amount = number(item, :quantity), number(item, :unit_price), number(item, :amount)
      discount = discount(item)
      return unless quantity && unit_price && amount && discount

      computed = quantity * unit_price - discount
      return if (computed - amount).abs <= LINE_TOLERANCE

      [ :line_sum, "Quantity × unit price − discount is #{text(computed)}, not the amount #{text(amount)}." ]
    end

    def summary_discount(item, index)
      discount = discount(item)
      return unless discount && discount > DISCOUNT_TOLERANCE

      others = other_discounts(index)
      if others && others > DISCOUNT_TOLERANCE && near?(discount, others)
        [ :summary_discount, "This discount is about the other lines' discounts together (#{text(others)}): it may be " \
          "the receipt's printed discount summary. #{ADJUSTMENT_LINE_MESSAGE}" ]
      elsif difference && difference.abs > DISCOUNT_TOLERANCE && near?(discount, difference)
        [ :summary_discount, "This discount is about the Difference (#{text(difference)}): it may be a discount for " \
          "the whole receipt. #{ADJUSTMENT_LINE_MESSAGE}" ]
      end
    end

    def adjustment_line(item)
      [ :adjustment_line, "“#{item.name}” is not an item. #{ADJUSTMENT_LINE_MESSAGE}" ] if Receipt::ADJUSTMENT_LINE_NAMES.key?(item.name)
    end

    def near?(one, other)
      (one - other).abs <= DISCOUNT_TOLERANCE
    end

    # The other kept lines' discounts together, or nil when one of them cannot be read.
    def other_discounts(index)
      discounts = @rows.reject { |_, row_index| row_index == index }.map { |item, _| discount(item) }
      discounts.sum(BigDecimal("0")) unless discounts.include?(nil)
    end

    # The total minus the items and the adjustment, or nil when one of them is blank or cannot be read (a blank
    # item amount counts as 0, as in the footer).
    def difference
      return @difference if defined?(@difference)

      @difference = begin
        total = number(@receipt, :total)
        amounts = @rows.map { |item, _| blank?(item, :amount) ? BigDecimal("0") : number(item, :amount) }
        adjustment = blank?(@receipt, :adjustment_amount) ? BigDecimal("0") : number(@receipt, :adjustment_amount)
        total - amounts.sum(BigDecimal("0")) - adjustment if total && adjustment && !amounts.include?(nil)
      end
    end

    def discount(item)
      blank?(item, :discount) ? BigDecimal("0") : number(item, :discount)
    end

    def blank?(record, field)
      record.read_attribute_before_type_cast(field.to_s).to_s.strip.empty?
    end

    # The value as the form shows it, as a BigDecimal: nil when it is blank or not a plain decimal. Read before the
    # type cast, since Rails casts unreadable text to 0.
    def number(record, field)
      raw = record.read_attribute_before_type_cast(field.to_s)
      case raw
      when BigDecimal then raw
      when Integer then BigDecimal(raw)
      when String
        text = MoneyInput.normalize(raw)
        BigDecimal(text) if text.present?
      end
    end

    # Exact, with at least two places: 12.50, 3.335 (a quantity of three places times a price), never rounded.
    def text(number)
      whole, fraction = number.abs.to_s("F").split(".")
      "#{'-' if number.negative?}#{whole}.#{fraction.to_s.sub(/0+\z/, '').ljust(2, '0')}"
    end
end
