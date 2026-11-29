# The rule that turns a list of amounts with categories into a transaction's lines: one line per category,
# the amounts of that category summed (docs/domain.md, "Acceptance"). Receipt acceptance (the items of a
# receipt, or the one total of a card slip) and manual entry (the rows a person typed) both book through it.
#
#   CategoryLines.build(items, sign: -1)
#   # => [{ category_id: 3, amount: -57.5 }, { category_id: nil, amount: -95.0 }]
#   CategoryLines.build(items, sign: -1, adjustment: BigDecimal("-0.05"))  # a receipt's rounding, spread
#
# - Each entry responds to `category_id` and `amount` (a BigDecimal; nil counts as zero). Entries without a
#   category form one line with no category.
# - Lines come in the order their categories first appear.
# - A category whose amounts sum to zero (a free item) adds no line; one that sums below zero (a deposit
#   returned) gives a line of the opposite sign.
# - `adjustment` (a receipt's discount or rounding, Receipt#adjustment) is spread over the lines whose sum is
#   positive, after the sums and before the sign: each gets a share in proportion to its sum, in whole kopecks
#   rounded toward zero, and the kopecks left go to the largest of them (the first on a tie). Lines whose sum is
#   not positive get no share; a line the spread brings to exactly zero is dropped. Integer arithmetic on
#   hundredths, so the shares sum to the adjustment exactly. Unspreadable when the adjustment is not zero and
#   no line has a positive sum, or when the spread would take a line below zero.
# - `sign` is -1 for an expense, 1 for an income; the line amounts carry it.
#
# Plain BigDecimal arithmetic: nothing is rounded, and the lines always sum to
# `sign * (total(entries) + adjustment)`.
module CategoryLines
  # One amount with its category, for callers that have no record to pass.
  Entry = Data.define(:category_id, :amount)

  # The adjustment cannot be spread over the lines.
  class Unspreadable < StandardError; end

  HUNDRED = 100

  module_function

  # The sum of the entries' amounts, as a BigDecimal.
  def total(entries)
    entries.sum(BigDecimal("0")) { |entry| entry.amount || 0 }
  end

  # The line attributes, ready for `lines_attributes`.
  def build(entries, sign:, adjustment: 0)
    raise ArgumentError, "sign must be 1 or -1" unless [ 1, -1 ].include?(sign)

    sums = entries.group_by(&:category_id).map { |category_id, group| [ category_id, total(group) ] }
    sums = spread(sums, BigDecimal(adjustment.to_s)) unless adjustment.zero?
    sums.filter_map { |category_id, sum| { category_id:, amount: sign * sum } unless sum.zero? }
  end

  # The sums with the adjustment's shares added.
  def spread(sums, adjustment)
    positive = sums.each_index.select { |index| sums[index].last.positive? }
    raise Unspreadable, "no line has a positive amount to take the adjustment" if positive.empty?

    cents = sums.to_h { |category_id, sum| [ category_id, hundredths(sum) ] }
    weights = positive.map { |index| cents[sums[index].first] }
    whole = weights.sum
    magnitude = hundredths(adjustment.abs)
    shares = weights.map { |weight| magnitude * weight / whole }
    largest = weights.index(weights.max)
    shares[largest] += magnitude - shares.sum
    direction = adjustment.negative? ? -1 : 1

    result = sums.map(&:dup)
    positive.each_with_index do |index, position|
      value = weights[position] + direction * shares[position]
      raise Unspreadable, "the adjustment would take a line below zero" if value.negative?

      result[index][1] = BigDecimal(value) / HUNDRED
    end
    result
  end

  # An amount in whole hundredths (an Integer); more places than two is a bug, never rounded.
  def hundredths(amount)
    value = amount * HUNDRED
    raise ArgumentError, "an amount has more than two decimal places" unless value.frac.zero?

    value.to_i
  end

  # True when a line has no category: the transaction then needs a person's review.
  def uncategorised?(lines)
    lines.any? { |line| line[:category_id].nil? }
  end
end
