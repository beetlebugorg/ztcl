# Module `ztcl::agent`

`ztcl::agent` runs an LLM agent loop in an isolated thread that has only the data and the tools that the host gives it. [Sandboxed agents](../agents.md) is the guide, with a recorded run.

```tcl
package require ztcl::agent
proc draft_reply {text} {save_draft $text; return "draft saved"}
ztcl::agent doc draft_reply "Save a draft reply. It does not send it." text string
set r [ztcl::agent run -endpoint https://api.example.com/v1/messages \
    -header [list x-api-key $key anthropic-version 2023-06-01] -model $model \
    -prompt "Sort this email." -data [list email $text] -tools {draft_reply} \
    -result {category {enum spam work personal} summary string}]
dict get $r result
```

The module needs `ztcl::json` in the build: in a build without it, `package require ztcl::agent` gives an error. It needs the capability `thread` in the host. The host posts to the endpoint, so it also needs `socket` and `channels`, and its network policy must allow the endpoint. An `https` endpoint needs the module `ztcl::tls`.

## The thread

The thread starts with `thread::create -caps {}`: it has no file, socket, program, clock, or thread command, so it has no `thread::send` to the host.

## The result schema

A result schema is a list of keys and types. A type is one of:

- `string`, `int`, `number`, `bool`;
- `{enum WORD ...}`: one of the words;
- `{list TYPE}`: a list of values of TYPE;
- `{dict SCHEMA}`: a dict with the keys of SCHEMA.

A dict has exactly the keys of its schema. The model gives its result with the tool `result`, whose input schema is `ztcl::agent schema SCHEMA`. A host tool or a thread tool cannot have the name `result`.

## The log

Each entry is a dict with `kind`:

- `model`: `turn`, `status`, `input_tokens`, `output_tokens`.
- `tool`: `where` (`host` or `thread`), `name`, `args` (the words of the call), `ok` (1 or 0), `result`, and `errorcode`. A call of a name that the thread has no command for has `ok 0`, the result `invalid command name "NAME"`, and the code `TCL LOOKUP COMMAND`. The model gets each error as the result of its call, with the error code and `errorInfo`.
- `result`: `ok`, and `error` when the result does not match the schema.

## The protocol

With `-api messages`, the requests have `messages` with `tool_use` and `tool_result` blocks and `tools` with `input_schema`, and the token counts are `usage.input_tokens` and `usage.output_tokens`. With `-api openai`, they have `messages` with `tool_calls` and `tool` messages and `tools` of type `function`, and the counts are `usage.prompt_tokens` and `usage.completion_tokens`. The loop ends when the model calls the tool `result`. A reply with no tool call gets one more user message that asks for the result tool, and a second such reply is the error `ZTCL AGENT MODEL`.

## Commands

[//]: # (commands ztcl::agent)

| Command | Description |
|---|---|
| [`ztcl::agent run ?-option value ...?`](https://beetlebug.org/ztcl/reference/ztcl-agent/run/) | Runs the loop of the model and gives a dict of the result, the log, and the counts. |
| [`ztcl::agent doc NAME TEXT ?ARG TYPE ...?`](https://beetlebug.org/ztcl/reference/ztcl-agent/doc/) | Sets the text of a tool and the types of its arguments. |
| [`ztcl::agent describe NAME`](https://beetlebug.org/ztcl/reference/ztcl-agent/describe/) | Gives the spec of a command as a tool. |
| [`ztcl::agent check SCHEMA VALUE`](https://beetlebug.org/ztcl/reference/ztcl-agent/check/) | Gives a value when it matches a result schema. |
| [`ztcl::agent schema SCHEMA`](https://beetlebug.org/ztcl/reference/ztcl-agent/schema/) | Gives the JSON schema of a result schema. |
| [`ztcl::agent post URL HEADERS BODY`](https://beetlebug.org/ztcl/reference/ztcl-agent/post/) | Sends one HTTP/1.1 POST of a JSON body. |

[//]: # (end commands)

## Errors

| `errorCode` | When |
|---|---|
| `ZTCL AGENT USAGE` | A bad option, no `-endpoint`, a tool named `result`, or a name of `-tools` with no command. |
| `ZTCL AGENT ENDPOINT` | A bad URL, or `https` with no `ztcl::tls`. |
| `ZTCL AGENT HTTP` | The endpoint gave no HTTP status line. |
| `ZTCL AGENT HEADER` | A header has a line end. |
| `ZTCL AGENT MODEL` | A status other than 200, a reply with no content, or no result. |
| `ZTCL AGENT LIMIT turns`, `calls`, `tokens` | A limit of the options. |
| `ZTCL AGENT LIMIT thread` | The thread ended: its compute limit, its memory limit, or a crash of its child process. |
| `ZTCL AGENT RESULT` | The result does not match the schema. |
| `ZTCL AGENT PROTOCOL` | The thread gave an action outside the protocol. |
| `ZTCL AGENT SCHEMA` | A bad type in `-result`. |
