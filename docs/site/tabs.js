// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
// The language of a page with tab groups: the examples of the reference
// in each programming language (z::portTabs of docs/site/fm/ztcl.tcl). A
// group works with no script: each tab is a radio input with its bar of
// tabs.
//
// With the script, the page has one switch: a menu Language in the top
// bar, next to the theme button. The menu opens the tab of its language
// in each group of the page and hides the bars of tabs, so the whole page
// is in one language. A group with no tab of that language shows its
// first tab. The menu keeps the language in localStorage for the next
// page.
// The radios, their labels, and the blocks of the other languages get
// `hidden`, so they are not in the accessibility tree (ztk#2333). Each
// group is a `role="group"` with a name from the heading of its example,
// such as "Examples: string, in Go": never only the name of a language.
// A block of code that scrolls gets `tabindex="0"`, `role="region"`, and
// a name, so a keyboard reader can scroll it. A block that fits stays out
// of the tab order.
// The site of ztk has the same rules in its tabs.js.
//
// The menu is on each page with code, with the same languages in the same
// order, so a reader finds it in one place. When a group has no tab of the
// language, or the page has no code block of the language, a note says so
// and names the languages of its code: the switch never shows one
// language in the place of another with no word.
const key = "ztcl-docs-lang";
const order = ["Tcl", "C", "Zig", "Go", "Rust", "JavaScript"];
const groups = [...document.querySelectorAll(".tabs")];
const tabsOf = (g) => [...g.querySelectorAll(":scope > input[data-tab]")];
const hasCode = groups.length > 0 || document.querySelector("pre code[class*='language-']") !== null;
// A page with JavaScript tabs (the web pages) has it at the end.
const extra = [...new Set(groups.flatMap((g) => tabsOf(g).map((i) => i.dataset.tab)))].filter((n) => !order.includes(n));
const langs = [...order, ...extra];

function note(where, text) {
  let n = where.querySelector(":scope > .lang-note");
  if (!text) { n?.remove(); return; }
  if (!n) {
    n = document.createElement("p");
    n.className = "lang-note";
    where.prepend(n);
  }
  n.textContent = text;
}

// The languages of the menu that the code blocks of the page have, in
// the order of the menu (the class language-NAME of Flight Manual).
const blockClass = { Tcl: "tcl", C: "c", Zig: "zig", Go: "go", Rust: "rust", JavaScript: "js" };
function pageLangs() {
  const main = document.querySelector("article, main");
  if (!main) return [];
  return order.filter((n) => main.querySelector(`pre code.language-${blockClass[n]}` + (n === "JavaScript" ? ", pre code.language-javascript" : "")));
}

// NAMES as words: "Tcl", "Tcl and C", or "Tcl, C, and Go".
function words(names) {
  if (names.length < 3) return names.join(" and ");
  return `${names.slice(0, -1).join(", ")}, and ${names[names.length - 1]}`;
}

// The text of the heading of the example of a group or a block: the
// nearest heading before it in the page, as a reader sees it.
function headingOf(g) {
  // The text of a heading without its anchor link ("#").
  const words = (h) => {
    const c = h.cloneNode(true);
    for (const a of c.querySelectorAll("a[href^='#']")) if (a.textContent.trim().length <= 1) a.remove();
    return c.textContent.replace(/\s+/g, " ").trim();
  };
  for (let e = g; e && e !== document.body; e = e.parentElement) {
    for (let s = e.previousElementSibling; s; s = s.previousElementSibling) {
      if (/^H[1-6]$/.test(s.tagName)) return words(s);
      const h = s.querySelectorAll?.("h1, h2, h3, h4, h5, h6");
      if (h?.length) return words(h[h.length - 1]);
    }
  }
  return document.title.split(" · ")[0];
}

// The name of each group without its language: "Examples: string", or
// "Examples 2: string" when two groups have the same heading.
function langNames() {
  const page = document.querySelector("h1")?.textContent.replace(/\s+/g, " ").trim();
  const base = groups.map((g) => {
    const h = headingOf(g);
    return h === "Examples" && page ? `Examples: ${page}` : `Examples: ${h}`;
  });
  const count = {};
  for (const b of base) count[b] = (count[b] ?? 0) + 1;
  const at = {};
  return base.map((b) => {
    at[b] = (at[b] ?? 0) + 1;
    return count[b] > 1 ? b.replace(":", ` ${at[b]}:`) : b;
  });
}

