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


#: Roaming. This deliberately overrides SCENE.md rule 4 ("Never invent
#: motion"), at the owner's explicit instruction after the rule was put to
#: them. Worth recording what the rule was protecting so the cost is known:
#: motion used to mean "work is happening", and it no longer does.
#:
#: What replaces it is the inverse reading, which is still unambiguous:
#:
#:     at the desk, screen lit, bobbing   -> working
#:     walking the floor                  -> idle, nothing assigned
#:
#: So the floor still answers "is anything happening" at a glance; it is the
#: still figures that now mean work, not the moving ones.
#:
#: Boundaries are not invented. Every waypoint below sits inside a room from
#: the bundle's own floor plan, and every wall crossing passes through a real
#: door from its partition table:
#:
#:     corridor      gy 4.6 .. 6.2, full width
#:     doors gy=4.6  gx 3.6-4.8 (product), 10.2-11.4 (tech)
#:     doors gy=6.2  gx 6-7.2 (qa), 8.8-10.2 (commons), 13.2-14.4 (exec)
#:
#: A walker therefore never crosses a wall, because the route never asks it
#: to. There is no collision check and no pathfinder: the routes are fixed
#: and can be verified by reading them against the plan, which is the same
#: argument the app's own static movement paths make.
ROAMING = [
    # Expose the drawing helpers once, from inside paintOffice where they are
    # all in scope. The walker is drawn with the app's own sprite functions,
    # not a reimplementation — a second pixel person would drift from the
    # first the moment either changed.
    (
        "expose sprite helpers",
        "function Ka(e,t,n=0){e.imageSmoothingEnabled=!1",
        "function Ka(e,t,n=0){window.__px||(window.__px={ve:ve,yd:yd,Te:Te,El:El,"
        "Cl:Cl,mi:mi,N:N,M:M,look:mo}),e.imageSmoothingEnabled=!1",
    ),
    # A roaming worker is not at the desk, so the desk is drawn without them.
    # The chair stays: it is furniture, not a person.
    (
        "empty the chair while roaming",
        "if(ve(e,gi,d.x-5,d.y-14,p),t.occupied){",
        "if(ve(e,gi,d.x-5,d.y-14,p),t.occupied&&!(window.__roam&&window.__roam.out(t))){",
    ),
    # Walkers are drawn in one final pass, after every room. Drawing them in
    # their own room's pass would put the commons furniture on top of anyone
    # who walked there, because rooms paint in a fixed order and depth sorting
    # only applies within a room.
    (
        "draw walkers last",
        "for(const i of fh.filter(o=>o.drawAfter===l.id))dm(e,i)}}",
        "for(const i of fh.filter(o=>o.drawAfter===l.id))dm(e,i)}"
        "window.__roam&&window.__roam.draw(e,t,n)}",
    ),
    # The attention label chain ends in "Blocked" for any reason it does not
    # know, so a task merely sitting on your desk was announced as blocked.
    # "On your desk" is the missing case, not a relabelling of blocked.
    (
        "name a task that is simply assigned",
        'e.reason==="unacknowledged-assume"?"Assumption to confirm":"Blocked"',
        'e.reason==="unacknowledged-assume"?"Assumption to confirm":'
        'e.reason==="assigned"?"On your desk":"Blocked"',
    ),
    # One vocabulary: a story holds tasks. The app says "card" in the two
    # places a person reads it on the attention strip.
    (
        "one task needs you",
        '"1 card needs you"',
        '"1 task needs you"',
    ),
    (
        "n tasks need you",
        '"cards need you"',
        '"tasks need you"',
    ),
    # The repaint loop runs only when something is working. Without this a
    # walker would take one step and freeze until the next poll.
    # Switching project reloads the page, and the app always booted on the
    # office — so every switch cost a second click to get back to the board.
    # defaultView now follows ?view= when the URL carries one.
    (
        "remember which tab you were on",
        'Ia={office:!0,defaultView:"office"}',
        'Ia={office:!0,defaultView:(new URLSearchParams(location.search).get("view")||"office")}',
    ),
    (
        "keep the loop running for walkers",
        "if(i||!o){Ka(s,e,0);return}",
        "if(i||!(o||window.__roam&&window.__roam.any(e))){Ka(s,e,0);return}",
    ),
]

ROAM_JS = """<script>
/* Injected by scripts/install-office-app.py — walking simulation.
   Routes are fixed; only the waiting is random. */
(function () {
  var SPEED = 1.5;          /* tiles per second */
  var DESK_WAIT = [7, 24];  /* seconds idling at the desk before setting off */
  var STOP_WAIT = [5, 15];  /* seconds at the coffee counter or cooler */

  /* A circuit inside the worker's own room, starting at their chair.
     Nobody leaves their office: no route touches a partition, so the doors
     and the corridor do not come into it. Each is also clear of that room's
     furniture — the tech lead's desk, the meeting table, the credenza. */
  var ROUTES = {
    "work":    [[12.9,2.0],[12.9,3.5],[11.2,3.9],[10.4,3.2]],
    "qa-exec": [[5.6,8.0],[6.4,9.0],[6.4,10.6],[5.4,11.3]],
    "human":   [[13.9,8.6],[12.9,9.4],[12.4,10.6],[13.2,11.2]]
  };

  /* The app's worker sprite is 19 rows that stop at the waist: it is drawn to
     be cut off by a desk, so it has no legs. Standing up needs some. These
     four rows continue the same 12-wide grid, in the palette the sprite is
     already given — "k" is the dark it uses for trousers, "g" for shoes.
     Two poses alternate to make a stride; the second doubles as standing. */
  var LEGS = [
    ["...kkkkkk...", "..kk....kk..", "..kk....kk..", ".gg......gg."],
    ["...kkkkkk...", "...kkkkkk...", "...kk..kk...", "...gg..gg..."]
  ];

  var walkers = {}, last = 0;

  function rnd(r) { return r[0] + Math.random() * (r[1] - r[0]); }

  function lengths(route) {
    var segs = [], total = 0;
    for (var i = 1; i < route.length; i++) {
      var d = Math.hypot(route[i][0] - route[i-1][0], route[i][1] - route[i-1][1]);
      segs.push(d); total += d;
    }
    return { segs: segs, total: total };
  }

  function at(route, L, dist) {
    if (dist <= 0) return route[0];
    if (dist >= L.total) return route[route.length - 1];
    for (var i = 0, run = 0; i < L.segs.length; i++) {
      if (run + L.segs[i] >= dist) {
        var k = (dist - run) / L.segs[i], a = route[i], b = route[i+1];
        return [a[0] + (b[0]-a[0]) * k, a[1] + (b[1]-a[1]) * k];
      }
      run += L.segs[i];
    }
    return route[route.length - 1];
  }

  /* Who wanders: a staffed desk with NOTHING ASSIGNED.
     Having work and doing it are different — a desk with tasks queued and no
     session sits still with a dim screen — but neither of them is wandering.
     So the test is the assigned count, not whether a session is in flight. */
  function assignedTo(role) {
    var s = window.__factoryState, r;
    if (!s || !s.roles) return 0;
    r = s.roles.filter(function (x) { return x.role === role; })[0];
    return r ? (r.assigned || 0) : 0;
  }

  function idle(e) {
    if (!ROUTES[e.role] || e.roleState !== "active") return false;
    return assignedTo(e.role) === 0;
  }

  function get(e) {
    var w = walkers[e.role];
    if (!w) {
      var L = lengths(ROUTES[e.role]);
      w = walkers[e.role] = {
        L: L, dist: 0, dir: 0, until: performance.now() + rnd(DESK_WAIT) * 1000,
      };
    }
    return w;
  }

  function step(now) {
    var dt = last ? Math.min(0.5, (now - last) / 1000) : 0;
    last = now;
    for (var role in walkers) {
      var w = walkers[role];
      if (w.dir === 0) {                      /* waiting, at either end */
        if (now >= w.until) w.dir = w.dist > 0 ? -1 : 1;
        continue;
      }
      w.dist += w.dir * SPEED * dt;
      if (w.dist >= w.L.total) {              /* arrived at the counter */
        w.dist = w.L.total; w.dir = 0; w.until = now + rnd(STOP_WAIT) * 1000;
      } else if (w.dist <= 0) {               /* home again */
        w.dist = 0; w.dir = 0; w.until = now + rnd(DESK_WAIT) * 1000;
      }
    }
  }

  function pos(e) {
    var w = walkers[e.role];
    return w ? at(ROUTES[e.role], w.L, w.dist) : null;
  }

  /* Away from the desk — true only once actually moving, so a worker waiting
     at their desk is still drawn sitting in the chair. */
  function away(e) {
    var w = idle(e) && walkers[e.role];
    return !!w && w.dist > 0.02;
  }

  function plate(label, pt) {
    var nodes = document.querySelectorAll(".px-plate");
    for (var i = 0; i < nodes.length; i++) {
      if ((nodes[i].firstChild && nodes[i].firstChild.textContent) === label) {
        nodes[i].style.left = (pt.x / 486 * 100) + "%";
        nodes[i].style.top = (pt.y / 336 * 100) + "%";
        return;
      }
    }
  }

  window.__roam = {
    any: function (props) { return props.entities.some(idle); },
    out: away,
    pos: function (role) { return walkers[role] && away({role: role, roleState: "active"})
      ? pos({role: role}) : null; },
    draw: function (ctx, props, frame) {
      var px = window.__px;
      if (!px) return;
      var now = performance.now();
      props.entities.forEach(function (e) { if (idle(e)) get(e); });
      step(now);
      props.entities.forEach(function (e) {
        /* Only once off the chair. Drawing at dist 0 as well puts a standing
           figure on top of the seated one and the desk has two people at it. */
        if (!away(e)) return;
        var g = pos(e); if (!g) return;
        var w = walkers[e.role];
        var moving = w.dir !== 0;
        var pt = px.N(g[0], g[1]);
        var L = px.look(e.role), h = px.Te(e.seed);
        var skin = px.El[h % px.El.length];
        /* One pixel of bob per frame while moving: the step. Standing still
           at the counter does not bob, or it reads as jittering. */
        var bob = moving && (frame + h % 3) % 2 === 1 ? 1 : 0;
        /* Legs together when standing; alternating while walking. The sprite
           grows downward from the same origin, so the extra four rows land
           the feet on the floor point rather than floating above it. */
        var stride = moving ? (frame + h % 3) % 2 : 1;
        var body = px.yd(L.outfit, "idle").concat(LEGS[stride]);
        px.ve(ctx, body, pt.x - 6, pt.y - 20 - px.mi + bob, {
          h: px.Cl[(h >> 3) % px.Cl.length], s: skin, a: skin, e: "#2a1c14",
          c: L.shirt, d: px.M(L.shirt, 0.72), w: "#efeeea", k: "#22252b",
          g: "#1e1e1e", y: "#e8b923", t: "#2a78a8"
        });
        if (away(e)) plate(e.roleLabel, px.N(g[0], g[1] + 0.45));
      });
    }
  };
})();
</script>
"""

