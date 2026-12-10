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
// The same code runs on the site of ztk, with the key "ztk-docs-lang".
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

function choose(name) {
  for (const g of groups) {
    const tabs = tabsOf(g);
    const tab = tabs.find((i) => i.dataset.tab === name);
    (tab ?? tabs[0]).checked = true;
    note(g, tab ? "" : `No ${name} version of this example yet: it is in ${tabs[0].dataset.tab}.`);
  }
  document.documentElement.dataset.lang = document.body.dataset.lang = name;
  // A page with code and no tab group, such as Embedding with blocks of
  // C, Zig, Go, and Rust: a note when it has no block of the language.
  const main = document.querySelector("article, main");
  if (main && !groups.length) {
    const have = pageLangs();
    note(main, !have.length || have.includes(name) ? "" : `This page has no ${name} code. Its code is in ${words(have)}.`);
  }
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
  choose(start);
}
