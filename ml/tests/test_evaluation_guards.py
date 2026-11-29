"""The evaluation guards on synthetic inputs: the receipt lists, adjustment lines, the sum rule,
unit price and quantity, the sideways segment, and the ground-truth export of a category run.

The standard set is the one of `tests/test_evaluation_harness.py` (its docstring): rcpt_000001's
QR total is 102.00, its reference items add up to 102.00 and its predicted ones to 100.00;
rcpt_000002's record is pre-filled by the run's model; rcpt_000003 is a card slip; rcpt_000004
failed. Every list, reason and name here is invented.
"""

import hashlib
import io
import json
from decimal import Decimal
from pathlib import Path
from typing import Any

import pytest

from evaluation import (
    guards,
    harness,
    item_categories_calibrate,
    item_categories_run,
    ocr_fields,
    ocr_run,
)
from evaluation import item_categories_combine as combine
from evaluation.common import UsageError
from evaluation.inputs import read_ground_truth, read_receipt_set, read_run
from evaluation.label_memory import LabelMemory
from evaluation.ocr_scoring import sum_adjustment
from evaluation.results import INDEX, Context, ResultsShapeError, check
from evaluation.truth import GroundTruth
from tests import evaluation_fixtures as fx
from tests.test_evaluation import ingest  # noqa: F401
from tests.test_evaluation import run_args as ocr_run_args
from tests.test_evaluation_harness import (  # noqa: F401
    G,
    H,
    all_text,
    category_inputs,
    inputs,
    result,
    run_harness,
    value,
)
from tests.test_item_categories_evaluation import (  # noqa: F401
    files,
    gt_line,
    item,
    make_run,
    predictions,
)
from tests.test_item_categories_evaluation import run_args as category_run_args
from tests.test_item_decisions_evaluation import combine_args, combo  # noqa: F401
from tests.test_item_decisions_evaluation import write_run as write_category_run

REASON = "invented reason: photo unreadable"


def write_list(path: Path, text: str) -> Path:
    path.write_text(text, encoding="utf-8")
    return path


# --- the list files ------------------------------------------------------------------------------


def test_the_exclusion_list_is_read(tmp_path: Path) -> None:
    path = write_list(
        tmp_path / "excluded.txt",
        "# receipts to leave out\n\nrcpt_000001  " + REASON + "\nrcpt_1234567\tduplicate  # dup\n",
    )
    assert guards.read_excluded(path) == {"rcpt_000001": REASON, "rcpt_1234567": "duplicate"}


@pytest.mark.parametrize(
    ("text", "message"),
    [
        ("rcpt_000001\n", "line 1 gives no reason"),
        ("# a comment\nrcpt_00001 too short\n", "line 2 does not start with a receipt id"),
        ("RCPT_000001 upper case\n", "line 1 does not start"),
        ("SentinelBread 40.00\n", "line 1 does not start"),
        ("rcpt_000001 one\nrcpt_000001 two\n", "line 2 repeats a receipt id"),
    ],
)
def test_a_bad_exclusion_list_is_refused(tmp_path: Path, text: str, message: str) -> None:
    path = write_list(tmp_path / "excluded.txt", text)
    with pytest.raises(UsageError, match=message) as error:
        guards.read_excluded(path)
    assert "excluded.txt" in str(error.value)
    # The error names the file and the line, never what the line says.
    for word in ("Sentinel", "one", "two", "upper", "short"):
        assert word not in str(error.value)


def test_the_sideways_list_is_strict(tmp_path: Path) -> None:
    path = write_list(tmp_path / "sideways.txt", "rcpt_000002\n# rcpt_000003\nrcpt_000004 # ok\n")
    assert guards.read_ids(path) == frozenset({"rcpt_000002", "rcpt_000004"})
    for text, message in (
        ("rcpt_000002 sideways\n", "line 1 has more than a receipt id"),
        ("rcpt_000002\nrcpt_000002\n", "line 2 repeats"),
        ("receipt 2\n", "line 1 does not start"),
    ):
        with pytest.raises(UsageError, match=message):
            guards.read_ids(write_list(path, text))
    with pytest.raises(UsageError, match="sideways list file not found"):
        guards.read_ids(tmp_path / "missing.txt")


def test_the_ids_selection_keeps_its_order_and_repeats_once(tmp_path: Path) -> None:
    path = write_list(tmp_path / "ids.txt", "rcpt_000003\nrcpt_000001  # first\nrcpt_000003\n")
    assert guards.read_id_list(path) == ["rcpt_000003", "rcpt_000001"]
    with pytest.raises(UsageError, match="line 1 has more than a receipt id"):
        guards.read_id_list(write_list(path, "rcpt_000003 extra\n"))


