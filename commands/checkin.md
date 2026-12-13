---
description: Stakeholder check-in. Gather everything the delivery system is waiting on you for, make sure each item has an honest, current assessment with a recommendation, brief you ranked by what each decision unblocks, then carry out the decisions you give in one reply.
argument-hint: optional focus, e.g. "specs only", "payments", or PR/ADO numbers
---

# Stakeholder Check-in

The user is the **Product Stakeholder and owner**, and the bottleneck of the delivery system.
They run this when they have time. Your job is to make their time count:

1. **Before it becomes their task, every item is already assessed.** An item reaches them with
   a recommendation, the reasons for it, the options, and what was and was not checked. "Read
   the PR before deciding" is not an assessment: if the stored one says that, you produce a
   real one (Step 3).
2. **Honest over agreeable.** Recommend against merging when that is the right call. Name what
   was not checked. Never imply a check ran when it did not.
3. **Their reply is the decision.** Carry it out exactly, under the rules below, and report what
   happened.

Focus requested: $ARGUMENTS (empty means everything).

Use TodoWrite to track the steps.

---

## Rules that hold throughout

- **Secrets.** Never run `copilot-ado-loop status` or `nightshift status`: they print the ADO
  PAT. Read daemon files by named field only (the gather script does). Never print an
  authenticated response body.
- **Merging to `main` is a production deploy.** Merge only what the Stakeholder approves in this
  session's reply. Before each merge, re-assert it yourself (branch protection is unavailable):
  the head SHA is the one that was assessed, every check is SUCCESS/NEUTRAL/SKIPPED except a
  `nightshift/code-review` hold the Stakeholder explicitly accepted, and `mergeStateStatus` is
  CLEAN (or UNSTABLE only because of that accepted hold).
- **Risk-tagged items are never approved by a range.** An item touching payments, auth, PII,
  schema or migrations (Step 2) proceeds only if the reply names it individually. If a range
  like "merge 1-6" covers one, carry out the rest and ask about that one by name.
- **The `production-migrations` environment approval stays with the human.** Never approve it.
- **Attribution.** Every write says it was made by Claude Code on the Stakeholder's behalf.
  GitHub comments and labels go through the bot account:
  `GH_TOKEN=$(gh auth token --user {AGENT_GH_LOGIN})`; check it is non-empty first, because
  an empty token silently posts as the Stakeholder. ADO writes carry
  "Posted by Claude Code on behalf of Jason Anthony." in the same call (a `System.History`
  op alongside any state or link change). The exception is the Stakeholder's own answers and
  ticket decisions, which go through `nightshift decide` (Step 7, item 5), never as a signed
  comment. Never run `gh auth switch`.
- **Search before creating.** Never file a ticket or issue without searching for an existing one.

---

## Step 1: Gather (read-only, about 20 seconds)

```bash
OUT=$(~/.claude/scripts/stakeholder-checkin-gather.sh)
echo "$OUT"; cat "$OUT/daemon.txt"
```

It writes, under `$OUT`:

| File | Contents |
|---|---|
| `daemon.txt` | daemon pid and uptime, the latest digest verdict, the latest cycle (with `needsHuman`), the last provider run |
| `prs.json` | every open PR in the target application repo and the loop repo: kind (`spec` / `change` / `dependency`), ADO id, head SHA, merge state, checks, files, labels |
| `reviews.json` | per PR: the nightshift code-review result **for the current head** (`status`, `recommendation`, text) and the QA gate lines from the PR body |
| `evaluations.json` | the daemon's stored evaluations, each with `fresh: true` only if it judged the PR's current head |
| `waiting.json` | the tickets the daemon's own queue lists as waiting on a person |
| `always-hold.txt` | the code-review always-hold path globs from the loop config |

If the daemon is not running, or the last provider run is recent and failed, that is item zero
of the briefing: the system is not waiting on decisions, it is broken.

Then read ADO for every ticket referenced in `waiting.json`, every ticket in the latest cycle's
`needsHuman`, and every ADO id in `prs.json` (one `get_batch` with State, Title, Parent). For each
ticket in `Blocked` or `Needs Decision`, also read its last two comments and its Predecessor links.

## Step 2: Build the item list and tag risk

One item per decision the Stakeholder must make:

