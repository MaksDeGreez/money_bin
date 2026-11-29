require "test_helper"

class CategoryLinesTest < ActiveSupport::TestCase
  Entry = CategoryLines::Entry

  test "amounts are summed per category, in the order categories first appear, with the sign" do
    entries = [ Entry.new(category_id: 2, amount: BigDecimal("10.10")), Entry.new(category_id: nil, amount: BigDecimal("5")),
                Entry.new(category_id: 2, amount: BigDecimal("0.20")), Entry.new(category_id: 3, amount: BigDecimal("-1.50")) ]

    assert_equal [ { category_id: 2, amount: BigDecimal("-10.30") }, { category_id: nil, amount: BigDecimal("-5") },
                   { category_id: 3, amount: BigDecimal("1.50") } ], CategoryLines.build(entries, sign: -1)
    assert_equal BigDecimal("13.80"), CategoryLines.total(entries)
    assert CategoryLines.uncategorised?(CategoryLines.build(entries, sign: 1))
  end

  test "a category that sums to zero adds no line, and the lines always sum to the signed total" do
    entries = [ Entry.new(category_id: 1, amount: BigDecimal("0.10")), Entry.new(category_id: 1, amount: BigDecimal("-0.10")),
                Entry.new(category_id: 2, amount: BigDecimal("0.20")), Entry.new(category_id: 2, amount: BigDecimal("0.10")) ]
    lines = CategoryLines.build(entries, sign: -1)

    assert_equal [ { category_id: 2, amount: BigDecimal("-0.30") } ], lines
    assert_equal(-CategoryLines.total(entries), lines.sum { |line| line[:amount] })
    assert lines.all? { |line| line[:amount].is_a?(BigDecimal) }, "never a Float: 0.1 + 0.2 is exactly 0.3"
  end

  def lines(amounts, adjustment, sign: -1)
    entries = amounts.each_with_index.map { |amount, index| Entry.new(category_id: index + 1, amount: BigDecimal(amount)) }
    CategoryLines.build(entries, sign:, adjustment: BigDecimal(adjustment)).to_h { |line| [ line[:category_id], line[:amount] ] }
  end

  test "an adjustment is spread over the lines in proportion to their sums, before the sign" do
    assert_equal({ 1 => BigDecimal("-54.00"), 2 => BigDecimal("-36.00") }, lines(%w[60.00 40.00], "-10.00"))
    assert_equal({ 1 => BigDecimal("10.01"), 2 => BigDecimal("20.04") }, lines(%w[10.00 20.00], "0.05", sign: 1),
      "a rounding up: shares 1 and 3 kopecks toward zero, the kopeck left to the largest line")
  end

  test "the kopecks left after the shares go to the largest line, the first one on a tie" do
    assert_equal({ 1 => BigDecimal("33.32"), 2 => BigDecimal("33.32"), 3 => BigDecimal("-33.31") }.transform_values(&:abs),
      lines(%w[33.33 33.33 33.34], "-0.05").transform_values(&:abs))
    assert_equal({ 1 => BigDecimal("-49.99"), 2 => BigDecimal("-50.00") }, lines(%w[50.00 50.00], "-0.01"))
  end

  test "a line the spread brings to zero is dropped; a line that is not positive gets no share" do
    assert_equal({ 2 => BigDecimal("-0.01") }, lines(%w[0.01 0.01], "-0.01"))
    assert_equal({ 1 => BigDecimal("-99.00"), 2 => BigDecimal("2.50") }, lines(%w[100.00 -2.50], "-1.00"))
    assert_equal({ 2 => BigDecimal("-10.00") }, lines(%w[0.00 10.00], "0.00"), "no adjustment: nothing changes")
  end

  test "an adjustment with no positive line, or one that takes a line below zero, cannot be spread" do
    error = assert_raises(CategoryLines::Unspreadable) { lines(%w[-2.50], "-0.05") }
    assert_equal "no line has a positive amount to take the adjustment", error.message
    assert_raises(CategoryLines::Unspreadable) { lines(%w[0.00 -1.00], "0.01") }
    error = assert_raises(CategoryLines::Unspreadable) { lines(%w[1.00], "-2.00") }
    assert_equal "the adjustment would take a line below zero", error.message
    assert_raises(CategoryLines::Unspreadable, "the kopeck left would take one below zero") { lines(%w[0.01 0.01 0.01], "-0.04") }
    # 2.99 over three lines of 1.00: 0.99 each toward zero, the 2 kopecks left to the first line take it to -0.01,
    # although the booked total (0.01) is still positive and another split would book it.
    error = assert_raises(CategoryLines::Unspreadable) { lines(%w[1.00 1.00 1.00], "-2.99") }
    assert_equal "the adjustment would take a line below zero", error.message
    assert_equal({}, lines(%w[1.00 2.00], "-3.00"), "every line brought to exactly zero is dropped")
  end

  test "the spread is exact: the lines sum to the signed total plus the adjustment, in BigDecimal" do
    [ [ %w[12.34 56.78 0.99 -1.50], "-7.77" ], [ %w[0.07 0.11 0.13], "0.10" ], [ %w[999.99 0.01], "-0.10" ] ].each do |amounts, adjustment|
      [ -1, 1 ].each do |sign|
        result = lines(amounts, adjustment, sign:)
        expected = sign * (amounts.sum { |amount| BigDecimal(amount) } + BigDecimal(adjustment))
        assert_equal expected, result.values.sum(BigDecimal("0")), "#{amounts} #{adjustment} #{sign}"
        assert result.values.all? { |amount| amount.is_a?(BigDecimal) && (amount * 100).frac.zero? }
      end
    end
    assert_raises(ArgumentError, "more than two places is never rounded") { lines(%w[1.005], "-0.01") }
  end

  test "the sign must be 1 or -1" do
    assert_raises(ArgumentError) { CategoryLines.build([], sign: 0) }
  end
end