// A block of code or a table that scrolls is in the tab order with a
// name, so a keyboard reader can scroll it; a block that fits is not.
// The browser can make a scroller focusable on its own, so a block that
// fits gets tabindex -1.
function scrollers() {
  // Two blocks under one heading get "Code: NAME" and "Code 2: NAME".
  const seen = {};
  for (const pre of document.querySelectorAll("main pre, main div.table")) {
    if (pre.closest("[hidden]") || pre.offsetParent === null) continue;
    const scrolls = pre.scrollWidth > pre.clientWidth + 1 || pre.scrollHeight > pre.clientHeight + 1;
    if (scrolls) {
      pre.tabIndex = 0;
      pre.setAttribute("role", "region");
      const g = pre.closest(".tabs[aria-label]");
      let name = g?.getAttribute("aria-label");
      if (!name) {
        const h = headingOf(pre);
        const kind = pre.tagName === "PRE" ? "Code" : "Table";
        seen[kind + h] = (seen[kind + h] ?? 0) + 1;
        name = seen[kind + h] > 1 ? `${kind} ${seen[kind + h]}: ${h}` : `${kind}: ${h}`;
      }
      pre.setAttribute("aria-label", name);
    } else {
      pre.tabIndex = -1;
      if (pre.getAttribute("role") === "region") {
        pre.removeAttribute("role");
        pre.removeAttribute("aria-label");
      }
    }
  }
}

let names = [];
function choose(name) {
  groups.forEach((g, n) => {
    const tabs = tabsOf(g);
    const tab = tabs.find((i) => i.dataset.tab === name);
    const on = tab ?? tabs[0];
    on.checked = true;
    for (const i of tabs) {
      i.hidden = true;
      const label = i.nextElementSibling;
      if (label?.tagName === "LABEL") label.hidden = true;
      const panel = label?.nextElementSibling;
      if (panel?.classList.contains("tab")) panel.hidden = i !== on;
    }
    g.setAttribute("role", "group");
    g.setAttribute("aria-label", `${names[n]}, in ${on.dataset.tab}`);
    note(g, tab ? "" : `No ${name} version of this example yet: it is in ${on.dataset.tab}.`);
  });
  document.documentElement.dataset.lang = document.body.dataset.lang = name;
  // A page with code and no tab group, such as Embedding with blocks of
  // C, Zig, Go, and Rust: a note when it has no block of the language.
  const main = document.querySelector("article, main");
  if (main && !groups.length) {
    const have = pageLangs();
    note(main, !have.length || have.includes(name) ? "" : `This page has no ${name} code. Its code is in ${words(have)}.`);
  }
  scrollers();
}

// The search panel reads the language from <body data-lang>, also on a
// page with no code and no menu (the search panel of Flight Manual). Its `dom
// query` searches below <html>, so <body> has a copy of <html data-lang>.
{
  let s = null;
  try { s = localStorage.getItem(key); } catch { /* A private window has no storage. */ }
  document.documentElement.dataset.lang = document.body.dataset.lang = langs.includes(s) ? s : "Tcl";
}

if (hasCode) {
  let saved = null;
  try { saved = localStorage.getItem(key); } catch { /* A private window has no storage. */ }
  const start = langs.includes(saved) ? saved : "Tcl";

  const label = document.createElement("label");
  label.className = "lang-switch";
  const menu = document.createElement("select");
  menu.setAttribute("aria-label", "Programming language");
  for (const n of langs) menu.append(new Option(n, n, false, n === start));
  label.append(menu);
  const end = document.querySelector(".bb-end");
  if (end) end.insertBefore(label, end.querySelector(".bb-theme"));
  else (document.querySelector("article, main") ?? document.body).prepend(label);

  menu.addEventListener("change", () => {
    // The page keeps its scroll position: a group above the reader can
    // change its height with the language.
    const anchor = groups.find((g) => g.getBoundingClientRect().bottom > 0) ?? groups[0];
    const top = anchor?.getBoundingClientRect().top ?? 0;
    choose(menu.value);
    if (anchor) window.scrollBy(0, anchor.getBoundingClientRect().top - top);
    try { localStorage.setItem(key, menu.value); } catch { /* A private window has no storage. */ }
  });
  // A page shown again from the cache of the browser keeps the language of
  // the other pages.
  window.addEventListener("pageshow", () => {
    let s = null;
    try { s = localStorage.getItem(key); } catch { /* none */ }
    if (s && langs.includes(s) && s !== menu.value) { menu.value = s; choose(s); }
  });
  document.documentElement.classList.add("one-lang");
  names = langNames();
  choose(start);
} else {
  scrollers();
}
// A block in a <details> gets its place in the tab order when it opens.
document.addEventListener("toggle", (e) => { if (e.target.open) scrollers(); }, true);
// A block can start or stop to scroll when its own width changes: with the
// window, or when any part of the page around it gets narrow or wide. So the
// observer looks at each block that can scroll, not at the column.
{
  let wait = 0;
  const sizes = new ResizeObserver(() => { clearTimeout(wait); wait = setTimeout(scrollers, 100); });
  for (const e of document.querySelectorAll("main pre, main div.table")) sizes.observe(e);
}
// A web font changes the width of the code, so the check runs again when
// the fonts are in.
document.fonts?.ready.then(scrollers);
