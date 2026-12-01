# 0019. Evaluation guards: rules fixed before the first full run

Status: accepted.

## Context

The evaluation harness (`docs/decisions/0014-evaluation-harness.md`) was built and tried on a pilot of
20 receipts. Labelling the full set showed cases its rules did not foresee:

- some receipts cannot be scored fairly by any model (a photo cut off, a receipt that is not one, a
  duplicate), and leaving them in measures the photos rather than the models;
- some photos were taken sideways, which may matter for a vision model and should be visible as a
  segment rather than hidden in the average;
- a receipt's total is its items plus a receipt-level adjustment: a kopeck rounding ("Округлення")
  or a discount on the whole receipt ("Знижка"). Ground-truth records carry it as an item line
  with that name, and the app now carries it as a field of its own (document schema version 3,
  `docs/decisions/0020-receipt-adjustment.md`; `receipts:convert_adjustment_lines` moves the old lines).
  Counted as an item, such a line charges a model for following the OCR prompt, which tells it not
  to list rounding lines; and the sum check, which asked the items to add up to the printed total,
  fails a model that read every item right;
- F1 looks at names and amounts only; whether a matched item's unit price and quantity were read
  right was not measured;
- an item-category run points at items by their position in one export's item lists. An export made
  after a correction (an adjustment line removed, an item added) moves the positions, and an older
  run would then be scored silently against the wrong items.

All of these change numbers. They are decided now, before the first full run, so that no rule is
chosen after seeing which way it moves a result.

## Decision

The rules live in one module, `ml/evaluation/guards.py`; the scoring code calls it. The result files'
structure moves to `RESULTS_VERSION` 3.

### Receipt lists, kept by hand outside the repository

An exclusion list (`rcpt_NNNNNN  reason` per line) and a sideways list (an id per line), by default in
`~/Documents/money_bin_data/eval/`, named with `--excluded` and `--sideways` (`EXCLUDED_FILE` and
`SIDEWAYS_FILE` for `make eval`). The lists are strict: a malformed id, a missing reason or a
repeated id stops any command that reads the list, and an id that is not in the receipt set stops
those that read one (the harness, `ocr_fields`, the category runner; the combiner and the
calibration read no receipt set, so they cannot check it). The error names the file and the line
(or a count), never the line's content. A default file that does not exist means no list; a file
named explicitly must exist, and a path that is there but is not a regular file is an error either
way, so a typo in a path is never read as "nothing excluded".

A listed receipt is not scored by any run, its ground-truth records are dropped (so they shape neither
the kind segment nor the set of labels), and the category runner, the combiner and the calibration
drop it before anything else: it is never sent to a categoriser, learned by the label memory or
fitted on. The sideways list gives the OCR segments `sideways` and `upright` (null without a list).

`index.json` records how many receipts each list holds, and nothing else of them. A digest of a list
was rejected: with a short list and a known id format, the ids could be recovered by trying
candidates against the digest. The reason column is for the owner and never leaves the file.

Rejected: a flag on the receipt in the app (the evaluation reads files, never the database, and an
exclusion is an evaluation decision, not a property of the receipt); dropping receipts silently in a
run (every run would have to agree, and the results would not say how many were left out).

### Adjustment lines are not items

A ground-truth item line named exactly "Округлення" or "Знижка" (surrounding spaces ignored, case
counts) is the receipt's adjustment, not an item; so is a version 3 document's `adjustment_amount`.
Both are added up on purpose: the app's total is items plus adjustment, and in a record that still
has a named line that line is one of the items there. Matching, precision, recall, F1, both character error rates and the reference
item count use the real items only; such a line is never a category row, and the category runner
neither sends it nor teaches it to the label memory. Positions stay those of the document (never
renumbered), so an item-category line still points at the same item.

A *predicted* line with such a name stays a predicted item. For a rounding line that is the model's
error: prompt v1 tells it to leave rounding out, so listing one costs it precision, and folding it
away would hide a model that ignores its instructions. A "Знижка" line is different. To the prompt it
is the discount of the item above it, and the post-processing folds a negative discount line into
that item, so a whole-receipt discount usually ends up as the discount of the last predicted item.
The reference keeps that item at its printed price, so the `strict` matching misses it (the `main`
one may still match it, the amounts being close), while the sum check hits the total directly. This
is a side effect of the prompt, which this decision does not change (the OCR prompt and
post-processing are frozen for the evaluation); it is stated next to the numbers. The names are
matched exactly rather than by a pattern:
"Знижка 10%" printed under one item is that item's discount, not the receipt's, and a looser rule
would turn real lines into adjustments.

### The sum check accepts either target

