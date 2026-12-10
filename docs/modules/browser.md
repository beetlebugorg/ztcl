# Module `ztcl::browser`

`ztcl::browser` drives web pages in the style of Expect. A script opens a page, clicks, types, and waits for text, a title, a URL, an element, or a console message. A pool keeps headless Chromium browsers started and ready, so that an `open` does not wait for a browser start. The package is Tcl code on [`ztcl::cdp`](cdp.md).

```tcl
package require ztcl::browser
try {
    set p [ztcl::browser open http://127.0.0.1:8080/]
    ztcl::browser type $p "Your name" Ann
    ztcl::browser click $p Save
    ztcl::browser expect $p text "Saved"
    ztcl::browser close $p
} finally {
    ztcl::browser pool stop
}
```

The package needs the capabilities of `ztcl::cdp`: `package`, `socket`, `channels`, `event`, `clock`, `file`, and `exec`. The `ztcl` program turns them on with `--allow file,channels,socket,package,clock,event,exec`.

> [!WARNING]
> Each browser is a process that `exec` starts. It is outside the root folder and outside each limit of the interpreter, and it has the power of the user. Do not give `exec` to a script that you do not trust.

## Test blocks

`test`, `page`, `parallel`, `suite`, and `report` make a block language for tests. A test is a list of steps, and no page token goes from command to command:

```tcl
package require ztcl::browser
namespace import ztcl::browser

browser suite -json results.json {
    test "login works" {
        page http://127.0.0.1:8000/login {
            type #user alice
            click "Sign in"
            expect text "Welcome"
            shot login.png
        }
    }
    parallel {
        test "home" {page http://127.0.0.1:8000/ {expect title Home}}
        test "help" {page http://127.0.0.1:8000/help {expect text "Contents"}}
    }
}
```

`namespace import ztcl::browser` makes the command `browser`. The script prints one line for each test, and the counts at the end:

```
ok login works (812 ms)
ok home (604 ms)
FAIL help: expect text "Contents": no match in 5000 ms
    url: http://127.0.0.1:8000/help
    near: No such page
    screenshot: /tmp/ztcl-cdp_Xa81/fail-12.png
2 pass, 1 fail
```

- `page URL ?-size WxH? BODY` opens a page from the pool, runs BODY, and closes the page at the end, also after an error. In BODY, `goto`, `click`, `type`, `key`, `expect`, `eval`, `text`, `shot`, `viewport`, and `console` have no page argument. They go to the page of the block.
- `test NAME ?-timeout MS? BODY` runs BODY and catches its error. It prints `ok NAME (N ms)` or `FAIL NAME: MESSAGE`. The record of a failed test has a screenshot of its page and the console lines of the page. With `-timeout`, each wait of the test ends at the time limit at the latest, and a test over the limit fails.
- `parallel {test ...; test ...}` runs the tests at the same time on the pool. The lines and the results are in the order of the script.
- `suite ?-json FILE? BODY` clears the results, runs BODY, and calls `report`.
- `report ?-json FILE? ?-exit BOOLEAN?` prints `N pass, M fail`. With `-json`, it writes the results to FILE for CI. In a script file, it calls `exit` with the code 1 when a test failed, and 0 when no test failed. The trace on `exit` stops the pool.

The bodies run in the namespace `::ztcl::browser::dsl`. A command that is not in that namespace runs from the global namespace. So `eval` in a body is the page command: use `::eval` for the Tcl command. A body reads and sets the variables of its caller, and a variable that a test makes is local to the test. A test of `parallel` gets a copy of the variables. A helper proc that uses the page commands goes in the namespace `::ztcl::browser::dsl`:

```tcl
namespace eval ::ztcl::browser::dsl {
    proc login {user} {
        type #user $user
        click "Sign in"
    }
}
```

`tools/docs/site-shell.tcl` tests the shell of the site with test blocks.

## Synopsis

