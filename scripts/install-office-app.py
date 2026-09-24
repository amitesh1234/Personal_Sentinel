#!/usr/bin/env python3
"""Install the Factory-floor app bundle so that it reads the real factory.

The single-file bundle is a **preview build**: it ships its own mock snapshot
and makes no network call at all. ``UI-START-HERE.md`` says so in as many
words — "Both views on mock data, as single files". Serving it unchanged means
serving a convincing picture of a factory that does not exist.

So it is patched on the way in, at exactly one seam:

    ch = new Yp(e => nh(e, ad()), 2500, oh)        the mock poller
    ch = new Yp(e => window.__factoryState || nh(e, ad()), 2500, oh)

and a bootstrap is injected ahead of the bundle which fills
``window.__factoryState`` from ``/api/state``.

**If the seam is not found exactly once this script fails and installs
nothing.** That is the whole point of it being a script rather than a sed: a
future bundle that minifies to different names must break loudly here, rather
than quietly render mock data that looks entirely plausible. That failure has
already happened once by hand and was caught by a human reading desk counts.

Usage:  install-office-app.py <bundle.html> <dest.html>
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

#: The transport construction: a builder called on a fixed interval. Names are
#: minified per build, so match on shape and capture whatever they are called.
SEAM = re.compile(
    r"new (?P<cls>[A-Za-z_$][\w$]*)\("
    r"(?P<arg>[A-Za-z_$][\w$]*)=>(?P<build>[A-Za-z_$][\w$]*)\("
    r"(?P=arg),(?P<scen>[A-Za-z_$][\w$]*)\(\)\),"
    r"(?P<ms>\d+),(?P<sub>[A-Za-z_$][\w$]*)\)"
)

#: Replaced by the server with the live snapshot, so the first paint is real
#: rather than a flash of mock that resolves a moment later.
PLACEHOLDER = "/*__FACTORY_STATE__*/null"

BOOTSTRAP = """<script>
/* Injected by scripts/install-office-app.py — not part of the app bundle.
   The first snapshot is templated in by the server so the first paint is
   already real; the poll keeps it fresh and matches the app's own cadence. */
window.__factoryState = %s;
(function () {
  var pull = function () {
    fetch("/api/state" + window.location.search, { cache: "no-store" })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) { if (j && !j.error) window.__factoryState = j; })
      .catch(function () { /* keep the last good snapshot on screen */ });
  };
  setInterval(pull, 2500);
})();
</script>
""" % PLACEHOLDER


#: The app sizes the office to `min(100%, (100vh - 292px) * 486/336, 1680px)`.
#: The 292px is chrome it assumes above the stage and the 1680px is a cap;
#: together they leave a small box in the middle of a wide screen.
#:
#: This relaxes both. It does NOT add zoom or pan: a transform layer over the
#: scene fought the app's own pointer handling — the desk hit targets sit in a
#: DOM overlay positioned in percentages, and scaling their container moved
#: them out from under the cursor. A view you cannot click is worse than a
#: view you cannot enlarge.
#:
#: The office is 486x336, about 1.45:1, so on a 16:9 screen HEIGHT is the
#: binding constraint. Filling the width would push the bottom third of the
#: floor below the fold. Fitting the height is the largest the whole office
#: can be and still be one picture.
VIEWPORT = """<style>
/* Injected by scripts/install-office-app.py */
.pixel-stage{padding:6px max(8px,1vw) 10px !important}
.pixel-scene{
  width:min(100%, calc((100dvh - 190px) * 486 / 336)) !important;
  max-width:none !important;
}
</style>
"""


#: Seating a staffed desk that has nothing running.
#:
#: The app seats a worker only when a session is in flight
#: (`occupied: v || p.agent !== null`) and draws the sprite only when that
#: worker is doing something (`occupied && displayState !== "idle"`). A live
#: role between cards therefore renders as an empty chair, which reads as "not
#: hired" rather than "hired, nothing to do".
#:
#: These three make a live role sit at its desk, idle: still, dim lamp, no
#: andon, no speech bubble, nameplate kept. The distinction the app cares
#: about survives — a person at rest looks nothing like a person working,
#: because working bobs a pixel and lights the screen.
#:
#: No pacing, no coffee run, no idle fidget. SCENE.md rule 4 is "Never invent
#: motion... A blocked worker sits still and its andon lamp pulses — that is
#: the only animation in the view", and src/architecture.test.ts enforces it.
#: Motion in this office is supposed to mean work is happening.
SEATING = [
    # An active role counts as at its desk, even with no session.
    (
        "seat a live role",
        'occupied:v||p.agent!==null',
        'occupied:v||p.agent!==null||(g==null?void 0:g.state)==="active"',
    ),
    # ...and is therefore drawn, rather than drawn only when busy.
    (
        "draw an idle sitter",
        'occupied&&t.displayState!=="idle"',
        'occupied',
    ),
    # The nameplate is hidden once a desk is occupied, on the assumption that
    # a busy desk has a speech bubble instead. An idle desk has neither, so
    # without this the seated worker would be a person with no name.
    (
        "keep the nameplate on an idle desk",
        '!s.occupied&&',
        '(!s.occupied||s.displayState==="idle")&&',
    ),
]


def patch(html: str) -> str:
    found = SEAM.findall(html)
    if len(found) != 1:
        raise SystemExit(
            f"refusing to install: expected exactly 1 data seam, found {len(found)}.\n"
            "The bundle's shape changed. Find how this build fetches its state and\n"
            "update SEAM — do NOT install unpatched, it would serve mock data."
        )

    html = SEAM.sub(
        lambda m: (
            f"new {m['cls']}({m['arg']}=>window.__factoryState||"
            f"{m['build']}({m['arg']},{m['scen']}()),{m['ms']},{m['sub']})"
        ),
        html,
    )

    for name, before, after in SEATING:
        if html.count(before) != 1:
            raise SystemExit(
                f"refusing to install: seating patch {name!r} matched "
                f"{html.count(before)} sites, expected 1.\n"
                "The bundle's shape changed. Do NOT install unpatched — the "
                "office would show empty chairs for desks that are staffed."
            )
        html = html.replace(before, after)

    idx = html.find("<script")
    if idx == -1:
        raise SystemExit("refusing to install: no <script> tag to inject ahead of")
    return html[:idx] + BOOTSTRAP + VIEWPORT + html[idx:]


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__)
        return 2
    src, dest = Path(argv[1]), Path(argv[2])
    out = patch(src.read_text(encoding="utf-8"))
    if PLACEHOLDER not in out:
        raise SystemExit("refusing to install: the state placeholder went missing")
    dest.write_text(out, encoding="utf-8")
    print(f"  installed {dest} ({len(out):,} bytes) — seam patched, bootstrap injected")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
