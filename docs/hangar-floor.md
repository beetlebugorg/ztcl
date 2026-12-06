# How the project is run

ztcl is run with [Hangar Floor](https://beetlebug.org/hangar-floor/), a skill for Claude Code. The skill sets up a small team of AI coding sessions on a project and runs it with a person as the owner. The same team runs ztk.

![The floor of the status page of Hangar Floor, with sample data: the benches of the workers, the gate, CI, and the shipping bay, with each pull request as a crate](images/hangar-floor/floor.png)

The floor of the status page, with sample data. Each pull request is a crate on its way from a bench to the shipping bay.

## The team

- **The owner** sets the goals and makes the decisions.
- **One coordinator session** on Linux plans the work, runs the gate before each merge, merges, and makes the releases.
- **One worker session for each platform** (Linux, macOS, and Windows) writes the changes and opens small pull requests.

Only the coordinator merges.

## The work

| Part | What it does |
|---|---|
| The gate | Before each merge, the coordinator runs one command, `./dev check run`, on its Linux machine: it runs every check on the tree. Each worker tests its change on its own platform before the push, and the merge comment says what ran where. A change reaches `main` only after the gate passes. |
| The hourly loop | The workers open small pull requests. Each hour the coordinator puts the ready ones in one test tree, runs the gate on it, and merges them. |
| Milestones | Each release has one milestone, with the name of its tag. Each open issue has the milestone of the release that plans to close it. |
| The status page | The plan, the questions for the owner, and the floor: each pull request is a crate on its way to the shipping bay. |

[PROCESS.md](https://github.com/beetlebugorg/ztcl/blob/main/PROCESS.md) gives the full work model: the roles, the pace, the loop, the messages, and the releases.
