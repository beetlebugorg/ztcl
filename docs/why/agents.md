# Why ztcl: tools for agents

A coding agent gets search, edit, and debug tools with short output, and a place to run its code with limits.

## Who has this problem

You work with a coding agent, or you write one. The agent reads long files and long logs, and each line costs tokens. It also runs code that nobody has read. It needs tools that print little, a debugger that it can call, and limits for each run.

## What people use today

- The tools of the shell: `grep`, `sed`, and `cat`.
- Language servers.
- An MCP server for each tool.

## What ztcl gives

| Claim | Proof |
|---|---|
| `ztcl code` has search, outline, edit, and run commands with short output. | [`ztcl::code`](../modules/code.md), and the example below |
| `ztcl debug --mcp` serves the debugger as MCP tools. | The session `mcp-session.jsonl` in [`debug-examples.tcl`](../../tests/debug-examples.tcl) |
| `ztcl::agent` runs an agent in an isolated thread. | [`tests/thread/agent.tcl`](../../tests/thread/agent.tcl) |
| Code of an agent runs with the limits and the capabilities that you set. | [Run code that you do not trust](untrusted-code.md) |

## Example

The outline of a file has one line for each definition, with its line numbers:

<!-- run: --allow file,channels -->
```tcl
package require ztcl::code
set f [open price.tcl w]
puts $f {# The price of an order.
proc price {count each} {
    expr {$count * $each}
}

proc total {orders} {
    set sum 0
    foreach {count each} $orders { incr sum [price $count $each] }
    return $sum
}}
close $f
puts [ztcl::code outline price.tcl]
```

```text
price.tcl 10 lines
2-4 proc price {count each}
6-10 proc total {orders}
```

## The limits of this claim

- `ztcl code` can start programs. Use it only on your own files.
- `ztcl::agent` needs a model, and a remote model needs access to the network.
- The outline comes from regular expressions, so a definition in an unusual form can be missing.

## Next

- [Use case: agents](../usecases/agents.md)
- [Sandboxed agents](../agents.md)
- [The debugger as an MCP server](../debug/mcp.md)
- [`ztcl::code`](../modules/code.md)