`items_sum_to_total` is a hit when the predicted amounts add up exactly to the total (the QR total,
else the ground truth's), or to that total less the adjustment. A model that leaves the adjustment
out (as the prompt asks of a rounding line, and as folding a discount into an item amounts to) and
one that lists it are both right; a wrong amount, a missing item or an invented
one still fails. The adjustment is ground truth like the items: it comes from the record the items
come from, with the same exclusions, precedence and pre-fill rule, and where no record counts for the
run the receipt is checked against the total alone, as a receipt without ground truth is. Using the
same adjustment for every run, whoever pre-filled the record, was the alternative; it is one function
(`ocr_scoring.sum_adjustment`), so the rule can be switched in one place if that is preferred.

A known limit: a tax-service (`dps_xml`) record comes first in the precedence and carries no
adjustment, since the app's reader does not read a register's rounding or receipt-level discount (its
file format for them is unconfirmed). On a receipt that has such a record the sum check therefore
uses the total alone, even when a person's record of the same receipt has an adjustment. Taking the
adjustment from the person's record while the items come from the register's was rejected: the two
would describe different item lists.

On the pilot, 6 of the 20 receipts have a ground-truth record and none of those has an adjustment, so
the pilot's sum figures are the same under both rules.

`evaluation.ocr_fields`, the quick score of one run against the QR codes, reads no ground truth and
keeps the strict check; it is documented as such.

### Unit price and quantity

Two metrics per item block, `unit_price_match` and `quantity_match`: over the pairs the `main`
matching chose whose reference item has the value, the share whose predicted value is the same
decimal (compared as decimals, so `1` equals `1.000`). A reference item without the value is not in
the denominator. They are reported beside F1, not folded into it: F1 answers "were the items found",
these answer "were their numbers read", and a blend would hide which one moved.

### The header metrics stay on the QR codes

Date, time, total, fiscal number and receipt number are scored only against the QR fields. A value a
person typed in a ground-truth record is never their reference: it can carry the very slip the metric
looks for, and a model may have pre-filled it. The one place a typed total is used is the sum check
of a receipt without a QR total, under the pre-fill rule.

### A category run is tied to the export and the exclusion list it was made with

The runner and the combiner write `ground_truth_sha256`, the SHA-256 of the `ground_truth.jsonl` they
read, into `run.json`. `--verify`, the combiner and the calibration refuse an input made from another
export or one that does not say, and the harness refuses such an item-category run, naming it (and
says so when there is no export at all). Matching items across exports by name was rejected: names
repeat on one receipt, and a correction may be the very name.

The exclusion list matters the same way. A run made with the label memory or labelled examples
before a receipt was listed has learned that receipt's labels, and a run made with a receipt listed
has no line for it if it is unlisted later; a count cannot tell two lists apart. So the runner and the
combiner also write `excluded_sha256`, a SHA-256 over the sorted excluded ids, one per line (editing
a reason changes nothing; no list is the digest of the empty text), and the same commands refuse a run
made with another list or one that does not say. This digest stays in the private run folder: it
never enters `eval/results/`, for the reason a list digest is kept out of `index.json`.

OCR runs are not affected by either digest: they do not point into the export and learn nothing.
The consequence is a working rule: the category runs are made after both the export and the
exclusion list are final, and a later correction to either means new category runs.

### Reviewed categories count for every categoriser

The pre-fill rule leaves a person's categories out of the test set of the categoriser whose
suggestions were on the form, because a person tends to keep a suggestion that looks right. Labels
chosen with suggestions on screen are therefore left out of exactly the categorisers whose
suggestions they were, the ones the evaluation most needs to score. Before the first full run the owner went over the categories of the
labelled receipts again, with the photos, and confirmed them as their own choice; the app records
that review per record (`categories_reviewed_at`, set by `receipts:mark_categories_reviewed` from a
list of the receipts that were *not* reviewed; ADR 0010 says how the mark is kept and cleared).

The harness treats a reviewed record's categories as independent of every categoriser, whatever
`categories_prefilled_by` says (`source:unknown` included), in `truth.prefill_reason` and in the
category runner's shared reader, so `combine` and `calibrate` follow. It applies to categories only:
the items, merchant and kind of the same record were not reviewed again and keep the rule.

What it costs: the review was not blind. The stored category, chosen with the suggestions on screen,
was visible while the owner reviewed it, so the reviewer may have leaned towards it, and part of
the pre-fill bias may survive in the reviewed records. The harness does not hide this: `index.json`
counts the reviewed and not-reviewed records (`categories_reviewed`, `categories_not_reviewed`),
and every category run its scored receipts both ways (`receipts_reviewed`, `receipts_not_reviewed`)
and, among the reviewed ones, those it scores only because of the review
(`receipts_admitted_by_review`: the pre-fill rule would have left them out of this very run; a
reviewed record another categoriser pre-filled was independent of the run already). All three are in
the `item_categories` table, so the write-up can name the threat and say on how many of a run's
scored receipts it bears. `categories_prefilled_by` stays in the export, so a stricter reading
(reviewed records left out for their categoriser all the same) can still be computed from it.

Rejected: a blind re-labelling pass (the categories chosen again from the photo with the stored ones
and the suggestions hidden, then compared): the stronger evidence, but it means labelling every
receipt a second time, and there was no time for it before the evaluation run.

The new counts move the result files' structure to `RESULTS_VERSION` 4.

## Consequences

- The results files carry `results_version` 3 for the guards and 4 with the reviewed-categories
  counts; a reader of an older folder can tell it was made without them.
- A list file with a mistake stops the evaluation instead of quietly changing what is scored.
- Category runs made before the final export or the final exclusion list cannot be scored and have
  to be made again; this is intended.
- The adjustment lines' removal from the ground truth and the new document version are the app's
  work (a separate change); the harness reads both forms, so it does not depend on the order in which
  the two changes land.

## Note (2026-12-01): the hosted runs' answer limit

The OCR prompt and post-processing stayed frozen, but one run setting fixed before the first full run
was changed after its results had been seen: the answer limit of the hosted OCR runs, from 3072 to
8192 tokens. The 3072 cap cut answers so that they could not be parsed; nothing the model reads and
no scoring rule changed. Both sets of runs are published side by side. The reasons and the threat to
validity: `docs/decisions/0023-ocr-answer-limit-main-results.md`.
