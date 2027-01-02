# Merge queue

Pull requests to `main` in factory and packages land through GitHub's merge
queue. The queue tests each batch on top of the latest `main` before it
lands, so `main` only ever moves to a commit whose checks passed. On top of
the queue, the factory ranks pull requests so that small, safe changes go
in together and big or risky ones go in alone, in priority order.

## Getting a pull request merged

1. Link the issue it works on with a closing keyword (`Closes #29`). The
   pull request takes that issue's `priority:`, `risk:` and `complexity:`
   labels, unless you label the pull request yourself.
2. Turn on auto-merge ("Merge when ready"). Through the API that is
   `gh pr merge <n> --auto --squash`.
3. Wait for its turn. The **Merge order** status on the pull request says
   where it stands, and turns green when the pull request is in the next
   batch. GitHub then adds it to the queue by itself.

The queue squash-merges, like droidc-dev's repositories. A pull request
can't be merged straight to `main` any more; repository admins can still
bypass the ruleset in an emergency.

## How batches are made

Every pull request has a cost, complexity times risk:

| | S | M | L | XL |
| --- | --- | --- | --- | --- |
| risk: low | 1 | 2 | 4 | alone |
| risk: medium | 2 | 4 | alone | alone |
| risk: high | alone | alone | alone | alone |

A batch holds a cost of up to 4: say four small low-risk changes, two
medium ones, or one large low-risk change. Anything over that merges in a
batch of its own.

Pull requests that are ready (not a draft, no conflicts, every check green,
auto-merge on) are taken strictly in rank order:

1. Priority, P0 first.
2. Then the oldest first.

A new batch goes in only when the queue is empty. It fills in rank order
until the next pull request doesn't fit; that one then leads the next
batch, so a big P1 change is never jumped by a stream of small P3 ones.

A pull request with no labels of its own and none from an issue counts as
P3, risk medium, complexity M: last in line, and a batch of its own.

When a pull request closes several issues, it takes the most cautious
reading: the highest priority, the highest risk and the largest
complexity.

## How it works

GitHub's merge queue has one batch setting per ruleset and takes pull
requests first come, first served, so the ranking lives in the
[Merge order](../.github/workflows/merge-order.yml) workflow and
[merge_order.py](../.github/scripts/merge_order.py):

- It runs when a pull request changes, when its checks finish, when a batch
  lands, and every 15 minutes.
- It copies missing ranking labels from the issues each pull request
  closes.
- It sets a **Merge order** commit status on every open pull request:
  success for the next batch, pending with the reason for the rest.
- The ruleset requires **Merge order**, so auto-merge holds a pull request
  back until its status is green. On merge queue commits the workflow
  passes **Merge order** straight away, since the batch was already let in.

packages calls the same workflow, so both repositories follow one policy.

### Builds of dropped groups

When a pull request leaves the queue, GitHub deletes the branches of its
group and of the groups behind it and makes new ones, but the old groups'
**Build images** runs carry on and hold the runners the new ones need. In
factory the
[Merge queue cleanup](../.github/workflows/merge-queue-cleanup.yml) workflow
cancels them. It starts whenever Merge order starts for a pull request
event, a new group or the schedule, and cancels an unfinished **Build
images** run only when it's a `merge_group` run and GitHub says its
`gh-readonly-queue/` branch doesn't exist. It's a workflow of its own
because packages calls Merge order without the right to cancel runs.

## What the queue requires

The `main` ruleset in each repository requires these checks, on pull
requests and on merge queue batches:

| Repository | Check | What it covers |
| --- | --- | --- |
| factory | CI passed | Every image builds on every architecture, Monk boots in an x86_64 VM, the signature test, and the merge order tests |
| factory | Merge order | The pull request's turn |
| packages | Specs checked | rpmlint and a source RPM for each changed package, and the spec check self-test |
| packages | Merge order | The pull request's turn |

Merge queue batches only build and test. Images are published from the
push to `main` after a batch lands, as before.

The VM boot gate (#29) is part of **CI passed**, so the ruleset doesn't
change as it grows: for now the vm-boot job boots Monk on x86_64
(tests/vm/boot.sh), and #183 adds the other images. The vm-switch job
(#184) installs the published Monk, switches it to the new build, reboots,
rolls back and reboots again, checking each boot.

## Ruleset settings

Both repositories use the same `main` ruleset:

- Target the default branch; block deletion and force pushes.
- Require a pull request, with no approvals required.
- Require the checks above, with "require branches to be up to date" off,
  since the queue tests on top of `main` itself.
- Merge queue: squash, "only merge non-failing pull requests" (all green),
  merge 1 to 4 at a time and wait 1 minute to gather a batch. In factory,
  build 1 entry at a time and allow checks 240 minutes: a full image build
  takes about 100 minutes with the runners to itself, and several at once
  slow each other down until they all time out.
- Repository admins may bypass.

## Actions policy

GitHub blocks `pull_request_target` on public repositories unless an
Actions event policy allows it
([enforced since December 2, 2026](https://github.blog/changelog/2026-11-02-pull_request_target-blocked-by-default-december-2/)).
Without one, every pull request event ends Merge order in a startup
failure, and a pull request's status only moves when a build finishes, a
batch lands or the schedule fires.

Each repository needs its own policy, under Settings, Actions, Policies:

- Enforcement: active.
- Workflow path: `.github/workflows/merge-order.yml` only, so the block
  stays in place for every other workflow.
- Restrict events, allowing every event Merge order uses, since the list is
  the whole allowlist for that workflow: `pull_request_target`,
  `workflow_run`, `push`, `merge_group`, `schedule`, `workflow_dispatch`
  and `workflow_call`.

Allowing the event is safe here because Merge order never checks out or
runs a pull request's code: it runs the script from factory's `main`. Keep
it that way.

The same policy through the API, as the body of
`POST /repos/{owner}/{repo}/actions/policies`:

```json
{
  "name": "Allow pull_request_target for Merge order",
  "enforcement": "active",
  "conditions": {
    "workflow_path": {
      "include": [".github/workflows/merge-order.yml"],
      "exclude": []
    }
  },
  "rules": [
    {
      "type": "restrict_action_events",
      "parameters": {
        "allowed_events": [
          "pull_request_target",
          "workflow_run",
          "push",
          "merge_group",
          "schedule",
          "workflow_dispatch",
          "workflow_call"
        ]
      }
    }
  ]
}
```