```tcl
ztcl::browser configure ?OPTION? ?VALUE OPTION VALUE ...?
ztcl::browser pool start ?-size N?
ztcl::browser pool stop
ztcl::browser pool stats
ztcl::browser pool list
ztcl::browser open ?URL? ?-size WIDTHxHEIGHT?
ztcl::browser close PAGE
ztcl::browser goto PAGE URL ?-timeout MS?
ztcl::browser click PAGE TARGET ?-timeout MS?
ztcl::browser type PAGE TARGET TEXT ?-timeout MS?
ztcl::browser key PAGE NAME
ztcl::browser expect PAGE KIND ARG ?-glob|-regexp? ?-in TARGET? ?-timeout MS?
ztcl::browser eval PAGE EXPRESSION
ztcl::browser text PAGE ?TARGET? ?-timeout MS?
ztcl::browser shot PAGE FILE ?TARGET? ?-timeout MS?
ztcl::browser viewport PAGE WIDTH HEIGHT ?SCALE?
ztcl::browser console PAGE ?PATTERN?
ztcl::browser wait MS
ztcl::browser parallel SCRIPT ?SCRIPT ...?
ztcl::browser test NAME ?-timeout MS? BODY
ztcl::browser page URL ?-size WIDTHxHEIGHT? BODY
ztcl::browser suite ?-json FILE? ?-exit BOOLEAN? BODY
ztcl::browser report ?-json FILE? ?-exit BOOLEAN?
```

The [reference](../reference/ztcl-browser.tcl) has each subcommand and each option.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::browser)

