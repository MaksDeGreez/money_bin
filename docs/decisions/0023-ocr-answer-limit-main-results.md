# 0023. OCR answer limit: the runs with 8192 answer tokens are the main results

Status: accepted, 2026-12-01.

## Context

The first full evaluation (1 December 2026, `eval/results/`) fixed its run settings before the runs:
the prompt version, the image side and 3072 answer tokens for every OCR run, hosted and local. The
guards decided before it (`docs/decisions/0019-evaluation-guards.md`) say why: no rule or setting
should be chosen after seeing which way it moves a result.

The failure analysis after the runs showed that every parse failure of a hosted run ended on that
limit, on the first call and again on the repair pass, which asks under the same limit. The hosted
Claude Haiku 5.5 run on full photos lost 14 of its 147 receipts this way, and a failed receipt counts
as wrong on every field. The same model on the same 147 receipts, with 8192 answer tokens and
nothing else changed, had no parse failure and made no repair call. The default of
`OPENROUTER_MAX_TOKENS` became 8192 on that evidence (`docs/decisions/0012-hosted-ocr-backend.md`,
addendum of 2026-12-01). That addendum also said the main results stay those of the 3072 run, with the
8192 run reported beside them. This record replaces that part.

## Decision

### The 3072 cap was a configuration error, and raising it is a fix

The cap cut answers before they were finished, so they could not be parsed. It did not change what
the model reads or how an answer is scored. With the limit raised, everything else stays as it was:
the prompt, the photos, the image preprocessing, the post-processing, the receipts, the exclusion
list and the scoring rules. A higher limit only lets a model finish an answer it was already writing;
it does not make an answer it finished any better.

So raising it is a fix of the run settings, not tuning on the evaluated receipts. A new prompt
version would be tuning: it changes what the model is asked, and choosing it after seeing these
receipts' results would fit the prompt to them.

### The main OCR results are the runs with 8192 answer tokens

For every hosted model the main result is its run with 8192 answer tokens. The hosted models that
had only a 3072 run (Claude Haiku 5.5 on cropped photos, gpt-6-luna, Claude Sonnet 5.5) are run again
on the same receipts with only the limit changed.

### The first runs stay, beside the main ones

The runs made with the 3072 cap stay in `eval/results/`, named "first run (3072-token cap)", with the
paired differences between the two limits beside them. Nothing is deleted. The harness pairs runs
automatically only when their token limits are equal, so these comparisons are declared
(`ml/README.md`, "Intervals and comparisons").

### The local model is not run again for now

The local model (Qwen3-VL-8B through MLX) keeps its runs. Its own limit, `MLX_OCR_MAX_TOKENS`, is 3072,
and its results are marked with it. One of its 106 receipts and one of its 41 failed to parse. Whether
to raise its limit and run it again is left open.

## Threat to validity

This decision was taken after the first results on these same receipts had been seen. That is the
situation the guards of ADR 0019 were written to avoid, and it is stated plainly with the results.
It is disclosed in full: both sets of results are published side by side, with the paired differences
between them, so a reader can judge it. A paired difference is not the cap's effect alone: a hosted
model does not give the same answer twice, even with every setting equal, so each difference mixes
the answers the cap had cut with the run-to-run variation of the model (most answers that were complete
in both runs still differ in some field), and another run with the same settings would move the figures
too. The argument above (the cap stopped answers from being read at all; nothing the model reads or is
scored on changed) is why it is treated as a fix and not as tuning. A confirmation on receipts nobody
has analysed is future work.

## Rejected alternative

Keeping the 3072 runs as the main results and reporting the 8192 run only beside them. That is what
the docs said until this record. It would make the main figures measure, in part, a run setting that
cut answers short rather than how well the models read receipts: a receipt lost to the cap counts as
wrong on every field, although the same model reads it when allowed to finish.

## Consequences

- `eval/results/README.md` names every run and says which one is main; the figures are there, not
  here.
- The main hosted runs (8192) and the local runs (3072) differ in the answer limit as well as the
  model. The local-against-hosted comparison is declared; the limit of each run is named in
  `eval/results/README.md` and is `run.max_tokens` in its run file (the tables do not show it).
- The default of `OPENROUTER_MAX_TOKENS` stays 8192, as set in the addendum of ADR 0012; nothing in the
  code or the settings changes with this record.
