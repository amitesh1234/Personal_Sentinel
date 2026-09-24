"""The walking routes, checked against the office's own walls.

There is no collision check and no pathfinder in the walker: the routes are
fixed, which is only safe if they are right. This is what makes them right.
The geometry below is transcribed from the bundle's floor plan and partition
table — if the office is ever re-laid-out, these numbers move with it.
"""

from __future__ import annotations

import ast
import importlib.util
import json
import re
from itertools import pairwise
from pathlib import Path
from typing import Any

import pytest

REPO = Path(__file__).resolve().parents[2]

FLOOR_W, FLOOR_H = 16.0, 12.0

#: id -> (gx0, gy0, gx1, gy1). The corridor spans the full width between the
#: two ranks of rooms and is open floor, so it is walkable everywhere.
ROOMS = {
    "product": (0.0, 0.0, 5.8, 4.6),
    "tech": (5.8, 0.0, 16.0, 4.6),
    "corridor": (0.0, 4.6, 16.0, 6.2),
    "qa": (0.0, 6.2, 7.6, 12.0),
    "commons": (7.6, 6.2, 11.4, 12.0),
    "exec": (11.4, 6.2, 16.0, 12.0),
}

#: (plane, at, from, to, doors) — a wall you may cross only inside a door.
PARTITIONS = [
    ("gx", 5.8, 0.0, 4.6, []),
    ("gy", 4.6, 0.0, 16.0, [(3.6, 4.8), (10.2, 11.4)]),
    ("gy", 6.2, 0.0, 16.0, [(6.0, 7.2), (8.8, 10.2), (13.2, 14.4)]),
    ("gx", 7.6, 6.2, 12.0, []),
    ("gx", 11.4, 6.2, 12.0, []),
]

EPS = 1e-9


def _routes() -> dict[str, list[list[float]]]:
    """Read ROUTES straight out of the installer's injected script."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r"var ROUTES = \{(.*?)\};", src, re.DOTALL)
    assert block, "ROUTES not found in the installer"
    body = re.sub(r"/\*.*?\*/", "", block.group(1), flags=re.DOTALL)
    return json.loads("{" + body.strip().rstrip(",") + "}")


def _install_module() -> Any:
    path = REPO / "scripts" / "install-office-app.py"
    spec = importlib.util.spec_from_file_location("install_office_app_roam", path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _inside_any_room(x: float, y: float) -> bool:
    return any(
        x0 - EPS <= x <= x1 + EPS and y0 - EPS <= y <= y1 + EPS
        for (x0, y0, x1, y1) in ROOMS.values()
    )


def _crossings(a: list[float], b: list[float]) -> list[tuple[str, float, float]]:
    """Where this segment passes through a partition plane, and at what offset."""
    out = []
    for plane, at, lo, hi, doors in PARTITIONS:
        i, j = (0, 1) if plane == "gx" else (1, 0)
        p0, p1 = a[i], b[i]
        if (p0 - at) * (p1 - at) >= 0:          # same side, or touching
            continue
        k = (at - p0) / (p1 - p0)
        where = a[j] + (b[j] - a[j]) * k
        if not (lo - EPS <= where <= hi + EPS):  # crosses off the wall's end
            continue
        ok = any(d0 - EPS <= where <= d1 + EPS for d0, d1 in doors)
        if not ok:
            out.append((plane, at, where))
    return out


@pytest.fixture(scope="module")
def routes() -> dict[str, list[list[float]]]:
    return _routes()


def test_there_is_a_route_for_every_live_desk(routes: dict[str, Any]) -> None:
    assert set(routes) == {"work", "qa-exec", "human"}


def test_every_waypoint_is_on_the_floor(routes: dict[str, Any]) -> None:
    for role, route in routes.items():
        for x, y in route:
            assert 0 <= x <= FLOOR_W and 0 <= y <= FLOOR_H, f"{role} {x},{y} off the floor"


def test_every_waypoint_is_inside_a_room_or_the_corridor(routes: dict[str, Any]) -> None:
    """Not merely on the floor — in a place with a floor painted under it."""
    for role, route in routes.items():
        for x, y in route:
            assert _inside_any_room(x, y), f"{role} stands at {x},{y}, which is nowhere"


def test_no_route_walks_through_a_wall(routes: dict[str, Any]) -> None:
    """The one that matters. Every crossing must land inside a door."""
    bad = []
    for role, route in routes.items():
        for a, b in pairwise(route):
            for plane, at, where in _crossings(a, b):
                bad.append(f"{role}: {a}->{b} crosses {plane}={at} at {where:.2f}, not a door")
    assert not bad, "\n".join(bad)


#: Which room each walker belongs to. Nobody leaves it.
HOME = {"work": "tech", "qa-exec": "qa", "human": "exec"}

#: Clearance from a wall, so the 12px-wide sprite does not overlap a partition.
MARGIN = 0.35


def test_nobody_leaves_their_own_room(routes: dict[str, Any]) -> None:
    """The stronger rule, and the reason no route needs a door."""
    for role, route in routes.items():
        x0, y0, x1, y1 = ROOMS[HOME[role]]
        for x, y in route:
            assert x0 + MARGIN <= x <= x1 - MARGIN, f"{role} at gx {x} leaves {HOME[role]}"
            assert y0 + MARGIN <= y <= y1 - MARGIN, f"{role} at gy {y} leaves {HOME[role]}"


def test_no_route_goes_near_another_room_desk(routes: dict[str, Any]) -> None:
    """Walking through the furniture reads as a bug even when it is legal."""
    desks = {"spec": (2.7, 2.3), "techlead": (8.2, 2.2), "work": (12.9, 2.0),
             "qa-design": (2.2, 8.0), "qa-exec": (5.6, 8.0), "human": (13.9, 8.6)}
    for role, route in routes.items():
        for other, (dx, dy) in desks.items():
            if other == role:
                continue
            for x, y in route[1:]:
                assert abs(x - dx) + abs(y - dy) > 1.2, f"{role} walks into {other}'s desk"


def test_the_walker_has_legs() -> None:
    """The app's sprite stops at the waist; it is drawn to be cut off by a desk.

    Standing it up without these four rows is a torso hovering over the floor.
    """
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    legs = re.search(r"var LEGS = \[(.*?)\];", src, re.DOTALL)
    assert legs, "no legs defined"
    rows = re.findall(r'"([.kg]+)"', legs.group(1))
    assert len(rows) == 8, "two four-row poses, for a stride"
    for row in rows:
        assert len(row) == 12, f"{row!r} is {len(row)} wide; the sprite grid is 12"


def test_the_walker_is_drawn_only_once() -> None:
    """At the chair the seated sprite already draws. Both is two people."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    assert "if (!away(e)) return;" in src, "the walker draws even while seated"


