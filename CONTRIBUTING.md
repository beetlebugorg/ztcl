# Contributing

A contribution to ztcl starts with an issue of a form.

1. Open an [issue](https://github.com/beetlebugorg/ztcl/issues/new/choose) with the form **Bug**, **Idea**, or **Question**. For a bug, give the smallest script that shows it, the result of ztcl, and the result that you expect. For an idea, give the use that you have for it. [ISSUES.md](https://github.com/beetlebugorg/ztcl/blob/main/ISSUES.md) has the facts that each form must give.
2. A maintainer reads the issue and asks questions there. When the work is clear, the owner approves it and the issue goes into a milestone.
3. An AI agent of the project does the work of the issue: the code, the tests, and the pull request. A maintainer reviews the pull request and merges it.

Do not open a pull request yourself. An issue is the start of each change, so that the maintainer and you agree on the work before the agent starts it.

Report a security problem in private, as [SECURITY.md](SECURITY.md) says. Do not file a public issue for it.

## Rules for the work

These rules are for the agents and the maintainers.

1. Read [WRITING.md](WRITING.md) and [AGENTS.md](AGENTS.md).
2. Run `zig build test` and `./dev suite run`. The pass counts must not drop.
3. Open a PR that names its issue. PRs merge by rebase.

Text and scripts that you post in an issue can go into the project under BSD-2-Clause. Do not post code copied from Tcl or from a project with a copyleft license.