| Command | Description |
|---|---|
| [`ztcl::browser configure ?OPTION? ?VALUE OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-browser/configure/) | Gives or sets the options of the pool and of the waits. |
| [`ztcl::browser pool start\|stop\|stats\|list ?-size N?`](https://beetlebug.org/ztcl/reference/ztcl-browser/pool/) | Starts, stops, and shows the pool of browsers. |
| [`ztcl::browser open ?URL? ?-size WIDTHxHEIGHT?`](https://beetlebug.org/ztcl/reference/ztcl-browser/open/) | Takes a browser from the pool and gives a new page on it. |
| [`ztcl::browser close PAGE`](https://beetlebug.org/ztcl/reference/ztcl-browser/close/) | Closes a page and gives its browser back to the pool. |
| [`ztcl::browser goto PAGE URL ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-browser/goto/) | Loads a URL in a page and waits for its load event. |
| [`ztcl::browser click PAGE TARGET ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-browser/click/) | Waits for a target and clicks its center with the mouse. |
| [`ztcl::browser type PAGE TARGET TEXT ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-browser/type/) | Clicks a target and types text into it, one key at a time. |
| [`ztcl::browser key PAGE NAME`](https://beetlebug.org/ztcl/reference/ztcl-browser/key/) | Presses one key, with modifiers. |
| [`ztcl::browser expect PAGE KIND ARG ?-glob\|-regexp? ?-in TARGET? ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-browser/expect/) | Waits until the page matches a pattern or a target. |
| [`ztcl::browser eval PAGE EXPRESSION`](https://beetlebug.org/ztcl/reference/ztcl-browser/eval/) | Runs JavaScript in the page and gives its value. |
| [`ztcl::browser text PAGE ?TARGET? ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-browser/text/) | Gives the visible text of the page or of a target. |
| [`ztcl::browser shot PAGE FILE ?TARGET? ?-timeout MS?`](https://beetlebug.org/ztcl/reference/ztcl-browser/shot/) | Writes a PNG screenshot of the viewport or of a target. |
| [`ztcl::browser viewport PAGE WIDTH HEIGHT ?SCALE?`](https://beetlebug.org/ztcl/reference/ztcl-browser/viewport/) | Sets the size of the viewport of a page. |
| [`ztcl::browser console PAGE ?PATTERN?`](https://beetlebug.org/ztcl/reference/ztcl-browser/console/) | Gives the console messages of a page. |
| [`ztcl::browser wait MS`](https://beetlebug.org/ztcl/reference/ztcl-browser/wait/) | Waits in the event loop for a time. |
| [`ztcl::browser parallel SCRIPT ?SCRIPT ...?`](https://beetlebug.org/ztcl/reference/ztcl-browser/parallel/) | Runs scripts at the same time, each in a coroutine, and gives their results. |
| [`ztcl::browser test NAME ?-timeout MS? BODY`](https://beetlebug.org/ztcl/reference/ztcl-browser/test/) | Runs a block of a test, records its result, and prints one line. |
| [`ztcl::browser page URL ?-size WIDTHxHEIGHT? BODY`](https://beetlebug.org/ztcl/reference/ztcl-browser/page/) | Opens a page, runs a block with the page commands bound to it, and closes the page. |
| [`ztcl::browser report ?-json FILE? ?-exit BOOLEAN?`](https://beetlebug.org/ztcl/reference/ztcl-browser/report/) | Prints the counts of the tests, and ends the script with exit code 1 when a test failed. |
| [`ztcl::browser suite ?-json FILE? ?-exit BOOLEAN? BODY`](https://beetlebug.org/ztcl/reference/ztcl-browser/suite/) | Runs a block of tests and ends with report. |

[//]: # (end commands)

## The pool

Each page comes from the pool. The pool is a set of headless Chromium browsers. Each browser has its own profile folder, its own debug port, and one connection. No command of the package starts a browser outside the pool.

- The pool starts on the first `open` with `-poolsize` browsers, 1 by default. `pool start` starts them before the first `open` and waits until they are ready.
- `open` removes an idle browser from the idle list and makes a new browser context and a page in it. No cookie and no storage goes from one page to the next.
- When `open` uses the last idle browser and no browser is starting, the pool starts one more in the background, up to `-poolmax`. With no idle browser, `open` starts one or waits for a `close`.
- `close` disposes of the browser context and makes the browser idle again.
- The pool sends `Browser.getVersion` to a browser before `open` gives it. A browser that does not answer is stopped and replaced.
- A browser that has had `-maxreuse` pages is stopped and replaced at the `close` of its last page.
- A browser above `-poolsize` that is idle for `-idletimeout` ms stops.
- `pool stop` closes each page and stops each browser.

```tcl
ztcl::browser configure -poolsize 3 -maxreuse 100 -idletimeout 10000
ztcl::browser pool start
puts [ztcl::browser pool stats]
# size 3 idle 3 busy 0 starting 0 starts 3 reuses 0 failed 0 meanstartms 410
```

`pool stats` gives the counts of the browsers, the count of starts and of reuses, and the mean time of a start. `pool list` gives the id, the state, the process id, and the count of pages of each browser.

A script that ends with no `exit` leaves the browsers running. Put `pool stop` in a `finally` clause. A script that calls `exit` stops the pool first.

## Options

| Option | Default | Description |
|---|---|---|
| `-poolsize N` | 1 | The count of browsers that the pool keeps. |
| `-poolmax N` | 8 | The most browsers at one time. |
| `-maxreuse N` | 50 | The count of pages of one browser before the pool replaces it. |
| `-idletimeout MS` | 30000 | The idle time after which a browser above `-poolsize` stops. |
| `-chromium PATH` | the first of `chromium`, `chromium-browser`, `google-chrome`, and `chrome` on the PATH | The browser program. |
| `-args LIST` | empty | More flags for each browser, such as `--no-sandbox` for root in a container. |
| `-timeout MS` | 5000 | The time limit of each wait with no `-timeout` of its own. |
| `-starttimeout MS` | 20000 | The time limit of a browser start, and of the wait of `open` for a free browser. |
| `-shotdir DIR` | a new temporary folder | The folder of the screenshots of the failed waits. |

## Targets

`click`, `type`, `text`, `shot`, `expect visible`, `expect gone`, and `expect text -in` take a target. A target is a CSS selector or visible text, by one rule:

1. When `document.querySelectorAll` accepts the target and a visible element matches it, the target is the first such element.
2. Otherwise the target is the first visible element, in the order of the document, whose text contains the target and that has no such element inside it.

Each run of white space counts as one space. The text of a field is its placeholder and its label, and the text of a button field is its value. So `#name`, `button.primary`, `Save`, and `Your name` are all targets. A target that is also a CSS selector, such as `button`, is a selector.

## Input

`click` waits for the target, scrolls it to the center of the viewport, and sends a mouse move, a press, and a release at its center with `Input.dispatchMouseEvent`. The page gets real events, so the element on top at that point gets the click.

`type` clicks the target and sends a key down and a key up for each character with `Input.dispatchKeyEvent`. `key` sends one key, such as `Enter`, `Tab`, `Escape`, `ArrowDown`, or `a`, with modifiers before it: `Control+a`, `Shift+Tab`.

## Waits

`expect` checks the page every 50 ms until the check passes or the time ends:

| Kind | Passes when | Result |
|---|---|---|
| `text PATTERN` | the visible text of the body matches | the text |
| `text PATTERN -in TARGET` | the text of the element of the target matches | the text |
| `title PATTERN` | the title matches | the title |
| `url PATTERN` | the URL matches | the URL |
| `console PATTERN` | a console message after the last match matches | the message |
| `visible TARGET` | the target is visible | empty |
| `gone TARGET` | no element is visible for the target | empty |

A pattern is a glob pattern by default and matches any part of the value. With `-regexp`, it is a regular expression. `expect console` starts after the message of its last match, as Expect does with its buffer. An uncaught exception of the page is a console message with the type `exception`.

A failed wait is an error with the code `ZTCL BROWSER TIMEOUT SHOT`, where SHOT is the path of a screenshot of the page. The message has the URL, the start of the visible text near the target, and the path:

```
expect text "Welcome": no match in 5000 ms
url: http://127.0.0.1:8080/login
near: Sign in Name Password Wrong password
screenshot: /tmp/ztcl-cdp_Xa81/fail-12.png
```

## Pages at the same time

Each wait yields to the event loop. Outside a coroutine, a wait is a `vwait`. In a coroutine, a wait yields, and an answer or an event of the browser resumes the coroutine. `parallel` runs each of its scripts in a coroutine and gives the list of their results. With a pool of K browsers, K scripts that each open a page take about the time of one.

```tcl
proc check {path} {
    set p [ztcl::browser open http://127.0.0.1:8080$path]
    set t [ztcl::browser expect $p title *]
    ztcl::browser close $p
    return $t
}
ztcl::browser pool start -size 3
puts [ztcl::browser parallel {check /a} {check /b} {check /c}]
```

Each script runs as the body of a procedure, so its variables are its own.

## Errors

| Error code | Cause |
|---|---|
| `ZTCL BROWSER OPTION` | A wrong option, an option with no value, or a wrong value. |
| `ZTCL BROWSER POOL` | No browser can start, or no browser is free in `-starttimeout` ms. |
| `ZTCL BROWSER PAGE` | The token is no open page. |
| `ZTCL BROWSER TIMEOUT SHOT` | A wait did not pass in its time. SHOT is the screenshot. |
| `ZTCL BROWSER NAVIGATE` | `goto` got an error text, such as a name that does not resolve. |
| `ZTCL BROWSER EXCEPTION` | A JavaScript exception in `eval`. |
| `ZTCL BROWSER KEY` | A wrong key name or modifier. |
| `ZTCL BROWSER EXPECT` | A wrong kind of `expect`. |
| `ZTCL BROWSER PATTERN` | A regular expression that does not compile. |
| `ZTCL CDP ...` | An error of the protocol or of the connection, from `ztcl::cdp`. |

## Tests

The examples of the reference run against a fake browser, so that they need no Chrome. `tests/browser-smoke.tcl` serves its own pages on the loopback address and runs the package with a pool of three real browsers: the page commands, a failed `expect`, reuse and isolation over six opens, the replacement of a killed browser, three pages at the same time, and the stop of an idle extra browser. The check `browser` of `./dev check` runs it when a Chrome or Chromium is on the PATH, and skips it otherwise. `tests/browser-dsl.tcl` tests the test blocks in the same way: a pass, a fail with its screenshot and console lines, the close of a page after an error, `parallel` in the order of the script, the time limit of a test, the JSON file, and the exit code of `suite`. The check `browser-dsl` runs it.
