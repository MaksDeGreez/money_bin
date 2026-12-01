"""A trained item categoriser, cross-validated by receipt, written as an item-category run folder.

    uv run python -m evaluation.item_categories_trained \\
        --ground-truth ~/Documents/money_bin_data/exports/ground_truth.jsonl \\
        --ingest ~/Documents/money_bin_data/receipts \\
        --categories ~/Documents/money_bin_data/exports/item_categories.json \\
        --out ~/Documents/money_bin_data/runs

The rows are the labelled items exactly as `evaluation.item_categories_run` selects them (its
reader, selection and time order: the exclusion list, rounding and whole-receipt discount lines left
out with positions kept, receipts in the receipt set only). The input is the item's name only, never
the merchant, an amount, a date or an id.

The settings were fixed before any score existed (`docs/decisions/0021-trained-item-categoriser.md`)
and are not tuned:

- features side by side, no other scaling: a character n-gram TF-IDF of `normalise_name(name)`
  (`char_wb`, 2 to 5, sublinear, `min_df=2`), fitted inside each fold on its training rows only,
  next to the multilingual-e5-base embedding of the raw name (`categoriser.embeddings`, the
  `e5-base` specification: `query: ` prefix, mean pooling), scaled to unit length, computed once
  for every row from the local Hugging Face cache (a pretrained model, nothing fitted; no cache of
  our own);
- `LogisticRegression(C=1.0, class_weight="balanced", max_iter=2000, random_state=42)`;
- `GroupKFold(n_splits=5, shuffle=True, random_state=42)` with the receipt as the group: every
  item is predicted once, by the fit that held its receipt out. A category absent from a fold's
  training rows cannot be predicted there (probability 0). Labels outside the category list are
  predicted and counted, never trained on.

`predictions.jsonl` has one line per labelled item, receipts in the runner's order, the top three
categories by probability as `candidates`, `source` `model`; `seconds` is null (a fold's fit is not
one item's time, and a null keeps the file the same for the same inputs: the timings are in
`run.json`). The folder must be outside any git repository; its files are readable by the owner
only. The console prints counts and timings only.

Limits: random folds let a fit learn from receipts later than the one it predicts, which the label
memory never does, so the two are not like for like; and `item_categories_combine --method learned`
refuses these scores (docs/decisions/0016). The predictions are byte-identical for the same inputs
given the same embeddings; the real encoder's are not promised bit-identical on every machine.
"""

import argparse
import json
import sys
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, Protocol, TextIO

import numpy as np

from app.categorise.prompt import categories_version
from categoriser.embeddings import EmbeddingError
from evaluation import guards
from evaluation.common import (
    UsageError,
    inside_git_repository,
    read_categories,
    read_receipt_set,
    timing_summary,
    write_private_json,
)
from evaluation.item_categories_run import TASK, read_ground_truth_counted, select
from evaluation.ocr_run import _open_private, git_commit, make_run_dir, run_id_for
from evaluation.text import normalise_name

BACKEND = "trained"
MODEL_NAME = "item-tfidf-e5-logreg"
MODEL_VERSION = "v1"
ENCODER = "e5-base"
FOLDS = 5
SEED = 42
TOP = 3
TFIDF = {"analyzer": "char_wb", "ngram_range": (2, 5), "sublinear_tf": True, "min_df": 2}
CLASSIFIER = {"C": 1.0, "class_weight": "balanced", "max_iter": 2000, "random_state": SEED}


class Encoder(Protocol):
    """Texts to vectors (`categoriser.embeddings.Encoder`)."""

    @property
    def key(self) -> str: ...

    def encode(self, texts: Sequence[str]) -> np.ndarray: ...


@dataclass(frozen=True)
class Row:
    receipt_id: str
    position: int
    name: str
    label: str
    trainable: bool  # the label is in the category list


@dataclass(frozen=True)
class Fold:
    train: tuple[int, ...]  # row indices the fit saw (trainable rows of the other receipts)
    test: tuple[int, ...]  # row indices it predicts (every row of its held-out receipts)
    seconds: float


