"""The trained item categoriser: folds by receipt, per-fold features, the run folder, the harness.

Every item name is invented (`Sentinel...`); the encoder is a fake one (no model weights).
"""

import hashlib
import io
import json
import stat
from collections.abc import Sequence
from pathlib import Path
from typing import Any

import numpy as np
import pytest

from categoriser.embeddings import EmbeddingError
from evaluation import harness, item_categories_run, item_categories_trained
from evaluation.common import UsageError
from evaluation.guards import excluded_sha256
from evaluation.item_categories_trained import (
    Row,
    candidates,
    cross_validate,
    make_classifier,
    make_vectoriser,
)
from evaluation.text import normalise_name
from tests import evaluation_fixtures as fx
from tests.categorise_helpers import CATEGORIES

REPOSITORY = Path(__file__).resolve().parents[2]
POOLS = {
    "groceries/groceries": ["SentinelMilk 900г", "SentinelBread white", "SentinelCheese"],
    "household-shopping/pets": ["SentinelCatFood", "SentinelDogTreat"],
    "health/health-pharmacy": ["SentinelAspirin 500мг", "SentinelPlaster"],
    "eating-out/cafes-bars-restaurants": ["SentinelLatte", "SentinelCroissant"],
}
RARE = ("SentinelSponge", "household-shopping/household-supplies")  # in one receipt only
IDS = [f"rcpt_{100 + n:06d}" for n in range(1, 13)]
EXCLUDED = IDS[-1]


class FakeEncoder:
    """Vectors from a digest of the text: the same text, the same vector."""

    key = "fake"

    def __init__(self) -> None:
        self.calls: list[list[str]] = []

    def encode(self, texts: Sequence[str]) -> np.ndarray:
        self.calls.append(list(texts))
        rows = [np.frombuffer(hashlib.sha256(t.encode()).digest()[:8], np.uint8) for t in texts]
        return np.asarray(rows, dtype=np.float32) - 127.5


def items_of(number: int) -> list[dict[str, Any]]:
    items = [fx.item(pool[number % len(pool)], "10.00", slug) for slug, pool in POOLS.items()]
    if number == 3:
        # A whole-receipt discount: not an item; the lines after it keep their positions.
        items.insert(1, fx.item("Знижка", "-5.00", None))
    if number == 5:
        items.append(fx.item(RARE[0], "12.00", RARE[1]))
    if number == 7:
        items.append(fx.item("SentinelGadget", "30.00", "other/not-in-the-list"))
        items.append(fx.item("SentinelUnlabelled", "1.00", None))
    return items


@pytest.fixture
def files(tmp_path: Path) -> dict[str, Path]:
    receipts = fx.write_receipt_set(tmp_path / "receipts", [*IDS, "rcpt_000200"])
    lines = [
        fx.truth_line(
            receipt_id,
            "manual",
            {
                **fx.document("fiscal", items_of(number), merchant="SentinelShop"),
                "issued_at": f"2026-03-{number:02d}T10:00:00+02:00",
            },
        )
        for number, receipt_id in enumerate(IDS, start=1)
    ]
    truth = fx.write_truth(tmp_path / "ground_truth", lines[::-1])  # file order is not time order
    excluded = tmp_path / "excluded.txt"
    excluded.write_text(f"{EXCLUDED}  invented reason\n", encoding="utf-8")
    categories = tmp_path / "item_categories.json"
    categories.write_text(json.dumps({"categories": CATEGORIES}, ensure_ascii=False))
    return {
        "receipts": receipts,
        "truth": truth,
        "excluded": excluded,
        "categories": categories,
        "runs": tmp_path / "runs",
        "out": tmp_path / "results",
    }


def trained_args(files: dict[str, Path], out: Path | None = None) -> Any:
    return item_categories_trained.parse_args(
        [
            "--ground-truth",
            str(files["truth"] / "ground_truth.jsonl"),
            "--ingest",
            str(files["receipts"]),
            "--categories",
            str(files["categories"]),
            "--out",
            str(out or files["runs"]),
            "--excluded",
            str(files["excluded"]),
        ]
    )


