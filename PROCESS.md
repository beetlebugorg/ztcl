# Development process

This page is the work model of the project. One coordinator and one worker for each platform do the work. Each of them is an AI session. The owner sets the goals and makes the decisions.

There are no pull requests. In this page, a PR is a branch of one change, and a merge is a land: `./dev land BRANCH`, or a push of the branch as `land/NAME` for the lander of the host (AGENTS.md: Commits and lands).

The model has two aims: `main` stays correct, and the work goes in at a steady pace. Quality comes before the count of changes.

## Roles

| Role | Count | Model | Machine |
|---|---|---|---|
| Owner | 1 | a person | any |
| Coordinator | 1 | the most capable model | Linux |
| Worker | 1 for each platform | a cheaper model | Linux, macOS, Windows |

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
- Writes a PR itself only when no PR waits for a test or a merge. The merge of the open PRs comes first.
- Gives each issue the milestone of a release. A milestone has the name of its tag, such as `v1.0.0-beta.7`.

### A worker

- Takes items from the coordinator, and continues with the next item without a wait.
- Tests each change on its platform before the push: a real window, an emulator, or a simulator.
- Opens one small PR for each item, at a pace of about one PR in each hour. It stacks a PR on an open PR only when the code needs it.
- Uses the rest of the hour for tests, docs, pictures, and the review of the PRs of the other workers.
- Merges main into its branch when the coordinator asks, and signs that merge.
- Does not merge, and does not close an issue.

## The pace

- The goal is about three new PRs in an hour: one from each session. It is a goal, not a limit. More is fine when the work is ready, but no session floods the queue.
- In each hour the coordinator tests and merges each open PR that is ready.
- The slow pace keeps the queue short. After a release or a QA pass of one or two hours, the coordinator finds 4 to 6 PRs, not 100.
- The slow pace also keeps the cost of the work steady.
- A PR that is not ready stays open for the next hour. No merge is done in a hurry.
- The plan of a day is about 8 hours of work. The milestone of the day holds about that much. The count of PRs never stops a day.
- The work of a day ends at 8 pm, Eastern time. The QA pass follows. The work of the next day starts when the release is out.

## Before the work: the research

Each task that starts in an area new to the team starts with research, before any code. An area is new when the team has no notes on it in `docs/dev/research/`: a block of hardware, a protocol, a file format, a part of the Tcl language, or an outside API.

1. The worker reads the specifications of the area first: the datasheet, the reference manual, the RFC, or the manual of the API, with their errata.
2. The worker writes a research page in `docs/dev/research/AREA.md`. The page has:
   - each source, with its URL and its license;
   - the rules that the code must keep, each with its source (a section, a table, or a page);
   - the known traps;
   - the parts that no document covers, and the test that measures each part;
   - the open drivers or programs that the worker read, each with its license. Read only code with a permissive license (MIT, BSD, ISC, Apache-2.0, or public domain). Do not read code with a copyleft license (GPL, LGPL, AGPL, MPL), not even for facts, and do not read notes or summaries made from it. For a part that only copyleft code explains, measure the hardware or the program instead.
3. A large or a risky area gets a deep research run (several research agents in parallel and one report) before the page.
4. A research agent gets the same rule of licenses in its brief.
5. Each comment of the code that keeps a rule cites the source of the rule. A rule from a test names the test.
6. A failure that shows a new rule adds the rule to the page, with the test that found it.

A task in an area with a research page starts with a read of the page.

## The loop

1. A worker pushes a PR and sends one line to the coordinator.
2. The coordinator collects the open PRs that are ready.
3. The coordinator merges them on `main` in one test tree and runs the gate of the repository on that tree.
4. If the gate fails, the coordinator finds the PR that causes the failure, removes it from the tree, and tells its worker.
5. The coordinator checks that the head of each PR did not move during the test.
6. Each change lands with `./dev land BRANCH` or a branch `land/NAME`: the lander merges it into `main`, runs the checks, lets GitHub sign the merge, and comments on its issues.
7. The workers continue to push during steps 2 to 6. A PR that arrives during a test goes into the next tree.
8. After the merges, the coordinator reads the CI of `main` and of each other workflow on the new head. While one is red, no other PR merges, except the fix of the red.

One test tree for several PRs is the key step. The gate runs one time for the set, and it also tests the PRs together.

## Rules of the coordinator

- Test before each merge. The gate and CI run the same checks, from one table: `tools/dev/check/table.tcl`. `./dev check run` runs each check on a tree and prints one line for each. `./dev check run -changed origin/main` runs only the checks of the areas that a branch changes.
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

- Start no subagent. The coordinator and the workers are the only agents.
- Keep scripts, logs, and worktrees out of the shared folders of the machine. Remove a worktree when its PR merges.
- Stop the other jobs before a benchmark. Record the load with each number.
- Stop only your own processes, by PID.

## Releases

A release comes out each night. The QA pass runs from 8 pm to midnight, Eastern time, and the release steps start at midnight.

1. At 8 pm the coordinator names the head of `main` as the release candidate. After that, only the fix of a fault of the QA pass merges before the release.
2. The coordinator and each worker run the QA pass on the candidate, each on its platform: the full gate, the suites, the release build, and the user paths of the notes. A worker reports pass or fail for each area, with the faults that stop the release first.
3. A fault that stops the release gets a fix PR, and the fix goes through the loop. Each other fault gets an issue with a milestone and a line in the known limits of the notes.
4. The coordinator makes the version PR with the notes and merges it.
5. The coordinator waits for a green CI run of `main`, and then tags. It also reads the last scheduled run of CI: a red scheduled run stops the tag as a red run of `main` does, since no push shows it. It watches the release jobs, checks the packages, and adds the highlights to the release notes.
6. The same steps follow for ztk, with ztcl at the commit of its tag.
7. The workers do not stop for a release.

Each open issue has the milestone of the release that plans to close it. When a release comes out, the coordinator closes its milestone and moves each issue that stays open to the next one.