#: Signing in, from the office.
#:
#: The app ships no login, on purpose — `UI-START-HERE.md` says "The UI never
#: changes factory state. Every action is a link." That rule still holds here:
#: this pill does not edit anything. It sets the session cookie and then the
#: Board link can. Keeping the writes on one page means one place to audit.
#:
#: The secret is sent once, over the same origin, and never stored in the page
#: — the cookie is HttpOnly, so this script cannot read it back even by
#: accident, and a screenshot of the office leaks nothing.
AUTH_JS = """<style>
.fx-auth{position:fixed;right:14px;bottom:14px;z-index:60;display:flex;gap:6px;
  align-items:center;font:12px/1 ui-monospace,SFMono-Regular,Menlo,monospace}
.fx-auth button,.fx-auth a{padding:7px 11px;border-radius:8px;cursor:pointer;
  background:#161618cc;-webkit-backdrop-filter:blur(8px);backdrop-filter:blur(8px);
  color:#f5f5f7;border:1px solid #ffffff24;font:inherit;text-decoration:none}
.fx-auth button:hover,.fx-auth a:hover{background:#2a2a2ecc}
.fx-auth .on{border-color:#3a7d4a;color:#8fe0a4}
.fx-auth input{padding:7px 9px;border-radius:8px;border:1px solid #ffffff24;
  background:#0f0f11;color:#f5f5f7;font:inherit;width:190px}
</style>
<script>
(function () {
  var bar = document.createElement("div");
  bar.className = "fx-auth";
  document.addEventListener("DOMContentLoaded", function () { document.body.appendChild(bar); });
  if (document.readyState !== "loading") document.body.appendChild(bar);

  function paint(authed) {
    // Writing a spec is a different act from watching the floor, so it gets
    // its own page rather than a dialog over the office.
    bar.innerHTML = authed
      // Carry the project. Without it /new writes to whichever project is
      // the default, and a story typed while looking at one lands in another
      // — which is exactly what happened.
      ? '<a href="/new' + location.search + '">+ New story</a>'
        + '<span class="on" style="padding:7px 11px;border:1px solid #3a7d4a;border-radius:8px">signed in</span>'
      : '<button id="fx-in">Sign in to act</button>';
    var b = document.getElementById("fx-in");
    if (b) b.onclick = ask;
  }

  function ask() {
    bar.innerHTML = '<input id="fx-pw" type="password" placeholder="shared secret" '
      + 'autocomplete="current-password"><button id="fx-go">Sign in</button>';
    var pw = document.getElementById("fx-pw");
    pw.focus();
    var go = function () {
      fetch("/api/login", {
        method: "POST", headers: {"Content-Type": "application/json"},
        body: JSON.stringify({password: pw.value}),
      }).then(function (r) { return r.json(); })
        .then(function (j) {
          if (j && j.ok) { check(); }
          else { pw.value = ""; pw.placeholder = "not accepted"; }
        })
        .catch(function () { pw.placeholder = "no answer"; });
    };
    document.getElementById("fx-go").onclick = go;
    pw.addEventListener("keydown", function (e) { if (e.key === "Enter") go(); });
  }

  function check() {
    fetch("/api/session", {cache: "no-store"})
      .then(function (r) { return r.json(); })
      .then(function (j) { paint(!!(j && j.authed)); })
      .catch(function () { paint(false); });
  }

  check();
  setInterval(check, 30000);   // the session expires; the pill should notice
})();
</script>
"""

#: Clicking a figure.
#:
#: The app makes a desk clickable only when a session is running on it
#: (`occupied && cardId !== null`) and opens exactly one card. With nothing
#: running, nothing is clickable — and even when something is, one card is not
#: "what is on that person's desk".
#:
#: So the hit areas are ours: one per staffed desk, tracking the walker if
#: they are pacing, opening a list of everything assigned to that role. It
#: reads `window.__factoryState`, so it is the same snapshot the scene is
#: drawn from and cannot disagree with it.
PANEL_JS = """<style>
.fx-desk{position:absolute;transform:translate(-50%,-70%);width:46px;height:52px;
  border:0;background:transparent;cursor:pointer;z-index:30;padding:0;
  display:flex;align-items:flex-start;justify-content:center}
.fx-face{font-size:15px;line-height:1;padding:3px 5px;border-radius:9px;
  background:#161618cc;-webkit-backdrop-filter:blur(6px);backdrop-filter:blur(6px);
  border:1px solid #ffffff1f;transform:translateY(-17px);pointer-events:none}
.fx-face.mood-orange{border-color:#c47b28;box-shadow:0 0 0 1px #c47b2855}
.fx-face.mood-red{border-color:#c4472d;box-shadow:0 0 0 1px #c4472d66}
.fx-face.mood-blue{border-color:#3d7fb8;box-shadow:0 0 0 1px #3d7fb855}
.fx-face.mood-green{border-color:#3a7d4a}
.fx-desk:focus-visible{outline:2px solid #ffce80;border-radius:6px}
.fx-panel{position:fixed;right:14px;top:14px;z-index:70;width:min(360px,calc(100vw - 28px));
  max-height:70vh;overflow:auto;background:#161618ee;-webkit-backdrop-filter:blur(10px);
  backdrop-filter:blur(10px);color:#f5f5f7;border:1px solid #ffffff24;border-radius:12px;
  padding:14px 15px;font:13px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
.fx-panel h4{margin:0 0 2px;font-size:14px}
.fx-panel .sub{color:#9a9aa2;font-size:11.5px;margin-bottom:10px}
.fx-panel ul{list-style:none;margin:0;padding:0}
.fx-panel li{padding:7px 0;border-top:1px solid #ffffff14}
.fx-panel code{font:11.5px ui-monospace,Menlo,monospace;color:#ffce80}
.fx-panel .st{color:#9a9aa2;font-size:11.5px}
.fx-panel .st b{font-weight:600}
.fx-panel .nx{font-style:italic;opacity:.8}
.fx-panel .s-draft{color:#9aa3ad}
.fx-panel .s-working{color:#5aaed6}
.fx-panel .s-review{color:#9cc4dd}
.fx-panel .s-stopped,.fx-panel .s-failed{color:#d2694f}
.fx-panel .s-completed{color:#7d8a96}
.fx-panel a{color:#7ab8ff;text-decoration:none}
.fx-panel .x{position:absolute;right:10px;top:9px;background:none;border:0;
  color:#9a9aa2;font-size:17px;cursor:pointer;line-height:1}
</style>
<script>
(function () {
  /* Desk anchors, from the bundle's own floor plan. */
  var DESKS = {
    "spec": [2.7, 2.3], "techlead": [8.2, 2.2], "work": [12.9, 2.0],
    "qa-design": [2.2, 8.0], "qa-exec": [5.6, 8.0], "human": [13.9, 8.6]
  };

  function state() { return window.__factoryState || null; }

  function tasksFor(role) {
    var s = state();
    if (!s || !s.cards) return [];
    return s.cards.filter(function (c) {
      if (c.type === "story" || !c.assignee) return false;
      return role === "human"
        ? c.assignee.kind === "human"
        : c.assignee.role === role;
    });
    }

  function project() {
    var s = state();
    return (s && s.project) || "";
  }

  function close() {
    var p = document.querySelector(".fx-panel");
    if (p) p.remove();
  }

  function open(roleId, label) {
    close();
    var rows = tasksFor(roleId);
    var q = project() ? "?project=" + encodeURIComponent(project()) : "";
    var el = document.createElement("div");
    el.className = "fx-panel";
    var s = state() || {};
    var proj = (s.projects || []).filter(function (p) { return p.id === s.project; })[0];
    var role = (s.roles || []).filter(function (r) { return r.role === roleId; })[0] || {};
    el.innerHTML =
      '<button class="x" aria-label="Close">\u00d7</button>'
      + "<h4>" + (role.face ? role.face + " " : "") + label + "</h4>"
      + '<div class="sub">'
      + (proj ? proj.key + " \u00b7 " + proj.name + " \u2014 " : "")
      + (role.deskState || "")
      + (rows.length ? " \u00b7 " + rows.length + " task(s)" : " \u00b7 nothing assigned")
      + "</div>"
      + "<ul>" + rows.map(function (c) {
          return '<li><code>' + c.key + "</code> " + c.title
            + '<br><span class="st"><b class="s-' + c.status + '">' + c.status + "</b>"
            + (c.reqIds && c.reqIds.length ? " \u00b7 " + c.reqIds.join(", ") : "")
            + (c.branch ? " \u00b7 " + c.branch : "")
            + "</span>"
            + (c.nextWhy ? '<br><span class="st nx">' + c.nextWhy + "</span>" : "")
            + "</li>";
        }).join("") + "</ul>"
      + '<p style="margin:12px 0 0"><a href="/?view=board'
        + (q ? "&" + q.slice(1) : "") + '">Open the board \u2192</a></p>';
    el.querySelector(".x").onclick = close;
    document.body.appendChild(el);
  }

  /* One button per staffed desk, following the walker when they pace. */
  function place() {
    var s = state(), scene = document.querySelector(".pixel-scene"), px = window.__px;
    if (!s || !scene || !px || !s.roles) return;
    s.roles.forEach(function (r) {
      if (r.state !== "active" || !DESKS[r.role]) return;
      var id = "fx-desk-" + r.role;
      var b = document.getElementById(id);
      if (!b) {
        b = document.createElement("button");
        b.id = id; b.className = "fx-desk"; b.type = "button";
        b.onclick = function (e) { e.stopPropagation(); open(r.role, r.label); };
        scene.appendChild(b);
      }
      b.setAttribute("aria-label",
        r.label + ", " + (r.deskState || "ready") + ", " + (r.assigned || 0) + " task(s)");
      /* The face is DOM, never painted: a glyph drawn into the canvas blurs
         under image-rendering: pixelated and no screen reader can reach it.
         OFFICE-STATES.md is explicit about both. */
      var want = (r.face || "") + "|" + (r.mood || "");
      if (b.dataset.mood !== want) {
        b.dataset.mood = want;
        b.innerHTML = '<span class="fx-face mood-' + (r.mood || "neutral")
          + '" title="' + (r.deskState || "") + '">' + (r.face || "") + "</span>";
      }
      var at = DESKS[r.role];
      if (window.__roam && window.__roam.out) {
        var w = window.__roam.pos && window.__roam.pos(r.role);
        if (w) at = w;
      }
      var pt = px.N(at[0], at[1]);
      b.style.left = (pt.x / 486 * 100) + "%";
      b.style.top = (pt.y / 336 * 100) + "%";
    });
  }

  setInterval(place, 600);
  document.addEventListener("DOMContentLoaded", place);
  if (document.readyState !== "loading") place();
})();
</script>
"""

