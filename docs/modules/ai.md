# Module `ztcl::ai`

`ztcl::ai` sends messages to the Messages API of Claude and gives the text of the reply. `send` waits for the whole reply. `stream` calls a command with each piece of text as it comes, so an app can show the reply while the model writes it.

```tcl
package require ztcl::ai
puts [ztcl::ai send -key $key -system "Answer in one line." {{user "What is Tcl?"}}]
```

```tcl
proc show {kind args} {
    switch $kind {
        text  {puts -nonewline [lindex $args 0]; flush stdout}
        done  {puts ""; set ::end 1}
        error {puts stderr [lindex $args 1]; set ::end 1}
    }
}
ztcl::ai stream -key $key -command show {{user "Write a haiku about Tcl."}}
vwait ::end
```

The module needs `ztcl::json` in the build, and the capabilities `socket` and `channels` in the host. `stream` also needs the event loop. The network policy of the host must allow `api.anthropic.com`, and the https URL needs the module `ztcl::tls`.

`models` gives the ids of the models that the key can use, for a choice of `-model`:

```tcl
ztcl::ai models -key $key
```

## Messages

MESSAGES is a list of messages. A message is a list of two words: the role, `user` or `assistant`, and the text. The last message is the one that the model answers:

```tcl
ztcl::ai send -key $key {{user "Name a color."} {assistant "Blue."} {user "Another one."}}
```

## The key

The key goes only into the header `x-api-key` of the request. No error, result, or variable of the module has it, and the `errorInfo` of an error of the module has no trace of the calls inside it. Keep the key out of the script: read it from a file or from the host.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::ai)
[//]: # (end commands)

## Errors

| Error code | Cause |
|---|---|
| `AI USAGE` | a bad option, message, or key |
| `AI NET` | the connection failed, or it closed before the end of the reply |
| `AI HTTP STATUS TYPE MESSAGE` | the API gave an error, such as `AI HTTP 429 rate_limit_error {...}` |
| `AI PROTOCOL` | the reply is not a message, or an event is not JSON |
