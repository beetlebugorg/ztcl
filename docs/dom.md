# Tcl in a web page

`ztcl-host.wasm` gives a script the command `dom` when the page allows it. The script reads and changes the elements below one root element, and runs a script for each event that you choose. No command runs JavaScript, and the script reaches no element outside the root.

The box below is a page with an input, a button, and an empty list. The Tcl code connects them. Type a note and press Enter or Add. Then change the code, for example the text of `puts`: the page runs it again.

<!-- dom -->
```tcl
set input [dom query #item]
set list [dom query #list]
proc add {} {
    global input list
    set text [string trim [dom value $input]]
    if {$text eq ""} return
    set li [dom create li]
    dom text $li $text
    dom append $list $li
    dom value $input ""
    dom text [dom query #count] "Notes: [llength [dom queryAll li]]"
    puts "added: $text"
}
dom on [dom query #add] click add
dom on $input keydown {if {"%key" eq "Enter"} add}
```

```html
<p><input id="item" placeholder="A note" aria-label="A note"> <button id="add" type="button">Add</button></p>
<ul id="list"></ul>
<p id="count">Notes: 0</p>
```

## Turn it on

`dom` exists only in `ztcl-host.wasm`, and only after the page gives the capability. `ztcl.wasm` has no `dom`. `zig build wasm-host` writes `zig-out/lib/ztcl-host.wasm`. The npm package does not have this file yet, so serve it next to `web/ztcl.mjs`.

```js
import { Interp } from "./ztcl.mjs";
const tcl = await Interp.create(new URL("ztcl-host.wasm", import.meta.url), {
  allow: ["dom", "event"],
  domRoot: document.querySelector("#app"),
  computeLimit: 10_000_000,
  onEvents: (r) => { if (!r.ok) console.error(r.result); },
});
tcl.eval(script);
```

| Option | Description |
|---|---|
| `allow: ["dom"]` | Adds the command `dom`. |
| `domRoot` | The root element. The default is `document.body`. |
| `allow: ["dom-html"]` | Also lets `dom html el value` set HTML. Without it, a set of HTML is an error. |
| `domComputeLimit` | The compute units of each event script. The default is 1,000,000. |
| `allow: ["event"]` | Adds `after`, `after idle`, and `update`, which run from timers of the page. |
| `onEvents(r)` | Gets the `{ ok, result, output }` of each run of the events. |
| `allow: ["interp"]` | Adds `interp`: child interpreters. A child never has more capabilities than its parent, and a child has no `dom`. A safe child (`interp create -safe`) with `interp limit` runs a script of the page, such as an example, with no access to the page or the host. |

## The commands

An element is a handle: the text `dom1`, `dom2`, and so on. A command with no element uses the root.

| Command | Description |
|---|---|
| `dom query ?EL? SELECTOR` | The first match of a CSS selector below the element, or `""`. |
| `dom queryAll ?EL? SELECTOR` | A list of all matches. |
| `dom text EL ?VALUE?` | Gets or sets the text. |
| `dom attr EL NAME ?VALUE?` | Gets or sets an attribute. An absent attribute gives `""`. |
| `dom class EL add\|remove\|toggle\|has NAME` | Changes or reads a class. `toggle` and `has` give 0 or 1. |
| `dom style EL PROPERTY ?VALUE?` | Gets or sets one property of the inline style. |
| `dom value EL ?VALUE?` | Gets or sets the value of a form element: 0 or 1 for a checkbox or a radio button. |
| `dom focus EL` | Moves the focus to the element. |
| `dom create TAG` | Makes a new element, outside the page. A tree of new elements is in scope before `dom append`. |
| `dom append PARENT CHILD` | Puts the child at the end of the parent. |
| `dom remove EL` | Takes the element out of the page. The handle ends. |
| `dom html EL ?VALUE?` | Gets the inner HTML, or sets it with the grant `dom-html`. |
| `dom on EL EVENT SCRIPT ?-prevent KEYS?` | Runs the script for each event of that name on the element. With `-prevent`, the page stops the default action of each key of the list `KEYS`. |
| `dom off EL EVENT` | Removes the script of `dom on`. |
| `dom go URL` | Goes to the URL. The URL can be relative, and it must have the origin of the page. |
| `dom location` | The URL of the page. |
| `dom scroll EL` | Scrolls the element into the view, with the smallest move. |
| `dom scroll by DX DY` | Scrolls the window by a number of pixels, or by a percent of the size of the window, such as `50%`. |
| `dom scroll to top\|end` | Scrolls the window to the top or to the end of the page. |

