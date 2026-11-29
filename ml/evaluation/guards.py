"""The evaluation's guards: rules fixed before the first full run, in one place.

**Receipt lists** (files outside the repository, kept by hand):

- the exclusion list (`--excluded`, by default
  `~/Documents/money_bin_data/eval/excluded_receipts.txt`): one receipt per line,
  `rcpt_NNNNNN  reason` (the id, white space, a reason of any words). A listed receipt is scored
  by no run and gives no ground truth (a photo that cannot be read, a receipt that is not one, a
  duplicate). The reason is for the owner; it is never read further and
  never reaches the results;
- the sideways list (`--sideways`, default `.../sideways_receipts.txt`): one id per line, the
  receipts photographed sideways; it gives the OCR segments `sideways` and `upright`.

In both, `#` starts a comment and blank lines are skipped. A malformed id, a missing reason (the
exclusion list), a repeated id, or an id that is not in the receipt set is a `UsageError` that
names the file and the line (or a count), never the line's content. A default file that does not
exist means an empty list (the exclusion list) or no list (the sideways list; its segments are
then null); a file named explicitly must exist. `index.json` gets the number of listed receipts,
never a digest of a list (a digest of a short list of ids could be searched for) nor a reason.

**Receipt-level adjustment lines.** A receipt's rounding ("Округлення") or whole-receipt discount
("Знижка") is not an item: it is part of the total (`total = items + adjustment`). In a
ground-truth document it is either an item line with exactly one of those names (an older
document) or the document's own `adjustment_amount` (document schema version 3). `split_items`
gives the real items with their 1-based positions in the document's `items` (never renumbered, so
an item-category line still points at the same item) and the adjustment, which everything that
scores uses instead of the raw item list. A *predicted* line with such a name stays a predicted
item: the OCR prompt tells the model not to list rounding lines, so listing one is the model's
error and costs it precision.
"""

import hashlib
import re
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from decimal import Decimal
from pathlib import Path
from typing import Any

from evaluation.common import UsageError
from evaluation.inputs import ReceiptInfo, file_sha256
from evaluation.matching import decimal_or_none

RECEIPT_ID = re.compile(r"\Arcpt_[0-9]{6,}\Z")
LISTS = Path("~/Documents/money_bin_data/eval")
DEFAULT_EXCLUDED = LISTS / "excluded_receipts.txt"
DEFAULT_SIDEWAYS = LISTS / "sideways_receipts.txt"
ADJUSTMENT_NAMES = frozenset({"Округлення", "Знижка"})


def _entries(path: Path, label: str) -> Iterator[tuple[int, str, str]]:
    """(line number, id, the rest) of every line that is not blank or a comment; the id must have
    the ingest-id form."""
    if not path.is_file():
        raise UsageError(f"{label} file not found: {path.name}")
    # `utf-8-sig`: a byte-order mark an editor wrote does not break line 1.
    for number, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), start=1):
        text = line.split("#", 1)[0].strip()
        if not text:
            continue
        receipt_id = text.split(maxsplit=1)[0]
        rest = text[len(receipt_id) :].strip()
        if not RECEIPT_ID.match(receipt_id):
            raise UsageError(f"{path.name}: line {number} does not start with a receipt id")
        yield number, receipt_id, rest


def read_id_list(path: Path, label: str = "--ids") -> list[str]:
    """Receipt ids in the file's order, a repeated one kept once (the `--ids` selection of the
    run scripts: blank lines and `#` comments skipped)."""
    ids: dict[str, None] = {}
    for number, receipt_id, rest in _entries(path, label):
        if rest:
            raise UsageError(f"{path.name}: line {number} has more than a receipt id")
        ids.setdefault(receipt_id)
    return list(ids)


def read_excluded(path: Path) -> dict[str, str]:
    """The exclusion list: id -> reason."""
    excluded: dict[str, str] = {}
    for number, receipt_id, reason in _entries(path, "the exclusion list"):
        if not reason:
            raise UsageError(f"{path.name}: line {number} gives no reason")
        if receipt_id in excluded:
            raise UsageError(f"{path.name}: line {number} repeats a receipt id")
        excluded[receipt_id] = reason
    return excluded


def read_ids(path: Path) -> frozenset[str]:
    """The sideways list: ids only, each once."""
    ids: set[str] = set()
    for number, receipt_id, rest in _entries(path, "the sideways list"):
        if rest:
            raise UsageError(f"{path.name}: line {number} has more than a receipt id")
        if receipt_id in ids:
            raise UsageError(f"{path.name}: line {number} repeats a receipt id")
        ids.add(receipt_id)
    return frozenset(ids)


def list_path(given: Path | None, default: Path, label: str) -> Path | None:
    """The list file to read: the one given (it must be a file), else the default when it exists
    (it must be a file too: a folder there is a mistake, not "no list"), else None."""
    if given is not None:
        path = given.expanduser()
        if not path.exists():
            raise UsageError(f"the {label} file {path.name} does not exist")
    else:
        path = default.expanduser()
        if not path.exists():
            return None
    if not path.is_file():
        raise UsageError(f"the {label} file {path.name} is not a regular file")
    return path


def excluded_sha256(ids: Iterable[str]) -> str:
    """The digest an item-category run records of the exclusion list it was made with: SHA-256 over
    the sorted ids, one per line (so a reason can be edited freely; no list, or an empty one, is
    the digest of the empty text). It is written to the private run folder only, never to
    `eval/results/`."""
    text = "".join(f"{receipt_id}\n" for receipt_id in sorted(set(ids)))
    return hashlib.sha256(text.encode()).hexdigest()