def test_a_default_list_is_optional_a_named_one_is_not(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The defaults do not exist (conftest): no list, said on the console.
    lists = guards.read_lists(None, None)
    assert lists == guards.ReceiptLists()
    assert lists.describe() == "exclusion list: none (no file); sideways list: none (no file)"
    with pytest.raises(UsageError, match=r"the exclusion list file nothing\.txt does not exist"):
        guards.read_lists(tmp_path / "nothing.txt", None)
    with pytest.raises(UsageError, match=r"the sideways list file nothing\.txt does not exist"):
        guards.read_lists(None, tmp_path / "nothing.txt")
    with pytest.raises(UsageError, match="does not exist"):
        guards.read_exclusions(tmp_path / "nothing.txt")
    # A folder where a list should be is a mistake, given or at the default place.
    (tmp_path / "folder").mkdir()
    with pytest.raises(UsageError, match="exclusion list file folder is not a regular file"):
        guards.read_exclusions(tmp_path / "folder")
    monkeypatch.setattr(guards, "DEFAULT_SIDEWAYS", tmp_path / "folder")
    with pytest.raises(UsageError, match="sideways list file folder is not a regular file"):
        guards.read_lists(None, None)
    # A default that exists is read.
    default = write_list(tmp_path / "excluded_receipts.txt", f"rcpt_000004 {REASON}\n")
    sideways = write_list(tmp_path / "sideways_receipts.txt", "")
    monkeypatch.setattr(guards, "DEFAULT_EXCLUDED", default)
    monkeypatch.setattr(guards, "DEFAULT_SIDEWAYS", sideways)
    lists = guards.read_lists(None, None)
    assert lists.excluded == frozenset({"rcpt_000004"})
    assert lists.sideways == frozenset()  # an empty list is a list: segments exist, empty
    assert lists.describe() == (
        "exclusion list: 1 receipt(s) (excluded_receipts.txt); "
        "sideways list: 0 receipt(s) (sideways_receipts.txt)"
    )


def test_listed_ids_must_be_in_the_receipt_set(inputs: dict[str, Path], tmp_path: Path) -> None:  # noqa: F811
    receipts = read_receipt_set(inputs["receipts"])
    lists = guards.ReceiptLists(
        excluded=frozenset({"rcpt_000001", "rcpt_000009"}), excluded_file="excluded.txt"
    )
    with pytest.raises(UsageError, match=r"excluded.txt: 1 id\(s\) are not in the receipt set"):
        guards.apply_lists(receipts, lists)
    lists = guards.ReceiptLists(sideways=frozenset({"rcpt_000008"}), sideways_file="sideways.txt")
    with pytest.raises(UsageError, match=r"sideways\.txt: 1 id"):
        guards.apply_lists(receipts, lists)
    applied = guards.apply_lists(
        receipts,
        guards.ReceiptLists(
            excluded=frozenset({"rcpt_000004"}), sideways=frozenset({"rcpt_000002"})
        ),
    )
    assert [(i.excluded, i.sideways) for i in applied.values()] == [
        (False, False),
        (False, True),
        (False, False),
        (True, False),
    ]
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000009 {REASON}\n")
    with pytest.raises(UsageError, match="not in the receipt set"):
        run_harness(inputs, "--excluded", str(excluded))


# --- adjustment lines ----------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("name", "expected"),
    [
        ("Округлення", True),
        ("  Знижка ", True),
        ("округлення", False),  # case counts
        ("Знижка 10%", False),
        ("Знижка на хліб", False),
        ("Rounding", False),
        (None, False),
    ],
)
def test_adjustment_lines_are_named_exactly(name: Any, expected: bool) -> None:
    assert guards.is_adjustment_line({"name": name, "amount": "0.01"}) is expected
    assert not guards.is_adjustment_line("Округлення")


def test_split_items_keeps_positions_and_adds_the_adjustment() -> None:
    document = {
        "items": [
            fx.item("Bread", "40.00"),
            {"name": "Округлення", "amount": "-0.02"},
            fx.item("Milk", "60.00"),
            {"name": "Знижка", "amount": "-1.50"},
            {"name": "Знижка", "amount": None},  # null counts as 0
            {"name": "Округлення", "amount": "n/a"},  # unreadable counts as 0
        ],
        "adjustment_amount": "-0.50",
    }
    real, adjustment = guards.split_items(document)
    assert [(position, item["name"]) for position, item in real] == [(1, "Bread"), (3, "Milk")]
    assert adjustment == Decimal("-2.02")
    assert guards.split_items({"items": [fx.item("Bread", "1.00")]})[1] == 0
    assert guards.split_items({"items": None, "adjustment_amount": None}) == ([], 0)
    assert guards.real_items(document) == [document["items"][0], document["items"][2]]


def r1_with(items: list[dict[str, Any]], **document: Any) -> list[dict[str, Any]]:
    """The standard truth with rcpt_000001's imported record holding `items` and `document`."""
    lines = fx.standard_truth()
    lines[0]["document"]["items"] = items
    lines[0]["document"].update(document)
    return lines


BREAD = fx.item("SentinelBread", "40.00")
MILK = fx.item("Milk 2.5% 900g", "60.00")


def test_adjustment_lines_are_not_reference_items(inputs: dict[str, Path]) -> None:  # noqa: F811
    lines = r1_with([BREAD, {"name": " Округлення ", "amount": "2.00"}, MILK])
    fx.write_truth(inputs["truth"], lines)
    predicted = fx.standard_predictions()
    # A predicted line named like an adjustment stays a predicted item: the model's error.
    predicted[0]["receipt"]["items"].append(fx.item("Округлення", "2.00"))
    fx.write_run(inputs["runs"], "run-a", predicted)
    run_harness(inputs)
    items = result(inputs, "run-a")["segments"]["all"]["items"]

    # r1: two reference items (the rounding line is not one), three predicted, two matched.
    assert (items["reference_items"], items["predicted_items"]) == (2, 3)
    assert value(items["main"]["recall"]) == 1.0
    assert value(items["main"]["precision"]) == pytest.approx(2 / 3)
    assert value(items["main"]["f1_micro"]) == pytest.approx(0.8)
    assert value(items["strict"]["f1_micro"]) == pytest.approx(0.8)
    # CER over the same two pairs as the standard run.
    assert (items["cer_normalised"]["numerator"], items["cer_normalised"]["denominator"]) == (1, 27)
    assert (items["cer_plain"]["numerator"], items["cer_plain"]["denominator"]) == (4, 27)


def sums(paths: dict[str, Path]) -> tuple[float, float, int]:
    payload = result(paths, "run-a")
    metric = payload["segments"]["all"]["items_sum_to_total"]
    return metric["numerator"], metric["denominator"], payload["counts"]["receipts_with_adjustment"]


