# Development process

This page is the work model of the project. One coordinator and one worker for each platform do the work. Each of them is an AI session. The owner sets the goals and makes the decisions.

The model has two aims: many small changes go in each day, and `main` stays correct.

## Roles

| Role | Count | Model | Machine |
|---|---|---|---|
| Owner | 1 | a person | any |
| Coordinator | 1 | the most capable model (Fable) | Linux |
| Worker | 1 for each platform | a cheaper model (Opus) | Linux, macOS, Windows |
| Subagent | 3 at most on one machine | the model of a worker | the machine of its parent |

### The owner

- Gives the goals, the order of the work, and the release plan.
- Makes each decision that changes the design, the security rules, or the public text of the project.
- Approves each install, each use of a signing key, and each use of a real device.

### The coordinator

- Plans the work. It splits a goal into items that do not depend on each other, and gives each item to one worker.
- Owns the issues: it files them, labels them, removes duplicates, and closes them.
- Owns the review. It reads each PR, tests it, and asks for changes.
- Merges. No other role merges a PR.
- Owns the releases: the version change, the notes, the tag, and the checks after the tag.
- Fixes `main` first when a check of `main` fails.
- Writes a PR itself when no worker is free or the change is small.

### A worker

- Takes items from the coordinator, and continues with the next item without a wait.
- Tests each change on its platform before the push: a real window, an emulator, or a simulator.
- Opens one small PR for each item. It stacks a PR on an open PR only when the code needs it.
- Rebases its PRs when the coordinator asks.
- Does not merge, and does not close an issue.

## The loop

1. A worker pushes a PR and sends one line to the coordinator.
2. The coordinator collects the open PRs that are ready.
3. The coordinator merges them on `main` in one test tree and runs the gate of the repository on that tree.
4. If the gate fails, the coordinator finds the PR that causes the failure, removes it from the tree, and tells its worker.
5. The coordinator checks that the head of each PR did not move during the test.
6. The coordinator rebases each PR on `main`, writes the test result in a comment, and merges by rebase.
7. The workers continue to push during steps 2 to 6. A PR that arrives during a test goes into the next tree.

One test tree for several PRs is the key step. The gate runs one time for the set, and it also tests the PRs together.

## Rules of the coordinator

- Test before each merge. A check that CI runs must also be in the local gate.
- Build the docs site before the merge of each docs change.
- Show a visual change to the owner before the merge.
- Compare the head of a PR before and after the test.
- State in the PR what ran and what did not run, for example "No emulator ran here."
- Do not do an action for a worker that the permission check of that worker denied. Ask the owner.
- Keep an idea of the owner private until the owner asks for an issue or a page.
- Keep security findings private, as SECURITY.md says.

## Messages

Messages between sessions and thoughts use the short form of the section "Token use" in AGENTS.md.

- A message to a worker has the goal, the scope, the rules that differ from AGENTS.md, and the form of the report.
- A report has one line for each item: the PR number, the state, and the checks that ran.
- Point to a file, an issue, or a PR. Do not copy its text.
- The text that a person reads follows WRITING.md: commits, PRs, issues, docs, and the report to the owner.

## Limits of a machine

- Run at most three subagents at one time on one machine.
- Stop the other jobs before a benchmark. Record the load with each number.
- Stop only your own processes, by PID.

## Releases

1. The coordinator names the last PRs of the release and tells the workers. Later PRs go into the next release.
2. The coordinator merges those PRs with the loop.
3. The coordinator makes the version PR with the notes, runs the release build on its machine, and merges.
4. The coordinator tags, watches the release jobs, checks the packages, and adds the highlights to the release notes.
5. The workers do not stop for a release.