#: Acting from the app's own board.
#:
#: The app is a viewer by design — `UI-START-HERE.md` says "The UI never
#: changes factory state. Every action is a link." That rule bought a pretty
#: view that can never be the thing that broke the factory, and it is worth
#: keeping in spirit: nothing below computes a threshold, decides a status or
#: edits a file. It posts to the same three endpoints the plain board posts
#: to, and re-reads the answer from `/api/state` like everything else.
#:
#: Injected rather than patched into the JSX. The drawer is React-rendered and
#: re-renders on every poll, so the controls are appended by an observer and
#: re-appended if React removes them. Patching the component would mean
#: matching minified JSX and re-doing it for every build of the app.
ACTIONS_JS = """<style>
.fx-act{margin:14px 0 0;padding:13px 14px;border:1px solid #ffffff1f;border-radius:10px;
  background:#ffffff08;font:13px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
.fx-act h5{margin:0 0 9px;font-size:11px;letter-spacing:.06em;text-transform:uppercase;
  color:#9a9aa2;font-weight:600}
.fx-up{display:flex;align-items:center;gap:8px;margin:14px 0 0;padding:11px 14px;
  border:1px solid #ffffff1c;border-radius:11px;background:#ffffff08;cursor:pointer;
  width:100%;text-align:left;color:inherit;font:inherit}
.fx-up:hover{background:#ffffff0f;border-color:#ffffff33}
.fx-up .arr{color:#9a9aa2;font-size:15px}
.fx-up .lbl{font-size:10.5px;letter-spacing:.06em;text-transform:uppercase;color:#9a9aa2}
.fx-up .nm{font-size:14px;font-weight:500;letter-spacing:-.01em}
.fx-up .cnt{margin-left:auto;font:11px ui-monospace,Menlo,monospace;color:#9a9aa2}
.fx-act .row{display:flex;gap:7px;align-items:center;flex-wrap:wrap}
.fx-act select,.fx-act button{font:inherit;font-size:12.5px;padding:6px 10px;border-radius:7px;
  border:1px solid #ffffff24;background:#161618;color:#f5f5f7;cursor:pointer}
.fx-act button.go{background:#2f6fd0;border-color:transparent}
.fx-act button[disabled]{opacity:.5;cursor:default}
.fx-act .msg{margin:8px 0 0;color:#9a9aa2;font-size:12px}
.fx-act .msg.bad{color:#ff8f7a}
.fx-act .row input{padding:7px 9px;border-radius:7px;border:1px solid #ffffff24;
  background:#0f0f11;color:#f5f5f7;font:inherit;font-size:12.5px}
.fx-ask{display:inline-block;margin:0 0 5px;padding:2px 8px;border-radius:999px;
  font-size:10.5px;font-weight:600;letter-spacing:.03em;text-transform:uppercase;
  color:#0f0f11;background:#ffce80}
.fx-needs{border-color:#ffce8047;background:linear-gradient(180deg,#ffce800f,transparent)}
.fx-need{padding:10px 0;border-top:1px solid #ffffff14}
.fx-need:first-of-type{border-top:0;padding-top:4px}
.fx-need-hd{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.fx-need-tag{margin-left:auto;padding:2px 8px;border-radius:999px;font-size:10.5px;
  font-weight:600;text-transform:uppercase;letter-spacing:.03em;color:#0f0f11;background:#ffce80}
.fx-need-q{margin-top:6px;font-size:13px;line-height:1.55;color:#f5f5f7}
.fx-done{display:inline-block;margin:0 0 5px;padding:2px 8px;border-radius:999px;
  font-size:10.5px;font-weight:600;letter-spacing:.03em;text-transform:uppercase;
  color:#8fe0a4;background:#8fe0a41f;border:1px solid #8fe0a43d}
.fx-lead{margin:2px 0 4px;font-size:12px;color:#9a9aa2}
.fx-q{font-size:13px;line-height:1.55;color:#f5f5f7}
.fx-ev{margin-top:6px}
.fx-ev summary{cursor:pointer;font-size:11.5px;color:#9a9aa2;list-style:none;
  padding:3px 0;user-select:none}
.fx-ev summary::before{content:"\25b8 ";font-size:10px}
.fx-ev[open] summary::before{content:"\25be "}
.fx-ev summary:hover{color:#f5f5f7}
.fx-ev .detail{max-height:320px;overflow:auto;white-space:pre-wrap}
.fx-prog{margin-top:7px;font:11.5px ui-monospace,Menlo,monospace;color:#9a9aa2;
  padding:5px 8px;border-radius:7px;background:#ffffff0a;border:1px solid #ffffff14}
.fx-prog.bad{color:#ff8f7a;border-color:#ff8f7a33}
.fx-act code{font:11.5px ui-monospace,Menlo,monospace;color:#ffce80}
.fx-act textarea{width:100%;margin-top:8px;min-height:74px;padding:8px;border-radius:7px;
  border:1px solid #ffffff24;background:#0f0f11;color:#f5f5f7;font:inherit;font-size:12.5px}
.fx-thread{margin:14px 0 0;padding:13px 14px;border:1px solid #ffffff1f;border-radius:10px;
  background:#ffffff08}
.fx-thread h5{margin:0 0 10px;font-size:11px;letter-spacing:.06em;text-transform:uppercase;
  color:#9a9aa2;font-weight:600}
.fx-ent{padding:8px 0;border-top:1px solid #ffffff14;font-size:12.5px}
.fx-ent:first-of-type{border-top:0}
.fx-ent .hd{display:flex;gap:8px;align-items:baseline}
.fx-ent .k{font:10.5px ui-monospace,Menlo,monospace;padding:2px 6px;border-radius:5px;
  border:1px solid #ffffff24;color:#9a9aa2;letter-spacing:.04em}
.fx-ent .k.DEFECT{color:#ff8f7a;border-color:#c4472d66}
.fx-ent .k.READY{color:#8fe0a4;border-color:#3a7d4a66}
.fx-ent .k.CLARIFY{color:#7ab8ff;border-color:#3d7fb866}
.fx-ent .k.SCOPE{color:#ffce80;border-color:#c47b2866}
.fx-ent .k.NOTE{color:#c9c9d1}
.fx-ent .who{color:#9a9aa2;font-size:11.5px}
.fx-ent .body{margin-top:4px;color:#e4e4ea}
.fx-ent .detail{margin-top:5px;padding-left:10px;border-left:2px solid #ffffff1f;
  color:#9a9aa2;white-space:pre-wrap;font-size:12px}
.fx-thread .empty{color:#9a9aa2;font-size:12.5px}
.fx-story{padding:0;border:0;background:none}
.fx-story h5{margin:16px 0 10px}
.fx-sub{border:1px solid #ffffff1c;border-radius:12px;background:#ffffff08;margin-bottom:9px;
  overflow:hidden;transition:border-color .12s}
.fx-sub.open{border-color:#ffffff33;background:#ffffff0d}
.fx-sub-top{display:flex;align-items:center;gap:10px;width:100%;padding:13px 15px 4px;
  background:none;border:0;cursor:pointer;text-align:left;color:inherit;font:inherit}
.fx-sub-key{font:11px ui-monospace,Menlo,monospace;color:#ffce80;letter-spacing:.02em}
.fx-sub-title{flex:1;font-size:14px;font-weight:500;letter-spacing:-.01em;color:#f5f5f7}
.fx-sub-state{font:10.5px ui-monospace,Menlo,monospace;padding:3px 7px;border-radius:6px;
  border:1px solid #ffffff24;color:#9a9aa2}
.fx-sub-chev{color:#6a6a72;font-size:16px;transition:transform .15s}
.fx-sub.open .fx-sub-chev{transform:rotate(90deg)}
.fx-sub-line{padding:0 15px 13px 15px;font-size:12.5px;color:#9a9aa2;line-height:1.45}
.fx-sub-body{padding:2px 15px 14px;border-top:1px solid #ffffff14;margin-top:2px}
.fx-step{padding:11px 0;border-bottom:1px solid #ffffff0f}
.fx-step:last-child{border-bottom:0}
.fx-step-who{font-size:12.5px;font-weight:600;color:#e4e4ea;display:flex;gap:8px;align-items:baseline}
.fx-step-out{font:10.5px ui-monospace,Menlo,monospace;font-weight:400;color:#9a9aa2}
.fx-step-out.defect{color:#ff8f7a} .fx-step-out.ready{color:#8fe0a4}
.fx-step-out.asked{color:#7ab8ff} .fx-step-out.scope{color:#ffce80}
.fx-step-e{margin-top:6px;font-size:12.5px;color:#c9c9d1;line-height:1.5}
.fx-step-d{margin-top:4px;padding-left:10px;border-left:2px solid #ffffff1c;color:#9a9aa2;
  white-space:pre-wrap;font-size:12px}
.fx-flow{display:flex;flex-wrap:wrap;align-items:center;gap:4px;margin:0 0 12px}
.fx-hop{display:flex;flex-direction:column;gap:2px;align-items:flex-start;padding:6px 9px;
  border-radius:9px;border:1px solid #ffffff24;background:#0f0f11;cursor:pointer;
  font:inherit;color:#f5f5f7;text-align:left}
.fx-hop:hover{background:#1d1d21}
.fx-hop.on{border-color:#ffce80;background:#1d1d21}
.fx-hop .w{font-size:12px}
.fx-hop .o{font:10px ui-monospace,Menlo,monospace;color:#9a9aa2;letter-spacing:.03em}
.fx-hop.defect{border-color:#c4472d88} .fx-hop.defect .o{color:#ff8f7a}
.fx-hop.ready{border-color:#3a7d4a88}  .fx-hop.ready .o{color:#8fe0a4}
.fx-hop.asked{border-color:#3d7fb888}  .fx-hop.asked .o{color:#7ab8ff}
.fx-hop.scope{border-color:#c47b2888}  .fx-hop.scope .o{color:#ffce80}
.fx-arrow{color:#6a6a72;font-size:12px;padding:0 1px}
.fx-hopnote{font-size:11.5px;color:#9a9aa2;margin:-4px 0 10px}
</style>
<script>
(function () {
  var DESKS = [["work", "Tech worker"], ["qa-exec", "QA worker"], ["human", "You"]];
  var authed = false;

  function session() {
    fetch("/api/session", {cache: "no-store"})
      .then(function (r) { return r.json(); })
      .then(function (j) { authed = !!(j && j.authed); })
      .catch(function () { authed = false; });
  }
  session();
  setInterval(session, 20000);

  function task(key) {
    var s = window.__factoryState;
    if (!s || !s.cards) return null;
    return s.cards.filter(function (c) { return c.key === key; })[0] || null;
  }

  /* Every write carries the project. Appended HERE rather than at each call
     site, because the one call that forgets is invisible: the write succeeds,
     lands in whichever project is the default, and the board you are looking
     at simply never changes. That is exactly how Start appeared to do
     nothing. */
  function post(url, body) {
    var q = location.search;
    if (q && url.indexOf("?") === -1) url += q;
    return fetch(url, {
      method: "POST", headers: {"Content-Type": "application/json"},
      body: JSON.stringify(body),
    }).then(function (r) {
      return r.json().then(function (j) {
        if (!r.ok) throw new Error(j.error || r.status);
        return j;
      });
    });
  }

  /* A story's drawer: one card per subtask, each saying what HAPPENED to it
     rather than what it is. The chain data already exists per task; this rolls
     each one up to a line you can scan, and opens to the detail.

     Fetched when the story is opened, not on the 2.5s poll — a thread per
     subtask every two and a half seconds is a lot of work to render something
     nobody is reading. */
  /* Everything in this story that is waiting on you, at the top, answerable
     here.

     A story's questions were one drawer down each: you opened the story, read
     a list of tasks, guessed which had stopped, opened it, and only then found
     what it wanted. With three open questions that is three round trips to
     learn there were three. The tasks and their logs are still below — this is
     the short version that can also act.

     The question text lives in each task's thread, not in the board state, so
     one fetch per task that is actually waiting. Tasks nobody is waiting on
     cost nothing. */
  function needsYou(drawer, s, kids) {
    var mine = kids.filter(function (c) { return c.nextAction; });
    if (!mine.length) return;

    var box = document.createElement("div");
    box.className = "fx-act fx-needs";
    box.innerHTML = "<h5>Needs you \u00b7 " + mine.length + " of " + kids.length
      + (kids.length === 1 ? " task" : " tasks") + "</h5>"
      + (authed ? "" : '<div class="msg">Sign in, bottom right, to answer here.</div>');
    drawer.insertBefore(box, drawer.firstChild);

    mine.forEach(function (c) {
      var num = String(c.id).padStart(4, "0");
      var row = document.createElement("div");
      row.className = "fx-need";
      row.innerHTML =
        '<div class="fx-need-hd"><span class="fx-sub-key">' + c.key + "</span>"
        + '<span class="fx-sub-title">' + c.title + "</span>"
        + '<span class="fx-need-tag">' + c.nextLabel + "</span></div>"
        + '<div class="fx-need-q">' + (c.nextWhy || "") + "</div>"
        + '<div class="msg out"></div>';
      box.appendChild(row);

      var q = "?card=" + num
        + (s0().project ? "&project=" + encodeURIComponent(s0().project) : "");
      // The plain question, when QA wrote one. Until it arrives the row shows
      // nextWhy, which is always true and never specific.
      fetch("/api/thread" + q, {cache: "no-store"})
        .then(function (r) { return r.json(); })
        .then(function (j) {
          var open = ((j && j.entries) || []).filter(function (e) { return e.ask; });
          if (!open.length) return;
          var q = open[open.length - 1];
          row.querySelector(".fx-need-q").textContent = q.ask;
          // An answer belongs to a question, not to a task. Without this the
          // server cannot tell which of two open questions was just answered.
          c.questionId = q.id || "";
        })
        .catch(function () { /* nextWhy stands */ });

      if (!authed) return;
      act(row, c, num);
    });
  }

  /* The one legal move, inline. Same server-decided action as the task drawer:
     this is a second place to press it, never a second thing to press. */
  function act(row, c, num) {
    var out = row.querySelector(".out");
    var bar = document.createElement("div");
    bar.className = "row"; bar.style.marginTop = "8px";
    var go = document.createElement("button");
    go.className = "go"; go.textContent = c.nextLabel;
    bar.appendChild(go); row.appendChild(bar);

    if (c.nextAction === "start") {
      go.onclick = function () {
        go.disabled = true; out.textContent = "queueing\u2026";
        post("/api/start", {card: num})
          .then(function () { out.textContent = "queued \u2014 picked up within 15s"; })
          .catch(function (e) { out.textContent = String(e.message); go.disabled = false; });
      };
      return;
    }
    if (c.nextAction !== "answer") { go.disabled = true; return; }

    go.onclick = function () {
      if (row.querySelector("textarea")) return;
      var ta = document.createElement("textarea");
      ta.placeholder = "Answer in your own words. If the worker was right, say so.";
      var send = document.createElement("button");
      send.className = "go"; send.textContent = "Write answer";
      send.style.marginTop = "8px";
      send.onclick = function () {
        if (!ta.value.trim()) { out.textContent = "an empty answer clears nothing"; return; }
        send.disabled = true; out.textContent = "writing\u2026";
        post("/api/answer", {card: num, text: ta.value, question: c.questionId || ""})
          .then(function (j) {
            out.textContent = "wrote " + j.wrote + " \u2014 the loop picks it up";
            ta.remove(); send.remove(); go.remove();
          })
          .catch(function (e) { out.textContent = String(e.message); send.disabled = false; });
      };
      row.appendChild(ta); row.appendChild(send); ta.focus();
    };
  }

  function story(drawer, s) {
    var kids = (window.__factoryState.cards || []).filter(function (c) {
      return c.parent === s.id && c.type !== "story";
    });
    var box = document.createElement("div");
    box.className = "fx-act fx-story";
    box.dataset.key = s.key;
    needsYou(drawer, s, kids);
    box.innerHTML = "<h5>Tasks in this story</h5>"
      + (kids.length ? "" : '<div class="msg">No tasks yet.</div>');
    drawer.appendChild(box);
    addRequirement(drawer, s);

    kids.forEach(function (c) {
      var card = document.createElement("div");
      card.className = "fx-sub";
      card.innerHTML =
        '<button class="fx-sub-top" type="button">'
        + '<span class="fx-sub-key">' + c.key + "</span>"
        + '<span class="fx-sub-title">' + c.title + "</span>"
        + '<span class="fx-sub-state s-' + c.status + '">' + c.status + "</span>"
        + '<span class="fx-sub-chev">\u203a</span>'
        + "</button>"
        + '<div class="fx-sub-line">reading\u2026</div>'
        + '<div class="fx-sub-body" hidden></div>';
      box.appendChild(card);

      var num = String(c.id).padStart(4, "0");
      var q = "?card=" + num
        + (s0().project ? "&project=" + encodeURIComponent(s0().project) : "");

      fetch("/api/thread" + q, {cache: "no-store"})
        .then(function (r) { return r.json(); })
        .then(function (j) {
          var hops = (j && j.hops) || [];
          var rows = (j && j.entries) || [];
          card.querySelector(".fx-sub-line").textContent = summarise(hops, c);
          card.querySelector(".fx-sub-body").innerHTML = detail(hops, rows);
        })
        .catch(function () {
          card.querySelector(".fx-sub-line").textContent = "no activity recorded";
        });

      var top = card.querySelector(".fx-sub-top");
      top.onclick = function () {
        var body = card.querySelector(".fx-sub-body");
        body.hidden = !body.hidden;
        card.classList.toggle("open", !body.hidden);
      };
    });
  }

  function s0() { return window.__factoryState || {}; }

  /* Talk to product.

     Everything else on this board is a decision about work that already
     exists. This is the one place work STARTS — you say what you want in your
     own words, and product turns it into requirements, asks you what it still
     needs, and writes the tasks.

     Deliberately not a form with a REQ-ID field. You are not writing the spec;
     you are telling someone what you want. The moment this asks you to phrase
     it as WHEN/THE SYSTEM SHALL, product has stopped doing its job. */
  function askPanel(host) {
    if (!authed || host.querySelector(".fx-ask-panel")) return;
    var box = document.createElement("div");
    box.className = "fx-act fx-ask-panel";
    box.innerHTML =
      "<h5>Ask for something</h5>"
      + '<div class="msg">Product reads this, asks what it still needs, and writes '
      + "the requirements. Say it however you like.</div>"
      + '<div class="row" style="margin-top:9px">'
      + '<input class="aname" placeholder="what to call it — e.g. Export to CSV" style="flex:1">'
      + "</div>"
      + '<textarea class="atext" style="min-height:76px" '
      + 'placeholder="What do you want, and what would make it wrong? Say it in your own words."></textarea>'
      + '<div class="row" style="margin-top:8px"><button class="go asend">Send to product</button></div>'
      + '<div class="msg aout"></div>';
    host.appendChild(box);

    var out = box.querySelector(".aout");
    box.querySelector(".asend").onclick = function (e) {
      var b = e.target;
      var name = box.querySelector(".aname").value.trim();
      var text = box.querySelector(".atext").value.trim();
      if (!name || !text) { out.textContent = "it needs a name and a sentence"; return; }
      b.disabled = true; out.textContent = "sending\u2026";
      post("/api/ask", {story: name, text: text})
        .then(function (j) {
          out.textContent = "product has it \u2014 " + j.wrote;
          box.querySelector(".atext").value = "";
        })
        .catch(function (err) { out.textContent = String(err.message); })
        .then(function () { b.disabled = false; });
    };
  }

  /* How far into the loop a task has got.

     Deliberately says "round 2 of 5" and not a percentage: the loop writes at
     round boundaries, so for most of a round there is genuinely nothing new to
     report, and a bar creeping along would be inventing motion that is not
     happening. A round number is coarse and true. */
  function progress(box, t) {
    var p = t.progress;
    if (!p) return;
    var bits = [];
    if (p.round) bits.push("round " + p.round + (p.maxRounds ? " of " + p.maxRounds : ""));
    if (p.failing) bits.push("\u2717 " + p.failing);
    else if (p.gate) bits.push("\u2713 through " + p.gate);
    if (p.peakTokens && p.softCap) {
      bits.push(Math.round(p.peakTokens / 1000) + "k / "
                + Math.round(p.softCap / 1000) + "k context");
    }
    if (!bits.length) return;
    var el = document.createElement("div");
    el.className = "msg fx-prog" + (p.failing ? " bad" : "");
    el.textContent = bits.join("  \u00b7  ");
    el.title = "From the loop's own round log, written at round boundaries — "
             + "not a live feed.";
    box.appendChild(el);
  }

  /* Appending a requirement to a story that already exists. It was the one
     thing the old plain board could do and this app could not, so retiring
     that board without moving it here would have quietly deleted a
     capability. It belongs on the story anyway — you are looking at the thing
     you are adding to. */
  function addRequirement(drawer, s) {
    if (!authed) return;
    var box = document.createElement("div");
    box.className = "fx-act";
    box.innerHTML = "<h5>Add a requirement</h5>"
      + '<div class="msg">Appended to <code>requirements/' + (s.slug || s.title)
      + '.md</code>. Adding is safe; editing one the worker has already read is not.</div>'
      + '<div class="row" style="margin-top:9px">'
      + '<input class="rid" placeholder="REQ-011" style="width:96px">'
      + '<input class="rwhen" placeholder="a reset link is requested" style="flex:1">'
      + "</div>"
      + '<textarea class="rshall" placeholder="email a single-use token"></textarea>'
      + '<div class="row" style="margin-top:8px"><button class="go radd">Append</button></div>'
      + '<div class="msg out"></div>';
    drawer.appendChild(box);

    var out = box.querySelector(".out");
    box.querySelector(".radd").onclick = function (e) {
      var b = e.target;
      var id = box.querySelector(".rid").value.trim().toUpperCase();
      var when = box.querySelector(".rwhen").value.trim();
      var shall = box.querySelector(".rshall").value.trim();
      if (!id || !shall) { out.textContent = "a requirement needs an id and a behaviour"; return; }
      b.disabled = true; out.textContent = "writing\u2026";
      post("/api/requirement", {
        story: s.slug || "",
        req_id: id,
        text: "WHEN " + (when || "<trigger>") + " THE SYSTEM SHALL " + shall,
      }).then(function (j) {
        out.textContent = "wrote " + j.wrote;
        box.querySelector(".rid").value = "";
        box.querySelector(".rwhen").value = "";
        box.querySelector(".rshall").value = "";
      }).catch(function (err) { out.textContent = String(err.message); })
        .then(function () { b.disabled = false; });
    };
  }

  /* One line you can read without opening it: how many hand-offs, how many
     were arguments, and where it stands. */
  function summarise(hops, c) {
    if (!hops.length) return "Not started.";
    var defects = hops.filter(function (h) { return h.outcome === "defect"; }).length;
    var asked = hops.filter(function (h) { return h.outcome === "asked"; }).length;
    var ready = hops.some(function (h) { return h.outcome === "ready"; });
    var bits = [hops.length + (hops.length === 1 ? " hand-off" : " hand-offs")];
    if (asked) bits.push(asked + (asked === 1 ? " question" : " questions"));
    if (defects) bits.push(defects + (defects === 1 ? " defect" : " defects"));
    bits.push(ready ? "passed review" : "with " + (hops[hops.length - 1].label || "someone"));
    return bits.join(" \u00b7 ");
  }

  function detail(hops, rows) {
    if (!hops.length) return '<div class="msg">Nothing recorded yet.</div>';
    return hops.map(function (h) {
      return '<div class="fx-step"><div class="fx-step-who">' + h.label
        + '<span class="fx-step-out ' + h.outcome + '">'
        + (h.outcomeLabel || "\u00b7") + "</span></div>"
        + h.entries.map(function (e) {
            return '<div class="fx-step-e"><span class="k ' + e.kind + '">'
              + e.kind + "</span>" + (e.text ? " " + e.text : "")
              + (e.detail ? '<div class="fx-step-d">' + e.detail + "</div>" : "")
              + "</div>";
          }).join("")
        + "</div>";
    }).join("");
  }

  /* Up to the story. A subtask is a piece of something, and the drawer showed
     no way back to the whole — you had to remember which story it belonged to
     and find it on the board again. */
  function upToStory(drawer, t) {
    var cards = (window.__factoryState || {}).cards || [];
    var parent = cards.filter(function (c) { return c.id === t.parent; })[0];
    if (!parent) return;
    var sibs = cards.filter(function (c) {
      return c.parent === parent.id && c.type !== "story";
    }).length;
    var up = document.createElement("button");
    up.type = "button";
    up.className = "fx-up";
    up.innerHTML = '<span class="arr">\u2039</span><span>'
      + '<span class="lbl">Story</span><br><span class="nm">' + parent.title + "</span></span>"
      + '<span class="cnt">' + sibs + " task" + (sibs === 1 ? "" : "s") + "</span>";
    up.onclick = function () {
      // The app opens a card by clicking its row on the board; the drawer has
      // no public way in. Closing and clicking the story's row is the honest
      // route rather than reaching into React's state.
      var link = [].slice.call(document.querySelectorAll(".card-key, .req-row-link code"))
        .filter(function (el) { return el.textContent.trim() === parent.key; })[0];
      if (link) { link.click(); return; }
      // Stay in the app. There is one board — the Board tab — so switch to
      // it and ask the next load to open this story, rather than sending you
      // to a second board that shows the same data a different way.
      var u = new URL(location.href);
      u.searchParams.set("view", "board");
      u.searchParams.set("open", parent.key);
      location.href = u.toString();
    };
    drawer.appendChild(up);
  }

  function build(drawer, key) {
    var t = task(key);
    if (t && t.type === "story") { story(drawer, t); return; }
    if (!t) return;
    upToStory(drawer, t);
    var box = document.createElement("div");
    box.className = "fx-act";
    box.dataset.key = key;

    if (!authed) {
      // Reading is open to everyone — that is the whole of UI phase 1. Only
      // the buttons need a session, so only the buttons wait for one; the
      // early return here hid the entire activity chain from anyone signed
      // out, which is the part most worth looking at.
      box.innerHTML = '<h5>Actions</h5><div class="msg">'
        + "Sign in, bottom right, to act on this task. The history below is "
        + "open to everyone.</div>";
      drawer.appendChild(box);
      thread(drawer, t);
      return;
    }

    /* One legal move, decided on the server. A dropdown offering QA a task the
       worker has not started offers a hand-off run.sh will not honour: it is
       the only thing that decides who acts next, and it decides from status.
       With two tech workers this becomes a choice again - of which desk,
       never of which stage. */
    box.innerHTML =
      "<h5>Next</h5>"
      + '<div class="msg why"></div>'
      + (t.nextAction
          ? '<div class="row" style="margin-top:9px"><button class="go act">'
            + t.nextLabel + "</button></div>"
          : "")
      + '<div class="msg"></div>';
    box.querySelector(".why").textContent = t.nextWhy || "";
    progress(box, t);

    var msg = box.querySelector(".msg");
    var say = function (text, bad) {
      msg.textContent = text;
      msg.className = "msg" + (bad ? " bad" : "");
    };

    var act = box.querySelector(".act");
    if (act && t.nextAction === "start") act.onclick = function () {
      act.disabled = true; say("queueing\u2026");
      post("/api/start", {card: String(t.id).padStart(4, "0")})
        .then(function () {
          say("queued. The orchestrator starts it; this button never runs code itself.");
        })
        .catch(function (err) { say(String(err.message), true); act.disabled = false; });
    };

    if (act && t.nextAction === "answer") act.onclick = function () {
      if (box.querySelector("textarea")) return;
      var ta = document.createElement("textarea");
      ta.placeholder = "Answer the question directly. If the worker was right, say so.";
      var send = document.createElement("button");
      send.className = "go"; send.textContent = "Write answer";
      send.style.marginTop = "8px";
      send.onclick = function () {
        send.disabled = true; say("writing\u2026");
        post("/api/answer", {card: String(t.id).padStart(4, "0"), text: ta.value,
                             question: t.questionId || ""})
          .then(function (j) { say("wrote " + j.wrote); ta.remove(); send.remove(); })
          .catch(function (err) { say(String(err.message), true); send.disabled = false; });
      };
      box.appendChild(ta); box.appendChild(send); ta.focus();
    };
    drawer.appendChild(box);
    thread(drawer, t);
  }

  /* The review thread: QA's findings, every hand-off, and your notes, in the
     order they happened. One store, not a comments table beside it — the
     argument a person reads at escalation has to be in order, and two stores
     interleaved by timestamp will eventually disagree about that order. */
  function thread(drawer, t) {
    var box = document.createElement("div");
    box.className = "fx-thread";
    box.innerHTML = '<h5>Activity</h5><div class="empty">reading\u2026</div>';
    drawer.appendChild(box);

    var num = String(t.id).padStart(4, "0");
    var s = window.__factoryState || {};
    var q = "?card=" + num + (s.project ? "&project=" + encodeURIComponent(s.project) : "");

    fetch("/api/thread" + q, {cache: "no-store"})
      .then(function (r) { return r.json(); })
      .then(function (j) {
        var rows = (j && j.entries) || [];
        var chain = (j && j.hops) || [];
        var picked = null;

        // Which question the Answer button will answer. A task can have
        // been asked more than once, and an answer that does not name its
        // question settles whichever was open last rather than the one you
        // actually read.
        // Every open question, not just the last — two can stand at once.
        t.openQuestions = rows.filter(function (e) { return e.ask; })
          .map(function (e) { return {id: e.id || "", ask: e.ask, kind: e.kind}; });
        t.questionId = t.openQuestions.length
          ? t.openQuestions[t.openQuestions.length - 1].id : "";

        /* The shape first. Three round trips between the worker and QA is a
           different story from one, and you can see which without reading a
           line. Clicking a hop narrows the entries to that hand-off. */
        function flow() {
          if (!chain.length) return "";
          return '<div class="fx-flow">' + chain.map(function (h, i) {
            return (i ? '<span class="fx-arrow">\u2192</span>' : "")
              + '<button type="button" class="fx-hop ' + h.outcome
              + (picked === i ? " on" : "") + '" data-hop="' + i + '">'
              + '<span class="w">' + h.label + "</span>"
              + '<span class="o">' + (h.outcomeLabel || "\u00b7") + "</span></button>";
          }).join("") + "</div>"
            + (picked === null
                ? '<div class="fx-hopnote">Whole thread. Click a step to narrow it.</div>'
                : '<div class="fx-hopnote">Step ' + (picked + 1) + " of " + chain.length
                  + " \u00b7 " + chain[picked].label
                  + (chain[picked].reason ? " \u2014 " + chain[picked].reason : "")
                  + ' \u00b7 <a href="#" id="fx-all">show all</a></div>');
        }

        function entriesFor() {
          return picked === null ? rows : (chain[picked].entries || []);
        }

        function paint() {
          box.innerHTML = "<h5>Activity</h5>" + flow() + body(entriesFor());
          box.querySelectorAll(".fx-hop").forEach(function (b) {
            b.onclick = function () {
              var n = Number(b.dataset.hop);
              picked = picked === n ? null : n;
              paint();
            };
          });
          var all = box.querySelector("#fx-all");
          if (all) all.onclick = function (e) { e.preventDefault(); picked = null; paint(); };
          if (authed) commentBox();
        }

        /* The one entry that is waiting on you.

           A thread is mostly a record of things that already happened, and at
           most one line in it needs an answer. That line was rendered like
           every other: six hundred characters of file paths and line numbers,
           with the actual choice in the last sentence, under eighty-six lines
           of working-out. The question was the hardest thing on the screen to
           find.

           So a decision leads with what is being asked, in the words it was
           asked in, and everything technical goes behind Details. `ask` is
           extracted server-side and never paraphrased — see _ask() in api.py.

           `on` names the requirement rather than the task: a scope question is
           always about what the requirement does not settle. */
        function decision(e) {
          var on = (e.meta || "").split(":").filter(function (x) {
            return /^REQ-/i.test(x);
          })[0];
          return '<div class="fx-ask">Needs your decision</div>'
            + '<div class="fx-lead">'
            + (on ? on + " does not settle this. Your call:" : "Your call:")
            + "</div>"
            + '<div class="body fx-q">' + e.ask + "</div>"
            + '<details class="fx-ev"><summary>Details</summary>'
            + (e.text ? '<div class="detail">' + e.text + "</div>" : "")
            + (e.detail ? '<div class="detail">' + e.detail + "</div>" : "")
            + "</details>";
        }

        /* The reasoning behind an entry, folded away.

           QA writes its findings and THEN its verdict, so every line of a
           hundred-line review attaches to the one [SCOPE] line that closes it.
           Printed in full it buried the actual question under its own evidence
           — the thing you have to decide was the one thing you could not find.
           The verdict stays open; the working-out is one click away. */
        function evidence(e) {
          var d = (e.detail || "").trim();
          if (!d) return "";
          if (!e.text) return '<div class="detail">' + d + "</div>";
          var lines = d.split("\\n").length;
          return '<details class="fx-ev"><summary>working-out \u00b7 '
               + lines + (lines === 1 ? " line" : " lines")
               + '</summary><div class="detail">' + d + "</div></details>";
        }

        function body(rows) {
          return (rows.length
              ? rows.map(function (e) {
                  return '<div class="fx-ent"><div class="hd">'
                    + '<span class="k ' + e.kind + '">' + e.kind + "</span>"
                    + (e.who ? '<span class="who">' + e.who + "</span>" : "")
                    + (e.meta ? '<span class="who">' + e.meta + "</span>" : "")
                    + "</div>"
                    + (e.ask ? decision(e) : (
                        (e.settled ? '<div class="fx-done">Answered</div>' : "")
                        + (e.text ? '<div class="body">' + e.text + "</div>" : "")
                        + evidence(e)))
                    + "</div>";
                }).join("")
              : '<div class="empty">Nothing yet. This fills as the task moves.</div>');
        }

        function commentBox() {
          var ta = document.createElement("textarea");
          ta.placeholder = "Add a note to this thread\u2026";
          ta.style.minHeight = "56px";
          var send = document.createElement("button");
          send.className = "go"; send.textContent = "Comment";
          send.style.marginTop = "8px";
          send.onclick = function () {
            if (!ta.value.trim()) return;
            send.disabled = true;
            post("/api/comment", {card: num, text: ta.value})
              .then(function () { ta.value = ""; box.remove(); thread(drawer, t); })
              .catch(function (err) { ta.placeholder = String(err.message); })
              .then(function () { send.disabled = false; });
          };
          box.appendChild(ta); box.appendChild(send);
        }

        paint();
      })
      .catch(function () {
        box.innerHTML = '<h5>Activity</h5><div class="empty">could not read the thread</div>';
      });
  }

  /* The drawer re-renders on every poll, so this runs again and re-appends. */
  function scan() {
    var drawer = document.querySelector(".drawer-body") || document.querySelector(".drawer");
    if (!drawer) return;
    var kicker = document.querySelector(".drawer-kicker");
    var key = kicker && (kicker.textContent.match(/[A-Z]+-\\d+/) || [])[0];
    if (!key) return;
    var box = drawer.querySelector(".fx-act");
    if (box && box.dataset.key === key) return;
    if (box) box.remove();
    build(drawer, key);
  }

  /* ?open=<KEY> — click that card once the board has drawn it, then drop the
     parameter so a refresh does not keep reopening it. */
  var wanted = new URLSearchParams(location.search).get("open");
  function autoOpen() {
    if (!wanted) return;
    var el = [].slice.call(document.querySelectorAll(".card-key, .req-row-link code"))
      .filter(function (n) { return n.textContent.trim() === wanted; })[0];
    if (!el) return;
    wanted = null;
    var u = new URL(location.href);
    u.searchParams.delete("open");
    history.replaceState(null, "", u);
    el.click();
  }

  new MutationObserver(function () { scan(); autoOpen(); })
    .observe(document.documentElement, {childList: true, subtree: true});
  setInterval(function () { scan(); autoOpen(); }, 1000);
})();
</script>
"""