@pytest.mark.parametrize(
    ("items", "document", "expected"),
    [
        # No adjustment: r1's predicted 100.00 is not the QR total 102.00 (only r2 adds up).
        ([BREAD, MILK, fx.item("Пакет", "2.00")], {}, (1, 3, 0)),
        # A rounding line of +2.00: 100.00 is the total less the adjustment.
        ([BREAD, MILK, {"name": "Округлення", "amount": "2.00"}], {}, (2, 3, 1)),
        # The version 3 key alone.
        ([BREAD, MILK], {"adjustment_amount": "2.00", "adjustment_kind": "rounding"}, (2, 3, 1)),
        # The key and a named line together: 1.50 + 0.50.
        (
            [BREAD, MILK, {"name": "Знижка", "amount": "0.50"}],
            {"adjustment_amount": "1.50"},
            (2, 3, 1),
        ),
        # Either one alone is not enough.
        ([BREAD, MILK], {"adjustment_amount": "1.50"}, (1, 3, 1)),
        # A zero adjustment is no adjustment.
        ([BREAD, MILK], {"adjustment_amount": "0.00"}, (1, 3, 0)),
    ],
)
def test_the_sum_check_takes_either_target(
    inputs: dict[str, Path],  # noqa: F811
    items: list[dict[str, Any]],
    document: dict[str, Any],
    expected: tuple[int, int, int],
) -> None:
    fx.write_truth(inputs["truth"], r1_with(items, **document))
    run_harness(inputs)
    assert sums(inputs) == expected


def test_the_sum_check_still_hits_when_the_model_lists_the_adjustment(
    inputs: dict[str, Path],  # noqa: F811
) -> None:
    fx.write_truth(
        inputs["truth"], r1_with([BREAD, MILK, {"name": "Округлення", "amount": "2.00"}])
    )
    predicted = fx.standard_predictions()
    predicted[0]["receipt"]["items"].append(fx.item("Округлення", "2.00"))
    fx.write_run(inputs["runs"], "run-a", predicted)
    run_harness(inputs)
    assert sums(inputs) == (2, 3, 1)


def test_a_pre_filled_record_gives_no_adjustment(inputs: dict[str, Path]) -> None:  # noqa: F811
    # r1's record is now a person's, pre-filled by the run's model: it is not ground truth for the
    # run, its adjustment included, so the receipt is checked against the total alone.
    lines = r1_with([BREAD, MILK, {"name": "Округлення", "amount": "2.00"}])
    lines[0] = fx.truth_line(
        "rcpt_000001", "manual", lines[0]["document"], prefilled_by="mlx-community/Model-A"
    )
    fx.write_truth(inputs["truth"], lines)
    run_harness(inputs)
    assert sums(inputs) == (1, 3, 0)
    # Another model's run uses it.
    meta = json.loads((inputs["runs"] / "run-a" / "run.json").read_text())
    meta["model_name"] = "openai/gpt-4.1-mini"
    (inputs["runs"] / "run-a" / "run.json").write_text(json.dumps(meta))
    run_harness(inputs)
    assert sums(inputs) == (2, 3, 1)


def test_the_adjustment_comes_from_the_items_record(inputs: dict[str, Path]) -> None:  # noqa: F811
    lines = r1_with([BREAD, MILK], adjustment_amount="2.00")
    # A disagreeing file is not ground truth: its adjustment is not used either.
    lines[0]["qr_check"] = "disagrees"
    fx.write_truth(inputs["truth"], lines)
    receipts = read_receipt_set(inputs["receipts"])
    records, _ = read_ground_truth(inputs["truth"])
    truth = GroundTruth(records, receipts)
    run = read_run(inputs["runs"] / "run-a")
    assert sum_adjustment(truth, "rcpt_000001", run) == 0
    lines[0]["qr_check"] = "agrees"
    fx.write_truth(inputs["truth"], lines)
    records, _ = read_ground_truth(inputs["truth"])
    assert sum_adjustment(GroundTruth(records, receipts), "rcpt_000001", run) == Decimal("2.00")
    assert sum_adjustment(GroundTruth(records, receipts), "rcpt_000003", run) == 0


# --- unit price and quantity -------------------------------------------------------------------


def test_unit_price_and_quantity_over_main_matched_pairs(inputs: dict[str, Path]) -> None:  # noqa: F811
    reference_milk = {**MILK, "unit_price": None}  # no unit price: not in that denominator
    fx.write_truth(inputs["truth"], r1_with([BREAD, reference_milk, fx.item("Пакет", "2.00")]))
    predicted = fx.standard_predictions()
    milk, bread = predicted[0]["receipt"]["items"]
    milk["quantity"] = "1"  # the same decimal as "1.000"
    bread["unit_price"] = "41.00"
    bread["quantity"] = "2.000"
    fx.write_run(inputs["runs"], "run-a", predicted)
    run_harness(inputs)
    items = result(inputs, "run-a")["segments"]["all"]["items"]

    unit_price, quantity = items["unit_price_match"], items["quantity_match"]
    assert (unit_price["numerator"], unit_price["denominator"]) == (0, 1)
    assert (quantity["numerator"], quantity["denominator"]) == (1, 2)
    assert value(quantity) == 0.5
    # Not part of F1.
    assert value(items["main"]["f1_micro"]) == pytest.approx(0.8)
    assert items["receipts"] == 2  # r3 has no item on either side: nothing in either denominator
    checked_only = result(inputs, "run-a")["segments"]["all"]["items_checked_only"]
    assert checked_only["unit_price_match"]["denominator"] == 0
    assert value(checked_only["quantity_match"]) is None
    table = (inputs["out"] / "tables" / "ocr_items.md").read_text(encoding="utf-8")
    assert "Unit price %" in table and "Quantity %" in table and "| 50.0 [" in table


