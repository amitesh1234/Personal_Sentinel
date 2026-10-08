#!/usr/bin/env python3
"""Hold a tech lead's send-back to its own format, mechanically.

"Is the code sound?" cannot be answered, so a review built on it returns a
send-back on taste, the worker churns, and nobody can tell whether the review
was right. The fix is not a better adjective — it is that a finding must name
WHERE, WHEN and WHAT, which is the same discipline QA's [DEFECT] already obeys.

A send-back that names all three stands. One that does not is rewritten as
[PREFERENCE], which is recorded and does NOT block the merge. The tech lead does
not get to insist, and this is the thing that enforces it — not the prompt,
which is advice.

ONE SENTENCE SHAPE, THREE LOCI. All three send-backs are graded, and they are
graded against the same grammar so there is one thing for the role prompt to
teach:

    [REWORK:<task>]        <file>:<line>        — <trigger> → <observable>
    [WEAK-TEST:REQ-###]    <test-file>          — <what it asserts> → <what the
                                                  criterion needs asserted>
    [SPLIT-WRONG]          <task> + <task>      — <what each covers> → <what
                                                  falls between them>

Only the locus differs. Everything right of the locus is parsed POSITIONALLY —
split on the first arrow, both halves must carry words — and that is the
enforcement. The two things it refuses to do are refuse on vocabulary and
reward it: see KEYWORDS below for why the old keyword list could not work in
either direction.

Reads a verdict on stdin, writes the graded verdict on stdout, the reason on
stderr. Exit 0 always: grading is not a failure, it is a classification.
"""

from __future__ import annotations

import re
import sys

#: The send-backs. Everything else — [APPROVE], [PREFERENCE], the reviewer's
#: prose — passes through untouched, because a grader that edited the argument
#: would leave a bare verdict with nothing attached to it.
#:
#: Two of these three used to be absent from this tuple, and grade() inspected
#: only lines starting "[REWORK". The rule was therefore one word away from
#: bypassable: identical taste blocked the merge as [WEAK-TEST] or
#: [SPLIT-WRONG] and was downgraded as [REWORK]. "[SPLIT-WRONG] I would have
#: split this differently" went back to the split and re-dealt a whole story on
#: nothing at all — the single most expensive send-back here, and the one least
#: checked.
SENDBACKS = ("REWORK", "WEAK-TEST", "SPLIT-WRONG")

#: `<file>:<line>` — a path with an extension, then a colon, then digits.
LOCATION = re.compile(r"\b[\w./-]+\.[A-Za-z0-9]+:\d+")

#: A python file, with an optional line. A [WEAK-TEST] names a test, and a test
#: lives in a file whose path says so — the locus of a weak assertion is the
#: test function, not a line that will move the next time the file is touched.
PY_FILE = re.compile(r"\b[\w./-]+\.py(?::\d+)?")

#: A 4-digit task number, which is what the factory's tasks are named by.
TASK_NUM = re.compile(r"\b\d{4}\b")

#: `→`, or the ASCII spellings a model reaches for when it cannot type it. The
#: arrow is load-bearing: it is the one character the reviewer cannot supply by
#: choosing a stronger adjective, because it demands a second clause with a
#: causal relationship to the first.
ARROW = re.compile(r"\s*(?:→|-->|->|=>)\s*")

#: Punctuation that separates the locus from the clause. Stripped, not required:
#: a reviewer who writes `src/a.py:3 a blank term → KeyError` with no dash has
#: still said everything the format needs.
LEAD_SEP = re.compile(r"^\s*[—–\-:;,.|]+\s*")

#: A half carries WORDS if it has a run of at least two letters. Not a word
#: count: an observable of "returns []" or "KeyError" is a complete observable
#: and a rule that demanded two tokens would downgrade the most precise
#: findings in the set. This only refuses `a → b`.
HAS_WORDS = re.compile(r"[A-Za-z]{2,}")

#: SECONDARY SIGNAL ONLY — advisory, never enforcement.
#:
#: This list used to be the rule, and a keyword list cannot separate taste from
#: consequence, in either direction:
#:
#:   FALSE POSITIVES — `wrong`, `lost`, `broken`, `incorrect` are ordinary
#:   adjectives and `if `, `when `, `on a `, `after ` are ordinary connectives,
#:   so seven bare taste complaints stood as blocking REWORKs having named no
#:   defect: "the variable name is wrong", "untidy; the old comment is lost",
#:   "rename this when you get a chance", "the abstraction feels broken to me".
#:   Every one of those is a preference wearing a keyword.
#:
#:   FALSE NEGATIVES — the fix for the first round was to strip the file:line
#:   spans out before searching, so a path could not supply the word. But
#:   LOCATION's character class contains `-` and `/`, so a hyphen-joined phrase
#:   touching a path got eaten with it, and
#:   `see breaks-on-blank/src/api.py:88 for the trace` started being downgraded
#:   for a reason that was not true of it.
#:
#: Both failures are gone because nothing is decided by vocabulary any more. The
#: list survives as a HINT printed to stderr beside a verdict that stood: a
#: structurally correct finding whose observable half names no breakage is worth
#: a second look by the human reading the journal, and that is all this is now.
KEYWORDS = re.compile(
    r"\b(break|breaks|broken|fails?|failing|raises?|returns?|"
    r"corrupts?|loses?|lost|silently|crash(es)?|hangs?|leaks?|wrong|incorrect|"
    r"empty|duplicate|skips?|drops?|never|nothing)\b",
    re.IGNORECASE,
)