def train(files: dict[str, Path], out: Path | None = None) -> tuple[dict[str, Any], Path, str]:
    console = io.StringIO()
    summary = item_categories_trained.run(trained_args(files, out), console, FakeEncoder)
    return summary, (out or files["runs"]) / summary["run_id"], console.getvalue()


def predictions(run_dir: Path) -> list[dict[str, Any]]:
    text = (run_dir / "predictions.jsonl").read_text(encoding="utf-8")
    return [json.loads(line) for line in text.splitlines()]


def test_every_labelled_item_is_predicted_once_in_the_runners_order(
    files: dict[str, Path],
) -> None:
    summary, run_dir, console = train(files)

    lines = predictions(run_dir)
    keys = [(line["receipt_id"], line["position"]) for line in lines]
    expected = []
    for number, receipt_id in enumerate(IDS[:-1], start=1):  # time order; the last one is listed
        positions = [1, 2, 3, 4] if number != 3 else [1, 3, 4, 5]  # Знижка at 2 is not an item
        positions += {5: [5], 7: [5]}.get(number, [])  # the unlabelled item has no line
        expected += [(receipt_id, position) for position in positions]
    assert keys == expected
    for line in lines:
        assert line["source"] == "model"
        assert line["seconds"] is None and line["cost_usd"] is None and line["error"] is None
        assert 1 <= len(line["candidates"]) <= 3
        scores = [c["score"] for c in line["candidates"]]
        assert scores == sorted(scores, reverse=True)
        assert all(0 < score <= 1 for score in scores)
        assert all(c["category_slug"] != "other/not-in-the-list" for c in line["candidates"])

    run_json = json.loads((run_dir / "run.json").read_text(encoding="utf-8"))
    assert run_json["task"] == "item_categories"
    assert run_json["backend"] == "trained"
    assert run_json["model_name"] == "item-tfidf-e5-logreg"
    assert run_json["model_version"] == "v1"
    assert run_json["prompt_version"] is None
    assert run_json["calibrated"] is False
    assert run_json["memory"]["enabled"] is False
    assert run_json["excluded_sha256"] == excluded_sha256({EXCLUDED})
    assert run_json["ground_truth_sha256"] == fx.export_sha256(files["truth"])
    counts = run_json["counts"]
    assert counts["receipts"] == 11
    assert counts["receipts_excluded_listed"] == 1
    assert counts["items"] == len(lines) == 46
    assert counts["labels_outside_categories"] == 1
    assert counts["training_items"] == 45
    training = run_json["training"]
    assert training["folds"] == 5 and training["seed"] == 42
    assert sum(training["items_per_fold"]) == 46
    assert sum(training["receipts_per_fold"]) == 11
    assert summary["run_id"] == run_dir.name
    for path in (run_dir / "predictions.jsonl", run_dir / "run.json"):
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert "Sentinel" not in console and "Sentinel" not in json.dumps(run_json)


def test_no_fit_sees_the_receipt_it_predicts(files: dict[str, Path]) -> None:
    rows = [
        Row(f"r{n}", position, name, slug, True)
        for n in range(10)
        for position, (slug, pool) in enumerate(POOLS.items(), start=1)
        for name in [pool[n % len(pool)]]
    ]
    embeddings = np.zeros((len(rows), 4))

    _, folds = cross_validate(rows, embeddings, sorted(POOLS))

    assert len(folds) == 5
    predicted = sorted(i for fold in folds for i in fold.test)
    assert predicted == list(range(len(rows)))
    for fold in folds:
        held_out = {rows[i].receipt_id for i in fold.test}
        assert held_out.isdisjoint(rows[i].receipt_id for i in fold.train)
        # Every item of a held-out receipt is predicted by this fit.
        assert set(fold.test) == {i for i, row in enumerate(rows) if row.receipt_id in held_out}