def parse_args(argv: Sequence[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="python -m evaluation.item_categories_trained",
        description="Train the item categoriser by cross-validation over receipts and write its "
        "out-of-fold predictions as a run folder.",
    )
    parser.add_argument("--ground-truth", required=True, type=Path, help="ground_truth.jsonl")
    parser.add_argument("--ingest", required=True, type=Path, help="the receipt set folder")
    parser.add_argument("--categories", required=True, type=Path, help="the exported categories")
    parser.add_argument("--out", required=True, type=Path, help="the folder for run folders")
    parser.add_argument(
        "--excluded",
        type=Path,
        help="receipts to leave out, 'rcpt_NNNNNN reason' per line "
        f"(default: {guards.DEFAULT_EXCLUDED} when it exists)",
    )
    return parser.parse_args(argv)


def make_vectoriser() -> Any:
    from sklearn.feature_extraction.text import TfidfVectorizer

    return TfidfVectorizer(**TFIDF)


def make_classifier() -> Any:
    from sklearn.linear_model import LogisticRegression

    return LogisticRegression(**CLASSIFIER)


def default_encoder() -> Encoder:  # pragma: no cover - needs torch, transformers and the weights
    from categoriser.embeddings import ENCODERS, TransformerEncoder

    return TransformerEncoder(ENCODERS[ENCODER])


def embed(encoder: Encoder, names: Sequence[str]) -> np.ndarray:
    """One unit-length vector per name, each distinct name encoded once."""
    distinct = sorted(set(names))
    vectors = np.asarray(encoder.encode(distinct), dtype=np.float64)
    if vectors.ndim != 2 or len(vectors) != len(distinct):
        raise UsageError("the encoder returned a wrong number of vectors")
    norms = np.linalg.norm(vectors, axis=1, keepdims=True)
    vectors = vectors / np.where(norms > 0, norms, 1.0)
    index = {name: i for i, name in enumerate(distinct)}
    return vectors[[index[name] for name in names]]


def features(vectoriser: Any, names: Sequence[str], embeddings: np.ndarray, *, fit: bool) -> Any:
    from scipy import sparse

    texts = [normalise_name(name) for name in names]
    tfidf = vectoriser.fit_transform(texts) if fit else vectoriser.transform(texts)
    return sparse.hstack([tfidf, sparse.csr_matrix(embeddings)], format="csr")


def split(rows: Sequence[Row]) -> list[tuple[list[int], list[int]]]:
    """The folds' (training, held-out) row indices, grouped by receipt."""
    from sklearn.model_selection import GroupKFold

    groups = [row.receipt_id for row in rows]
    if len(set(groups)) < FOLDS:
        raise UsageError(f"cross-validation needs at least {FOLDS} receipts with labelled items")
    folds = GroupKFold(n_splits=FOLDS, shuffle=True, random_state=SEED)
    return [
        (train.tolist(), test.tolist())
        for train, test in folds.split(np.zeros(len(rows)), groups=groups)
    ]


def cross_validate(
    rows: Sequence[Row], embeddings: np.ndarray, slugs: Sequence[str]
) -> tuple[np.ndarray, list[Fold]]:
    """Out-of-fold probabilities, one row per item and one column per slug of `slugs`."""
    column = {slug: i for i, slug in enumerate(slugs)}
    probabilities = np.zeros((len(rows), len(slugs)))
    folds = []
    names = [row.name for row in rows]
    for train_all, test in split(rows):
        started = time.perf_counter()
        train = [i for i in train_all if rows[i].trainable]
        labels = [rows[i].label for i in train]
        vectoriser = make_vectoriser()
        x_train = features(vectoriser, [names[i] for i in train], embeddings[train], fit=True)
        x_test = features(vectoriser, [names[i] for i in test], embeddings[test], fit=False)
        if len(set(labels)) == 1:  # nothing to choose between: the one class gets everything
            probabilities[np.ix_(test, [column[labels[0]]])] = 1.0
        else:
            classifier = make_classifier().fit(x_train, labels)
            columns = [column[slug] for slug in classifier.classes_]
            probabilities[np.ix_(test, columns)] = classifier.predict_proba(x_test)
        folds.append(Fold(tuple(train), tuple(test), time.perf_counter() - started))
    return probabilities, folds


def candidates(probabilities: np.ndarray, slugs: Sequence[str]) -> list[dict[str, Any]]:
    """The top three slugs by probability (ties by slug), scores that round to zero left out."""
    order = sorted(range(len(slugs)), key=lambda i: (-probabilities[i], slugs[i]))
    top = [(slugs[i], round(float(probabilities[i]), 6)) for i in order[:TOP]]
    return [{"category_slug": slug, "score": score} for slug, score in top if score > 0]


def run(
    args: argparse.Namespace,
    out: TextIO = sys.stdout,
    encoder_factory: Callable[[], Encoder] | None = None,
) -> dict[str, Any]:
    runs = args.out.expanduser().resolve()
    if inside_git_repository(runs):
        raise UsageError("--out is inside a git repository; run folders hold receipt content")
    categories = tuple(read_categories(args.categories))
    in_set = {line["receipt_id"] for line in read_receipt_set(args.ingest.expanduser())}
    lists = guards.read_exclusions(args.excluded)
    lists.check_in(in_set)
    print(lists.describe_excluded(), file=out)
    ground_truth = args.ground_truth.expanduser()
    export_sha256 = guards.export_digest(ground_truth)
    in_ground_truth, excluded_receipts = read_ground_truth_counted(ground_truth, lists.excluded)
    receipts = select(in_ground_truth, in_set, ids=None, all_receipts=False, limit=None)
    slugs = {category.slug for category in categories}
    rows = [
        Row(receipt.ingest_id, item.position, item.name, item.label, item.label in slugs)
        for receipt in receipts
        for item in receipt.items
        if item.label
    ]
    if not any(row.trainable for row in rows):
        raise UsageError("no receipt with labelled items matches the filters")
    print(f"{len(receipts)} receipt(s), {len(rows)} labelled item(s)", file=out)

    started_at = datetime.now(UTC)
    load_started = time.perf_counter()
    encoder = (encoder_factory or default_encoder)()
    prepare = getattr(encoder, "prepare", None)
    if prepare is not None:
        prepare()
    load_seconds = round(time.perf_counter() - load_started, 3)
    encode_started = time.perf_counter()
    embeddings = embed(encoder, [row.name for row in rows])
    encode_seconds = round(time.perf_counter() - encode_started, 3)
    print(
        f"encoder loaded in {load_seconds:.1f} s, names encoded in {encode_seconds:.1f} s", file=out
    )

    trained_slugs = sorted({row.label for row in rows if row.trainable})
    probabilities, folds = cross_validate(rows, embeddings, trained_slugs)
    for number, fold in enumerate(folds, start=1):
        receipts_held_out = len({rows[i].receipt_id for i in fold.test})
        print(
            f"fold {number}/{len(folds)}: {len(fold.train)} training item(s), "
            f"{len(fold.test)} predicted in {receipts_held_out} receipt(s), {fold.seconds:.1f} s",
            file=out,
        )

    run_dir = make_run_dir(runs, f"{run_id_for(BACKEND, MODEL_NAME, started_at)}-items")
    with _open_private(run_dir / "predictions.jsonl") as predictions:
        for index, row in enumerate(rows):
            line = {
                "receipt_id": row.receipt_id,
                "position": row.position,
                "candidates": candidates(probabilities[index], trained_slugs),
                "source": "model",
                "seconds": None,
                "cost_usd": None,
                "error": None,
            }
            predictions.write(json.dumps(line, ensure_ascii=False) + "\n")

    summary: dict[str, Any] = {
        "task": TASK,
        "run_id": run_dir.name,
        "backend": BACKEND,
        "model_name": MODEL_NAME,
        "model_version": MODEL_VERSION,
        "prompt_version": None,
        "prompt_versions": {},
        "categories_version": categories_version(categories),
        "ground_truth_sha256": export_sha256,
        "excluded_sha256": lists.excluded_sha256,
        "score_kinds": {"probability": len(rows)},
        "calibrated": False,
        "calibration": None,
        "memory": {"enabled": False},
        "training": {
            "input": "item name only",
            "features": [
                {
                    "kind": "tfidf",
                    "text": "normalise_name",
                    "analyzer": TFIDF["analyzer"],
                    "ngram_range": list(TFIDF["ngram_range"]),
                    "sublinear_tf": TFIDF["sublinear_tf"],
                    "min_df": TFIDF["min_df"],
                    "fitted": "per fold on its training rows",
                },
                {
                    "kind": "embedding",
                    "text": "raw name",
                    "encoder": ENCODER,
                    "normalised": "l2",
                    "fitted": "nothing (pretrained)",
                },
            ],
            "stacking": "side by side, no other scaling",
            "classifier": {
                "kind": "logistic_regression",
                "C": CLASSIFIER["C"],
                "class_weight": CLASSIFIER["class_weight"],
                "max_iter": CLASSIFIER["max_iter"],
                "random_state": CLASSIFIER["random_state"],
            },
            "split": "GroupKFold by receipt, shuffled; each item predicted once by the fit "
            "that held its receipt out",
            "folds": FOLDS,
            "seed": SEED,
            "items_per_fold": [len(fold.test) for fold in folds],
            "receipts_per_fold": [len({rows[i].receipt_id for i in fold.test}) for fold in folds],
            "training_items_per_fold": [len(fold.train) for fold in folds],
            "classes": len(trained_slugs),
        },
        "git": git_commit(),
        "started_at": started_at.isoformat(),
        "finished_at": datetime.now(UTC).isoformat(),
        "load_seconds": load_seconds,
        "encode_seconds": encode_seconds,
        "seconds_per_fold": timing_summary(fold.seconds for fold in folds),
        "counts": {
            "receipts": len(receipts),
            "receipts_selected": len(receipts),
            "receipts_excluded_listed": excluded_receipts,
            "items": len(rows),
            "labelled_items": len(rows),
            "labels_outside_categories": sum(not row.trainable for row in rows),
            "training_items": sum(row.trainable for row in rows),
            "memory_items": 0,
            "model_items": len(rows),
            "failed_items": 0,
            "receipts_failed": 0,
            "folds": len(folds),
            "classes": len(trained_slugs),
        },
        "stopped": None,
        "cost_usd": None,
    }
    write_private_json(run_dir / "run.json", summary)
    print(f"run {summary['run_id']}", file=out)
    print(
        "receipts {receipts}, items {items}, trained on {training_items}, labels outside the "
        "categories {labels_outside_categories}, classes {classes}".format(**summary["counts"]),
        file=out,
    )
    return summary


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        run(args)
    except (UsageError, EmbeddingError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
