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


#: The app sizes the office to `min(100%, (100vh - 292px) * 486/336, 1680px)`
#: and offers no way to zoom or pan it. On a wide screen that leaves a small
#: box in a large empty page. This gives the scene the whole viewport and adds
#: wheel zoom, drag pan and two-finger pinch.
#:
#: The transform is applied to `.pixel-scene` itself, which carries the canvas
#: AND the DOM overlay — room signs, nameplates, speech bubbles, hit targets —
#: so labels stay pinned to their desks at every zoom level. Transforming only
#: the canvas would slide the office out from under its own captions.
VIEWPORT = """<style>
/* Injected by scripts/install-office-app.py */
.pixel-stage{
  padding:0 !important;
  overflow:hidden;
  position:relative;
  touch-action:none;               /* we handle pinch ourselves */
  cursor:grab;
}
.pixel-stage.fx-drag{cursor:grabbing}
.pixel-scene{
  width:var(--fx-w,1944px) !important;
  max-width:none !important;
  margin:0 !important;
  transform-origin:0 0;
  will-change:transform;
}
.fx-controls{
  position:absolute; right:14px; bottom:14px; z-index:40;
  display:flex; gap:6px; align-items:center;
  font:12px/1 ui-monospace,SFMono-Regular,Menlo,monospace;
}
.fx-controls button{
  width:30px; height:30px; padding:0; cursor:pointer;
  background:#161618a8; -webkit-backdrop-filter:blur(8px); backdrop-filter:blur(8px);
  color:#f5f5f7; border:1px solid #ffffff24; border-radius:7px;
  font:inherit; font-size:14px; line-height:1;
}
.fx-controls button:hover{background:#2a2a2ecc}
.fx-controls .fx-zoom{width:auto; padding:0 9px; font-variant-numeric:tabular-nums}
</style>
<script>
/* Injected by scripts/install-office-app.py — not part of the app bundle. */
(function () {
  var MIN = 0.35, MAX = 6;
  var vp, scene, s = 1, tx = 0, ty = 0, base = 1, fitted = false;

  function apply() {
    scene.style.transform = "translate(" + tx + "px," + ty + "px) scale(" + s + ")";
    var pct = vp.querySelector(".fx-zoom");
    if (pct) pct.textContent = Math.round((s / base) * 100) + "%";
  }

  function sceneBox() {
    // Untransformed size: offsetWidth/Height ignore the transform, which is
    // what we want — getBoundingClientRect would feed the current scale back
    // into the next fit and drift a little further every resize.
    return { w: scene.offsetWidth, h: scene.offsetHeight };
  }

  function fit() {
    var r = vp.getBoundingClientRect(), b = sceneBox();
    if (!b.w || !b.h || !r.width) return;
    base = Math.min(r.width / b.w, r.height / b.h);
    s = base;
    tx = (r.width - b.w * s) / 2;
    ty = (r.height - b.h * s) / 2;
    apply();
  }

  function height() {
    // Measured, not guessed: the hero text above the stage changes height with
    // its content and the viewport width, so a hard-coded offset is wrong on
    // the first narrow screen it meets.
    var top = vp.getBoundingClientRect().top + window.scrollY;
    vp.style.height = Math.max(380, window.innerHeight - top - 20) + "px";
  }

  function zoomAt(cx, cy, factor) {
    var r = vp.getBoundingClientRect();
    var px = cx - r.left, py = cy - r.top;
    var next = Math.min(MAX * base, Math.max(MIN * base, s * factor));
    if (next === s) return;
    // Keep the point under the cursor fixed: solve for the translation that
    // leaves (px,py) mapping to the same scene coordinate after the scale.
    tx = px - (px - tx) * (next / s);
    ty = py - (py - ty) * (next / s);
    s = next;
    apply();
  }

  function controls() {
    if (vp.querySelector(".fx-controls")) return;
    var bar = document.createElement("div");
    bar.className = "fx-controls";
    bar.innerHTML =
      '<button data-fx="out" title="Zoom out" aria-label="Zoom out">-</button>' +
      '<button class="fx-zoom" data-fx="fit" title="Reset to fit" aria-label="Reset zoom">100%</button>' +
      '<button data-fx="in" title="Zoom in" aria-label="Zoom in">+</button>';
    bar.addEventListener("pointerdown", function (e) { e.stopPropagation(); });
    bar.addEventListener("click", function (e) {
      var b = e.target.closest("button"); if (!b) return;
      var r = vp.getBoundingClientRect();
      if (b.dataset.fx === "fit") fit();
      else zoomAt(r.left + r.width / 2, r.top + r.height / 2, b.dataset.fx === "in" ? 1.25 : 0.8);
    });
    vp.appendChild(bar);
  }

  var pointers = new Map(), pinch = null, moved = 0;

  function bind() {
    vp.addEventListener("wheel", function (e) {
      e.preventDefault();
      zoomAt(e.clientX, e.clientY, e.deltaY < 0 ? 1.12 : 1 / 1.12);
    }, { passive: false });

    vp.addEventListener("pointerdown", function (e) {
      pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
      moved = 0;
      if (pointers.size === 2) {
        var p = [...pointers.values()];
        pinch = { d: Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y) };
      }
      vp.classList.add("fx-drag");
      vp.setPointerCapture(e.pointerId);
    });

    vp.addEventListener("pointermove", function (e) {
      var prev = pointers.get(e.pointerId);
      if (!prev) return;
      pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });

      if (pointers.size === 2 && pinch) {
        var p = [...pointers.values()];
        var d = Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y);
        if (pinch.d > 0) {
          zoomAt((p[0].x + p[1].x) / 2, (p[0].y + p[1].y) / 2, d / pinch.d);
        }
        pinch.d = d;
        moved = 99;
        return;
      }
      var dx = e.clientX - prev.x, dy = e.clientY - prev.y;
      moved += Math.abs(dx) + Math.abs(dy);
      tx += dx; ty += dy;
      apply();
    });

    function release(e) {
      pointers.delete(e.pointerId);
      if (pointers.size < 2) pinch = null;
      if (pointers.size === 0) vp.classList.remove("fx-drag");
    }
    vp.addEventListener("pointerup", release);
    vp.addEventListener("pointercancel", release);

    // A drag that ends over a desk must not also open that desk. Threshold in
    // pixels, because a click is never perfectly still on a trackpad.
    vp.addEventListener("click", function (e) {
      if (moved > 6) { e.stopPropagation(); e.preventDefault(); }
    }, true);

    vp.addEventListener("dblclick", function (e) { e.preventDefault(); fit(); });
    window.addEventListener("resize", function () { height(); fit(); });
  }

  function attach() {
    var el = document.querySelector(".pixel-scene");
    if (!el) return false;
    if (scene === el && fitted) { controls(); return true; }
    scene = el;
    vp = el.closest(".pixel-stage") || el.parentElement;
    if (!vp) return false;
    var c = el.querySelector("canvas");
    // Four device pixels per art pixel: a whole-number scale, so the art is
    // crisp before any zoom is applied on top of it.
    if (c && c.width) scene.style.setProperty("--fx-w", c.width * 4 + "px");
    if (!vp.dataset.fxBound) { vp.dataset.fxBound = "1"; bind(); }
    controls();
    height();
    fit();
    fitted = true;
    return true;
  }

  function boot() {
    if (attach()) return;
    var tries = 0;
    var iv = setInterval(function () {
      if (attach() || ++tries > 100) clearInterval(iv);
    }, 100);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else { boot(); }

  // The office is one tab of three; React unmounts it when you leave and
  // mounts a fresh node when you come back, so re-attach rather than assume
  // the element we measured is still on the page.
  new MutationObserver(function () {
    var el = document.querySelector(".pixel-scene");
    if (el && el !== scene) { fitted = false; attach(); }
    else if (el && !el.style.transform) apply();
  }).observe(document.body, { childList: true, subtree: true });
})();
</script>
"""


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