def test_comparisons_carry_unit_price_and_quantity(inputs: dict[str, Path]) -> None:  # noqa: F811
    fx.write_run(inputs["runs"], "run-crops", fx.standard_predictions(), crops=True)
    index, _ = run_harness(inputs)
    assert index is not None
    (comparison,) = index["comparisons"]
    body = json.loads((inputs["out"] / comparison["file"]).read_text(encoding="utf-8"))
    for key in ("items.unit_price_match", "items.quantity_match"):
        assert body["differences"][key]["difference"] == 0.0


# --- the exclusion list in the harness ---------------------------------------------------------


def test_an_excluded_receipt_is_scored_by_no_run(inputs: dict[str, Path], tmp_path: Path) -> None:  # noqa: F811
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000001 {REASON}\n")
    index, console = run_harness(inputs, "--excluded", str(excluded))
    payload = result(inputs, "run-a")

    assert payload["counts"]["excluded_listed"] == 1
    all_ = payload["segments"]["all"]
    assert all_["receipts"] == 3
    # r1 gave the only item truth with items; r3 (a card slip) is left.
    assert (all_["items"]["receipts"], all_["items"]["reference_items"]) == (1, 0)
    assert all_["fields"]["total"]["denominator"] == 2
    assert index is not None
    assert index["inputs"]["excluded_receipts"] == 1
    assert index["inputs"]["sideways_receipts"] is None
    assert index["inputs"]["ground_truth"]["excluded_listed"] == 1
    assert "exclusion list: 1 receipt(s) (excluded.txt)" in console
    assert "invented" not in all_text(inputs["out"]) and "invented" not in console
    _, checked = run_harness(inputs, "--excluded", str(excluded), "--check")
    assert "run-a: ocr, 4 lines, 3 scored" in checked and "1 on the exclusion list" in checked


def test_without_a_list_nothing_is_excluded(inputs: dict[str, Path]) -> None:  # noqa: F811
    index, console = run_harness(inputs)
    assert index is not None
    assert index["inputs"]["excluded_receipts"] == 0
    assert index["inputs"]["ground_truth"]["excluded_listed"] == 0
    assert result(inputs, "run-a")["counts"]["excluded_listed"] == 0
    assert "exclusion list: none (no file); sideways list: none (no file)" in console
    with pytest.raises(UsageError, match="does not exist"):
        run_harness(inputs, "--sideways", str(inputs["receipts"] / "missing.txt"))


def test_an_excluded_receipt_gives_no_category_truth(
    category_inputs: dict[str, Path],  # noqa: F811
    tmp_path: Path,
) -> None:
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000001 {REASON}\n")
    index, _ = run_harness(category_inputs, "--excluded", str(excluded))
    cats = result(category_inputs, "cats")
    assert cats["counts"]["receipts_excluded_listed"] == 1
    assert cats["counts"]["receipts"] == 1  # the card slip; r2 is left out by the pre-fill rule
    assert cats["headline"]["items"] == 0
    assert index is not None
    assert index["inputs"]["ground_truth"]["excluded_listed"] == 2  # r1's two records
    _, checked = run_harness(category_inputs, "--excluded", str(excluded), "--check")
    assert "1 on the exclusion list" in checked


def test_an_excluded_receipts_labels_are_not_labels(
    category_inputs: dict[str, Path],  # noqa: F811
    tmp_path: Path,
) -> None:
    receipts = read_receipt_set(category_inputs["receipts"])
    records, _ = read_ground_truth(category_inputs["truth"])
    assert H in GroundTruth(records, receipts).category_slugs()
    applied = guards.apply_lists(receipts, guards.ReceiptLists(excluded=frozenset({"rcpt_000001"})))
    # Soap (H) was only on the excluded receipt.
    assert H not in GroundTruth(records, applied).category_slugs()


# --- adjustment lines in category scoring ------------------------------------------------------


def test_an_adjustment_line_is_never_a_category_row(category_inputs: dict[str, Path]) -> None:  # noqa: F811
    lines = [
        json.loads(text)
        for text in (category_inputs["truth"] / "ground_truth.jsonl").read_text().splitlines()
    ]
    manual = lines[1]["document"]["items"]
    # Soap goes to position 4; the discount line takes position 3 with a slug no item has.
    manual.insert(2, {"name": "Знижка", "amount": "-1.00", "category_slug": "other/other-spending"})
    fx.write_truth(category_inputs["truth"], lines)
    folder = category_inputs["runs"] / "cats"
    predicted = [
        json.loads(text) for text in (folder / "predictions.jsonl").read_text().splitlines()
    ]
    for entry in predicted:
        if entry["receipt_id"] == "rcpt_000001" and entry["position"] == 3:
            entry["position"] = 4  # Soap's line follows Soap
    predicted.append(fx.category_line("rcpt_000001", 3, [("other/other-spending", 0.9)]))
    folder.joinpath("predictions.jsonl").write_text(
        "".join(json.dumps(entry) + "\n" for entry in predicted), encoding="utf-8"
    )
    run_harness(category_inputs)
    cats = result(category_inputs, "cats")

    assert cats["counts"]["adjustment_lines"] == 1
    assert cats["counts"]["unmatched_lines"] == 1  # only the line for position 9
    assert cats["headline"]["items"] == 3
    assert value(cats["headline"]["accuracy"]) == pytest.approx(2 / 3)
    slugs = {row["category_slug"] for row in cats["per_class"]}
    assert "other/other-spending" not in slugs
    receipts = read_receipt_set(category_inputs["receipts"])
    records, _ = read_ground_truth(category_inputs["truth"])
    assert "other/other-spending" not in GroundTruth(records, receipts).category_slugs()


# --- the sideways segment ------------------------------------------------------------------------


