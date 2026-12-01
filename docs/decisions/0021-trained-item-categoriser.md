# 0021. A trained item categoriser, cross-validated by receipt, as an evaluation baseline

Status: accepted.

## Context

Every item categoriser evaluated so far is used without training on this project's labels: the
label memory (`docs/decisions/0015-item-categoriser.md`) only repeats earlier labels, the local and
hosted language models answer zero-shot over the category list, and the decision model
(`docs/decisions/0016-decision-model-categoriser.md`) sees at most a few labelled examples. Once the
receipts are labelled there are enough items to ask the plain question a reader of the evaluation
will ask: how far does a small supervised classifier, trained on these labels, get on the same
items? Without that baseline the numbers of the language models have nothing ordinary to be
compared with.

The answer must be scored by the same harness, on the same items, with the same guards
(`docs/decisions/0014-evaluation-harness.md`, `docs/decisions/0019-evaluation-guards.md`), and its
settings must be fixed before any score exists, so that none is chosen for the number it gives.

## Decision

### A run folder like the others

`ml/evaluation/item_categories_trained.py` (`python -m evaluation.item_categories_trained`) trains
the classifier and writes its out-of-fold predictions as an item-category run folder (`backend`
`trained`, `model_name` `item-tfidf-e5-logreg`, `model_version` `v1`), which `make eval` scores like
any other run. Its rows are the labelled items exactly as `evaluation.item_categories_run` selects
them, through the runner's own reader and selection: the same receipts and time order, the
exclusion list, adjustment lines left out with positions kept, `ground_truth_sha256` and
`excluded_sha256` in `run.json`, the output folder refused inside git, private file modes. Labels
outside the category list are predicted and counted, never trained on.

### The name only

The input is the item's name. Never the merchant, an amount, a date or an id: the classifier is
compared with categorisers that see the name (the hosted ones see nothing else), and the merchant
would let it learn shops rather than items.

### The settings, fixed before the first score

- Features side by side, no other scaling: a character n-gram TF-IDF
  (`TfidfVectorizer(analyzer="char_wb", ngram_range=(2, 5), sublinear_tf=True, min_df=2)`) of
  `evaluation.text.normalise_name(name)`, the harness's comparable form of a name, fitted inside
  each fold on that fold's training rows only; next to the multilingual-e5-base embedding of the
  raw name (the `e5-base` specification the transaction categoriser uses, `query: ` prefix, mean
  pooling, a pinned revision), scaled to unit length. The embedding is a pretrained model, nothing
  is fitted, so it is computed once for every row, from the local Hugging Face cache only, with no
  cache file of its own. Character n-grams carry the abbreviations and typos of printed receipts;
  the embedding carries meaning across words and languages.
- `LogisticRegression(C=1.0, class_weight="balanced", max_iter=2000, random_state=42)`: the
  default regularisation, and balanced class weights because the categories are very unequal in
  size and macro-F1 is the headline metric.
- `GroupKFold(n_splits=5, shuffle=True, random_state=42)` with the receipt as the group. Every
  item is predicted once, by the fit that held its whole receipt out: items of one receipt are
  often near copies of each other (the same product twice, a bag and its contents), and a fit that
  saw one of them would be scored on its own training data. A category absent from a fold's
  training rows cannot be predicted in that fold (probability 0).

There is one configuration and nothing is tuned: no second set of settings, no search over `C` or
the n-gram range. A score of a tuned model on the folds it was tuned on would be optimistic.

### The output

`predictions.jsonl` has one line per labelled item, receipts in the runner's order, the top three
categories by probability as `candidates`, `source` `model`, `cost_usd` and `seconds` null. A fold's
fit is not one item's time, and a null keeps the file byte-identical for the same inputs given the
same embeddings (the tests prove it with a deterministic encoder; the real encoder's embeddings are
not promised bit-identical from run to run on every machine). The results tables therefore show
`n/a` for this run's seconds per item; the encoder's load and encoding times and the seconds per
fold are in the private `run.json` only, with a `training`
block (the features, the classifier's settings, the folds, the seed, the items and receipts per
fold: numbers and fixed words only). The scores are not calibrated (`calibrated: false`). The
console prints counts and timings only.

## Consequences and limits

- Random folds let a fit learn from receipts later than the one it predicts. The label memory, and
  every run that uses it, only ever knows earlier receipts. The two are therefore not like for
  like: the trained run estimates a model trained on every label, not what the app would have
  suggested when the receipt arrived. A forward-in-time split would answer that second question,
  but with few labelled receipts its first folds would train on almost nothing; this record chooses
  the question the random split answers and says so.
- Its scores must not be fed to `item_categories_combine --method learned`. That combiner is clean
  only when every input's score for an earlier receipt knows nothing of later labels
  (`docs/decisions/0016-decision-model-categoriser.md`, "Combinations are runs too, fitted without
  leakage"); this run's scores for early receipts were fitted on later ones. The combiner refuses
  it: under `--method learned`, an input whose `backend` is `trained`, or whose `combined_from`
  lists a `trained` entry, is a usage error naming the run folder. `cascade` and `average`, which
  fit nothing, still take it.
- Nothing is sent anywhere: the names are encoded on this machine, from the local cache only.
- The fit is made once on the real labels, after the export and the exclusion list are final (the
  run is refused by the harness otherwise). The model is not saved: the run is an evaluation, not
  a categoriser the app can call.