| Source | Item type | The decision |
|---|---|---|
| open `spec/` PR | **spec** | approve (merge), request changes, or leave |
| open `change` PR on an ADO ticket | **change** | merge, send back, or leave |
| `dependency` PR, or a change PR with no ticket (security sweep, nightshift) | **other PR** | merge, close, or leave |
| ticket in `Blocked` / parked / `Needs Decision` | **ticket** | unblock, answer, close, or defer |

Tag each PR item from its file list:

- **payments**: `app/api/stripe/**`, `**/*stripe*`, `lib/*Checkout*`, `**/billing/**`, or a `stripe` dependency bump
- **auth**: `app/api/auth/**`, `middleware.ts`, invitation code
- **schema/migrations**: `scripts/migrations/**`, `scripts/databaseSchema/**`, any `*.sql`
- **PII**: `app/(default)/privacy/**`, or code reading or writing customer personal data
- **held**: any file matching `always-hold.txt` (the code review always holds these)

A nightshift PR also needs `nightshift upgrade` after merge to reach the running daemon; say so on the item.

## Step 3: Make every assessment current and real

An item needs a **fresh assessment** when:

- it is a spec with no evaluation, or `fresh: false`;
- it is a change PR whose code review is a hold (`status: failure`) or missing, or whose stored
  evaluation only restates the hold ("touches a path that always needs a full read", "shares a
  file with another open PR", "Read the PR before deciding");
- it is an other-PR (no daemon review exists for these).

First check the cache: `~/.claude/stakeholder-checkin/reviews/<repo>-pr<N>-<head7>.md`. A cached
review of the same head SHA is current; reuse it. Otherwise run one agent per item, **in parallel**
(one message, several Agent calls; at most 6 at once). Each agent is read-only: it must not
comment, label, approve, close or merge anything, whatever its own instructions allow.

**Start every review agent with `isolation: "worktree"`.** The harness then creates the worktree
before the agent's first command and removes it afterwards. Never ask an agent to make its own
scratch worktree: on 2026-12-12 a reviewer's `git worktree add` failed, its `;`-chained commands
carried on, and a `git merge` ran in the application repo's real `main` checkout. Put these
lines in every brief:

- Work only in the worktree you were started in. Never run `git merge`, `reset`, `rebase`,
  `commit`, `pull`, `checkout` or `switch` against the application or loop repo's
  main checkouts themselves; to look at another branch there, use
  `git -C <repo> show` or `git -C <repo> diff`.
- Chain dependent commands with `&&`, never `;`, so a failed step stops the rest.
- Run tests in the foreground with a timeout and no watch mode
  (`npx jest --watchAll=false --forceExit <files>`). Start nothing in the background.
- Before reporting, stop every process you started. If anything touched a checkout outside your
  worktree, say so first in your report, with what you did about it.

- **spec** → `spec-reviewer`. Give it the PR, ADO id and repo; tell it this is report-only and
  to return its verdict, issues by severity, and the merge recommendation it would make.
- **change, held or unreviewed** → `senior-code-reviewer`. Give it the PR, the ticket's approved
  spec path (`docs/specs/ADO-<id>-*/spec.md`), the risk tags, and the hold reasons. Ask for a
  full read of the diff against the spec, and for a payments/auth/PII item a security pass too
  (webhook verification, idempotency, error and log hygiene, authorization). It must end with:
  `RECOMMENDATION: MERGE | MERGE AFTER <condition> | DO NOT MERGE`, the reasons, the issues by
  severity, what it could not check, and what to watch after deploy.
- **dependency PR** → `dependency-auditor`, scoped to that one bump: breaking changes between the
  two versions, advisories fixed or introduced, whether the code uses the changed APIs. Same
  RECOMMENDATION line.
- **other change PR** (security sweep, nightshift) → `senior-code-reviewer`, same format.
- **ticket** → no agent. Triage it yourself from the comments and predecessor states: what it is
  waiting on, whether that is still true, and a recommendation (unblock / close / defer / leave,
  with the open item that would unblock it).

Save each agent result to the cache file (`umask 077`), keyed by the head SHA it judged.

**After the agents return, check the checkouts yourself.** Do not rely on an agent saying it
left nothing behind; the 2026-12-12 merge was found only because the agent admitted it.

```bash
# Checkouts only people and sessions use: HEAD history and working-tree state are meaningful.
for r in "$LOOP_REPO_DIR"; do
  echo "== $r"; git -C "$r" status -sb | head -3
  git -C "$r" reflog -5 --date=iso --format='%h %gd %gs'
done
# Every checkout, the daemon's included: worktrees, and processes running inside one.
for r in "$APP_REPO_DIR" "$LOOP_REPO_DIR"; do git -C "$r" worktree list; done
ps -axo pid,etime,command | grep -E '\.claude/worktrees/|scratchpad/' | grep -v grep
```

Run this same block once **before** starting the agents and keep the output as the baseline.
Compare the two: no new reflog entries or new untracked or modified files in the people-only
checkouts, and no new worktree or process that an agent left behind (compare against the
baseline, since other sessions keep worktrees of their own). Anything else is an item in the
briefing's lead lines: what was found, who did it, and whether it is still unfixed. Never list
it as fixed unless you fixed it and checked the result. Stop leftover processes from this
session by PID, and remove leftover worktrees only once nothing is running in them.

**Do not compare HEAD history or working-tree state in `$APP_REPO_DIR`.** It is also the loop
daemon's working checkout: the daemon commits spec versions, merges `origin/main`,
rebases, resets and checks out PR heads there all day, and the reflog does not record who acted,
so a before/after diff would flag the daemon in every check-in and could not tell it from an
agent. A detached HEAD there is the daemon parked on the commit it last reviewed, not a fault;
do not pull, switch or reset that checkout while the daemon may be mid-stage. In that checkout
the protection is preventive: reviewers run in harness worktrees, and the
`subagent-git-guard.sh` hook denies history-changing git from any subagent in a main checkout.

## Step 4: Evidence of what was checked

For every **change** and **other PR** item, build the checks table from what actually ran.
Required by the Stakeholder's pipeline: Performance, Security, UI/UX, QA, Accessibility,
Observability, Documentation, code review, PR comments addressed.

| Check | Where the evidence is |
|---|---|
| QA | `reviews.json` `qaGate` (nightshift impl_qa verdict) |
| Code review | `reviews.json` `codeReview`, plus this check-in's review if one ran |
| Security | this check-in's review security pass, or a `security-audit` / sweep report; otherwise **not run** |
| CI | `prs.json` checks: `typed-build`, `check-migrations`, `precommit-parity`, `docs-drift` |
| E2E (Playwright) | **not run in CI** for any PR; say so unless the review ran it |
| Docs | `docs-drift` check plus the PR body's docs-conformance section |
| Performance, UI/UX, Accessibility, Observability | **not run** unless the PR or a review shows a result |

Mark each **passed**, **failed**, or **not run**. Do not soften "not run". If the missing checks
matter for this item (UI change with no UI/UX or accessibility check, a query change with no
performance look), say so in the reasons.

## Step 5: Work out the order

- **What each decision unblocks**: a Blocked ticket whose predecessor is an open item; a spec whose
  approval starts work other tickets wait on.
- **Same-file groups**: change PRs that share a file (from `prs.json` files). Only one per group can
  merge before the rest need a rebase; recommend which goes first and why (smallest, least risky,
  or the one others depend on).
- **Spec vs change overlap**: a spec planning changes to files an open change PR rewrites or
  deletes (for example a spec editing a file another PR removes). Note which should land first.

Rank: (1) items that unblock other work, (2) ready changes recommended to merge, (3) specs
recommended to approve, (4) items needing a real decision, (5) items recommended to send back or
close, (6) low-urgency (dependency bumps), (7) waiting on something else, listed for completeness.

## Step 6: The briefing

Lead with four lines: daemon health; how many items, of which N are recommended to approve or
merge as is; what the biggest unblock is; anything broken.

Then numbered items, grouped by the rank above. Numbers stay fixed for this check-in. Each item:

```
3. MERGE: #1056 ADO-465, invoice status view.  change · deploys
   Recommend: merge. The review read the full diff against the spec, and QA passed. The only
   finding is a missing empty state on one tab (minor, cosmetic).
   Checked: QA passed · code review passed · CI passed · security not run · e2e not run · a11y not run
   Options: merge / send back with the minor / leave
   Link: https://github.com/{GITHUB_ORG}/{GITHUB_REPO}/pull/1056
```

Rules for the text: the recommendation comes first and is one word or phrase (APPROVE, MERGE,
MERGE AFTER …, SEND BACK, CLOSE, UNBLOCK, DEFER, DECIDE: …). The reasons are the two or three
that decide it, not a summary of the PR. A risk tag is shown on the first line. "Needs your
judgement" items say exactly what the question is and what each answer leads to.

End with a suggested reply the Stakeholder can send as is or edit, built from your
recommendations, risk-tagged items listed by name:

```
Suggested reply: approve 4, 5, 7-9 · merge 2, 3 · merge 6 (payments) · send back 11 · leave the rest
```

## Step 7: Carry out the reply

Parse the reply into actions. If any part is ambiguous, ask once about that part and carry out
the rest. Then, in this order:

1. **Spec approvals and change merges**, one at a time. For each:
   - re-read the PR: head SHA equals the assessed SHA, checks as in the rules above, merge state
     clean. If the head moved, stop for that item: it needs a fresh assessment.
   - `gh pr merge <N> --repo <R> --merge --match-head-commit <SHA> --body "<PR title>`
     `<blank line>Merged by Claude Code on behalf of Jason Anthony, approved in a Stakeholder check-in on <date>."`
     Keep the PR title in the body: it carries the `AB#` the deploy pipeline uses to close the ticket.
   - after each merge, re-read the merge state of the remaining approved PRs. A same-file sibling
     that is no longer clean is reported as needing a rebase, not merged.
2. **Send back a spec**: follow `/spec-review` Step 3 exactly (verdict comment through the bot
   account, then the `spec:retry` label, then verify both landed).
3. **Send back a change PR**: a verdict comment through the bot account with the reasons, then the
   `pr:retry` label; verify both landed.
4. **Close a PR**: only when the reply says close. Comment why, through the bot account.
5. **Ticket actions** (unblock, close, defer, answer, reject a spec ticket): relay them to the
   loop with `nightshift decide`, not as ADO comments. The loop discards every agent-signed
   comment as an answer or as rejection feedback (that filter is what stops an agent inventing a
   Stakeholder approval), so a signed `System.History` comment is read by the loop as nothing.
   `nightshift decide` records the decision with its provenance and the daemon applies it.
   - Print the batch in chat first: one line per action with the ADO id, the kind and the exact
     text. The hook prompt also shows it, but the Stakeholder should have read it already.
   - Write **one** batch file for the whole reply, in the session scratch or temp directory
     (never inside a repo), with `umask 077`. `approvedWords` is the Stakeholder's reply
     verbatim, not a paraphrase. Read each ticket's current `rev` first.

     ```json
     {"version":1,"approvedWords":"<the Stakeholder verbatim reply>","sessionId":"<optional>","actions":[
       {"kind":"answer","adoId":N,"expectedRev":R,"text":"..."},
       {"kind":"set_state","adoId":N,"expectedRev":R,"state":"Active","reason":"..."},
       {"kind":"reject_spec","adoId":N,"expectedRev":R,"feedback":"..."},
       {"kind":"comment","adoId":N,"expectedRev":R,"text":"..."}]}
     ```

     - `answer` answers a spec decision (the Needs Decision question). `reject_spec` posts the
       feedback and then sets Spec Rejected. `set_state` changes the state with a reason.
       `comment` is a plain note.
     - Actions apply in order. `expectedRev` may be omitted on a later action for the same
       ticket: the rev is carried forward.
     - `set_state` may target only New, Active, Refinement, Blocked or Closed; anything else is
       refused before it is queued.
   - Hash the file once it is final (`shasum -a 256 <file>`) and run
     `nightshift decide --batch <file> --sha256 <hex>` **once per reply**. The hash binds the
     Stakeholder's approval to those exact bytes: the hook denies a missing or mismatched hash,
     and `decide` re-hashes what it reads and refuses a mismatch. Do not edit the file after
     hashing. Run it as a single simple command, each flag once, with no `cd … &&`, pipes or
     redirects: the hook denies anything else. Keep each text field under 4000 characters. A PreToolUse hook (`hooks/nightshift-decide-gate.sh`) stops for the Stakeholder to
     approve the batch; do not try to route around it. If it is denied, report that and stop.
   - A rev conflict is parked by the daemon, not applied. Report it as pending, not done.
6. **nightshift merges**: after merging, run `nightshift upgrade --dry-run`, then `nightshift
   upgrade`, only if the reply asked for the daemon to be upgraded; otherwise say it is needed.

Then watch the deploys: the deploy pipeline check runs on each merge commit (back-to-back
merges fold into one deploy of the latest `main`). Wait in the background, not with a foreground
`sleep`. When they finish, confirm each ticket the pipeline should have closed is closed.

## Step 8: Report

A table: item, action taken, result (merged and deployed / labelled / unblocked / skipped and why).
Then anything left waiting, and anything that went wrong. Keep it short: the Stakeholder already
read the briefing.