def _clause(rest: str) -> tuple[str, str] | str:
    """Split what follows the locus into (trigger, observable), or say what is missing.

    Returns a str on failure, which is the note the downgrade prints. The arrow
    must come AFTER the locus and not before it, because the halves are
    identified by position and nothing else — a body whose arrow precedes its
    file:line has two clauses in an order that makes the left half a file path.
    Saying that out loud beats reporting "no consequence" about a line that
    obviously has one.
    """
    parts = ARROW.split(rest, maxsplit=1)
    if len(parts) < 2:
        return "no consequence — needs `<trigger> → <observable>` after the location"
    trigger = LEAD_SEP.sub("", parts[0]).strip()
    observable = LEAD_SEP.sub("", parts[1]).strip()
    if not HAS_WORDS.search(trigger):
        return "nothing before the arrow — say what triggers it"
    if not HAS_WORDS.search(observable):
        return "nothing after the arrow — say what is observed when it does"
    return trigger, observable


def _grade_rework(body: str) -> tuple[str, str]:
    """A defect in the code. Locus: `<file>:<line>`. -> (missing, observable)."""
    loc = LOCATION.search(body)
    if not loc:
        return "no file:line", ""
    split = _clause(body[loc.end():])
    if isinstance(split, str):
        # An arrow before the location is a format error, not a missing
        # consequence, and the two deserve different sentences.
        if ARROW.search(body[:loc.start()]):
            return "the file:line must come before the `<trigger> → <observable>` clause", ""
        return split, ""
    return "", split[1]


def _grade_weak_test(body: str) -> tuple[str, str]:
    """A test that asserts something irrelevant. Locus: the test file."""
    for m in PY_FILE.finditer(body):
        if "test" in m.group(0).lower():
            split = _clause(body[m.end():])
            if isinstance(split, str):
                return split, ""
            return "", split[1]
    return "no test file path", ""


def _grade_split_wrong(body: str) -> tuple[str, str]:
    """A seam in the wrong place. Locus: the two task numbers either side of it.

    Two DISTINCT numbers: "[SPLIT-WRONG] 0010 and 0010 leave a gap" names one
    task, and a gap needs two sides. This is the send-back that re-deals a whole
    story, so it is the one that most needs to be unable to fire on a feeling.
    """
    nums: list[re.Match[str]] = []
    seen: set[str] = set()
    for m in TASK_NUM.finditer(body):
        if m.group(0) not in seen:
            seen.add(m.group(0))
            nums.append(m)
        if len(nums) == 2:
            break
    if len(nums) < 2:
        return "fewer than two task numbers — a gap has two sides", ""
    split = _clause(body[nums[-1].end():])
    if isinstance(split, str):
        return split, ""
    return "", split[1]


GRADERS = {
    "REWORK": _grade_rework,
    "WEAK-TEST": _grade_weak_test,
    "SPLIT-WRONG": _grade_split_wrong,
}


def grade(line: str) -> tuple[str, str]:
    """(graded line, why). Verdicts that are not send-backs pass through untouched."""
    stripped = line.strip()
    verdict = ""
    for name in SENDBACKS:
        if stripped.startswith(f"[{name}"):
            verdict = name
            break
    if not verdict:
        return stripped, ""
    # An unclosed bracket must not delete the finding. This was
    # `split("]", 1)[1] if "]" in stripped else ""`, so a reviewer who typed
    # `[REWORK src/a.py:1 — breaks when blank` and never closed the bracket got
    # "downgraded — no file:line, no consequence" and lost every word they
    # wrote. Both parts were there; nothing had looked at them. A typo in one
    # character silently discarded a real defect, against this module's own
    # promise to keep every word.
    if "]" in stripped:
        tag, body = stripped.split("]", 1)
        tag = tag.lstrip("[")
    else:
        tag, body = verdict, stripped[len(verdict) + 1:]

    missing, observable = GRADERS[verdict](body)
    if not missing:
        # The structure held. The keyword list gets the last word only as a
        # remark, because a finding can be correctly shaped and still be a
        # preference in arrow form — and a human reading the journal is the
        # right judge of that, which a regex is not.
        if not KEYWORDS.search(observable):
            return stripped, "hint"
        return stripped, ""
    # Keep every word the reviewer wrote. The claim is preserved; only its
    # authority is withdrawn, and the reason is on the line so it can be argued
    # with rather than guessed at.
    #
    # The original tag is quoted WITHOUT its brackets on purpose. It carries the
    # REQ-### or task number the reviewer chose, which is information and must
    # survive — but `[WEAK-TEST:REQ-007]` reappearing inside the line would make
    # the downgrade invisible to the two greps that route on it: techlead.sh
    # matches `$GRADED` against `\[WEAK-TEST*` to decide where the task goes
    # next, and counts review cycles with `^\[(REWORK|WEAK-TEST|SPLIT-WRONG)`
    # over the journal. A downgraded verdict that still looks like a send-back
    # to either of those would block the merge it was just denied the authority
    # to block.
    return (f"[PREFERENCE] (downgraded from {tag} — {missing}) {body.strip()}", missing)


def main() -> int:
    for raw in sys.stdin.read().splitlines():
        graded, why = grade(raw)
        if not graded:
            continue
        print(graded)
        if why == "hint":
            print("  note: this stands on its structure, but the half after the arrow names "
                  "no breakage — check it is a consequence and not a preference in arrow form.",
                  file=sys.stderr)
        elif why:
            print(f"  note: a send-back must name a locus, a trigger and an observable ({why}).",
                  file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
