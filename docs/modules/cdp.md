# Module `ztcl::cdp`

`ztcl::cdp` drives a headless Chrome or Chromium with the Chrome DevTools Protocol. A test script starts the browser, loads a page, runs JavaScript in it, waits for events, and makes a screenshot. The package is Tcl code on [`ztcl::websocket`](websocket.md) and [`ztcl::json`](json.md).

```tcl
package require ztcl::cdp
set b [ztcl::cdp launch]
set p [ztcl::cdp page $b]
ztcl::cdp navigate $p {data:text/html,<title>Hi</title><p id=x>hello</p>}
puts [ztcl::cdp eval $p {document.title + " " + document.getElementById("x").textContent}]   ;# Hi hello
ztcl::cdp screenshot $p page.png
ztcl::cdp close $b
```

The package needs the capabilities of `ztcl::websocket` (`package`, `socket`, `channels`, `event`, `clock`), and `file` and `exec` for `launch` and `screenshot`. The `ztcl` program turns them on with `--allow file,channels,socket,package,clock,event,exec`.

> [!WARNING]
> The browser is a process that `exec` starts. It is outside the root folder and outside each limit of the interpreter, and it has the power of the user. Do not give `exec` to a script that you do not trust.

## Synopsis

```tcl
ztcl::cdp launch ?-chrome PATH? ?-args LIST? ?-timeout MS?
ztcl::cdp page BROWSER ?URL?
ztcl::cdp call TARGET METHOD ?PARAMS?
ztcl::cdp navigate PAGE URL
ztcl::cdp eval PAGE EXPRESSION
ztcl::cdp wait TARGET EVENT ?-timeout MS?
ztcl::cdp events TARGET ?PATTERN?
ztcl::cdp screenshot PAGE FILE ?-clip RECT?
ztcl::cdp key PAGE TYPE KEY ?-code CODE? ?-text TEXT? ?-modifiers N? ?-vk N?
ztcl::cdp mouse PAGE TYPE X Y ?-button NAME? ?-buttons N? ?-clickcount N?
ztcl::cdp viewport PAGE WIDTH HEIGHT ?-mobile BOOL? ?-scale N?
ztcl::cdp sleep MS
ztcl::cdp waitfor PAGE EXPRESSION ?-timeout MS? ?-interval MS?
ztcl::cdp close BROWSER
```

The [reference](../reference/ztcl-cdp.tcl) has each subcommand and each option.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::cdp)