@dataclass(frozen=True)
class ReceiptLists:
    """The receipt lists a command read. `sideways` is None when no sideways list was read."""

    excluded: frozenset[str] = frozenset()
    sideways: frozenset[str] | None = None
    excluded_file: str | None = None
    sideways_file: str | None = None

    @property
    def excluded_sha256(self) -> str:
        return excluded_sha256(self.excluded)

    def describe_excluded(self) -> str:
        """The exclusion list for the console: a count and a file name only."""
        if self.excluded_file is None:
            return "exclusion list: none (no file)"
        return f"exclusion list: {len(self.excluded)} receipt(s) ({self.excluded_file})"

    def describe(self) -> str:
        """Both lists for the console: counts and file names only."""
        sideways = (
            f"{len(self.sideways)} receipt(s) ({self.sideways_file})"
            if self.sideways is not None
            else "none (no file)"
        )
        return f"{self.describe_excluded()}; sideways list: {sideways}"

    def check_in(self, known: set[str] | frozenset[str] | dict[str, Any]) -> None:
        """Refuse a listed id that is not in the receipt set (a typo would silently do nothing)."""
        for ids, name in ((self.excluded, self.excluded_file), (self.sideways, self.sideways_file)):
            unknown = sum(1 for receipt_id in ids or () if receipt_id not in known)
            if unknown:
                raise UsageError(f"{name}: {unknown} id(s) are not in the receipt set")


def read_lists(excluded: Path | None, sideways: Path | None = None) -> ReceiptLists:
    """Both lists: each the file given, else its default file when that exists."""
    excluded_path = list_path(excluded, DEFAULT_EXCLUDED, "exclusion list")
    sideways_path = list_path(sideways, DEFAULT_SIDEWAYS, "sideways list")
    return ReceiptLists(
        excluded=frozenset(read_excluded(excluded_path)) if excluded_path else frozenset(),
        sideways=read_ids(sideways_path) if sideways_path else None,
        excluded_file=excluded_path.name if excluded_path else None,
        sideways_file=sideways_path.name if sideways_path else None,
    )


def read_exclusions(excluded: Path | None) -> ReceiptLists:
    """The exclusion list only (the commands that have no segments)."""
    path = list_path(excluded, DEFAULT_EXCLUDED, "exclusion list")
    return ReceiptLists(
        excluded=frozenset(read_excluded(path)) if path else frozenset(),
        excluded_file=path.name if path else None,
    )


def apply_lists(receipts: dict[str, ReceiptInfo], lists: ReceiptLists) -> dict[str, ReceiptInfo]:
    """The receipt set with `excluded` and `sideways` set from the lists."""
    lists.check_in(receipts)
    return {
        receipt_id: replace(
            info,
            excluded=receipt_id in lists.excluded,
            sideways=None if lists.sideways is None else receipt_id in lists.sideways,
        )
        for receipt_id, info in receipts.items()
    }


def export_digest(path: Path) -> str:
    """The SHA-256 of a ground-truth export (a category run's `ground_truth_sha256`)."""
    digest = file_sha256(path)
    if digest is None:
        raise UsageError(f"ground-truth file not found: {path.name}")
    return digest


def check_made_with(
    summary: dict[str, Any], export_sha256: str | None, excluded_digest: str, what: str
) -> None:
    """Refuse an item-category run (its `run.json` as `summary`) made from another ground-truth
    export or with another exclusion list, or that does not say. Its positions point into one
    export's item lists, and a run made with the label memory or labelled examples has learned the
    labels of every receipt that was not listed then; a run made with a receipt listed has no line
    for it."""
    if export_sha256 is None:
        raise UsageError(f"{what}: there is no ground-truth export to check it against")
    digest = summary.get("ground_truth_sha256")
    if not isinstance(digest, str) or not digest:
        raise UsageError(f"{what} does not name the ground-truth export it was made from")
    if digest != export_sha256:
        raise UsageError(f"{what} was made from another ground-truth export")
    listed = summary.get("excluded_sha256")
    if not isinstance(listed, str) or not listed:
        raise UsageError(f"{what} does not name the exclusion list it was made with")
    if listed != excluded_digest:
        raise UsageError(f"{what} was made with another exclusion list")


def is_adjustment_line(item: Any) -> bool:
    """An item line that is the receipt's rounding or whole-receipt discount: its name, stripped of
    surrounding white space, is exactly one of `ADJUSTMENT_NAMES` (case counts)."""
    if not isinstance(item, dict):
        return False
    name = item.get("name")
    return isinstance(name, str) and name.strip() in ADJUSTMENT_NAMES


def _amount(value: Any) -> Decimal:
    """An adjustment amount; null or unreadable counts as 0."""
    number = decimal_or_none(value)
    return number if number is not None else Decimal(0)


def split_items(document: dict[str, Any]) -> tuple[list[tuple[int, Any]], Decimal]:
    """The real items of a ground-truth document with their 1-based positions in its `items`, and
    the receipt-level adjustment: the adjustment lines' amounts plus `adjustment_amount`."""
    real: list[tuple[int, Any]] = []
    adjustment = Decimal(0)
    for position, item in enumerate(document.get("items") or [], start=1):
        if is_adjustment_line(item):
            adjustment += _amount(item.get("amount"))
        else:
            real.append((position, item))
    return real, adjustment + _amount(document.get("adjustment_amount"))


def real_items(document: dict[str, Any]) -> list[Any]:
    """The document's items without the adjustment lines."""
    return [item for _, item in split_items(document)[0]]
