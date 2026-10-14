"""The adopter's hardcoded matrix, against the repo's own ownership lists.

`setup/factory-adopt` runs as root and is the only thing the web server may
invoke that way, so it hardcodes which paths it chowns — reading the list from
a product-owned file would let product decide what root does. The cost of
hardcoding is drift, and the file says this module is what catches it. It did
not exist; these are the assertions it claimed to make.

The two kinds of list are NOT interchangeable, which is the subtlety worth
writing down:

- `delivery-owned.txt` / the adopter's `DELIVERY_PATHS` are a **chown map** —
  who owns the path on disk in the canonical checkout.
- `qa-owned.txt` is gate 8's **path classification** — whose paths a worker may
  not touch. Nothing runs as the `qa` Unix user; QA is a Claude session with
  its own allow list, working in a worktree delivery owns outright. So
  `tests/acceptance/` is QA's for gate 8 and product's on disk, and that is
  deliberate rather than a mismatch.
"""

from __future__ import annotations

import re
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
ADOPTER = REPO / "setup" / "factory-adopt"


def _array(name: str) -> list[str]:
    """One `NAME=(a b c)` array out of the adopter, as a list."""
    text = ADOPTER.read_text(encoding="utf-8")
    m = re.search(rf"^{name}=\(([^)]*)\)", text, flags=re.MULTILINE)
    assert m, f"{name}= is no longer an array literal in {ADOPTER.name}"
    return m.group(1).split()


def _list(name: str) -> set[str]:
    """One ownership list, with the trailing slashes normalised off."""
    path = REPO / "scripts" / name
    out = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            out.add(line.rstrip("/"))
    return out


def test_the_adopter_chowns_exactly_what_delivery_owns() -> None:
    """Both are chown maps, so they must agree exactly.

    A path in the list but not the adopter is never handed over, and the
    agents cannot write somewhere they are supposed to own — the failure that
    left `acme-web` unable to accept work. A path in the adopter but not the
    list is root giving away something nobody declared.
    """
    assert set(_array("DELIVERY_PATHS")) == _list("delivery-owned.txt")


def test_the_adopter_never_hands_a_product_path_to_an_agent() -> None:
    """The one that matters if a list is edited carelessly.

    `checks.sh` finding its way into delivery-owned.txt would give the agent
    being graded write access to its own oracle — invariant 1 defeated by a
    one-line edit to a text file, with every test still green.
    """
    product = _list("product-owned.txt")
    for name in ("DELIVERY_PATHS", "QA_PATHS"):
        overlap = product & set(_array(name))
        assert not overlap, f"{name} would chown product-owned paths away: {sorted(overlap)}"
    assert not (product & _list("delivery-owned.txt")), "the two chown maps overlap"


def test_the_adopter_only_chowns_paths_qa_is_declared_to_own() -> None:
    """Subset, not equality — see this module's docstring.

    `qa-owned.txt` answers gate 8's question and is the wider list; the
    adopter answers the narrower one about disk.
    """
    assert set(_array("QA_PATHS")) <= _list("qa-owned.txt")


def test_every_executable_at_the_repo_root_is_product_owned() -> None:
    """The drift that started this: five phases with no entry point.

    `product.sh`, `qa-lead.sh`, `techlead.sh` and the two merge scripts sat in
    no ownership list at all. Nothing on disk made them safe — they were
    product's only because product happened to run the scaffold, and gate 8
    would not have objected to a worker rewriting the reviewer that judges its
    work. A new root script is now either declared or this test fails.
    """
    product = _list("product-owned.txt")
    shipped = {p.name for p in REPO.glob("*.sh")}
    undeclared = shipped - product
    assert not undeclared, (
        f"root scripts in no ownership list: {sorted(undeclared)} — add them to "
        "scripts/product-owned.txt, which gate 8, 10-ownership.sh and the Claude "
        "deny rules all read"
    )
