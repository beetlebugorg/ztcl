# The command reference: ztcl::cdp. The format is in
# docs/dev/reference-format.md.

command ztcl::cdp {
    area ztcl
    since 1.0.0-beta.12
    capability exec
    flags {--allow package,channels,socket,event,clock,file,exec}
    setup {
        package require ztcl::cdp
        # A fake browser, so that the examples need no Chrome. It is a WebSocket server on the loopback address that answers
        # the commands of the protocol with fixed results. The browser token is made here, in place of `launch`, which starts
        # a real browser. A page that navigates gets the events Runtime.consoleAPICalled and Page.loadEventFired.
        proc reply {tok id result {session {}}} {
            set msg "\"id\":$id,\"result\":$result"
            if {$session ne ""} {append msg ",\"sessionId\":\"$session\""}
            ztcl::websocket send $tok "\{$msg\}"
        }
        proc event {tok method params session} {
            ztcl::websocket send $tok "\{\"method\":\"$method\",\"params\":$params,\"sessionId\":\"$session\"\}"
        }
        proc fake {tok type data} {
            if {$type ne "text"} return
            set id [ztcl::json get $data id]
            set method [ztcl::json get $data method]
            set session ""
            if {[ztcl::json exists $data sessionId]} {set session [ztcl::json get $data sessionId]}
            switch -- $method {
                Target.createTarget {reply $tok $id {{"targetId":"T1"}}}
                Target.attachToTarget {reply $tok $id {{"sessionId":"S1"}}}
                Page.enable - Runtime.enable - Input.dispatchKeyEvent - Input.dispatchMouseEvent - Emulation.setDeviceMetricsOverride {reply $tok $id {{}} $session}
                Page.navigate {
                    reply $tok $id {{"frameId":"F1"}} $session
                    event $tok Runtime.consoleAPICalled {{"type":"log"}} $session
                    event $tok Page.loadEventFired {{"timestamp":1.5}} $session
                }
                Runtime.evaluate {
                    set expr [ztcl::json get $data params expression]
                    if {[string match *nosuch* $expr]} {
                        reply $tok $id {{"result":{"type":"object"},"exceptionDetails":{"text":"Uncaught","exception":{"description":"ReferenceError: nosuch is not defined"}}}} $session
                    } else {
                        reply $tok $id "\{\"result\":\{\"type\":\"string\",\"value\":\"value of $expr\"\}\}" $session
                    }
                }
                Page.captureScreenshot {reply $tok $id "\{\"data\":\"[binary encode base64 \x89PNG\r\n]\"\}" $session}
                Browser.close {
                    reply $tok $id {{}}
                    after 10 [list ztcl::websocket close $tok]
                }
                Browser.getVersion {reply $tok $id {{"product":"Fake/1.0"}}}
                default {
                    ztcl::websocket send $tok "\{\"id\":$id,\"error\":\{\"code\":-32601,\"message\":\"'$method' wasn't found\"\}\}"
                }
            }
        }
        proc accept {tok} {ztcl::websocket onmessage $tok fake}
        set srv [ztcl::websocket server 0 accept]
        set port [lindex [fconfigure $srv -sockname] 2]
        set b ::ztcl::cdp::browser99
        array set $b {pid 0 watch {} profile /nonexistent next 0 timeout 2000}
        set ${b}(ws) [ztcl::websocket connect ws://127.0.0.1:$port/ -onmessage [list ::ztcl::cdp::Message $b]]
    }
    synopsis {ztcl::cdp SUBCOMMAND ?ARG ...?}
    summary {Drives a headless Chrome or Chromium with the Chrome DevTools Protocol.}
    description {
        A client of the Chrome DevTools Protocol on [ztcl::websocket](cmd:ztcl::websocket), for tests of web pages. `launch` starts the browser and connects to it. `page` makes a page, `navigate` loads a URL, `eval` runs JavaScript, `screenshot` writes a PNG, `wait` and `events` give the events of the page, `call` sends any command of the protocol, and `close` ends the browser.

        A browser is a token: the name of an array in the namespace `::ztcl::cdp`. A page is the token of its browser, a slash, and the session id of the page, so each page is a session on the one connection. The commands that take a TARGET take a browser or a page. The results and the params of the events are dicts, as `ztcl::json get` gives them, with `null` as an empty string.

        `launch` starts the program with `--headless=new --remote-debugging-port=0` and a new profile folder, reads the port from the file `DevToolsActivePort` of the profile, and connects. The package loads with `package require ztcl::cdp`. It needs the capabilities of `ztcl::websocket`, and `file` and `exec` for `launch`. The browser is a process outside the limits of the interpreter: `exec` gives a script the full power of the user. The package loads `ztcl::json` and `ztcl::websocket`.

        The examples of this page run against a fake browser, a WebSocket server of the setup that answers the commands of the protocol with fixed results, so that the checks need no Chrome. The variable `$b` is its token. The tests of the package with a real Chromium are in `tests/cdp-smoke.tcl`.
    }
    returns {The result of the subcommand.}
    page modules/cdp/
    see {ztcl::websocket ztcl::json exec}
    example {
        set p [ztcl::cdp page $b]
        ztcl::cdp navigate $p http://example.test/
        ztcl::cdp eval $p {document.title}
    } {value of document.title}
    error {ztcl::cdp} {wrong # args: should be "ztcl::cdp subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::cdp bogus} {unknown or ambiguous subcommand "bogus": must be call, close, eval, events, key, launch, mouse, navigate, page, screenshot, sleep, viewport, wait, or waitfor} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand launch {
        synopsis {ztcl::cdp launch ?-chrome PATH? ?-args LIST? ?-timeout MS?}
        summary {Starts a headless browser and connects to it.}
        description {
            Starts the browser with a new profile folder, waits until it writes the file `DevToolsActivePort`, and connects to the browser target. With no `-chrome`, the program is the first of `chromium`, `chromium-browser`, `google-chrome`, and `chrome` on the PATH. `-args` is a list of more flags for the browser, such as `--no-sandbox`. `-timeout` is the time in milliseconds for the start, 20000 by default, and the time of each later command.

            The errors: `ZTCL CDP OPTION` for a wrong option, `ZTCL CDP CHROME` when no browser is on the PATH, `ZTCL CDP LAUNCH` when the program does not start or ends with no port, with the first line that it wrote to its standard error (not on Windows), and `ZTCL CDP TIMEOUT` when the browser gives no port in the time. After a failure, no process and no profile folder stay.
        }
        returns {The token of the browser.}
        see {{ztcl::cdp close}}
        option -chrome {
            type {file name}
            value PATH
            summary {The browser program.}
            description {A name with no folder is searched on the PATH by `exec`. The default is the first browser that `auto_execok` finds.}
            example {
                catch {ztcl::cdp launch -chrome /nonexistent/chrome} m o
                dict get $o -errorcode
            } {ZTCL CDP LAUNCH}
            error {ztcl::cdp launch -chrome} {missing value for option "-chrome"} {ZTCL CDP OPTION}
        }
        option -args {
            type list
            value LIST
            default {}
            summary {More flags for the browser.}
            description {The flags come after the flags that `launch` sets. A flag such as `--no-sandbox` is needed to run as root in a container.}
            example {
                catch {ztcl::cdp launch -chrome /nonexistent/chrome -args --no-sandbox} m o
                dict get $o -errorcode
            } {ZTCL CDP LAUNCH}
            error {ztcl::cdp launch -args} {missing value for option "-args"} {ZTCL CDP OPTION}
        }
        option -timeout {
            type integer
            value MS
            default 60000
            summary {The time in milliseconds for the start, and for each later command.}
            description {The time of a command applies to `call`, and so to each command that uses it, and to `wait`, unless `wait` has its own `-timeout`.}
            example {
                catch {ztcl::cdp launch -chrome /nonexistent/chrome -timeout 100} m o
                dict get $o -errorcode
            } {ZTCL CDP LAUNCH}
            error {ztcl::cdp launch -timeout} {missing value for option "-timeout"} {ZTCL CDP OPTION}
        }
        example {
            catch {ztcl::cdp launch -chrome /nonexistent/chrome} m o
            dict get $o -errorcode
        } {ZTCL CDP LAUNCH}
        error {ztcl::cdp launch -bogus 1} {bad option "-bogus": must be -chrome, -args, or -timeout} {ZTCL CDP OPTION}
    }

    subcommand page {
        synopsis {ztcl::cdp page BROWSER ?URL?}
        summary {Makes a page and gives its token.}
        description {
            Makes a target with `Target.createTarget`, attaches to it with the flat session mode, and turns on the events of the domains `Page` and `Runtime`. The URL is `about:blank` by default. The result is the token of the page, which the other commands take as TARGET.
        }
        returns {The token of the page.}
        see {{ztcl::cdp navigate} {ztcl::cdp close}}
        argument BROWSER {
            type token
            summary {The token that `launch` gave.}
        }
        argument URL {
            type URL
            optional
            default about:blank
            summary {The first address of the page.}
        }
        example {
            set p [ztcl::cdp page $b]
            string match {*/S1} $p
        } 1
        error {ztcl::cdp page nosuch} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
    }

    subcommand call {
        synopsis {ztcl::cdp call TARGET METHOD ?PARAMS?}
        summary {Sends a command of the protocol and gives its result.}
        description {
            Sends the command METHOD, such as `Page.reload`, to the browser or to the page. PARAMS is JSON text of an object, `{}` by default. The call waits in the event loop for the answer with the same id. The result is a dict of the `result` of the answer, or an empty string when it has none.

            An error of the protocol is an error of Tcl with the code `ZTCL CDP ERROR`, and the message is the method and the text of the browser. A browser that does not answer in the time (`-timeout` of `launch`) gives `ZTCL CDP TIMEOUT`, and a connection that ended gives `ZTCL CDP CLOSED`.
        }
        returns {A dict of the result.}
        see {ztcl::json}
        argument TARGET {
            type token
            summary {A browser or a page.}
        }
        argument METHOD {
            type string
            summary {The name of the command, such as `Browser.getVersion`.}
        }
        argument PARAMS {
            type JSON
            optional
            default {{}}
            summary {The params of the command, as JSON text of an object.}
        }
        example {ztcl::cdp call $b Browser.getVersion} {product Fake/1.0}
        error {ztcl::cdp call $b No.such} {No.such: 'No.such' wasn't found} {ZTCL CDP ERROR}
        error {ztcl::cdp call nosuch Page.reload} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
    }

    subcommand navigate {
        synopsis {ztcl::cdp navigate PAGE URL}
        summary {Loads a URL in a page and waits for the load event.}
        description {
            Sends `Page.navigate` and waits for the event `Page.loadEventFired` of the page. The load events from before the call are taken out of the queue first. An error text of the navigation, such as a name that does not resolve, is an error with the code `ZTCL CDP NAVIGATE`. A page that does not load in the time gives `ZTCL CDP TIMEOUT`.
        }
        returns {An empty string.}
        see {{ztcl::cdp wait}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument URL {
            type URL
            summary {The address to load.}
            description {A `data:` URL works.}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp navigate $p http://example.test/
        } {}
        error {ztcl::cdp navigate nosuch http://example.test/} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
    }

    subcommand eval {
        synopsis {ztcl::cdp eval PAGE EXPRESSION}
        summary {Runs JavaScript in a page and gives the value.}
        description {
            Evaluates EXPRESSION with `Runtime.evaluate`, waits for a promise, and gives the value by value: a string, a number, a boolean, or the JSON of an object as Tcl dicts and lists. An expression with no value gives an empty string. An exception in the page is an error with the code `ZTCL CDP EXCEPTION`, and the message is the description of the exception.
        }
        returns {The value of the expression.}
        see {{ztcl::cdp call}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument EXPRESSION {
            type string
            summary {The JavaScript.}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp eval $p 1+1
        } {value of 1+1}
        error {
            set p [ztcl::cdp page $b]
            ztcl::cdp eval $p nosuch.x
        } {ReferenceError: nosuch is not defined} {ZTCL CDP EXCEPTION}
    }

    subcommand wait {
        synopsis {ztcl::cdp wait TARGET EVENT ?-timeout MS?}
        summary {Waits for an event and gives its params.}
        description {
            Takes the first event with the name EVENT from the queue of the target, or waits in the event loop until one comes. The result is the params of the event as a dict. The events of other names stay in the queue. The time is the `-timeout` of `launch` unless the call gives one. A timeout is an error with the code `ZTCL CDP TIMEOUT`.
        }
        returns {A dict of the params of the event.}
        see {{ztcl::cdp events}}
        argument TARGET {
            type token
            summary {A browser or a page.}
        }
        argument EVENT {
            type string
            summary {The name of the event, such as `Page.loadEventFired`.}
        }
        option -timeout {
            type integer
            value MS
            summary {The time in milliseconds to wait.}
            description {The time starts at the call. An event that is in the queue is given at once.}
            example {
                set p [ztcl::cdp page $b]
                catch {ztcl::cdp wait $p Page.frameNavigated -timeout 50} m o
                dict get $o -errorcode
            } {ZTCL CDP TIMEOUT}
            error {ztcl::cdp wait nosuch Page.loadEventFired -timeout 50} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp call $p Page.navigate {{"url":"http://example.test/"}}
            ztcl::cdp wait $p Page.loadEventFired
        } {timestamp 1.5}
        error {ztcl::cdp wait nosuch Page.loadEventFired} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
    }

    subcommand events {
        synopsis {ztcl::cdp events TARGET ?PATTERN?}
        summary {Takes the events of the queue whose names match a pattern.}
        description {
            Runs the event loop once for the events that came, then removes each event of the queue whose name matches PATTERN, a glob pattern with `*` as the default. The result is a list of pairs: the name and the params. The events that do not match stay in the queue.
        }
        returns {A list of pairs of the name and the params.}
        see {{ztcl::cdp wait}}
        argument TARGET {
            type token
            summary {A browser or a page.}
        }
        argument PATTERN {
            type string
            optional
            default *
            summary {A glob pattern for the names of the events.}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp navigate $p http://example.test/
            ztcl::cdp events $p Runtime.*
        } {{Runtime.consoleAPICalled {type log}}}
        error {ztcl::cdp events nosuch} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
    }

    subcommand screenshot {
        synopsis {ztcl::cdp screenshot PAGE FILE ?-clip RECT?}
        summary {Writes a PNG of a page to a file.}
        description {
            Sends `Page.captureScreenshot` with the format `png`, decodes the data, and writes the bytes to FILE. With `-clip`, the picture has only the rectangle RECT, a list of X, Y, WIDTH, and HEIGHT in CSS pixels of the page. The command needs the capability `file`.
        }
        returns {An empty string.}
        see {{ztcl::cdp call}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument FILE {
            type {file name}
            summary {The file to write.}
        }
        example {
            set p [ztcl::cdp page $b]
            close [file tempfile f]
            ztcl::cdp screenshot $p $f
            set n [file size $f]
            file delete $f
            set n
        } 6
        option -clip {
            type list
            value RECT
            summary {The part of the page to write.}
            description {A list of 4 numbers: X, Y, WIDTH, and HEIGHT in CSS pixels. Y counts from the top of the page, not of the window.}
            example {
                set p [ztcl::cdp page $b]
                close [file tempfile f]
                ztcl::cdp screenshot $p $f -clip {0 0 100 50}
                set n [file size $f]
                file delete $f
                set n
            } 6
            error {ztcl::cdp screenshot nosuch x.png -clip {0 0 1 1}} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        }
        error {ztcl::cdp screenshot nosuch x.png} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        error {ztcl::cdp screenshot nosuch x.png -bogus} {bad option "-bogus": must be -clip with a list of 4 numbers} {ZTCL CDP OPTION}
    }

    subcommand key {
        synopsis {ztcl::cdp key PAGE TYPE KEY ?-code CODE? ?-text TEXT? ?-modifiers N? ?-vk N?}
        summary {Sends one key event to a page.}
        description {
            Sends `Input.dispatchKeyEvent`. A key press is two calls: `keyDown` with the TEXT of the key, and `keyUp`. TYPE `rawKeyDown` sends a key with no text, such as Alt and a letter, and `char` sends a character only. The default of `-vk`, the virtual key code, is 13 for `Enter`, 9 for `Tab`, 27 for `Escape`, and the code of the upper case letter for a KEY of one character.
        }
        returns {An empty string.}
        see {{ztcl::cdp mouse} {ztcl::cdp call}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument TYPE {
            type choice
            values {keyDown keyUp rawKeyDown char}
            summary {The kind of event.}
        }
        argument KEY {
            type string
            summary {The `key` of the event: `Enter`, `Tab`, `a`.}
        }
        option -code {
            type string
            value CODE
            summary {The `code` of the event, such as `KeyI`.}
            description {The `code` field names the physical key, as `KeyI` for the key I. A page reads it as `event.code`.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp key $p keyDown i -code KeyI
            } {}
            error {ztcl::cdp key nosuch keyDown a -code} {missing value for option "-code"} {ZTCL CDP OPTION}
        }
        option -text {
            type string
            value TEXT
            summary {The text that the key types.}
            description {The text that the key types into a focused field. A `keyDown` with no text does not type.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp key $p keyDown a -text a
            } {}
            error {ztcl::cdp key nosuch keyDown a -text} {missing value for option "-text"} {ZTCL CDP OPTION}
        }
        option -modifiers {
            type integer
            value N
            default 0
            summary {The sum of 1 (Alt), 2 (Control), 4 (Meta), and 8 (Shift).}
            description {The sum of the flags: 1 is Alt, 2 is Control, 4 is Meta, and 8 is Shift.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp key $p rawKeyDown i -code KeyI -modifiers 1
            } {}
            error {ztcl::cdp key nosuch keyDown a -modifiers} {missing value for option "-modifiers"} {ZTCL CDP OPTION}
        }
        option -vk {
            type integer
            value N
            summary {The virtual key code.}
            description {The `windowsVirtualKeyCode` of the event. A key of one letter, `Enter`, `Tab`, and `Escape` have a default, so give `-vk` for other keys.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp key $p keyDown F5 -vk 116
            } {}
            error {ztcl::cdp key nosuch keyDown a -vk} {missing value for option "-vk"} {ZTCL CDP OPTION}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp key $p keyDown Enter
            ztcl::cdp key $p keyUp Enter
        } {}
        error {ztcl::cdp key nosuch keyDown a} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        error {ztcl::cdp key nosuch bogus a} {bad type "bogus": must be keyDown, keyUp, rawKeyDown, or char} {ZTCL CDP OPTION}
        error {ztcl::cdp key nosuch keyDown a -bogus 1} {bad option "-bogus": must be -code, -text, -modifiers, or -vk} {ZTCL CDP OPTION}
    }

    subcommand mouse {
        synopsis {ztcl::cdp mouse PAGE TYPE X Y ?-button NAME? ?-buttons N? ?-clickcount N?}
        summary {Sends one mouse event to a page.}
        description {
            Sends `Input.dispatchMouseEvent` at the point X, Y of the window, in CSS pixels. A click is `mousePressed` and `mouseReleased`. A drag is `mousePressed`, some `mouseMoved` with `-buttons 1`, and `mouseReleased`.
        }
        returns {An empty string.}
        see {{ztcl::cdp key} {ztcl::cdp call}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument TYPE {
            type choice
            values {mousePressed mouseReleased mouseMoved}
            summary {The kind of event.}
        }
        argument X {
            type number
            summary {The distance from the left edge of the window.}
        }
        argument Y {
            type number
            summary {The distance from the top edge of the window.}
        }
        option -button {
            type string
            value NAME
            default left
            summary {The button of the event.}
            description {The button that changes. The value `none` is for a move with no button down.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp mouse $p mousePressed 5 5 -button right
            } {}
            error {ztcl::cdp mouse nosuch mouseMoved 1 1 -button} {missing value for option "-button"} {ZTCL CDP OPTION}
        }
        option -buttons {
            type integer
            value N
            default 0
            summary {The mask of the buttons that are down: 1 is left.}
            description {The mask of the buttons that are down during the event. Give 1 for each move of a drag with the left button.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp mouse $p mouseMoved 5 5 -buttons 1
            } {}
            error {ztcl::cdp mouse nosuch mouseMoved 1 1 -buttons} {missing value for option "-buttons"} {ZTCL CDP OPTION}
        }
        option -clickcount {
            type integer
            value N
            default 1
            summary {The count of clicks.}
            description {The count of clicks in a row. A double click has 2 on its second press.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp mouse $p mousePressed 5 5 -clickcount 2
            } {}
            error {ztcl::cdp mouse nosuch mouseMoved 1 1 -clickcount} {missing value for option "-clickcount"} {ZTCL CDP OPTION}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp mouse $p mousePressed 10 20
            ztcl::cdp mouse $p mouseReleased 10 20
        } {}
        error {ztcl::cdp mouse nosuch mousePressed 1 1} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        error {ztcl::cdp mouse nosuch bogus 1 1} {bad type "bogus": must be mousePressed, mouseReleased, or mouseMoved} {ZTCL CDP OPTION}
        error {ztcl::cdp mouse nosuch mouseMoved 1 1 -bogus 1} {bad option "-bogus": must be -button, -buttons, or -clickcount} {ZTCL CDP OPTION}
    }

    subcommand viewport {
        synopsis {ztcl::cdp viewport PAGE WIDTH HEIGHT ?-mobile BOOL? ?-scale N?}
        summary {Sets the size of the window of a page.}
        description {
            Sends `Emulation.setDeviceMetricsOverride`. With `-mobile true`, the page gets the layout and the touch of a phone. `-scale` is the device pixel ratio.
        }
        returns {An empty string.}
        see {{ztcl::cdp call}}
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
        option -mobile {
            type boolean
            value BOOL
            default false
            summary {Emulate a phone.}
            description {A true value gives the page the layout and the touch events of a phone.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp viewport $p 390 800 -mobile true
            } {}
            error {ztcl::cdp viewport nosuch 1 1 -mobile} {missing value for option "-mobile"} {ZTCL CDP OPTION}
        }
        option -scale {
            type number
            value N
            default 1
            summary {The device pixel ratio.}
            description {The ratio of device pixels to CSS pixels. A screenshot has the size of the window times this ratio.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp viewport $p 400 300 -scale 2
            } {}
            error {ztcl::cdp viewport nosuch 1 1 -scale} {missing value for option "-scale"} {ZTCL CDP OPTION}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp viewport $p 390 800 -mobile true
        } {}
        error {ztcl::cdp viewport nosuch 1 1} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        error {ztcl::cdp viewport nosuch 1 1 -bogus 1} {bad option "-bogus": must be -mobile or -scale} {ZTCL CDP OPTION}
    }

    subcommand sleep {
        synopsis {ztcl::cdp sleep MS}
        summary {Waits in the event loop.}
        description {
            Waits MS milliseconds with `vwait`, so that the events of the browser come in during the wait. `after MS` does not do this.
        }
        returns {An empty string.}
        see {{ztcl::cdp waitfor}}
        argument MS {
            type integer
            summary {The time in milliseconds.}
        }
        example {ztcl::cdp sleep 10} {}
        error {ztcl::cdp sleep x} {bad argument "x": must be cancel, idle, info, or an integer} {TCL LOOKUP INDEX argument x}
    }

    subcommand waitfor {
        synopsis {ztcl::cdp waitfor PAGE EXPRESSION ?-timeout MS? ?-interval MS?}
        summary {Waits until a JavaScript expression is true in a page.}
        description {
            Runs `eval` with EXPRESSION each INTERVAL until the value is not empty, `0`, `false`, `null`, or `undefined`. A JavaScript exception counts as false, so an expression can use an element that the page has not made yet.
        }
        returns {1 when the expression became true, 0 after the timeout.}
        see {{ztcl::cdp eval} {ztcl::cdp sleep}}
        argument PAGE {
            type token
            summary {The page.}
        }
        argument EXPRESSION {
            type string
            summary {JavaScript.}
        }
        option -timeout {
            type integer
            value MS
            default 10000
            summary {The time in milliseconds to wait.}
            description {The time to wait in milliseconds. After it, `waitfor` gives 0.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp waitfor $p {document.readyState} -timeout 500
            } 1
            error {ztcl::cdp waitfor nosuch x -timeout} {missing value for option "-timeout"} {ZTCL CDP OPTION}
        }
        option -interval {
            type integer
            value MS
            default 50
            summary {The time in milliseconds between two tries.}
            description {The pause between two evaluations in milliseconds.}
            example {
                set p [ztcl::cdp page $b]
                ztcl::cdp waitfor $p {document.readyState} -interval 10
            } 1
            error {ztcl::cdp waitfor nosuch x -interval} {missing value for option "-interval"} {ZTCL CDP OPTION}
        }
        example {
            set p [ztcl::cdp page $b]
            ztcl::cdp waitfor $p {document.readyState} -timeout 500
        } 1
        error {ztcl::cdp waitfor nosuch x} {no browser or page "nosuch"} {ZTCL CDP TOKEN}
        error {ztcl::cdp waitfor nosuch x -bogus 1} {bad option "-bogus": must be -timeout or -interval} {ZTCL CDP OPTION}
    }

    subcommand close {
        synopsis {ztcl::cdp close BROWSER}
        summary {Closes the browser and frees its token.}
        description {
            Sends `Browser.close`, waits up to 5 seconds for the end of the connection, and ends the process if it is still there. It then deletes the profile folder, and repeats the delete for up to 2 seconds, because the browser can still write to the folder as it ends. The token is free after that.
        }
        returns {An empty string.}
        see {{ztcl::cdp launch}}
        argument BROWSER {
            type token
            summary {The token that `launch` gave.}
        }
        example {
            ztcl::cdp close $b
            info exists ${b}(ws)
        } 0
        error {ztcl::cdp close nosuch} {no browser "nosuch"} {ZTCL CDP TOKEN}
    }
}