| Command | Description |
|---|---|
| [`ztcl::cdp launch ?-chrome PATH? ?-args LIST? ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/launch/) | Starts a headless browser and connects to it. |
| [`ztcl::cdp page BROWSER ?URL?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/page/) | Makes a page and gives its token. |
| [`ztcl::cdp call TARGET METHOD ?PARAMS?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/call/) | Sends a command of the protocol and gives its result. |
| [`ztcl::cdp navigate PAGE URL`](https://beetlebug.org/ztcl/reference/ztcl-cdp/navigate/) | Loads a URL in a page and waits for the load event. |
| [`ztcl::cdp eval PAGE EXPRESSION`](https://beetlebug.org/ztcl/reference/ztcl-cdp/eval/) | Runs JavaScript in a page and gives the value. |
| [`ztcl::cdp wait TARGET EVENT ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/wait/) | Waits for an event and gives its params. |
| [`ztcl::cdp events TARGET ?PATTERN?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/events/) | Takes the events of the queue whose names match a pattern. |
| [`ztcl::cdp screenshot PAGE FILE ?-clip RECT?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/screenshot/) | Writes a PNG of a page to a file. |
| [`ztcl::cdp key PAGE TYPE KEY ?-code CODE? ?-text TEXT? ?-modifiers N? ?-vk N?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/key/) | Sends one key event to a page. |
| [`ztcl::cdp mouse PAGE TYPE X Y ?-button NAME? ?-buttons N? ?-clickcount N?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/mouse/) | Sends one mouse event to a page. |
| [`ztcl::cdp viewport PAGE WIDTH HEIGHT ?-mobile BOOL? ?-scale N?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/viewport/) | Sets the size of the window of a page. |
| [`ztcl::cdp sleep MS`](https://beetlebug.org/ztcl/reference/ztcl-cdp/sleep/) | Waits in the event loop. |
| [`ztcl::cdp waitfor PAGE EXPRESSION ?-timeout MS? ?-interval MS?`](https://beetlebug.org/ztcl/reference/ztcl-cdp/waitfor/) | Waits until a JavaScript expression is true in a page. |
| [`ztcl::cdp close BROWSER`](https://beetlebug.org/ztcl/reference/ztcl-cdp/close/) | Closes the browser and frees its token. |

[//]: # (end commands)

## Browsers and pages

`launch` starts the program with `--headless=new --remote-debugging-port=0` and a new profile folder. It reads the port and the path of the browser target from the file `DevToolsActivePort` of the profile, and connects. With no `-chrome`, it uses the first of `chromium`, `chromium-browser`, `google-chrome`, and `chrome` on the PATH. A container that runs as root needs `-args --no-sandbox`.

A browser is a token. A page is the token of its browser, a slash, and a session id, so each page is one session on the one connection. `call`, `wait`, and `events` take a browser or a page.

## Commands and events

`call` sends any command of the protocol and gives its result as a dict, as `ztcl::json get` does, with `null` as an empty string. The PARAMS are JSON text.

```tcl
ztcl::cdp call $p Emulation.setDeviceMetricsOverride {{"width":400,"height":300,"deviceScaleFactor":1,"mobile":false}}
```

Each event goes to the queue of its session. `wait` removes the first event of a name, and waits for it if it has not come. `events` removes each event whose name matches a glob pattern. `navigate` clears the old load events, sends `Page.navigate`, and waits for `Page.loadEventFired`. `page` turns on the events of the domains `Page` and `Runtime`.

`eval` runs `Runtime.evaluate` with `awaitPromise` and `returnByValue`. An exception in the page is an error with the code `ZTCL CDP EXCEPTION`.

## Input, size, and waits

`key` and `mouse` send one input event each, as `Input.dispatchKeyEvent` and `Input.dispatchMouseEvent`. A key press is a `keyDown` and a `keyUp`. `viewport` sets the size of the window, with `-mobile true` for a phone. `screenshot -clip {X Y WIDTH HEIGHT}` writes one part of the page.

`sleep` waits in the event loop, so that events come in. `waitfor` runs a JavaScript expression until it is true, and gives 1, or 0 after the timeout. A JavaScript exception in the expression counts as false.

## Close

`close` sends `Browser.close`, waits up to 5 seconds for the end of the connection, and ends the process if it is still there. It deletes the profile folder. A script that fails before `close` leaves the browser and the folder: use `try ... finally`.

## Errors

| Error code | Cause |
|---|---|
| `ZTCL CDP OPTION` | A wrong option, or an option with no value. |
| `ZTCL CDP CHROME` | No browser on the PATH. |
| `ZTCL CDP LAUNCH` | The browser program does not start. |
| `ZTCL CDP TIMEOUT` | No port after `launch`, no answer to a command, or no event in the time. |
| `ZTCL CDP ERROR` | The protocol gave an error for the command. |
| `ZTCL CDP EXCEPTION` | A JavaScript exception in `eval`. |
| `ZTCL CDP NAVIGATE` | `navigate` got an error text, such as a name that does not resolve. |
| `ZTCL CDP CLOSED` | The browser closed the connection. |
| `ZTCL CDP TOKEN` | The token is no browser and no page. |

## Tests

The examples of the reference run against a fake browser, so that they need no Chrome. `tests/cdp-smoke.tcl` runs the package with a real browser. The check `cdp` of `./dev check` runs it when a Chrome or Chromium is on the PATH, and skips it otherwise.
