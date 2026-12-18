# The command reference: ztcl::ai. The format is in
# docs/dev/reference-format.md.

command ztcl::ai {
    area ztcl
    since 1.0.0-beta.2
    capability socket
    flags {--allow thread,socket,channels,event}
    setup {
        package require ztcl::ai
        # A fake Messages API on 127.0.0.1, on a port of the system, in a
        # thread: each request gets the next reply of ::replies, and
        # ::requests keeps the bodies.
        set srv [thread::create {
            proc serve {c a p} {
                fconfigure $c -translation binary
                set len 0
                while {[gets $c line] >= 0 && [set line [string trim $line]] ne ""} {
                    regexp -nocase {^content-length: *(\d+)} $line -> len
                }
                lappend ::requests [read $c $len]
                lassign [lindex $::replies 0] status type body
                set ::replies [lrange $::replies 1 end]
                catch {puts -nonewline $c "HTTP/1.1 $status OK\r\nContent-Type: $type\r\nContent-Length: [string length $body]\r\nConnection: close\r\n\r\n$body"}
                catch {close $c}
            }
            set ::replies {}
            set ::requests {}
            set ::port [lindex [fconfigure [socket -server serve -myaddr 127.0.0.1 0] -sockname] 2]
            thread::wait
        }]
        set url http://127.0.0.1:[thread::send $srv {set ::port}]/v1/messages
        # Sets the replies of the fake API, and gives the bodies of the requests.
        proc replies {args} { thread::send $::srv [list set ::replies $args] }
        proc requests {} { thread::send $::srv {set ::requests} }
        # A reply of the Messages API with TEXT.
        proc message {text} { list 200 application/json "{\"content\":\[{\"type\":\"text\",\"text\":\"$text\"}\]}" }
    }
    synopsis {ztcl::ai SUBCOMMAND ?ARG ...?}
    summary {Sends messages to the Messages API of Claude and gives the text of the reply, at once or as it comes, and lists the models.}
    description {
        A client of the Messages API of Claude. `send` posts the messages and gives the text of the reply. `stream` asks for the reply as server-sent events and calls a command with each piece of text. Each subcommand is also a command of the namespace, such as `ztcl::ai::send`.

        Load the module with `package require ztcl::ai`. It needs `ztcl::json` in the build, and the capabilities `socket` and `channels` in the host; `stream` also needs the event loop. The network policy of the host must allow the host of the URL, and an `https` URL needs the module `ztcl::tls`.

        MESSAGES is a list of messages, and a message is a list of a role, `user` or `assistant`, and its text. The key goes only into the header `x-api-key` of the request: no error, result, or variable of the module has it, and the `errorInfo` of an error of the module has no trace of the calls inside it.

        An error of the module has a code that starts with `AI`: `AI USAGE`; `AI NET`, for an error of the connection; `AI HTTP STATUS TYPE MESSAGE`, for an error of the API, with the type and the message of its reply; and `AI PROTOCOL`, for a reply that is not a message.

        The examples of this page run with `--allow thread,socket,channels,event`. The setup starts a fake Messages API on 127.0.0.1 in a thread, which gives the replies that `replies` sets, and makes the procs `message`, which writes a reply with one text, and `requests`.
    }
    returns {The result of the subcommand.}
    page modules/ai/
    see {ztcl::json ztcl::tls ztcl::agent}
    example {
        replies [message "Hello."]
        ztcl::ai send -key K -url $url {{user Hi}}
    } Hello.
    error {ztcl::ai bogus} {unknown or ambiguous subcommand "bogus": must be cancel, models, send, or stream} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand send {
        synopsis {ztcl::ai send -key KEY ?-option value ...? MESSAGES}
        summary {Sends MESSAGES and gives the text of the reply.}
        description {
            Posts one request to the URL and waits for the reply. The result is the text of each block of type `text` of the reply, joined. A status other than 200 is the error `AI HTTP STATUS TYPE MESSAGE`.
        }
        returns {The text of the reply.}
        see {{ztcl::ai stream}}
        example {
            replies [message "Hello."]
            ztcl::ai::send -key K -url $url {{user Hi}}
            lindex [requests] end
        } {{"model":"claude-opus-5-5","max_tokens":1024,"messages":[{"role":"user","content":"Hi"}]}}
        error {
            replies {429 application/json {{"type":"error","error":{"type":"rate_limit_error","message":"Slow down."}}}}
            ztcl::ai::send -key K -url $url {{user Hi}}
        } {Slow down.} {AI HTTP 429 rate_limit_error {Slow down.}}
        error {ztcl::ai::send {{user Hi}}} {ztcl::ai::send needs -key} {AI USAGE}
        error {ztcl::ai::send -key K -bogus 1 {{user Hi}}} {bad option "-bogus": must be -key, -max, -model, -system, -url} {AI USAGE}
        error {ztcl::ai::send -key K {{robot Hi}}} {bad message "robot Hi": must be {user TEXT} or {assistant TEXT}} {AI USAGE}
        option -key {
            value KEY
            type string
            summary {Gives the API key.}
            description {The header `x-api-key` of the request. It is needed, and it has no control character.}
            example {
                replies [message ok]
                ztcl::ai::send -key K1 -url $url {{user Hi}}
            } ok
            error {ztcl::ai::send -key "a\nb" {{user Hi}}} {the key has a control character} {AI USAGE}
        }
        option -model {
            value NAME
            type string
            summary {Gives the model.}
            description {The field `model` of the request. The default is `claude-opus-5-5`.}
            example {
                replies [message ok]
                ztcl::ai::send -key K -url $url -model m1 {{user Hi}}
                string match {*"model":"m1"*} [lindex [requests] end]
            } 1
            error {ztcl::ai::send -key K -model "" {{user Hi}}} {bad model ""} {AI USAGE}
        }
        option -system {
            value TEXT
            type string
            summary {Gives the system text.}
            description {The field `system` of the request. An empty TEXT sends no field.}
            example {
                replies [message ok]
                ztcl::ai::send -key K -url $url -system "Be brief." {{user Hi}}
                string match {*"system":"Be brief."*} [lindex [requests] end]
            } 1
            noerrors {Each text is valid.}
        }
        option -max {
            value N
            type integer
            summary {Gives the most tokens of the reply.}
            description {The field `max_tokens` of the request. The default is 1024.}
            example {
                replies [message ok]
                ztcl::ai::send -key K -url $url -max 50 {{user Hi}}
                string match {*"max_tokens":50*} [lindex [requests] end]
            } 1
            error {ztcl::ai::send -key K -max 0 {{user Hi}}} {expected a positive integer for -max but got "0"} {AI USAGE}
        }
        option -url {
            value URL
            type URL
            summary {Gives the URL of the API.}
            description {An `http://` or `https://` URL. The default is `https://api.anthropic.com/v1/messages`.}
            example {
                replies [message ok]
                ztcl::ai::send -key K -url $url {{user Hi}}
            } ok
            error {ztcl::ai::send -key K -url ftp://x {{user Hi}}} {bad url "ftp://x"} {AI USAGE}
        }
    }

    subcommand stream {
        synopsis {ztcl::ai stream -key KEY -command CMD ?-option value ...? MESSAGES}
        summary {Sends MESSAGES and calls CMD with each piece of the text of the reply as it comes.}
        description {
            Posts the request with the field `stream` and reads the reply as server-sent events from `fileevent`, so it needs the event loop. CMD gets the words `text PIECE` for each piece of text, then `done TEXT` with all of the text, or `error ERRORCODE MESSAGE`. It runs at the global level. The options are the options of `send` and `-command`.
        }
        returns {The id of the stream, for `cancel`.}
        see {{ztcl::ai send} {ztcl::ai cancel} fileevent}
        example {
            replies [list 200 text/event-stream "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}\n\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"]
            set ::got {}
            proc got {args} { lappend ::got $args; if {[lindex $args 0] ne "text"} { set ::end 1 } }
            ztcl::ai::stream -key K -url $url -command got {{user Hi}}
            vwait ::end
            set ::got
        } {{text Hi} {done Hi}}
        error {ztcl::ai::stream -key K {{user Hi}}} {ztcl::ai::stream needs -command} {AI USAGE}
        option -command {
            value CMD
            type command
            summary {Gives the command that gets the text.}
            description {A command prefix. It is needed.}
            example {
                replies [list 200 text/event-stream "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"]
                set ::got {}
                ztcl::ai::stream -key K -url $url -command {lappend ::got} {{user Hi}}
                vwait ::got
                set ::got
            } {done {}}
            error {ztcl::ai::stream -key K {{user Hi}}} {ztcl::ai::stream needs -command} {AI USAGE}
        }
    }

    subcommand models {
        synopsis {ztcl::ai models -key KEY ?-url URL?}
        summary {Gives the ids of the models that KEY can use.}
        description {
            Gets the list of models of the API, each page in turn, with the URL `models` in the folder of URL. The options are `-key` and `-url` of `send`.
        }
        returns {A list of model ids, in the order of the API.}
        see {{ztcl::ai send}}
        example {
            replies {200 application/json {{"data":[{"id":"m-a"},{"id":"m-b"}],"has_more":false}}}
            ztcl::ai::models -key K -url $url
        } {m-a m-b}
        error {ztcl::ai::models} {ztcl::ai::models needs -key} {AI USAGE}
        error {ztcl::ai::models -key K -bogus 1} {bad option "-bogus": must be -key, -url} {AI USAGE}
        option -key {
            value KEY
            type string
            summary {Gives the API key.}
            description {The header `x-api-key` of each request. It is needed.}
            example {
                replies {200 application/json {{"data":[{"id":"m-a"}]}}}
                ztcl::ai::models -key K -url $url
            } m-a
            error {ztcl::ai::models -key "a\nb"} {the key has a control character} {AI USAGE}
        }
        option -url {
            value URL
            type URL
            summary {Gives the URL of the messages of the API.}
            description {The request goes to `models` in the folder of URL. The default is `https://api.anthropic.com/v1/messages`, so the models come from `https://api.anthropic.com/v1/models`.}
            example {
                replies {200 application/json {{"data":[{"id":"m-a"}]}}}
                ztcl::ai::models -key K -url $url
            } m-a
            error {ztcl::ai::models -key K -url ftp://x} {bad url "ftp://x"} {AI USAGE}
        }
    }

    subcommand cancel {
        synopsis {ztcl::ai cancel ID}
        summary {Ends a stream with no more calls of its command.}
        description {Closes the connection of stream ID.}
        returns {An empty string.}
        see {{ztcl::ai stream}}
        example {
            replies [message ok]
            ztcl::ai::cancel [ztcl::ai::stream -key K -url $url -command list {{user Hi}}]
        } {}
        error {ztcl::ai::cancel ai0} {no stream "ai0"} {AI USAGE}
    }
}