def test_sideways_and_upright_segments(inputs: dict[str, Path], tmp_path: Path) -> None:  # noqa: F811
    run_harness(inputs)
    segments = result(inputs, "run-a")["segments"]
    assert segments["sideways"] is None and segments["upright"] is None
    by_segment = (inputs["out"] / "tables" / "ocr_fields_by_segment.md").read_text()
    assert "sideways" not in by_segment.split("\n\n")[1]  # no row; the note may name it

    sideways = write_list(tmp_path / "sideways.txt", "rcpt_000002\n")
    index, _ = run_harness(inputs, "--sideways", str(sideways))
    segments = result(inputs, "run-a")["segments"]
    assert segments["sideways"]["receipts"] == 1
    assert segments["upright"]["receipts"] == 3
    assert value(segments["sideways"]["fields"]["total"]) == 1.0
    assert index is not None and index["inputs"]["sideways_receipts"] == 1
    rows = (inputs["out"] / "tables" / "ocr_fields_by_segment.csv").read_text().splitlines()
    assert [row.split(",")[3] for row in rows if ",sideways," in row or ",upright," in row] == [
        "sideways",
        "upright",
    ]


def test_outputs_with_lists_are_byte_identical(inputs: dict[str, Path], tmp_path: Path) -> None:  # noqa: F811
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000004 {REASON}\n")
    sideways = write_list(tmp_path / "sideways.txt", "rcpt_000002\n")
    options = ("--excluded", str(excluded), "--sideways", str(sideways))
    run_harness(inputs, *options)
    first = {p.relative_to(inputs["out"]): p.read_bytes() for p in inputs["out"].rglob("*.*")}
    second_out = tmp_path / "second"
    run_harness({**inputs, "out": second_out}, *options)
    second = {p.relative_to(second_out): p.read_bytes() for p in second_out.rglob("*.*")}
    assert first == second
    text = all_text(inputs["out"])
    assert "rcpt_" not in text and "invented" not in text
    assert hashlib.sha256(excluded.read_bytes()).hexdigest() not in text


@pytest.mark.parametrize(
    "smuggle",
    [
        lambda section: section.update(excluded_receipts="rcpt_000004 invented"),
        lambda section: section.update(excluded_receipts=["rcpt_000004"]),
        lambda section: section.update(sideways_receipts=["rcpt_000002"]),
        lambda section: section.update(excluded_receipts_sha256="0" * 64),
        lambda section: section["ground_truth"].update(excluded_listed="rcpt_000004"),
    ],
)
def test_the_writer_refuses_list_content(inputs: dict[str, Path], smuggle: Any) -> None:  # noqa: F811
    index, _ = run_harness(inputs)
    assert index is not None
    context = Context(frozenset(harness.run_values([read_run(inputs["runs"] / "run-a")])))
    check(index, INDEX, context)
    smuggle(index["inputs"])
    with pytest.raises(ResultsShapeError) as error:
        check(index, INDEX, context)
    assert "rcpt_" not in str(error.value)


# --- the export a category run was made from ---------------------------------------------------


def test_the_harness_refuses_a_category_run_of_another_export(
    category_inputs: dict[str, Path],  # noqa: F811
) -> None:
    with pytest.raises(UsageError, match="cats does not name the ground-truth export"):
        run_harness(category_inputs, stamp=False)
    meta_path = category_inputs["runs"] / "cats" / "run.json"
    meta = json.loads(meta_path.read_text())
    meta["ground_truth_sha256"] = "0" * 64
    meta_path.write_text(json.dumps(meta))
    with pytest.raises(UsageError, match="cats was made from another ground-truth export"):
        run_harness(category_inputs, stamp=False)
    meta["ground_truth_sha256"] = fx.export_sha256(category_inputs["truth"])
    meta_path.write_text(json.dumps(meta))
    with pytest.raises(UsageError, match="cats does not name the exclusion list"):
        run_harness(category_inputs, stamp=False)
    meta["excluded_sha256"] = guards.excluded_sha256(())
    meta_path.write_text(json.dumps(meta))
    index, _ = run_harness(category_inputs, stamp=False)
    assert index is not None
    # An OCR run names no export and needs none.
    fx.write_run(category_inputs["runs"], "run-a", fx.standard_predictions())
    run_harness(category_inputs, stamp=False)


def test_the_runner_records_its_export(files: dict[str, Path]) -> None:  # noqa: F811
    summary = item_categories_run.run(category_run_args(files), io.StringIO())
    digest = hashlib.sha256(files["ground_truth"].read_bytes()).hexdigest()
    assert summary["ground_truth_sha256"] == digest
    run_json = json.loads((files["out"] / summary["run_id"] / "run.json").read_text())
    assert run_json["ground_truth_sha256"] == digest


def test_verify_combine_and_calibrate_refuse_another_export(
    files: dict[str, Path],  # noqa: F811
    combo: dict[str, Any],  # noqa: F811
    tmp_path: Path,
) -> None:
    proposer = item_categories_run.run(category_run_args(files), io.StringIO())
    proposer_dir = files["out"] / proposer["run_id"]
    with files["ground_truth"].open("a", encoding="utf-8") as file:
        file.write(json.dumps(gt_line("rcpt_000004", [item("Гвинт", None)])) + "\n")
    args = category_run_args(files)
    args.backend = "decisions"
    args.verify = proposer_dir
    with pytest.raises(UsageError, match=r"--verify: .* was made from another ground-truth export"):
        item_categories_run.run(args, io.StringIO())

    other = write_category_run(
        tmp_path / "other", "run-o", [], model_name="model-o", ground_truth_sha256="0" * 64
    )
    unnamed = write_category_run(tmp_path / "unnamed", "run-u", [], model_name="model-u")
    for bad, message in ((other, "run-o was made from another"), (unnamed, "run-u does not name")):
        combined = combine_args(combo, "--method", "average")
        combined.run = [combo["a"], bad]
        with pytest.raises(UsageError, match=message):
            combine.run(combined, io.StringIO())
    summary = combine.run(combine_args(combo, "--method", "average"), io.StringIO())
    assert summary["ground_truth_sha256"] == combo["sha"]

    run_dir = make_run(tmp_path, [("rcpt_000001", 1, G, 0.9)])
    truth = tmp_path / "gt.jsonl"
    truth.write_text(json.dumps(gt_line("rcpt_000001", [item("x", G)])) + "\n")
    calibrate = item_categories_calibrate.parse_args(
        ["--run", str(run_dir), "--ground-truth", str(truth), "--out", str(tmp_path / "m")]
    )
    with pytest.raises(UsageError, match="the run does not name the ground-truth export"):
        item_categories_calibrate.run(calibrate, io.StringIO())
    calibrate.ground_truth = tmp_path / "missing.jsonl"
    with pytest.raises(UsageError, match=r"ground-truth file not found: missing\.jsonl"):
        item_categories_calibrate.run(calibrate, io.StringIO())


