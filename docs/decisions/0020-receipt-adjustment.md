# 0020. A receipt-level adjustment: a discount or a rounding of the whole receipt

Status: accepted.

## Context

Some receipts print, below the items, an amount that belongs to no item: a discount on the whole purchase (a
loyalty card, a coupon) or the register's rounding of the amount to a coin (cash totals are rounded to 10
kopecks). The receipt's total is then the items' sum plus that amount. The app had no place for it, so a person
labelling a receipt typed it as an item line named "Округлення" (rounding) or "Знижка" (discount), in the
receipt's items and in its manual ground truth, where such lines got a category like any item.

Those lines are wrong in three ways: they are scored as items by the OCR evaluation (a model that reads the
rounding as an item gets credit, one that leaves it out is penalised for an item that is not one), they get a
category in the item categoriser's ground truth although they have none, and on acceptance they become a
separate category line, or land in one, in the ledger.

## Decision

### A field of the receipt, not an item line

The receipt gets `adjustment_amount` and `adjustment_kind`, and **total = items + adjustment**. The items stay
what was bought; the adjustment is said once, for the receipt. Every figure that compares the items with the
total takes it in (`Receipt#booking_total`, `total_difference`, `items_match_total?`, the review footer, the
read-only page, the link candidates, the duplicate check, `Accept.review_reasons`); `items_total` stays the
items' sum, in the app and in the API.

Rejected: keeping item lines with a flag (every reader of items would have to skip them: the evaluation, the
categoriser, the label memory, the API, the booking), and a table of adjustments per receipt (no receipt seen
prints more than one, and one amount is what the form, the footer and the ground truth need).

### One signed amount with a kind

`adjustment_amount` is one signed `decimal(15, 2)`, 0 when there is none (never null, so every sum adds it
without a case), and `adjustment_kind` is `discount` or `rounding`, null exactly when the amount is 0. A
discount is negative; a typed positive discount is an error, never negated for the person, because a sign the
app guesses is a sign nobody checked. A rounding is within ±0.10 either way: a larger one is a typing error or
something else. A card slip has none (no items to adjust; its total is its one line). The model validates the
rules and the database checks them again.

Rejected: two amounts (a discount and a rounding at once: not seen on a real receipt, and the form, the
document and the spread would carry a second field for nothing), and an unsigned amount with the sign taken
from the kind (a rounding goes both ways).

### Booking: the adjustment is spread over the lines

