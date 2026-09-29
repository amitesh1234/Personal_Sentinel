/* Drive the injected sidebar through the page lifecycle that broke it:
   observer fires while <head> is parsing and document.body is still null,
   then body appears, then React re-renders and detaches the node. */

const fs = require("fs");

function makeEl(tag) {
  const el = {
    tagName: tag, className: "", children: [], parent: null,
    dataset: {}, style: {}, isConnected: false,
    _html: "",
    get innerHTML() { return this._html; },
    set innerHTML(v) { this._html = v; },
    setAttribute() {}, addEventListener() {},
    appendChild(c) { c.parent = el; c.isConnected = el.isConnected; el.children.push(c); return c; },
    insertBefore(c) { return el.appendChild(c); },
    remove() {
      el.isConnected = false;
      if (el.parent) el.parent.children = el.parent.children.filter((x) => x !== el);
      el.parent = null;
    },
    querySelector(sel) {
      if (sel === "textarea") return el._editing ? makeEl("textarea") : null;
      if (sel === "#fx-brief") return el._html.includes("fx-brief") ? makeEl("div") : null;
      if (sel === "#fx-newp") return { onclick: null };
      return null;
    },
    querySelectorAll() { return []; },
    classList: { add() {}, remove() {}, toggle() {} },
    focus() {},
  };
  return el;
}

const state = { body: null, scene: false };

global.document = {
  readyState: "loading",
  documentElement: makeEl("html"),
  get body() { return state.body; },
  createElement: makeEl,
  addEventListener() {},
  querySelector(sel) {
    if (sel === ".pixel-scene") return state.scene ? makeEl("canvas") : null;
    if (sel === ".fx-side") {
      const found = state.body && state.body.children.find((c) => c.className === "fx-side");
      return found && found.isConnected ? found : null;
    }
    return null;
  },
  getElementById() { return null; },
};

let fired = null;
global.MutationObserver = class { constructor(fn) { fired = fn; } observe() {} };
global.setInterval = () => 0;
global.location = { href: "https://x/?project=rag-api&view=board", search: "?project=rag-api&view=board" };
global.URL = require("url").URL;
global.URLSearchParams = require("url").URLSearchParams;
global.navigator = { clipboard: { writeText: () => Promise.resolve() } };
global.fetch = () =>
  Promise.resolve({ ok: true, json: () => Promise.resolve({ projects: [{ id: "rag-api", key: "RAG", name: "Rag Api", tasks: 0, requirements: 0, self: false }] }) });

const src = fs.readFileSync("/tmp/side.js", "utf8");
eval(src);

function sidebarPresent() {
  return !!(state.body && state.body.children.some((c) => c.className === "fx-side" && c.isConnected));
}

const results = [];
function check(name, ok) { results.push([name, ok]); }

// 1. Observer fires during <head> parsing — body does not exist yet.
let threw = null;
try { fired(); } catch (e) { threw = e; }
check("survives a null document.body", threw === null);

// 2. Body appears; the observer fires again.
state.body = makeEl("body");
state.body.isConnected = true;
fired();
check("sidebar appears once body exists", sidebarPresent());

// 3. React detaches it (a re-render replacing body children).
state.body.children.forEach((c) => (c.isConnected = false));
state.body.children = [];
fired();
check("sidebar comes back after being detached", sidebarPresent());

// 4. The office is the page you land on, so the switcher must survive it —
//    otherwise you arrive at the default project with no way to leave it.
state.scene = true;
fired();
check("sidebar stays on the office", sidebarPresent());

// 5. And back.
state.scene = false;
fired();
check("sidebar stays when leaving the office", sidebarPresent());

let bad = 0;
for (const [name, ok] of results) {
  console.log(`  ${ok ? "ok  " : "FAIL"}  ${name}`);
  if (!ok) bad += 1;
}
if (threw) console.log("     threw:", threw.message);
process.exit(bad ? 1 : 0);
