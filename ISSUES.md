# Issues

An issue is a request, and the owner approves each request before the work starts. An issue from a person whom the owner vouches for needs no approval: see [Trusted people](#trusted-people).

This page is for a person or an AI agent who opens a GitHub issue of ztcl or ztk to report a bug, give an idea, or ask a question. The same page is in both repositories.

## Before you write

- Search the issues first. If your topic is there, add to it, or link it from yours.
- Give each issue one topic. Two bugs are two issues.
- Pick the form: **Bug**, **Idea**, or **Question**. Each form asks for the facts below.
- Do not report a security problem in an issue. Report it in private, as [SECURITY.md](SECURITY.md) says.

## How to write

- Follow [WRITING.md](WRITING.md): short sentences, one fact each.
- Give facts that a reader can check: a version, a command, an output. Leave out how you feel about the bug and what you did before it.
- Paste text as text. A picture is for a fault of a drawing only.
- Leave out private data: names of people, user names, host names, paths of your home folder, tokens, and keys. Change them in the logs that you paste.
- Do not post code copied from Tcl or from a project with a copyleft license. Text and scripts of an issue can go into the project under BSD-2-Clause.

## A bug

The coordinator of the project must run your script and see the fault. Give:

| Field | What to give |
|---|---|
| Version | The line of `ztcl version` or `ztk version`. |
| System | The OS, its version, and the CPU, such as `Windows 11, x86_64` or `macOS 15, arm64`. |
| Install | Where the program came from: a release download, Homebrew, a package, or a build of a commit. |
| Script | The smallest script that shows the fault, which runs as it is, with no file of yours. |
| Command | The exact command line, with its flags, such as `ztcl --tcl 9.1 --allow file bug.tcl`. |
| Expected | The result that you expect, as text. |
| Got | The result that you got, as text: the output, the error message, and `errorInfo`. For a crash, give each line from `panic:` on, with its addresses. |
| How often | Each time, or how many runs of how many. |
| tclsh or wish | For a claim that ztcl or ztk differs from Tcl or Tk: the result of the same script in tclsh or wish, and its `info patchlevel`. |
| Capabilities | The flags of `--allow`, or the capabilities that an embedder turns on. |

## An idea

The owner decides which ideas the project accepts. Give the facts that help the decision:

| Field | What to give |
|---|---|
| The problem | Who needs it, and what they do today in its place. Start with the problem, then give the solution. |
| The Tcl surface | The commands and the options that you propose, with one example script. |
| What it must not break | The sandbox: with no capability on, a script reaches no file, socket, process, clock, or environment (rule 3 of [AGENTS.md](AGENTS.md)). Output depends only on the script and its inputs. The project adds no dependency. Say how the idea keeps these rules. |
| Size | Your guess: a small change, a new command, or a new module. |
| Alternatives | What you tried, and why it does not solve the problem. |

## A question

Say what you read first: the page of the docs, the command reference, or the example. Then ask the question. The answer can become a change of that page.

## What happens next

1. A new issue has the label **needs-triage**. The coordinator of the project reads it and gives it one label:
   - **needs-info**: a fact is missing. The coordinator asks for it in the issue.
   - **ready**: the issue has what the work needs.
   - **duplicate**: another issue has the topic. The coordinator links it and closes the issue.
   - **declined**: the project does not accept it. The coordinator says why and closes the issue.
2. For an issue that is ready, the coordinator writes a summary on the issue: the scope, the checks that show the work is done, and the platforms.
3. The owner approves the summary or not. With the approval, the issue goes into a milestone.
4. An agent of the project does the work. The project gives no dates.

## Trusted people

The file `.github/VOUCHED.td` lists the people whom the owner trusts, in the format of [vouch](https://github.com/mitchellh/vouch). The same list is in both repositories. A person can also be trusted in one project alone, by the list of that project: Lookout Marine has its own.

- An issue from a vouched person gets the label **vouched**. The coordinator triages it as usual, and the work starts with no approval of the owner.
- The issue of a denounced person is closed.
- An issue from any other person follows the steps above.

Only the owner adds a person to the list or denounces one. `tools/vouch.tcl` reads and writes the list.