A transaction's lines are the items summed per category (`CategoryLines`), and they must sum to the amount
booked. With an adjustment, `CategoryLines.build(entries, sign:, adjustment:)` spreads it over the lines with a
positive sum, in proportion to them, after the sums and before the sign: each share in whole kopecks rounded
toward zero (integer arithmetic on hundredths, on magnitudes with the adjustment's sign put back: exact), and
the kopecks left to the largest of those lines (the first on a tie). A line with a sum of zero or less gets no
share (a deposit returned is not discounted); a line that ends at exactly zero is dropped. It is refused
(`Receipts::Accept::AdjustmentNotSpreadable`) when the adjustment is not zero and no line has a positive sum, or
when a line would go below zero. The lines then sum to items + adjustment: the amount of a new expense, and the
figure a linked or already booked transaction's amount must equal (`TotalMismatch` otherwise, as before).

The rule can refuse a booking another split would allow: when the adjustment takes almost the whole booked total
(three lines of 1.00 with a discount of 2.99 leave 0.01), the kopecks left after the shares can take the largest
line below zero, and the booking is refused although some split exists. The refusal says so. This is accepted: a
receipt whose discount leaves a few kopecks is rare and is corrected by hand, and a rule that searched for any
split that fits would be harder to explain and to check than the one used.

Why in proportion: a discount on the whole receipt lowers what each category cost, and the reports per category
should say so; a rounding of a few kopecks barely moves anything either way. Rejected: the whole adjustment on
the largest line (simple, but a large discount would make one category look cheaper than it was and the others
dearer), and a line of its own (a category for "rounding" or "discount" would put the adjustment in the
reports as spending of its own, and a discount as negative spending).

### Ground-truth documents, version 3

The adjustment is part of what the receipt says, so the ground-truth document gets it: schema version 3 =
version 2 + `adjustment_amount` (a money string, `"0.00"` when none) and `adjustment_kind`, with the same rules.
Reading upgrades one version at a time (1 → 2 → 3), so every stored record reads as version 3 and no stored row
is rewritten by reading it (`docs/decisions/0010-receipt-ground-truth.md`). Every writer writes version 3. The
import from saved tax-service files writes no adjustment: the file format is implemented from documentation and
unconfirmed, and its rounding field is not read until a real file shows it. "Save as ground truth" treats a
record that reads the same as unchanged, whatever version it is stored in: re-saving what a person already
saved must not rewrite it (or clear its check) only because the shape grew.

### Converting the lines that exist

`bin/rails "receipts:convert_adjustment_lines[REPORT_DIR]"` (`Receipts::ConvertAdjustmentLines`) moves the
existing lines named exactly "Округлення" or "Знижка" into the adjustment, in the receipt and in its manual
ground truth, one receipt per database transaction, under the locks the review form takes (the receipt row,
then its manual record). The receipt goes through the model, so its `lock_version` moves and an open form goes
stale instead of writing the line back. The manual record gets its new document and version 3, and nothing
else: what pre-filled it, its categories, its check and `updated_at` stay. This is the one exception to "a
manual record changes only by saving it again": what the person read is the same, only where the amount sits
changes, and asking a person to re-save every record would ask them to confirm a diff they did not make.

It refuses the whole receipt (both copies untouched, the reason in the report) when either copy breaks a rule
about the line: a card slip (first), more than one such line, an amount that is null or unreadable, a quantity, a unit price or a
discount on the line, an adjustment already there, no other item left, a card slip, a rounding beyond ±0.10, a
discount that is not negative, or a converted copy that would not be valid. A refused receipt is for a person
to look at; converting half of it would make the two copies disagree in a way nobody chose. A receipt that is
booked, not `extracted`, or has OCR queued, running or held in a batch keeps its own copy (a booked receipt
changes through "Accept again" only, and OCR is about to replace the items), while its ground truth is still
converted: the ground truth is what the evaluation reads, and it is not booked. A line of amount zero is just
removed. A tax-service record with such a line is reported and never changed (it is what the file says). The
report file stays outside git (it lists amounts) and is written as the run goes: each receipt's line is flushed
before its transaction commits, and the file is never removed, so a run that stops partway leaves a true record
of what moved. The console says counts and receipt ids only. Names that are like the two but not exactly them
(another case, punctuation, look-alike letters) are never converted, only listed as near misses: guessing would
move an item that may really be one.

### The migration's rollback refuses

The migration adds the two columns and their checks. Its `down` refuses (`ActiveRecord::IrreversibleMigration`)
while any receipt has an adjustment or any ground-truth record is of version 3: the code before this change
would drop the amounts (and the receipts would no longer sum to their totals) and call the version 3 records
invalid. The pattern is the one of `20261118160000_add_labelling_fields.rb`.

## Consequences

- A receipt's discount or rounding is entered once, in its own field under the items; the footer's difference
  takes it in, and booking spreads it, so the ledger never gets a "rounding" category line.
- The OCR evaluation and the item categoriser's ground truth stop counting the adjustment as an item once the
  conversion has run; the OCR model still reads such a line as an item (the OCR contract has no adjustment, and
  its prompt and post-processing are unchanged), which is now visible as an item the ground truth does not have.
- A new OCR answer resets the adjustment to none: it belonged to the items the answer replaces.
- The API and the MCP server serve `adjustment_amount` and `adjustment_kind` on every receipt (an additive
  change: `info.version` of the OpenAPI document stays "1"); `items_total` keeps its meaning.
- Spreading changes the split of a booked transaction's lines by kopecks; the amount itself is the receipt's
  total, as before.