def test_the_vectoriser_is_fitted_per_fold_on_its_training_rows_only(
    files: dict[str, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    fitted: list[list[str]] = []

    def recording() -> Any:
        vectoriser = make_vectoriser()
        original = vectoriser.fit_transform

        def fit_transform(texts: list[str]) -> Any:
            fitted.append(list(texts))
            return original(texts)

        vectoriser.fit_transform = fit_transform
        return vectoriser

    monkeypatch.setattr(item_categories_trained, "make_vectoriser", recording)
    rows = [
        Row(f"r{n}", position, f"{name} {n}", slug, True)  # names unique per receipt
        for n in range(10)
        for position, (slug, pool) in enumerate(POOLS.items(), start=1)
        for name in [pool[n % len(pool)]]
    ]

    _, folds = cross_validate(rows, np.zeros((len(rows), 2)), sorted(POOLS))

    assert len(fitted) == len(folds) == 5
    for texts, fold in zip(fitted, folds, strict=True):
        assert texts == [normalise_name(rows[i].name) for i in fold.train]
        assert not set(texts) & {normalise_name(rows[i].name) for i in fold.test}


def test_a_category_missing_from_a_training_fold_is_never_predicted_there(
    files: dict[str, Path],
) -> None:
    summary, run_dir, _ = train(files)

    # The only item of that category is in one receipt, so the fit that predicts that receipt
    # never saw the category: it gets other candidates, never that one.
    line = next(
        line
        for line in predictions(run_dir)
        if (line["receipt_id"], line["position"]) == (IDS[4], 5)
    )
    assert line["candidates"]
    assert all(c["category_slug"] != RARE[1] for c in line["candidates"])
    assert summary["counts"]["classes"] == 5  # the other folds trained on it


def test_same_inputs_give_byte_identical_predictions(
    files: dict[str, Path], tmp_path: Path
) -> None:
    _, first, _ = train(files, tmp_path / "first")
    _, second, _ = train(files, tmp_path / "second")

    assert (first / "predictions.jsonl").read_bytes() == (second / "predictions.jsonl").read_bytes()


def test_the_encoder_sees_names_only_each_once(files: dict[str, Path]) -> None:
    encoder = FakeEncoder()

    item_categories_trained.run(trained_args(files), io.StringIO(), lambda: encoder)

    (texts,) = encoder.calls
    assert texts == sorted(set(texts))
    assert all(text.startswith("Sentinel") for text in texts)
    assert "SentinelShop" not in texts and "Знижка" not in texts


def test_the_harness_scores_the_run(files: dict[str, Path]) -> None:
    summary, _, _ = train(files)
    console = io.StringIO()

    index = harness.run(
        harness.parse_args(
            [
                "--receipts",
                str(files["receipts"]),
                "--runs",
                str(files["runs"]),
                "--ground-truth",
                str(files["truth"]),
                "--out",
                str(files["out"]),
                "--excluded",
                str(files["excluded"]),
                "--resamples",
                "50",
            ]
        ),
        console,
    )

    assert index is not None
    result = json.loads(
        (files["out"] / "runs" / f"{harness.file_stem(summary['run_id'])}.json").read_text()
    )
    assert result["run"]["backend"] == "trained"
    assert result["run"]["model_name"] == "item-tfidf-e5-logreg"
    assert result["headline"]["items"] == 46
    written = "".join(path.read_text() for path in files["out"].rglob("*") if path.is_file())
    assert "Sentinel" not in written and "rcpt_" not in written


def test_too_few_receipts_are_refused(files: dict[str, Path]) -> None:
    rows = [Row(f"r{n}", 1, "SentinelMilk", "groceries/groceries", True) for n in range(4)]

    with pytest.raises(UsageError, match="at least 5 receipts"):
        cross_validate(rows, np.zeros((4, 2)), ["groceries/groceries"])


def test_an_output_folder_inside_git_is_refused(files: dict[str, Path]) -> None:
    with pytest.raises(UsageError, match="inside a git repository"):
        train(files, REPOSITORY / "tmp" / "trained-runs")


def test_main_prints_usage_errors(
    files: dict[str, Path], capsys: pytest.CaptureFixture[str]
) -> None:
    argv = [
        "--ground-truth",
        str(files["truth"] / "missing.jsonl"),
        "--ingest",
        str(files["receipts"]),
        "--categories",
        str(files["categories"]),
        "--out",
        str(files["runs"]),
    ]

    assert item_categories_trained.main(argv) == 2
    assert "ground-truth file not found" in capsys.readouterr().err


def test_the_rows_are_the_runners_labelled_items_in_its_order(
    files: dict[str, Path], tmp_path: Path
) -> None:
    _, trained, _ = train(files)
    runner_args = item_categories_run.parse_args(
        [
            "--ground-truth",
            str(files["truth"] / "ground_truth.jsonl"),
            "--ingest",
            str(files["receipts"]),
            "--categories",
            str(files["categories"]),
            "--out",
            str(tmp_path / "runner"),
            "--excluded",
            str(files["excluded"]),
            "--backend",
            "stub",
        ]
    )
    runner_summary = item_categories_run.run(runner_args, io.StringIO())
    runner = predictions(tmp_path / "runner" / runner_summary["run_id"])

    labelled = {
        (receipt_id, position)
        for number, receipt_id in enumerate(IDS[:-1], start=1)
        for position, entry in enumerate(items_of(number), start=1)
        if entry["category_slug"] is not None and entry["name"] != "Знижка"
    }
    runner_keys = [(line["receipt_id"], line["position"]) for line in runner]
    trained_keys = [(line["receipt_id"], line["position"]) for line in predictions(trained)]
    assert trained_keys == [key for key in runner_keys if key in labelled]
    assert set(runner_keys) - set(trained_keys) == {(IDS[6], 6)}  # the unlabelled item
    assert (
        runner_summary["ground_truth_sha256"]
        == json.loads((trained / "run.json").read_text(encoding="utf-8"))["ground_truth_sha256"]
    )


def test_the_classifier_gets_unit_length_embeddings(
    files: dict[str, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    fitted: list[Any] = []

    def recording() -> Any:
        classifier = make_classifier()
        original = classifier.fit

        def fit(x: Any, y: Any) -> Any:
            fitted.append(x)
            return original(x, y)

        classifier.fit = fit
        return classifier

    monkeypatch.setattr(item_categories_trained, "make_classifier", recording)

    train(files)

    assert len(fitted) == 5
    for x in fitted:
        embedding = x.toarray()[:, -8:]  # the fake encoder's eight dimensions come last
        assert np.allclose(np.linalg.norm(embedding, axis=1), 1.0)


def test_scores_that_round_to_zero_are_left_out() -> None:
    slugs = ["a/one", "b/two", "c/three"]

    result = candidates(np.array([0.6, 4e-7, 0.3999996]), slugs)

    assert result == [
        {"category_slug": "a/one", "score": 0.6},
        {"category_slug": "c/three", "score": 0.4},
    ]


def test_main_prints_embedding_errors(
    files: dict[str, Path], capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    def missing() -> Any:
        raise EmbeddingError("the weights are not in the local Hugging Face cache")

    monkeypatch.setattr(item_categories_trained, "default_encoder", missing)
    argv = [
        "--ground-truth",
        str(files["truth"] / "ground_truth.jsonl"),
        "--ingest",
        str(files["receipts"]),
        "--categories",
        str(files["categories"]),
        "--out",
        str(files["runs"]),
        "--excluded",
        str(files["excluded"]),
    ]

    assert item_categories_trained.main(argv) == 2
    assert "error: the weights are not in the local Hugging Face cache" in capsys.readouterr().err
    assert not files["runs"].exists() or not any(files["runs"].iterdir())