def test_a_route_starts_at_its_own_desk(routes: dict[str, Any]) -> None:
    """Transcribed from the bundle's floor plan, so a moved desk fails here."""
    desks = {"work": [12.9, 2.0], "qa-exec": [5.6, 8.0], "human": [13.9, 8.6]}
    for role, start in desks.items():
        assert routes[role][0] == start, f"{role} does not set off from its chair"


def test_the_wall_check_would_catch_a_bad_route() -> None:
    """A test that cannot fail is not a test. This is the control."""
    # Straight from the tech office into the commons, through the floor plate.
    assert _crossings([12.9, 2.0], [12.9, 8.0]), "the wall check never fires"


def test_routes_do_not_end_where_another_route_ends(routes: dict[str, Any]) -> None:
    """Two workers standing in the same pixel read as one worker."""
    ends = [tuple(r[-1]) for r in routes.values()]
    for i, a in enumerate(ends):
        for b in ends[i + 1:]:
            assert abs(a[0] - b[0]) + abs(a[1] - b[1]) > 0.5, f"{a} and {b} overlap"


def test_the_installer_refuses_when_a_roaming_site_is_missing() -> None:
    mod = _install_module()
    seam = "new Yp(e=>nh(e,ad()),2500,oh)"
    sites = ";".join(before for _, before, _ in mod.SEATING)
    with pytest.raises(SystemExit, match="scene patch"):
        mod.patch(f"<script>{seam};{sites}</script>")


def test_the_installed_app_carries_the_walker() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "window.__roam =" in html, "the walker script is not installed"
    assert "window.__roam.draw" in html, "walkers are never drawn"
    assert "window.__roam.any" in html, "the repaint loop will not run for walkers"


def test_the_walker_script_parses_as_javascript() -> None:
    """Caught by node in CI; here we at least check it is balanced."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    js = re.search(r"ROAM_JS = \"\"\"(.*?)\"\"\"", src, re.DOTALL)
    assert js
    body = js.group(1)
    assert body.count("{") == body.count("}"), "unbalanced braces in the walker"
    assert body.count("(") == body.count(")"), "unbalanced parens in the walker"


def test_ast_of_the_installer_is_valid() -> None:
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    ast.parse(src)