# --- the exclusion list and adjustment lines in the category commands --------------------------


def recorded_texts(monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, ...]]:
    from app.categorise.stub import StubCategoriser

    sent: list[tuple[str, ...]] = []
    real = StubCategoriser.categorise

    def record(self: StubCategoriser, request: Any) -> Any:
        sent.append(tuple(request.texts))
        return real(self, request)

    monkeypatch.setattr(StubCategoriser, "categorise", record)
    return sent


def test_the_runner_drops_excluded_receipts_first(
    files: dict[str, Path],  # noqa: F811
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    sent = recorded_texts(monkeypatch)
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000001 {REASON}\n")
    out = io.StringIO()
    summary = item_categories_run.run(
        category_run_args(files, "--memory", "--excluded", str(excluded)), out
    )
    lines = predictions(files["out"] / summary["run_id"])
    assert {line["receipt_id"] for line in lines} == {"rcpt_000002"}
    # Not learned either: without rcpt_000001's labels the memory cannot answer for rcpt_000002.
    assert all(line["source"] == "model" for line in lines)
    assert sent == [("Мол900г", "Хліб")]
    assert summary["counts"]["receipts_excluded_listed"] == 1
    assert "exclusion list: 1 receipt(s) (excluded.txt)" in out.getvalue()
    assert "invented" not in out.getvalue()
    write_list(excluded, f"rcpt_000009 {REASON}\n")
    with pytest.raises(UsageError, match="not in the receipt set"):
        item_categories_run.run(category_run_args(files, "--excluded", str(excluded)), out)


def test_the_runner_never_sends_or_learns_an_adjustment_line(
    files: dict[str, Path],  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    lines = [json.loads(text) for text in files["ground_truth"].read_text().splitlines()]
    first = next(line for line in lines if line["ingest_id"] == "rcpt_000001")
    first["document"]["items"].insert(
        1, {"name": "Округлення", "amount": "0.02", "category_slug": "groceries/groceries"}
    )
    files["ground_truth"].write_text("".join(json.dumps(line) + "\n" for line in lines))
    sent = recorded_texts(monkeypatch)
    learned: list[str] = []
    real_add = LabelMemory.add

    def add(self: LabelMemory, name: str, slug: str) -> None:
        learned.append(name)
        real_add(self, name, slug)

    monkeypatch.setattr(LabelMemory, "add", add)
    summary = item_categories_run.run(category_run_args(files, "--memory"), io.StringIO())

    positions = [
        (line["receipt_id"], line["position"])
        for line in predictions(files["out"] / summary["run_id"])
    ]
    # rcpt_000001's pet food keeps its position 3.
    assert positions == [
        ("rcpt_000001", 1),
        ("rcpt_000001", 3),
        ("rcpt_000002", 1),
        ("rcpt_000002", 2),
    ]
    assert all("Округлення" not in texts for texts in sent)
    assert "Округлення" not in learned and learned
    assert summary["counts"]["labelled_items"] == 3


def test_combine_drops_the_excluded_receipts_lines(combo: dict[str, Any], tmp_path: Path) -> None:  # noqa: F811
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000000 {REASON}\n")
    for run_dir in (combo["a"], combo["b"]):
        fx.made_with_list(run_dir, {"rcpt_000000"})
    out = io.StringIO()
    summary = combine.run(
        combine_args(combo, "--method", "average", "--excluded", str(excluded)), out
    )
    counts = summary["counts"]
    assert counts["items"] == 27
    assert (counts["items_excluded_listed"], counts["receipts_excluded_listed"]) == (3, 1)
    lines = predictions(combo["out"] / summary["run_id"])
    assert "rcpt_000000" not in {line["receipt_id"] for line in lines}
    assert "3 on the exclusion list left out" in out.getvalue()
    assert "invented" not in out.getvalue()


def test_calibrate_never_fits_on_an_excluded_receipt(tmp_path: Path) -> None:
    rows = [
        (f"rcpt_00000{receipt}", n + 1, G if n % 4 else "other/other-spending", 0.5 + n / 100)
        for receipt in (1, 2)
        for n in range(30)
    ]
    run_dir = make_run(tmp_path, rows)
    truth = tmp_path / "gt.jsonl"
    truth.write_text(
        "".join(
            json.dumps(gt_line(f"rcpt_00000{receipt}", [item(f"x {n}", G) for n in range(30)]))
            + "\n"
            for receipt in (1, 2)
        )
    )
    summary = json.loads((run_dir / "run.json").read_text())
    summary["ground_truth_sha256"] = hashlib.sha256(truth.read_bytes()).hexdigest()
    summary["excluded_sha256"] = guards.excluded_sha256({"rcpt_000002"})
    (run_dir / "run.json").write_text(json.dumps(summary))
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000002 {REASON}\n")
    out = io.StringIO()
    fitted = item_categories_calibrate.run(
        item_categories_calibrate.parse_args(
            [
                "--run",
                str(run_dir),
                "--ground-truth",
                str(truth),
                "--out",
                str(tmp_path / "models"),
                "--excluded",
                str(excluded),
            ]
        ),
        out,
    )
    assert fitted["items"] == 30
    assert "30 prediction line(s) of listed receipts left out" in out.getvalue()


# --- ocr_fields -----------------------------------------------------------------------------------


def test_ocr_fields_leaves_excluded_receipts_out(ingest: Path, tmp_path: Path) -> None:  # noqa: F811
    out = tmp_path / "runs"
    ocr_run.run(ocr_run.parse_args(ocr_run_args(ingest, out)), io.StringIO())
    (run_dir,) = out.iterdir()
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000002 {REASON}\n")
    console = io.StringIO()
    scores = ocr_fields.run(
        ocr_fields.parse_args(["--run", str(run_dir), "--excluded", str(excluded)]), console
    )
    # The standard OCR run: 1, 2 and 5 scored against a QR; 2 is listed now.
    assert scores["excluded"] == 1
    assert scores["scored_with_qr"] == 2
    assert scores["items_sum_to_qr_total"]["of"] == 2
    assert "excluded (listed) 1" in console.getvalue()
    assert json.loads((run_dir / "scores.json").read_text())["excluded"] == 1
    assert ocr_fields.run(ocr_fields.parse_args(["--run", str(run_dir)]), console)["excluded"] == 0
    write_list(excluded, f"rcpt_000099 {REASON}\n")
    with pytest.raises(UsageError, match="not in the receipt set"):
        ocr_fields.run(
            ocr_fields.parse_args(["--run", str(run_dir), "--excluded", str(excluded)]), console
        )
    with pytest.raises(UsageError, match="does not exist"):
        ocr_fields.run(
            ocr_fields.parse_args(["--run", str(run_dir), "--excluded", str(tmp_path / "no")]),
            console,
        )


def test_a_typed_total_is_used_only_without_a_qr_total(inputs: dict[str, Path]) -> None:  # noqa: F811
    # rcpt_000005: a fiscal receipt without a QR code; a person typed its total and a rounding.
    fx.write_receipt_set(inputs["receipts"], [*fx.PARTS, "rcpt_000005"])
    document = fx.document(
        "fiscal",
        [
            fx.item("Tea", "10.00"),
            fx.item("Sugar", "19.99"),
            {"name": "Округлення", "amount": "0.01"},
        ],
        total="30.00",
    )
    lines = [*fx.standard_truth(), fx.truth_line("rcpt_000005", "manual", document)]
    fx.write_truth(inputs["truth"], lines)
    predicted = [
        *fx.standard_predictions(),
        fx.prediction(
            "rcpt_000005",
            body=fx.receipt("fiscal", [fx.item("Tea", "10.00"), fx.item("Sugar", "19.99")]),
        ),
    ]
    fx.write_run(inputs["runs"], "run-a", predicted)
    run_harness(inputs)
    assert sums(inputs) == (2, 4, 1)  # r2, and r5 against 30.00 less 0.01
    # The QR fields are never scored against a typed value.
    assert result(inputs, "run-a")["segments"]["all"]["fields"]["total"]["denominator"] == 3
    # Pre-filled by the run's model: neither its total nor its adjustment counts for the run.
    lines[-1] = fx.truth_line(
        "rcpt_000005", "manual", document, prefilled_by="mlx-community/Model-A"
    )
    fx.write_truth(inputs["truth"], lines)
    run_harness(inputs)
    assert sums(inputs) == (1, 3, 0)


# --- review fixes --------------------------------------------------------------------------------


def test_the_cost_leaves_listed_receipts_out(inputs: dict[str, Path], tmp_path: Path) -> None:  # noqa: F811
    records = fx.standard_predictions()
    for number, record in enumerate(records):
        record["diagnostics"] = {"model_calls": 1, "cost_usd": f"0.00{number + 1}"}
    fx.write_run(inputs["runs"], "run-h", records, backend="openrouter", model="vendor/model-h")
    excluded = write_list(
        tmp_path / "excluded.txt",
        "".join(f"rcpt_00000{n} {REASON}\n" for n in (2, 3, 4)),
    )
    run_harness(inputs, "--excluded", str(excluded))
    cost = result(inputs, "run-h")["cost_usd"]
    # Only rcpt_000001 is scored, so only its call is counted.
    assert cost["receipts_with_cost"] == 1
    assert Decimal(cost["total_usd"]) == Decimal("0.001")
    assert result(inputs, "run-h")["segments"]["all"]["seconds_per_receipt"]["count"] == 1


def test_the_list_digest_ignores_reasons_and_order(tmp_path: Path) -> None:
    empty = hashlib.sha256(b"").hexdigest()
    assert guards.excluded_sha256(()) == empty == guards.ReceiptLists().excluded_sha256
    first = write_list(tmp_path / "a.txt", f"rcpt_000002 {REASON}\nrcpt_000001 other\n")
    second = write_list(tmp_path / "b.txt", "﻿rcpt_000001 changed\nrcpt_000002 again\n")
    one, two = guards.read_exclusions(first), guards.read_exclusions(second)
    assert one.excluded_sha256 == two.excluded_sha256 != empty
    assert one.excluded_sha256 == hashlib.sha256(b"rcpt_000001\nrcpt_000002\n").hexdigest()


def test_the_harness_refuses_a_category_run_made_with_another_list(
    category_inputs: dict[str, Path],  # noqa: F811
    tmp_path: Path,
) -> None:
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000002 {REASON}\n")
    # Made with no list, scored with one.
    fx.stamp_category_runs(category_inputs["runs"], category_inputs["truth"])
    with pytest.raises(UsageError, match="cats was made with another exclusion list"):
        run_harness(category_inputs, "--excluded", str(excluded), stamp=False)
    fx.made_with_list(category_inputs["runs"] / "cats", {"rcpt_000002"})
    index, _ = run_harness(category_inputs, "--excluded", str(excluded), stamp=False)
    assert index is not None
    # The digest stays in the private run folder: never in the results.
    assert guards.excluded_sha256({"rcpt_000002"}) not in all_text(category_inputs["out"])


def test_a_nested_category_run_of_another_export_is_refused(
    category_inputs: dict[str, Path],  # noqa: F811
) -> None:
    folder = category_inputs["runs"] / "cats"
    deep = category_inputs["runs"] / "pilot" / "items" / "cats"
    deep.parent.mkdir(parents=True)
    folder.rename(deep)
    fx.stamp_category_runs(category_inputs["runs"], category_inputs["truth"])
    meta = json.loads((deep / "run.json").read_text())
    meta["ground_truth_sha256"] = "f" * 64
    (deep / "run.json").write_text(json.dumps(meta))
    with pytest.raises(UsageError, match="cats was made from another ground-truth export"):
        run_harness(category_inputs, stamp=False)


def test_a_category_run_without_any_export_is_refused_as_such(
    category_inputs: dict[str, Path],  # noqa: F811
) -> None:
    fx.stamp_category_runs(category_inputs["runs"], category_inputs["truth"])
    (category_inputs["truth"] / "ground_truth.jsonl").unlink()
    with pytest.raises(UsageError, match="cats: there is no ground-truth export to check it"):
        run_harness(category_inputs, stamp=False)


def test_verify_combine_and_calibrate_refuse_another_list(
    files: dict[str, Path],  # noqa: F811
    combo: dict[str, Any],  # noqa: F811
    tmp_path: Path,
) -> None:
    proposer = item_categories_run.run(category_run_args(files), io.StringIO())
    assert proposer["excluded_sha256"] == guards.excluded_sha256(())
    excluded = write_list(tmp_path / "excluded.txt", f"rcpt_000003 {REASON}\n")
    listed = item_categories_run.run(
        category_run_args(files, "--excluded", str(excluded)), io.StringIO()
    )
    assert listed["excluded_sha256"] == guards.excluded_sha256({"rcpt_000003"})
    args = category_run_args(files, "--excluded", str(excluded))
    args.backend = "decisions"
    args.verify = files["out"] / proposer["run_id"]
    with pytest.raises(UsageError, match=r"--verify: .* was made with another exclusion list"):
        item_categories_run.run(args, io.StringIO())

    combined = combine_args(combo, "--method", "average", "--excluded", str(excluded))
    with pytest.raises(UsageError, match="run-a was made with another exclusion list"):
        combine.run(combined, io.StringIO())
    summary = combine.run(combine_args(combo, "--method", "average"), io.StringIO())
    assert summary["excluded_sha256"] == guards.excluded_sha256(())

    run_dir = make_run(tmp_path, [("rcpt_000001", 1, G, 0.9)])
    truth = tmp_path / "gt.jsonl"
    truth.write_text(json.dumps(gt_line("rcpt_000001", [item("x", G)])) + "\n")
    calibrate = item_categories_calibrate.parse_args(
        [
            "--run",
            str(run_dir),
            "--ground-truth",
            str(truth),
            "--out",
            str(tmp_path / "m"),
            "--excluded",
            str(excluded),
        ]
    )
    summary = json.loads((run_dir / "run.json").read_text())
    summary["ground_truth_sha256"] = hashlib.sha256(truth.read_bytes()).hexdigest()
    (run_dir / "run.json").write_text(json.dumps(summary))
    with pytest.raises(UsageError, match="the run does not name the exclusion list"):
        item_categories_calibrate.run(calibrate, io.StringIO())
    fx.made_with_list(run_dir, set())
    with pytest.raises(UsageError, match="the run was made with another exclusion list"):
        item_categories_calibrate.run(calibrate, io.StringIO())


def test_a_tax_service_record_hides_a_persons_adjustment(inputs: dict[str, Path]) -> None:  # noqa: F811
    # rcpt_000001 has the register's own record (no adjustment: the app's reader does not read a
    # register's rounding or receipt-level discount) and a person's record with a rounding line.
    # The register's record comes first, so the sum check uses the total alone: a known limit.
    lines = r1_with([BREAD, MILK])
    lines.insert(
        1,
        fx.truth_line(
            "rcpt_000001",
            "manual",
            fx.document("fiscal", [BREAD, MILK, {"name": "Округлення", "amount": "2.00"}]),
        ),
    )
    fx.write_truth(inputs["truth"], lines)
    run_harness(inputs)
    assert sums(inputs) == (1, 3, 0)


def test_unreadable_predicted_numbers_are_misses(inputs: dict[str, Path]) -> None:  # noqa: F811
    predicted = fx.standard_predictions()
    milk, bread = predicted[0]["receipt"]["items"]
    milk["unit_price"], milk["quantity"] = "sixty", None
    bread["unit_price"], bread["quantity"] = "40,00", "1 шт"
    fx.write_run(inputs["runs"], "run-a", predicted)
    run_harness(inputs)
    items = result(inputs, "run-a")["segments"]["all"]["items"]
    for key in ("unit_price_match", "quantity_match"):
        assert (items[key]["numerator"], items[key]["denominator"]) == (0, 2)


def test_a_card_slip_with_an_adjustment_is_not_sum_checked(inputs: dict[str, Path]) -> None:  # noqa: F811
    lines = fx.standard_truth()
    lines[2]["document"]["adjustment_amount"] = "-5.00"
    lines[2]["document"]["items"] = [{"name": "Знижка", "amount": "-1.00"}]
    fx.write_truth(inputs["truth"], lines)
    run_harness(inputs)
    assert sums(inputs) == (1, 3, 0)
