# The command reference: ztcl::browser. The format is in
# docs/dev/reference-format.md.

command ztcl::browser {
    area ztcl
    since 1.0.0-beta.12
    capability exec
    flags {--allow package,channels,socket,event,clock,file,exec}
    setup {
        package require ztcl::browser
        # A fake browser, so that the examples need no Chrome. It is a WebSocket server on the loopback address that answers
        # the commands of the protocol with fixed results. The setup puts one busy instance of the fake browser in the pool
        # and one page on it, page1, in place of `open`, which starts a real browser. The fake page has the title Home, the
        # URL http://example.test/, the text Saved, and a button Save. A navigation gives the console message saved.
        proc reply {tok id result {session {}}} {
            set msg "\"id\":$id,\"result\":$result"
            if {$session ne ""} {append msg ",\"sessionId\":\"$session\""}
            ztcl::websocket send $tok "\{$msg\}"
        }
        proc event {tok method params session} {
            ztcl::websocket send $tok "\{\"method\":\"$method\",\"params\":$params,\"sessionId\":\"$session\"\}"
        }
        proc value {tok id json session} {reply $tok $id "\{\"result\":\{\"type\":\"object\",\"value\":$json\}\}" $session}
        proc fake {tok type data} {
            if {$type ne "text"} return
            set id [ztcl::json get $data id]
            set method [ztcl::json get $data method]
            set session ""
            if {[ztcl::json exists $data sessionId]} {set session [ztcl::json get $data sessionId]}
            switch -- $method {
                Page.navigate {
                    reply $tok $id {{"frameId":"F1"}} $session
                    event $tok Runtime.consoleAPICalled {{"type":"log","args":[{"type":"string","value":"saved"}]}} $session
                    event $tok Page.loadEventFired {{"timestamp":1.5}} $session
                }
                Runtime.evaluate {
                    set expr [ztcl::json get $data params expression]
                    switch -glob -- $expr {
                        *scrollIntoView* {value $tok $id {{"x":40,"y":20,"text":"Save"}} $session}
                        *scrollX* {value $tok $id {{"x":10,"y":10,"w":60,"h":20}} $session}
                        {*!== null} {value $tok $id [expr {[string match {*"Save"*} $expr] ? "true" : "false"}] $session}
                        {*e.value||'') : null*} {value $tok $id {"Saved"} $session}
                        {*return e ?*} {value $tok $id [expr {[string match {*"Save"*} $expr] ? {"Save"} : "null"}] $session}
                        *innerText* {value $tok $id {"Saved"} $session}
                        document.title {value $tok $id {"Home"} $session}
                        location.href {value $tok $id {"http://example.test/"} $session}
                        *nosuch* {
                            reply $tok $id {{"result":{"type":"object"},"exceptionDetails":{"text":"Uncaught","exception":{"description":"ReferenceError: nosuch is not defined"}}}} $session
                        }
                        default {value $tok $id [ztcl::json encode -schema string "value of $expr"] $session}
                    }
                }
                Page.captureScreenshot {reply $tok $id "\{\"data\":\"[binary encode base64 \x89PNG\r\n]\"\}" $session}
                Browser.getVersion {reply $tok $id {{"product":"Fake/1.0"}}}
                Input.dispatchMouseEvent - Input.dispatchKeyEvent - Emulation.setDeviceMetricsOverride -
                Target.disposeBrowserContext {reply $tok $id {{}} $session}
                default {
                    ztcl::websocket send $tok "\{\"id\":$id,\"error\":\{\"code\":-32601,\"message\":\"'$method' wasn't found\"\}\}"
                }
            }
        }
        proc accept {tok} {ztcl::websocket onmessage $tok fake}
        set srv [ztcl::websocket server 0 accept]
        set port [lindex [fconfigure $srv -sockname] 2]
        set tok [ztcl::cdp::Adopt 0 /nonexistent $port / 2000]
        trace add variable $tok write [list ::ztcl::browser::OnWrite $tok]
        set ::ztcl::browser::inst(1) [dict create state busy tok $tok pid 0 uses 1 since 0]
        set ::ztcl::browser::page(page1) [dict create id 1 tok $tok target $tok/S1 ctx C1 console {} mark 0 loads 0]
        set p page1
        ztcl::browser configure -shotdir /nonexistent
    }
    synopsis {ztcl::browser SUBCOMMAND ?ARG ...?}
    summary {Drives pages of headless Chromium browsers from a pool, in the style of Expect.}
    description {
        Browser automation on [ztcl::cdp](cmd:ztcl::cdp), for tests of web pages. A pool keeps headless Chromium browsers started and ready. `open` gets a browser from the pool and gives a page, and `close` gives the browser back. The page commands go to a URL, click, type, press keys, wait for text, a title, a URL, an element, or a console message, run JavaScript, and make screenshots.

        A page is a token, such as `page1`. Each page is a new browser context, so no cookie and no storage goes from one page to the next. Each wait has a time limit, 5000 ms by default (`configure -timeout`). A failed wait is an error with the code `ZTCL BROWSER TIMEOUT` and the path of a screenshot, and its message has the URL, the start of the visible text near the target, and the path of the screenshot.

        A target is a CSS selector or visible text. When `document.querySelectorAll` accepts the target and a visible element matches it, the target is the first such element. Otherwise the target is the first visible element whose text contains the target and that has no such element inside it. The text of a field is its placeholder and its label, and the text of a button field is its value.

        `test`, `page`, `parallel`, `suite`, and `report` make a block language for tests: in the body of `page`, the page commands have no PAGE argument, `test` records a pass or a fail with one line of output, and `report` prints the counts and ends a script with exit code 1 when a test failed.

        `parallel` runs scripts in coroutines, so that several pages wait at the same time in one interp. The package loads with `package require ztcl::browser`. It needs the capabilities of `ztcl::websocket`, and `file` and `exec`. The browsers are processes outside the limits of the interpreter: `exec` gives a script the full power of the user.

        The examples of this page run against a fake browser, a WebSocket server of the setup that answers the commands of the protocol with fixed results, so that the checks need no Chrome. The variable `$p` is a page on it: its title is Home, its text is Saved, and it has a button Save. The tests with a real Chromium are in `tests/browser-smoke.tcl`.
    }
    returns {The result of the subcommand.}
    page modules/browser/
    see {ztcl::cdp ztcl::websocket exec}
    example {
        ztcl::browser click $p Save
        ztcl::browser expect $p text Saved
    } {Saved}
    error {ztcl::browser} {wrong # args: should be "ztcl::browser subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::browser bogus} {unknown or ambiguous subcommand "bogus": must be click, close, configure, console, eval, expect, goto, key, open, page, parallel, pool, report, shot, suite, test, text, type, viewport, or wait} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand configure {
        synopsis {ztcl::browser configure ?OPTION? ?VALUE OPTION VALUE ...?}
        summary {Gives or sets the options of the pool and of the waits.}
        description {
            With no argument, gives a dict of each option and its value. With one option, gives its value. With pairs, sets each option and gives an empty string. The pool uses a new value of `-poolsize`, `-poolmax`, `-maxreuse`, and `-idletimeout` at its next change. A new `-chromium` or `-args` applies to the browsers that start after it.
        }
        returns {A dict, a value, or an empty string.}
        see {{ztcl::browser pool}}
        option -poolsize {
            type integer
            value N
            default 1
            summary {The count of browsers that the pool keeps.}
            description {The pool starts this count of browsers on the first `open`, or at `pool start`. A browser that ends or that has had `-maxreuse` pages is replaced, so that the pool keeps this count.}
            example {ztcl::browser configure -poolsize 2; ztcl::browser configure -poolsize} 2
            error {ztcl::browser configure -poolsize 0} {expected a count of 1 or more for -poolsize but got "0"} {ZTCL BROWSER OPTION}
        }
        option -poolmax {
            type integer
            value N
            default 8
            summary {The most browsers that the pool has at one time.}
            description {When no browser is idle, `open` starts one more, up to this count. Above it, `open` waits for a `close`. The browsers above `-poolsize` stop when they are idle for `-idletimeout` ms.}
            example {ztcl::browser configure -poolmax 4; ztcl::browser configure -poolmax} 4
            error {ztcl::browser configure -poolmax 0} {expected a count of 1 or more for -poolmax but got "0"} {ZTCL BROWSER OPTION}
        }
        option -maxreuse {
            type integer
            value N
            default 50
            summary {The count of pages of one browser before the pool replaces it.}
            description {At the `close` of the page that reaches this count, the pool stops the browser and starts a new one.}
            example {ztcl::browser configure -maxreuse 10; ztcl::browser configure -maxreuse} 10
            error {ztcl::browser configure -maxreuse x} {expected a count of 1 or more for -maxreuse but got "x"} {ZTCL BROWSER OPTION}
        }
        option -idletimeout {
            type integer
            value MS
            default 30000
            summary {The time in milliseconds after which an idle browser above `-poolsize` stops.}
            description {The pool keeps `-poolsize` browsers with no time limit.}
            example {ztcl::browser configure -idletimeout 1000; ztcl::browser configure -idletimeout} 1000
            error {ztcl::browser configure -idletimeout -1} {expected a time in milliseconds but got "-1"} {ZTCL BROWSER OPTION}
        }
        option -chromium {
            type {file name}
            value PATH
            default {}
            summary {The browser program.}
            description {With no value, the program is the first of `chromium`, `chromium-browser`, `google-chrome`, and `chrome` on the PATH.}
            example {ztcl::browser configure -chromium /usr/bin/chromium; ztcl::browser configure -chromium} /usr/bin/chromium
            error {ztcl::browser configure -poolsize 2 -chromium} {missing value for option "-chromium"} {ZTCL BROWSER OPTION}
        }
        option -args {
            type list
            value LIST
            default {}
            summary {More flags for each browser.}
            description {The flags come after the flags of the pool: `--headless=new`, `--remote-debugging-port=0`, a new profile folder, `--no-first-run`, `--no-default-browser-check`, and `--disable-gpu`. A browser that runs as root in a container needs `--no-sandbox`.}
            example {ztcl::browser configure -args --no-sandbox; ztcl::browser configure -args} --no-sandbox
            error {ztcl::browser configure -args x -poolsize} {missing value for option "-poolsize"} {ZTCL BROWSER OPTION}
        }
        option -timeout {
            type integer
            value MS
            default 5000
            summary {The time limit in milliseconds of each wait with no `-timeout` of its own.}
            description {It applies to `goto`, `click`, `type`, `expect`, `text`, and `shot`.}
            example {ztcl::browser configure -timeout 2000; ztcl::browser configure -timeout} 2000
            error {ztcl::browser configure -timeout soon} {expected a time in milliseconds but got "soon"} {ZTCL BROWSER OPTION}
        }
        option -starttimeout {
            type integer
            value MS
            default 20000
            summary {The time limit in milliseconds of the start of a browser, and of the wait of `open` for a free browser.}
            description {A browser that gives no debug port in this time is stopped, and `open` gives the error `ZTCL BROWSER POOL`.}
            example {ztcl::browser configure -starttimeout 30000; ztcl::browser configure -starttimeout} 30000
            error {ztcl::browser configure -starttimeout x} {expected a time in milliseconds but got "x"} {ZTCL BROWSER OPTION}
        }
        option -shotdir {
            type {folder name}
            value DIR
            default {}
            summary {The folder of the screenshots of the failed waits.}
            description {With no value, the first failed wait makes a new temporary folder. The pool does not delete the folder. A screenshot that cannot be written gives an empty path in the error.}
            example {ztcl::browser configure -shotdir shots; ztcl::browser configure -shotdir} shots
            error {ztcl::browser configure -shotdir a -bogus 1} {bad option "-bogus" for configure: must be -poolsize, -poolmax, -maxreuse, -idletimeout, -chromium, -args, -timeout, -starttimeout, or -shotdir} {ZTCL BROWSER OPTION}
        }
        example {dict size [ztcl::browser configure]} 9
        error {ztcl::browser configure -bogus} {bad option "-bogus" for configure: must be -poolsize, -poolmax, -maxreuse, -idletimeout, -chromium, -args, -timeout, -starttimeout, or -shotdir} {ZTCL BROWSER OPTION}
        error {ztcl::browser configure -poolsize 4 -poolmax 2} {-poolmax 2 is less than -poolsize 4} {ZTCL BROWSER OPTION}
    }

    subcommand pool {
        synopsis {ztcl::browser pool start|stop|stats|list ?-size N?}
        summary {Starts, stops, and shows the pool of browsers.}
        description {
            The pool starts on the first `open` with no call of `pool`. These forms control it:

            - `pool start ?-size N?` sets `-poolsize` to N when it is given, starts browsers until the pool has `-poolsize` of them, and waits until each is ready. It gives the count of idle browsers. Use it to have the browsers ready before the first `open`.
            - `pool stop` closes each page, stops each browser, and deletes the profile folders. Call it at the end of a script, in a `finally` clause: a script that ends with no `exit` and no `pool stop` leaves the browsers running. A script that calls `exit` stops the pool first.
            - `pool stats` gives a dict: `size` (the browsers of the pool), `idle`, `busy`, `starting`, `starts` (the browsers started since the load of the package), `reuses` (the opens on a browser that had a page before), `failed` (the starts that failed), and `meanstartms` (the mean time of a start in milliseconds).
            - `pool list` gives a list with a dict for each browser: `id`, `state`, `pid`, and `uses`.

            Before `open` gives an idle browser, the pool sends `Browser.getVersion` to it. A browser that does not answer is stopped and replaced. When `open` uses the last idle browser and no browser is starting, the pool starts one more in the background, up to `-poolmax`, so that the next `open` does not wait.
        }
        returns {The count of idle browsers for start, a dict for stats, a list for list, or an empty string.}
        see {{ztcl::browser configure} {ztcl::browser open}}
        option -size {
            type integer
            value N
            summary {The count of browsers that the pool keeps, as `configure -poolsize`.}
            description {Only `pool start` has this option. A size above `-poolmax` sets `-poolmax` to the size.}
            example {
                catch {ztcl::browser pool start -size 0} m
                set m
            } {expected a count of 1 or more for -poolsize but got "0"}
            error {ztcl::browser pool start -size} {missing value for option "-size"} {ZTCL BROWSER OPTION}
        }
        example {dict get [ztcl::browser pool stats] busy} 1
        example {lmap d [ztcl::browser pool list] {dict get $d state}} busy
        error {ztcl::browser pool bogus} {bad subcommand "bogus": must be list, start, stats, or stop} {ZTCL BROWSER POOL}
        error {ztcl::browser pool stats -size 1} {bad option "-size" for pool stats: must be no option} {ZTCL BROWSER OPTION}
    }

    subcommand open {
        synopsis {ztcl::browser open ?URL? ?-size WIDTHxHEIGHT?}
        summary {Takes a browser from the pool and gives a new page on it.}
        description {
            Takes an idle browser of the pool, makes a new browser context and a page in it, and turns on the events of the domains `Page` and `Runtime`. With a URL, it goes to the URL as `goto` does. Each browser has one page at a time, so a test with K pages at once needs a pool of K browsers.

            With no idle browser, `open` starts one when the pool has fewer than `-poolmax`, and else waits for a `close`, up to `-starttimeout` ms. A browser that cannot start gives the error `ZTCL BROWSER POOL`, with the cause.
        }
        returns {The token of the page.}
        see {{ztcl::browser close} {ztcl::browser pool} {ztcl::browser parallel}}
        argument URL {
            type URL
            optional
            summary {The first address of the page.}
        }
        option -size {
            type string
            value WIDTHxHEIGHT
            default 1280x800
            summary {The size of the viewport in CSS pixels.}
            description {The same as `viewport` with a scale of 1.}
            example {
                catch {ztcl::browser open -size 0x0} m
                set m
            } {bad size "0x0": must be WIDTHxHEIGHT}
            error {ztcl::browser open -size big} {bad size "big": must be WIDTHxHEIGHT} {ZTCL BROWSER OPTION}
        }
        example {
            ztcl::browser configure -chromium /nonexistent/chromium
            catch {ztcl::browser open} m o
            dict get $o -errorcode
        } {ZTCL BROWSER POOL}
        error {ztcl::browser open http://example.test/ -bogus 1} {bad option "-bogus" for open: must be -size} {ZTCL BROWSER OPTION}
    }

    subcommand close {
        synopsis {ztcl::browser close PAGE}
        summary {Closes a page and gives its browser back to the pool.}
        description {
            Disposes of the browser context of the page, so that its cookies and its storage go away, and makes the browser idle. A browser that does not answer, or that has had `-maxreuse` pages, is stopped and replaced.
        }
        returns {An empty string.}
        see {{ztcl::browser open}}
        argument PAGE {
            type token
            summary {The token that `open` gave.}
        }
        example {
            ztcl::browser close $p
            dict get [ztcl::browser pool stats] idle
        } 1
        error {ztcl::browser close nosuch} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand goto {
        synopsis {ztcl::browser goto PAGE URL ?-timeout MS?}
        summary {Loads a URL in a page and waits for its load event.}
        description {
            Sends `Page.navigate` and waits for the event `Page.loadEventFired` of the page. An error text of the navigation, such as a name that does not resolve, gives `ZTCL BROWSER NAVIGATE`. The time limit covers the answer of the server to `Page.navigate` and the load event. A page that does not load in the time gives `ZTCL BROWSER TIMEOUT`, and the load stops.
        }
        returns {An empty string.}
        see {{ztcl::browser expect}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument URL {
            type URL
            summary {The address.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit in milliseconds, `configure -timeout` by default.}
            description {The time starts after the answer to `Page.navigate`.}
            example {ztcl::browser goto $p http://example.test/ -timeout 2000} {}
            error {ztcl::browser goto $p http://example.test/ -timeout x} {expected a time in milliseconds but got "x"} {ZTCL BROWSER OPTION}
        }
        example {
            ztcl::browser goto $p http://example.test/
            ztcl::browser expect $p console saved
        } saved
        error {ztcl::browser goto nosuch http://example.test/} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand click {
        synopsis {ztcl::browser click PAGE TARGET ?-timeout MS?}
        summary {Waits for a target and clicks its center with the mouse.}
        description {
            Waits until the target is visible, scrolls it to the center of the viewport, and sends `mouseMoved`, `mousePressed`, and `mouseReleased` at its center with `Input.dispatchMouseEvent`. The page gets real events, so an element on top of the target gets the click. A target that is not visible in the time gives `ZTCL BROWSER TIMEOUT`.
        }
        returns {An empty string.}
        see {{ztcl::browser type}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument TARGET {
            type target
            summary {A CSS selector or visible text.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit in milliseconds, `configure -timeout` by default.}
            description {The wait for the target.}
            example {ztcl::browser click $p Save -timeout 1000} {}
            error {ztcl::browser click $p Save -timeout} {missing value for option "-timeout"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser click $p Save} {}
        error {ztcl::browser click nosuch Save} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand type {
        synopsis {ztcl::browser type PAGE TARGET TEXT ?-timeout MS?}
        summary {Clicks a target and types text into it, one key at a time.}
        description {
            Clicks the target as `click` does, then sends a key down and a key up with `Input.dispatchKeyEvent` for each character of TEXT. A newline is the key Enter. The text goes after the text that the field has.
        }
        returns {An empty string.}
        see {{ztcl::browser key} {ztcl::browser click}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument TARGET {
            type target
            summary {A CSS selector or visible text, such as the placeholder of a field.}
        }
        argument TEXT {
            type string
            summary {The characters to type.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit in milliseconds, `configure -timeout` by default.}
            description {The wait for the target.}
            example {ztcl::browser type $p Save abc -timeout 1000} {}
            error {ztcl::browser type $p Save abc -timeout -5} {expected a time in milliseconds but got "-5"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser type $p Save "Ann\n"} {}
        error {ztcl::browser type nosuch Save abc} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand key {
        synopsis {ztcl::browser key PAGE NAME}
        summary {Presses one key, with modifiers.}
        description {
            NAME is one character or the name of a key: Enter, Tab, Escape, Backspace, Delete, Space, ArrowLeft, ArrowUp, ArrowRight, ArrowDown, Home, End, PageUp, or PageDown. Modifiers come before it, each with a `+`: Alt, Control, Meta, and Shift, as in `Control+a` or `Shift+Tab`. A key with Alt, Control, or Meta gives no text. The key goes to the element with the focus, with `Input.dispatchKeyEvent`.
        }
        returns {An empty string.}
        see {{ztcl::browser type}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument NAME {
            type string
            summary {The key, such as `Enter` or `Control+a`.}
        }
        example {ztcl::browser key $p Control+a} {}
        example {ztcl::browser key $p Enter} {}
        error {ztcl::browser key $p Hyper+a} {bad modifier "Hyper": must be Alt, Control, Meta, or Shift} {ZTCL BROWSER KEY}
        error {ztcl::browser key $p F99} {bad key "F99": must be one character or one of Enter, Tab, Escape, Backspace, Delete, Space, ArrowLeft, ArrowUp, ArrowRight, ArrowDown, Home, End, PageUp, or PageDown} {ZTCL BROWSER KEY}
    }

    subcommand expect {
        synopsis {ztcl::browser expect PAGE KIND ARG ?-glob|-regexp? ?-in TARGET? ?-timeout MS?}
        summary {Waits until the page matches a pattern or a target.}
        description {
            Checks the page every 50 ms until the check passes or the time ends. KIND is one of these:

            - `text`: the visible text of the body matches the pattern ARG. With `-in TARGET`, the text of the element of the target matches. The result is the text.
            - `title`: the title matches. The result is the title.
            - `url`: the URL matches. The result is the URL.
            - `console`: a console message after the last match of `expect console` matches. The result is the message, and the next `expect console` starts after it. An uncaught exception is a message too, and so is a violation of the Content-Security-Policy.
            - `visible`: the target ARG is visible.
            - `gone`: no element is visible for the target ARG.

            A pattern is a glob pattern by default, and matches any part of the value, as `*ARG*` does. With `-regexp`, it is a regular expression, and it also matches any part unless it has `^` or `$`. A failed wait gives `ZTCL BROWSER TIMEOUT` and the path of a screenshot as the fourth element of the error code. The message has the URL, the start of the text near the target (for `gone`, the text of the element), and the path of the screenshot.
        }
        returns {The matched value for text, title, url, and console, or an empty string.}
        see {{ztcl::browser text} {ztcl::browser console}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument KIND {
            type string
            values {text title url console visible gone}
            summary {What to wait for.}
        }
        argument ARG {
            type string
            summary {The pattern, or the target for visible and gone.}
        }
        option -glob {
            type flag
            summary {Matches ARG as a glob pattern, the default.}
            description {The pattern matches any part of the value.}
            example {ztcl::browser expect $p title Ho* -glob} Home
            error {ztcl::browser expect $p title Ho* -glob -timeout} {missing value for option "-timeout"} {ZTCL BROWSER OPTION}
        }
        option -regexp {
            type flag
            summary {Matches ARG as a regular expression.}
            description {The flag comes before `-timeout`.}
            example {ztcl::browser expect $p url {^http://[a-z.]+/$} -regexp} http://example.test/
            error {ztcl::browser expect $p title x -regexp -bogus 1} {bad option "-bogus" for expect title: must be -timeout} {ZTCL BROWSER OPTION}
        }
        option -in {
            type string
            value TARGET
            summary {Matches the text of one element, for the kind text.}
            description {TARGET is a CSS selector or visible text, as for `click`. The check passes when an element is visible for the target and its text, or the value of a field, matches the pattern. The option comes before `-timeout`.}
            example {ztcl::browser expect $p text Sav* -in #status} Saved
            error {ztcl::browser expect $p title Home -in #status} {-in works only with the kind text} {ZTCL BROWSER OPTION}
            error {ztcl::browser expect $p text Saved -in} {missing value for option "-in"} {ZTCL BROWSER OPTION}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit in milliseconds, `configure -timeout` by default.}
            description {The last check runs at the end of the time.}
            example {
                catch {ztcl::browser expect $p title Nope -timeout 100} m o
                lrange [dict get $o -errorcode] 0 2
            } {ZTCL BROWSER TIMEOUT}
            error {ztcl::browser expect $p title Home -timeout x} {expected a time in milliseconds but got "x"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser expect $p text Saved} Saved
        example {ztcl::browser expect $p visible Save} {}
        example {ztcl::browser expect $p gone Cancel} {}
        error {ztcl::browser expect $p bogus x} {bad kind "bogus": must be console, gone, text, title, url, or visible} {ZTCL BROWSER EXPECT}
        error {ztcl::browser expect nosuch text x} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand eval {
        synopsis {ztcl::browser eval PAGE EXPRESSION}
        summary {Runs JavaScript in the page and gives its value.}
        description {
            Runs the expression with `Runtime.evaluate`, waits for a promise, and gives the value, as `ztcl::cdp eval` does. An object is a dict and an array is a list. An exception in the page gives `ZTCL BROWSER EXCEPTION`.
        }
        returns {The value of the expression.}
        see {{ztcl::cdp eval}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument EXPRESSION {
            type JavaScript
            summary {The expression.}
        }
        example {ztcl::browser eval $p document.title} Home
        error {ztcl::browser eval $p nosuch.x} {ReferenceError: nosuch is not defined} {ZTCL BROWSER EXCEPTION}
    }

    subcommand text {
        synopsis {ztcl::browser text PAGE ?TARGET? ?-timeout MS?}
        summary {Gives the visible text of the page or of a target.}
        description {
            With no target, gives the `innerText` of the body. With a target, waits until it is visible and gives its text, or the value of a field.
        }
        returns {The text.}
        see {{ztcl::browser expect}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument TARGET {
            type target
            optional
            summary {A CSS selector or visible text.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit in milliseconds, `configure -timeout` by default.}
            description {The wait for the target.}
            example {ztcl::browser text $p Save -timeout 1000} Save
            error {ztcl::browser text $p Save -timeout x} {expected a time in milliseconds but got "x"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser text $p} Saved
        example {ztcl::browser text $p button} Save
        error {ztcl::browser text nosuch} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand shot {
        synopsis {ztcl::browser shot PAGE FILE ?TARGET? ?-timeout MS?}
        summary {Writes a PNG screenshot of the viewport or of a target.}
        description {
            With no target, writes the viewport. With a target, waits until it is visible and writes only its box.
        }
        returns {An empty string.}
        see {{ztcl::browser viewport}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument FILE {
            type {file name}
            summary {The PNG file.}
        }
        argument TARGET {
            type target
            optional
            summary {A CSS selector or visible text.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit in milliseconds, `configure -timeout` by default.}
            description {The wait for the target.}
            example {
                set f [file tempfile path]
                close $f
                ztcl::browser shot $p $path Save -timeout 1000
                set n [file size $path]
                file delete $path
                expr {$n > 0}
            } 1
            error {ztcl::browser shot $p x.png Save -timeout x} {expected a time in milliseconds but got "x"} {ZTCL BROWSER OPTION}
        }
        example {
            set f [file tempfile path]
            close $f
            ztcl::browser shot $p $path
            set n [file size $path]
            file delete $path
            expr {$n > 0}
        } 1
        error {ztcl::browser shot nosuch x.png} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand viewport {
        synopsis {ztcl::browser viewport PAGE WIDTH HEIGHT ?SCALE?}
        summary {Sets the size of the viewport of a page.}
        description {
            Sends `Emulation.setDeviceMetricsOverride` with the width and the height in CSS pixels and the scale of the device, 1 by default. A screenshot has WIDTH times SCALE pixels in each row.
        }
        returns {An empty string.}
        see {{ztcl::browser shot}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument WIDTH {
            type integer
            summary {The width in CSS pixels.}
        }
        argument HEIGHT {
            type integer
            summary {The height in CSS pixels.}
        }
        argument SCALE {
            type number
            optional
            default 1
            summary {The count of device pixels in one CSS pixel.}
        }
        example {ztcl::browser viewport $p 400 300 2} {}
        error {ztcl::browser viewport $p 0 300} {expected a size in pixels but got "0"} {ZTCL BROWSER OPTION}
        error {ztcl::browser viewport $p 400 300 0} {expected a scale above 0 but got "0"} {ZTCL BROWSER OPTION}
    }

    subcommand console {
        synopsis {ztcl::browser console PAGE ?PATTERN?}
        summary {Gives the console messages of a page.}
        description {
            Gives each console message since the `open` of the page whose text matches the glob pattern PATTERN, `*` by default, as a list of pairs of the type and the text. The type is the type of the console call, such as `log` or `error`, `exception` for an uncaught exception, or `csp` for a violation of the Content-Security-Policy of the page. The text of a console call is its arguments, with a space between each two.

            The text of a `csp` message is `DIRECTIVE blocked WHAT at URL:LINE`. DIRECTIVE is the directive of the policy, such as `script-src-elem`. WHAT is the blocked URL, or a word such as `inline` or `eval`. With a policy that only reports, the word is `reported` and not `blocked`. The part `at URL:LINE` is absent when the browser gives no place. `expect console` does not change this list.
        }
        returns {A list of pairs of a type and a text.}
        see {{ztcl::browser expect}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument PATTERN {
            type pattern
            optional
            default *
            summary {A glob pattern for the text.}
        }
        example {
            ztcl::browser goto $p http://example.test/
            ztcl::browser console $p sav*
        } {{log saved}}
        error {ztcl::browser console nosuch} {no page "nosuch"} {ZTCL BROWSER PAGE}
    }

    subcommand wait {
        synopsis {ztcl::browser wait MS}
        summary {Waits in the event loop for a time.}
        description {
            Waits for MS milliseconds. In a script of `parallel`, the other scripts run during the wait.
        }
        returns {An empty string.}
        see {{ztcl::browser parallel}}
        argument MS {
            type integer
            summary {The time in milliseconds.}
        }
        example {ztcl::browser wait 10} {}
        error {ztcl::browser wait soon} {expected a time in milliseconds but got "soon"} {ZTCL BROWSER OPTION}
    }

    subcommand parallel {
        synopsis {ztcl::browser parallel ?-max N? SCRIPT ?SCRIPT ...?}
        summary {Runs scripts at the same time, each in a coroutine, and gives their results.}
        description {
            Runs each script as the body of a procedure with no arguments in the global namespace, each in its own coroutine. A wait of the package in a script lets the other scripts run, so K scripts that each open a page and wait take about the time of one when the pool has K browsers. The command waits in the event loop until each script ends.

            At most N scripts run at one time. The other scripts are in a queue, in order, and the next one starts when a script ends. N is `-poolmax` by default. It is never more than `-poolmax` less the pages that are open at the call, so a script that has one page open at a time does not wait for a browser. When the open pages hold the whole pool at the call, one script runs, and its `open` waits at most `-starttimeout` for a `close`. A smaller N uses less memory, because each page has its own browser.

            The result is the list of the results of the scripts, in order. When a script fails, the command waits for the other scripts, and then gives the error of the first script in order that failed.

            With one script whose commands are each `test`, the command runs the tests at the same time, each in its own coroutine. It prints the line of each test in the order of the script, adds the records in that order, and gives the list of 1 for each test that passed and 0 for each test that failed. Each test gets a copy of the variables of the script.
        }
        returns {The list of the results.}
        see {{ztcl::browser open} {ztcl::browser wait} coroutine}
        argument SCRIPT {
            type script
            repeats
            summary {A script.}
        }
        option -max {
            value N
            type integer
            default {the value of -poolmax}
            summary {The most scripts that run at one time.}
            example {ztcl::browser parallel -max 1 {ztcl::browser wait 50; expr 1} {expr 2}} {1 2}
            error {ztcl::browser parallel -max 0 {expr 1}} {expected a count of 1 or more for -max but got "0"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser parallel {ztcl::browser wait 50; expr 1} {expr 2}} {1 2}
        example {
            ztcl::browser parallel {
                test first {wait 50; error late}
                test second {error early}
            }
        } {0 0} -output "FAIL first: late\nFAIL second: early\n"
        error {ztcl::browser parallel {expr 1} {error boom}} {boom} {NONE}
    }

    subcommand test {
        synopsis {ztcl::browser test NAME ?-timeout MS? BODY}
        summary {Runs a block of a test, records its result, and prints one line.}
        description {
            Runs BODY, catches its error, and adds a record to the results that `report` counts. The record has the name, the status `pass` or `fail`, the time in ms, the message of the error, the path of a screenshot, and the console lines of the page. A screenshot and console lines come from the `page` block that failed. The command prints `ok NAME (N ms)` for a pass, and `FAIL NAME: MESSAGE` for a fail, with the other lines of the message, the screenshot, and the last 10 console lines below it, each with an indent of four spaces.

            BODY runs in a new frame with a link to each variable of the caller, so it reads and sets the variables of the caller. A variable that BODY makes is local to BODY. The commands of BODY resolve first in the namespace `::ztcl::browser::dsl`, which has `test`, `page`, `parallel`, `suite`, `report`, `configure`, `pool`, and `wait`, and the page commands of `page`, and then in the global namespace. So `eval` in BODY is the page command: use `::eval` for the Tcl command.

            In the script of a `parallel` with only tests, `test` adds the test to a list, and `parallel` runs the tests of the list at the same time.
        }
        returns {1 when the test passed, 0 when it failed.}
        see {{ztcl::browser page} {ztcl::browser report} {ztcl::browser suite} {ztcl::browser parallel}}
        argument NAME {
            type string
            summary {The name of the test in its line and its record.}
        }
        argument BODY {
            type script
            summary {The script of the test.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time limit of the test in milliseconds.}
            description {Each wait of the test ends at this time at the latest. A test that fails after this time, or that ends after it, fails with the message `over the time limit of MS ms`. With no `-timeout`, the test has no time limit of its own.}
            example {ztcl::browser test late -timeout 10 {ztcl::browser wait 50; error late}} 0 -output "FAIL late: over the time limit of 10 ms: late\n"
            error {ztcl::browser test late -timeout soon {}} {expected a time in milliseconds but got "soon"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser test login {error "no user alice"}} 0 -output "FAIL login: no user alice\n"
        example {ztcl::browser test "no page" {click Save}} 0 -output "FAIL no page: click: no page: use click in the body of page\n"
        error {ztcl::browser test login} {wrong # args: should be "ztcl::browser test name ?-timeout ms? body"} {TCL WRONGARGS}
        error {ztcl::browser test login -bogus 1 {}} {bad option "-bogus" for test: must be -timeout} {ZTCL BROWSER OPTION}
    }

    subcommand page {
        synopsis {ztcl::browser page URL ?-size WIDTHxHEIGHT? BODY}
        summary {Opens a page, runs a block with the page commands bound to it, and closes the page.}
        description {
            Opens a page at URL as `open` does, and runs BODY. In BODY, the commands `goto`, `click`, `type`, `key`, `expect`, `eval`, `text`, `shot`, `viewport`, and `console` have no PAGE argument: they go to the page of the innermost `page` block of the coroutine. A page command outside a `page` block is an error with the code `ZTCL BROWSER PAGE`. The command closes the page at the end of BODY, also after an error.

            In the body of `test`, `page`, or `suite`, BODY runs in the frame of the caller. In other code, BODY runs in a new frame with a link to each variable of the caller, as the body of `test` does.

            When BODY fails in a test, the command puts a screenshot and the console lines of the page in the record of the test before it closes the page. A failed wait has a screenshot already, and the record gets its path.
        }
        returns {The result of BODY.}
        see {{ztcl::browser open} {ztcl::browser test}}
        argument URL {
            type URL
            summary {The first address of the page.}
        }
        argument BODY {
            type script
            summary {The script of the page.}
        }
        option -size {
            type string
            value WIDTHxHEIGHT
            default 1280x800
            summary {The size of the viewport in CSS pixels.}
            description {The same as `-size` of `open`.}
            example {
                catch {ztcl::browser page http://example.test/ -size 0x0 {}} m
                set m
            } {bad size "0x0": must be WIDTHxHEIGHT}
            error {ztcl::browser page http://example.test/ -size big {}} {bad size "big": must be WIDTHxHEIGHT} {ZTCL BROWSER OPTION}
        }
        example {
            catch {ztcl::browser page http://example.test/ -size 640x} m o
            dict get $o -errorcode
        } {ZTCL BROWSER OPTION}
        error {ztcl::browser page http://example.test/} {wrong # args: should be "ztcl::browser page url ?-size WIDTHxHEIGHT? body"} {TCL WRONGARGS}
        error {ztcl::browser page http://example.test/ -bogus 1 {}} {bad option "-bogus" for page: must be -size} {ZTCL BROWSER OPTION}
    }

    subcommand report {
        synopsis {ztcl::browser report ?-json FILE? ?-exit BOOLEAN?}
        summary {Prints the counts of the tests, and ends the script with exit code 1 when a test failed.}
        description {
            Counts the records of the tests since the start of the interp, or since the start of the last `suite`, and prints `N pass, M fail`. With `-exit` true, the command calls `exit` with the code 1 when a test failed, and 0 when no test failed. The trace on `exit` stops the pool first.
        }
        returns {A dict with the keys pass and fail, when the command does not exit.}
        see {{ztcl::browser test} {ztcl::browser suite}}
        option -json {
            type {file name}
            value FILE
            summary {A file for the results as JSON.}
            description {The command writes an object with the keys `pass`, `fail`, and `tests`. Each element of `tests` is an object with the keys `name`, `status`, `ms`, `message`, `screenshot`, and `console`, a list of pairs of the type and the text.}
            example {
                ztcl::browser test login {error "no user"}
                set f [file tempfile path]
                close $f
                ztcl::browser report -json $path -exit 0
                set f [open $path]
                set json [read $f]
                close $f
                file delete $path
                ztcl::json get $json tests 0 message
            } {no user} -output "FAIL login: no user\n0 pass, 1 fail\n"
            noerrors {A file that cannot be opened is an error of open.}
        }
        option -exit {
            type boolean
            value BOOLEAN
            default {true when a script file runs}
            summary {Whether the command calls exit.}
            description {The default is true when `info script` is not empty, so a test file that ends with `report` gives exit code 1 on a fail.}
            example {
                ztcl::browser suite -exit 0 {
                    test sum {if {1 + 1 != 3} {error "1 + 1 is 2"}}
                }
            } {pass 0 fail 1} -output "FAIL sum: 1 + 1 is 2\n0 pass, 1 fail\n"
            error {ztcl::browser report -exit maybe} {expected a boolean for -exit but got "maybe"} {ZTCL BROWSER OPTION}
        }
        example {ztcl::browser report -exit 0} {pass 0 fail 0} -output "0 pass, 0 fail\n"
        error {ztcl::browser report -bogus 1} {bad option "-bogus" for report: must be -json, or -exit} {ZTCL BROWSER OPTION}
    }

    subcommand suite {
        synopsis {ztcl::browser suite ?-json FILE? ?-exit BOOLEAN? BODY}
        summary {Runs a block of tests and ends with report.}
        description {
            Clears the records of the tests, runs BODY, and calls `report` with the options. BODY runs as the body of `test` does, so `test`, `page`, and `parallel` in it need no prefix. An error of BODY outside a test is a failed record with the name `suite`. In a script file, the end of `suite` is the end of the script: `report` calls `exit`.
        }
        returns {A dict with the keys pass and fail, when the command does not exit.}
        see {{ztcl::browser test} {ztcl::browser report}}
        argument BODY {
            type script
            summary {The tests.}
        }
        option -json {
            type {file name}
            value FILE
            summary {A file for the results as JSON, as `report -json` writes it.}
            description {The file has the records of the tests of BODY.}
            example {
                set f [file tempfile path]
                close $f
                ztcl::browser suite -json $path -exit 0 {test two {error two}}
                set f [open $path]
                set json [read $f]
                close $f
                file delete $path
                ztcl::json get $json fail
            } 1 -output "FAIL two: two\n0 pass, 1 fail\n"
            noerrors {A file that cannot be opened is an error of open.}
        }
        option -exit {
            type boolean
            value BOOLEAN
            default {true when a script file runs}
            summary {Whether `report` calls exit at the end.}
            description {With `-exit` false, the command gives the counts, and the caller stops the pool.}
            example {ztcl::browser suite -exit 0 {error "no server"}} {pass 0 fail 1} -output "FAIL suite: no server\n0 pass, 1 fail\n"
            error {ztcl::browser suite -exit maybe {}} {expected a boolean for -exit but got "maybe"} {ZTCL BROWSER OPTION}
        }
        example {
            ztcl::browser suite -exit 0 {
                test one {error "one failed"}
                test two {error "two failed"}
            }
        } {pass 0 fail 2} -output "FAIL one: one failed\nFAIL two: two failed\n0 pass, 2 fail\n"
        error {ztcl::browser suite} {wrong # args: should be "ztcl::browser suite ?-json file? ?-exit boolean? body"} {TCL WRONGARGS}
    }
}