#: The requirements table, expandable.
#:
#: The app's Requirements tab lists a requirement, its story, whether a test
#: exists, and buttons for the tasks that claim it — but not what those tasks
#: are DOING. A requirement showing "failing" with three task buttons does not
#: tell you whether anyone has started.
#:
#: So each row gets a toggle that opens a detail row: the acceptance criteria,
#: and every claiming task with its status and next step. Injected by observer
#: for the same reason as the drawer — the table re-renders on every poll.
REQS_JS = """<style>
.fx-exp{margin-right:7px;border:0;background:none;color:#9a9aa2;cursor:pointer;
  font:11px ui-monospace,Menlo,monospace;padding:0 3px;line-height:1}
.fx-exp:hover{color:#f5f5f7}
tr.fx-detail td{padding:0 0 12px 30px !important;border-top:0 !important}
.fx-detail .box{background:#ffffff08;border:1px solid #ffffff14;border-radius:9px;padding:11px 13px}
.fx-detail h6{margin:0 0 6px;font-size:10.5px;letter-spacing:.06em;text-transform:uppercase;
  color:#9a9aa2;font-weight:600}
.fx-detail ul{list-style:none;margin:0 0 10px;padding:0;font-size:12.5px}
.fx-detail li{padding:3px 0;color:#c9c9d1}
.fx-detail .t{display:flex;gap:9px;align-items:baseline;padding:4px 0}
.fx-detail code{font:11.5px ui-monospace,Menlo,monospace;color:#ffce80}
.fx-detail .s{font-size:11.5px;font-weight:600}
.fx-detail .why{font-size:11.5px;color:#9a9aa2;font-style:italic}
.s-draft{color:#9aa3ad}.s-working{color:#5aaed6}.s-review{color:#9cc4dd}
.s-stopped,.s-failed{color:#d2694f}.s-completed{color:#7d8a96}
</style>
<script>
(function () {
  function state() { return window.__factoryState || null; }

  function reqById(id) {
    var s = state();
    if (!s || !s.requirements) return null;
    return s.requirements.filter(function (r) { return r.id === id; })[0] || null;
  }

  function taskById(id) {
    var s = state();
    if (!s || !s.cards) return null;
    return s.cards.filter(function (c) { return c.id === id; })[0] || null;
  }

  function detailRow(row, req) {
    var tr = document.createElement("tr");
    tr.className = "fx-detail";
    var td = document.createElement("td");
    td.colSpan = row.children.length || 3;
    var tasks = (req.cards || []).map(taskById).filter(Boolean);
    td.innerHTML =
      '<div class="box">'
      + "<h6>Acceptance criteria</h6>"
      + (req.criteria && req.criteria.length
          ? "<ul>" + req.criteria.map(function (c) { return "<li>\u2022 " + c + "</li>"; }).join("") + "</ul>"
          : '<ul><li style="opacity:.7">No acceptance test yet, so there is nothing to enumerate.</li></ul>')
      + "<h6>Tasks</h6>"
      + (tasks.length
          ? tasks.map(function (c) {
              return '<div class="t"><code>' + c.key + "</code>"
                + "<span>" + c.title + "</span>"
                + '<span class="s s-' + c.status + '">' + c.status + "</span></div>"
                + (c.nextWhy ? '<div class="why">' + c.nextWhy + "</div>" : "");
            }).join("")
          : '<div class="why">No task claims this requirement yet.</div>')
      + "</div>";
    tr.appendChild(td);
    return tr;
  }

  function wire() {
    var links = document.querySelectorAll(".req-row-link");
    for (var i = 0; i < links.length; i++) {
      var link = links[i];
      var row = link.closest("tr");
      if (!row || row.dataset.fxExp) continue;
      var code = link.querySelector("code");
      var id = code && code.textContent.trim();
      if (!id) continue;
      row.dataset.fxExp = id;

      var btn = document.createElement("button");
      btn.className = "fx-exp";
      btn.type = "button";
      btn.textContent = "\u25b8";
      btn.setAttribute("aria-expanded", "false");
      btn.setAttribute("aria-label", "Show tasks for " + id);
      (function (button, tableRow, reqId) {
        button.onclick = function (e) {
          e.stopPropagation();
          var open = tableRow.nextElementSibling
            && tableRow.nextElementSibling.classList.contains("fx-detail");
          if (open) {
            tableRow.nextElementSibling.remove();
            button.textContent = "\u25b8";
            button.setAttribute("aria-expanded", "false");
            return;
          }
          var req = reqById(reqId);
          if (!req) return;
          tableRow.parentNode.insertBefore(detailRow(tableRow, req), tableRow.nextSibling);
          button.textContent = "\u25be";
          button.setAttribute("aria-expanded", "true");
        };
      })(btn, row, id);
      link.parentNode.insertBefore(btn, link);
    }
  }

  new MutationObserver(wire).observe(document.documentElement, {childList: true, subtree: true});
  setInterval(wire, 1000);
})();
</script>
"""