Each command uses one compute unit, and the text that it gives counts in the memory limit.

## Events

`dom on` keeps the script, and the page puts each event in a queue. A timer of the page runs the queue with `runEvents`, so an event script runs after the current `eval` ends, at the global level. Before the run, these codes in the script change to the values of the event:

| Code | Value |
|---|---|
| `%x`, `%y` | The position of the pointer in the window (`clientX`, `clientY`). |
| `%key` | The key of a key event, such as `Enter` or `a`. |
| `%value` | The value of the target: the text of an input, or 0 or 1 for a checkbox or a radio button. |
| `%target` | The handle of the element of the event. |
| `%mods` | The modifier keys that are down: a list of `alt`, `ctrl`, `meta`, and `shift`, in that order. |
| `%%` | One `%`. |

Each event script has its own compute limit, so a script that does not end stops alone with `compute limit reached`, and the page keeps working. `after ms script` and `after idle script` run from the same pump: after each `eval` and each run of the events, a timer of `setTimeout` waits for the next event. `vwait` and `after ms` with no script give an error, because a call into WebAssembly cannot wait for the page.

### Keys

An event script runs after the event, so it cannot stop the default action of the browser. Give the keys to stop to `-prevent`. The page calls `preventDefault` at once for each key of the list:

```tcl
set q [dom query #search]
dom on $q keydown {key %key %mods} -prevent {ArrowUp ArrowDown Enter Ctrl+k}
```

A key is the `key` of the event, such as `Enter`, `ArrowDown`, `k`, or `?`, with the modifiers before it: `Alt+`, `Ctrl+`, `Meta+`, and `Shift+`. A letter matches in each case. Alt, Ctrl, and Meta must be down when the key names them, and up when it does not. Shift must be down when the key names it. When the key does not name Shift, Shift does not count, so `?` matches on each keyboard. A new `dom on` of the same event replaces the list. A key that the reader types in a text field stays in the field when the listener is on an element above the field: an `input` of a text kind, a `textarea`, a `select`, or an element with `contenteditable`. A listener on the field itself stops its keys.

## Safety

- The table of handles is in `web/ztcl.mjs`. Tcl gets a name and never a pointer. Each command checks that the element is the root, below the root, or a new element of `dom create`. A handle of an element outside the root gives `invalid DOM handle "domN"`.
- `dom create` gives an error for `script`, `iframe`, `frame`, `frameset`, `object`, `embed`, `base`, `link`, `meta`, and `template`.
- `dom attr` gives an error for each attribute whose name starts with `on`, for `srcdoc` and `is`, and for a value that starts with `javascript:` or `vbscript:`.
- `dom go` gives an error for a URL of another origin, and for a URL that is not `http` or `https`, such as `javascript:`.
- `dom html` sets HTML only with the grant `dom-html`. Give it only to a script that you trust as much as the code of your page.

## In another module

A WebAssembly module that links ztcl as a Zig module, such as `ztk.wasm` of ztk, can have the same command. Its Zig code calls `ztcl.wasmdom.allow` for the grant, and `ztcl.wasmdom.runPacked` for the script of each event. The module exports `ztcl_dom_reply`, and its page gives the import `ztcl_host.dom` with the class `DomHost` of `web/ztcl.mjs`:

```js
import { DomHost } from "./ztcl.mjs";

const dom = new DomHost({
  exports: instance.exports,         // memory and ztcl_dom_reply
  alloc: (n) => instance.exports.my_alloc(n),
  root: document.querySelector("#app"),
  html: false,                       // true: the grant dom-html
  kick: () => setTimeout(runQueue),  // an event is in the queue
});
// imports.ztcl_host.dom = (...a) => dom.call(...a)
```

`dom.take()` gives the events of the queue, each `{ script, vals }`. The page runs each script with `vals.join("\0")` through `runPacked`. `dom.close()` removes the listeners of `dom on`. The checks of the section Safety are in `DomHost`, so each module has them.

## Coming

- `fetch` with a list of allowed origins, as a capability of its own.

[web::](modules/web.md) gives handles to the JavaScript objects of the page. [WebAssembly](webassembly.md) has the other builds, the JS module, and the bundles of `ztcl build --wasm` and `ztcl build --component`.
