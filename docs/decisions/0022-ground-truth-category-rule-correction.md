# 0022. Correcting ground-truth categories by a written rule: bag lines

Status: accepted.

## Context

After the first full evaluation (`eval/results/`), a check of the hand-labelled receipts against the
owner's category rules found that shop and packing bags, which the rules put under Household supplies
(`household-shopping/household-supplies`), had often been saved under another category, mostly
Groceries: a bag is printed among the food it carried, and the form was filled in that flow. The
labels are the test set of every item categoriser, so a line labelled against the rule counts a
categoriser that follows the rule as wrong.

A person can correct a record by opening it and saving it again, but "Save as ground truth" judges the
"categories reviewed" mark (`docs/decisions/0010-receipt-ground-truth.md`, "Categories reviewed"):
a changed category clears it, and the record would then be left out of the score of the categoriser
whose suggestions were on the form. Doing it by hand for every bag line would also leave the rule
applied unevenly.

## Decision

### A correction task over a fixed rule

`bin/rails "receipts:recategorise_bag_lines[REPORT_DIR]"` (`Receipts::RecategoriseBagLines`) applies the
rule once, to every matching line, in the shape of the adjustment line conversion
(`docs/decisions/0020-receipt-adjustment.md`): a dry run (`DRY_RUN=1`), one database transaction per
receipt under the review form's locks, a private report file outside git with the changed lines, counts
and receipt ids on the console, idempotent. The report file, the dry run's rollback and the rule about
which receipt copies may be written are one module, `Receipts::CorrectionRun`, used by both tasks.

### Which lines

A bag line is an item whose name's first word, on its letters only, in lower case and with Latin
look-alike letters read as Cyrillic (as `ItemName.key` reads them), begins with "пакет". A name where
the word comes later describes food sold in a pack: it is listed in the report as a near miss and
never changed. A line already under the target is already right; a line with no category is left
alone, since the task moves a choice a person made, it does not make one.

### Both copies, each by its own names

The `manual` ground-truth record (its `document` only, in the schema version it is stored in) and the
receipt's own items (their `category` only, through the receipt, so `lock_version` moves) are
corrected, so the review form and a later "Save as ground truth" agree with the record. A booked, not
extracted or OCR-busy receipt keeps its own copy, as in the conversion; its record is still corrected.
A `dps_xml` record carries no categories and is never touched; transactions, payees, suggestions, OCR
and QR columns are never written.

### The review mark is kept

`categories_reviewed_at`, `categories_prefilled_by`, `prefilled_by` and `updated_at` stay as they were.
The correction is not a new judgement of a record: it applies a category rule written before the labels
were made to a named kind of line, the same way on every record.

## Consequences and limits

- The ground-truth export changes, so its digest changes: every item-category run is refused against
  the new export (`docs/decisions/0019-evaluation-guards.md`) and must be made again from it, and the
  earlier item-category results are replaced. OCR results are not affected: categories play no part in
  OCR scoring.
- A threat to validity, to be named with the results: the correction was made after the first results
  had been seen. That is why it is a fixed rule applied to every line it matches, whatever any
  categoriser answered for that line, and why the near misses are left for a person rather than
  guessed at.
- A first word that begins with "пакет" but is not a bag ("Пакетик ...") would be moved too; the report
  lists every changed line, so such a case can be found and set back by hand.
- The task is one-off. Another rule found the same way would get its own task and its own record.
