# Why ztcl: tools for agents

A coding agent gets tools with short output, a debugger that it can call, and a place to run its code with limits.

## Who has this problem

You use a coding agent, or you build one. Each line that a tool prints costs tokens, and a long log hides the line that matters. The agent also writes code and runs it, and you did not read that code.

## What people use today

- The tools of the shell, such as `grep`, `sed`, and `cat`.
- Language servers.
- An MCP server for each tool.

## What ztcl gives

| Claim | Proof |
|---|---|
| `ztcl code` has search, read, edit, and run in one program, and `run` shortens a long output. | [`tests/stdlib/code.test`](../../tests/stdlib/code.test), the example below, and [`ztcl::code`](../modules/code.md#the-output-of-run) |
| `ztcl debug --mcp` serves the debugger as tools of the Model Context Protocol. | [`tests/debug-examples.tcl`](../../tests/debug-examples.tcl): `mcp: run gives the error` and `mcp: eval in the last run` |
| `ztcl::agent` runs an agent loop in an isolated thread with no capability. The tools of the loop are Tcl commands that the host gives it. | [`tests/thread/agent.tcl`](../../tests/thread/agent.tcl), against a fake model server |
| The code of an agent can run with a compute limit, a memory limit, and only the capabilities that you give it. | [Run code that you do not trust](untrusted-code.md) |

[roost](https://github.com/beetlebugorg/roost) is a harness for coding agents on ztcl. Its docs tell what it does.

## Example

`shop.tcl` is a file of the project:

<!-- file: shop.tcl -->
```tcl
# The prices of the shop.
namespace eval shop {
    variable rate 0.2
}

proc shop::tax {net} {
    variable rate
    return [expr {$net * $rate}]
}

proc shop::total {net} {
    return [expr {$net + [tax $net]}]
}
```

The script gets the outline of the file, reads one proc, and changes one line:

<!-- run: --allow file,channels -->
```tcl
package require ztcl::code
puts [ztcl::code outline shop.tcl]
puts [ztcl::code show shop.tcl shop::total]
puts [ztcl::code replace shop.tcl {variable rate 0.2} {variable rate 0.25}]
```

```text
shop.tcl 13 lines
2-4 namespace eval shop
6-9 proc shop::tax {net}
11-13 proc shop::total {net}
11	proc shop::total {net} {
12	    return [expr {$net + [tax $net]}]
13	}
shop.tcl:3 +1 -1
```

## The limits of this claim

- `ztcl code` has `exec`, so a script has the full power of the user. It is not a sandbox. Use it only on your own tree.
- `ztcl debug --mcp` runs the scripts of its client, so treat the client as trusted.
- `ztcl::agent` needs a model service. The host needs the capability `socket` and a network policy that allows the service.

## Next

- [Agents](../usecases/agents.md): the tools, the harness, and an agent loop.
- [Sandboxed agents](../agents.md): a run with a prompt injection.
- [MCP tools](../debug/mcp.md)
- [`ztcl::code`](../modules/code.md)
- [`ztcl::agent`](../modules/agent.md)