#: Projects, down the left of every view that is not the office.
#:
#: The app has one project dropdown in its header and no way to make a
#: project at all. A dropdown hides the list you are choosing from, which is
#: the wrong shape once there is more than one: you cannot see that ACM has
#: eleven open tasks without selecting it and losing your place in FAC.
#:
#: Switching sets ?project= and reloads. The bootstrap poller already appends
#: window.location.search to /api/state, so one URL is the whole of the
#: switching mechanism — no second source of "which project am I looking at",
#: which is the thing that would eventually disagree with the data on screen.
SIDEBAR_JS = """<style>
.fx-side{position:fixed;left:0;top:0;bottom:0;width:196px;z-index:45;overflow:auto;
  background:#131316;border-right:1px solid #ffffff18;padding:14px 12px;
  font:13px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
.fx-side h6{margin:6px 4px 9px;font-size:10.5px;letter-spacing:.07em;text-transform:uppercase;
  color:#8a8a92;font-weight:600}
.fx-side a.p{display:block;padding:8px 10px;border-radius:9px;color:#d8d8de;text-decoration:none;
  border:1px solid transparent}
.fx-side a.p:hover{background:#1d1d21}
.fx-side input,.fx-side textarea{width:100%;margin:4px 0;padding:7px 9px;border-radius:8px;
  border:1px solid #ffffff1c;background:#0c0c0e;color:#f5f5f7;font:inherit;font-size:12px}
.fx-side textarea{min-height:64px;resize:vertical}
.fx-side #fx-asend{width:100%;margin-top:4px;padding:7px;border-radius:8px;
  border:1px solid transparent;background:#2f6fd0;color:#fff;font:inherit;font-size:12px;cursor:pointer}
.fx-side #fx-asend:disabled{opacity:.5}
.fx-side a.p.on{background:#1d1d21;border-color:#ffce8055}
.fx-side .k{font:11px ui-monospace,Menlo,monospace;color:#ffce80}
.fx-side .nm{display:block;font-size:12.5px;margin-top:1px}
.fx-side .ct{display:block;font-size:11px;color:#8a8a92;margin-top:2px}
.fx-side .warn{color:#e0a86a}
.fx-side button{width:100%;margin-top:11px;padding:8px 10px;border-radius:9px;
  border:1px dashed #ffffff2e;background:none;color:#9a9aa2;font:inherit;font-size:12.5px;
  cursor:pointer}
.fx-side button:hover{color:#f5f5f7;border-color:#ffffff55}
.fx-side .msg{font-size:11.5px;color:#8a8a92;margin:8px 4px 0}
.fx-side .msg.bad{color:#ff8f7a}
.fx-fix{margin-top:9px;padding:10px;border:1px solid #c47b2866;border-radius:9px;
  background:#c47b280f}
.fx-fix p{margin:0 0 7px;font-size:11.5px;color:#e0a86a;line-height:1.45}
.fx-fix code{display:block;font:10.5px/1.5 ui-monospace,Menlo,monospace;color:#d8d8de;
  background:#0c0c0e;border:1px solid #ffffff1c;border-radius:7px;padding:8px;
  white-space:pre-wrap;word-break:break-all;max-height:130px;overflow:auto}
.fx-fix button{margin-top:7px;border-style:solid}
.fx-brief{margin-top:16px;border-top:1px solid #ffffff18;padding-top:12px}
.fx-brief h6{margin:0 0 7px 4px}
.fx-brief .txt{font-size:12px;line-height:1.5;color:#b8b8c0;white-space:pre-wrap;
  max-height:230px;overflow:auto;padding:0 4px}
.fx-brief .txt.none{color:#8a8a92;font-style:italic}
.fx-brief textarea{width:100%;min-height:150px;margin-top:8px;padding:9px;border-radius:9px;
  border:1px solid #ffffff24;background:#0c0c0e;color:#f5f5f7;font:inherit;font-size:12px;
  resize:vertical}
.fx-brief .row{display:flex;gap:7px;margin-top:8px}
.fx-brief .row button{margin:0;border-style:solid}
.fx-side input{width:100%;margin-top:9px;padding:8px 10px;border-radius:9px;
  border:1px solid #ffffff24;background:#0c0c0e;color:#f5f5f7;font:inherit;font-size:12.5px}
body.fx-has-side{padding-left:196px}
@media (max-width:820px){
  .fx-side{position:static;width:auto;border-right:0;border-bottom:1px solid #ffffff18}
  body.fx-has-side{padding-left:0}
}
</style>
<script>
(function () {
  var here = new URLSearchParams(location.search).get("project") || "";
  var bar = null, listed = null;

  /* The sidebar used to hide on the office, on the reasoning that a nav down
     the side of a picture of a floor crops it. That was the wrong trade: the
     office is the page you land on, so hiding the switcher there means you
     arrive at whichever project is the default — the factory, usually empty —
     with no way to reach the one doing the work except by editing the URL.
     Being unable to choose what you are looking at beats a narrower picture. */
  function office() { return false; }

  function go(id) {
    var u = new URL(location.href);
    if (id) u.searchParams.set("project", id); else u.searchParams.delete("project");
    // Carry the tab across the reload. The sidebar only exists off the
    // office, so whatever you were reading, you were not on it.
    u.searchParams.set("view", current_view());
    location.href = u.toString();
  }

  /* Which tab is showing, read off the app's own toggle rather than tracked
     separately — a second record of "where am I" is a second thing to be
     wrong. */
  function current_view() {
    var on = document.querySelector('[aria-pressed="true"], .seg-on, [aria-selected="true"]');
    var word = (on && on.textContent || "").trim().toLowerCase();
    if (word === "board" || word === "requirements") return word;
    return new URLSearchParams(location.search).get("view") || "board";
  }

  function render(data) {
    if (!alive()) return;
    var projects = (data && data.projects) || [];
    var current = here || (projects.filter(function (p) { return p.self; })[0] || {}).id;
    bar.innerHTML = "<h6>Projects</h6>"
      + projects.map(function (p) {
          /* A scaffolded project is not yet a staffed one: until
             setup/10-ownership.sh has run there as root, the directories
             belong to whoever created them and no agent can write. Saying so
             here beats discovering it when a worker cannot commit. */
          return '<a class="p' + (p.id === current ? " on" : "") + '" href="#" data-id="'
            + p.id + '"><span class="k">' + p.key + "</span>"
            + '<span class="nm">' + p.name + "</span>"
            + '<span class="ct">' + p.tasks + " task(s) \u00b7 " + p.requirements
            + " req" + (p.self ? " \u00b7 this factory" : "") + "</span></a>";
        }).join("")
      + '<button id="fx-newp">+ New project</button><div class="msg" id="fx-pmsg"></div>'
      /* Where work STARTS. Everything else on this board decides about work
         that already exists; this is the one place you say you want something.
         Deliberately not a form with a REQ-ID field — you are not writing the
         spec, you are telling product what you want, and the moment this asks
         you to phrase it as WHEN/THE SYSTEM SHALL, product has stopped doing
         its job. */
      + '<h6 style="margin-top:14px">Ask product</h6>'
      + '<input id="fx-aname" placeholder="call it something">'
      + '<textarea id="fx-atext" placeholder="What do you want, and what would make it wrong?"></textarea>'
      + '<button id="fx-asend">Send to product</button>'
      + '<div class="msg" id="fx-amsg"></div>'
      + '<div class="fx-brief" id="fx-brief"></div>';
    brief();

      var asend = bar.querySelector("#fx-asend");
      if (asend) asend.onclick = function () {
        var nm = bar.querySelector("#fx-aname"), tx = bar.querySelector("#fx-atext");
        var msg = bar.querySelector("#fx-amsg");
        if (!nm.value.trim() || !tx.value.trim()) {
          msg.textContent = "needs a name and a sentence"; return;
        }
        asend.disabled = true; msg.textContent = "sending\u2026";
        fetch("/api/ask" + (here ? "?project=" + encodeURIComponent(here) : ""), {
          method: "POST", headers: {"Content-Type": "application/json"},
          body: JSON.stringify({story: nm.value, text: tx.value}),
        }).then(function (r) { return r.json().then(function (j) {
            if (!r.ok) throw new Error(j.error || r.status);
            msg.textContent = "product has it"; tx.value = "";
          }); })
          .catch(function (e) { msg.textContent = String(e.message); })
          .then(function () { asend.disabled = false; });
      };

    bar.querySelectorAll("a.p").forEach(function (a) {
      a.onclick = function (e) { e.preventDefault(); go(a.dataset.id); };
    });
    bar.querySelector("#fx-newp").onclick = ask;
  }

  function ask() {
    var msg = bar.querySelector("#fx-pmsg");
    var input = document.createElement("input");
    input.placeholder = "Project name, then Enter";
    bar.insertBefore(input, msg);
    input.focus();
    input.addEventListener("keydown", function (e) {
      if (e.key !== "Enter" || !input.value.trim()) return;
      input.disabled = true;
      msg.className = "msg"; msg.textContent = "scaffolding\u2026";
      fetch("/api/projects", {
        method: "POST", headers: {"Content-Type": "application/json"},
        body: JSON.stringify({name: input.value.trim(), type: "python"}),
      }).then(function (r) { return r.json().then(function (j) {
          if (!r.ok) throw new Error(j.error || r.status);
          return j;
        }); })
        .then(function (j) {
          var ad = (j.project || {}).adopted || {};
          if (ad.ok || !ad.fix) { go(j.project.id); return; }
          /* Created, but no agent can write there yet. Say so with the exact
             command, once — "see the handbook" is how a one-time step becomes
             a permanent chore. */
          msg.className = "msg";
          msg.innerHTML = '<div class="fx-fix"><p>' + j.project.key
            + " is scaffolded, but agents cannot write there yet."
            + " Run this once, in your terminal \u2014 not here, because that"
            + " password is root on this box and this page is on a public"
            + " tunnel.</p><code id=\'fx-cmd\'></code>"
            + '<button id="fx-copy">Copy</button>'
            + ' <button id="fx-anyway">Open it anyway</button></div>';
          document.getElementById("fx-cmd").textContent = ad.fix;
          document.getElementById("fx-copy").onclick = function () {
            navigator.clipboard.writeText(ad.fix).then(function () {
              document.getElementById("fx-copy").textContent = "Copied";
            });
          };
          document.getElementById("fx-anyway").onclick = function () { go(j.project.id); };
        })
        .catch(function (err) {
          msg.className = "msg bad";
          msg.textContent = String(err.message);
          input.disabled = false;
        });
    });
  }

  /* The brief is the one place you state intent that is not a requirement:
     what this is for, and what must never happen. It lives in docs/, which
     agents read and never write — not in knowledge/, which has a token budget
     a gate enforces and is written for agents rather than by you. */
  function brief() {
    var box = alive() && bar.querySelector("#fx-brief");
    if (!box) return;
    fetch("/api/brief" + location.search, {cache: "no-store"})
      .then(function (r) { return r.json(); })
      .then(function (j) { show(box, (j && j.text) || ""); })
      .catch(function () { box.innerHTML = ""; });
  }

  function show(box, text) {
    box.innerHTML = "<h6>Brief</h6>"
      + '<div class="txt' + (text ? "" : " none") + '">'
      + (text || "No brief yet. What is this for, and what must never happen?")
      + "</div>"
      + '<button id="fx-editbrief">' + (text ? "Edit brief" : "Write the brief") + "</button>";
    var b = document.getElementById("fx-editbrief");
    b.onclick = function () { edit(box, text); };
  }

  function edit(box, text) {
    box.innerHTML = "<h6>Brief</h6><textarea id=\'fx-bt\'></textarea>"
      + '<div class="row"><button id="fx-bsave">Save</button>'
      + '<button id="fx-bcancel">Cancel</button></div>'
      + '<div class="msg" id="fx-bmsg"></div>';
    var ta = document.getElementById("fx-bt");
    ta.value = text;
    ta.focus();
    document.getElementById("fx-bcancel").onclick = function () { show(box, text); };
    document.getElementById("fx-bsave").onclick = function () {
      var msg = document.getElementById("fx-bmsg");
      msg.className = "msg"; msg.textContent = "saving\u2026";
      fetch("/api/brief" + location.search, {
        method: "POST", headers: {"Content-Type": "application/json"},
        body: JSON.stringify({text: ta.value}),
      }).then(function (r) { return r.json().then(function (j) {
          if (!r.ok) throw new Error(j.error || r.status);
          return j;
        }); })
        .then(function () { brief(); })
        .catch(function (err) {
          msg.className = "msg bad"; msg.textContent = String(err.message);
        });
    };
  }

  /* The refresh must never fight you. It is skipped while the brief is open
     for editing — a poll that silently discards what you are typing is worse
     than a list fifteen seconds out of date — and it does nothing at all when
     the sidebar is not on the page, which is every moment you are looking at
     the office. */
  function editing() {
    return alive() && !!bar.querySelector("textarea");
  }

  function load() {
    if (!alive() || editing()) return;
    fetch("/api/projects", {cache: "no-store"})
      .then(function (r) { return r.json(); })
      .then(function (j) { listed = j; if (alive() && !editing()) render(j); })
      .catch(function () {
        if (alive()) {
          bar.innerHTML = '<div class="msg bad">cannot read /api/projects</div>';
        }
      });
  }

  /* This script is injected in <head>, so the observer starts firing while
     the head is still parsing and document.body does not exist yet. The first
     version assigned `bar` and THEN appended it; the append threw, `bar`
     stayed truthy, and `if (bar) return` wedged the sidebar shut for the rest
     of the page's life. It only showed when the first paint was the office —
     which returned early — so adding ?view=board is what made it visible.

     Hence: no body, no work; and `bar` is only remembered once it is actually
     in the document. */
  function alive() { return !!(bar && bar.isConnected); }

  function sync() {
    if (!document.body) return;
    if (office()) {
      if (alive()) bar.remove();
      bar = null;
      document.body.classList.remove("fx-has-side");
      return;
    }
    if (alive()) return;

    var el = document.createElement("nav");
    el.className = "fx-side";
    el.setAttribute("aria-label", "Projects");
    document.body.appendChild(el);
    bar = el;                       // only after it is really attached
    document.body.classList.add("fx-has-side");
    if (listed) render(listed); else load();
  }

  new MutationObserver(sync).observe(document.documentElement, {childList: true, subtree: true});
  document.addEventListener("DOMContentLoaded", sync);
  if (document.readyState !== "loading") sync();
  setInterval(load, 15000);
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

    for name, before, after in SEATING + ROAMING:
        if html.count(before) != 1:
            raise SystemExit(
                f"refusing to install: scene patch {name!r} matched "
                f"{html.count(before)} sites, expected 1.\n"
                "The bundle's shape changed. Do NOT install unpatched — the "
                "office would show empty chairs for desks that are staffed."
            )
        html = html.replace(before, after)

    idx = html.find("<script")
    if idx == -1:
        raise SystemExit("refusing to install: no <script> tag to inject ahead of")
    return (html[:idx] + BOOTSTRAP + VIEWPORT + ROAM_JS + PANEL_JS
            + AUTH_JS + ACTIONS_JS + REQS_JS + SIDEBAR_JS + html[idx:])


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
