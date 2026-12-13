# Hooks

Hooks that make agent-authored actions self-identifying, and that keep secrets and personal
data out of tool output (and so out of the persisted transcript).

These are **enforcement**, not instruction. The rules they encode already existed as written
guidance and did not hold: the agent GitHub account was created 2026-09-02 with a documented
instruction to use it, and on 2026-09-08 an agent session opened turnoverly spec PRs #767 and
#768 as `rezmequick-dot` anyway. Days later those PRs were read as the Stakeholder's own
hand-authored work and a diagnosis was built on that false premise. A hook does not depend on
what the model remembered.

Where a hook can sign the call safely it **rewrites** it, so the action still happens,
correctly attributed. Where it cannot (a shell string, or an ADO write with no text field) it
**denies** the call and says exactly what to add; an unsignable write blocks rather than passes.

| Hook | Fires on | Effect |
|---|---|---|
| `ado-comment-signature.sh` | `mcp__azure-devops__wit_work_item_comment_write` | Appends `_Posted by Claude Code on behalf of Jason Anthony._` to the comment body |
| `ado-mcp-write-guard.sh` | `mcp__azure-devops__.*` | Denies unsigned structural ADO writes (any `*_write` tool, or an action that names a write verb). Read actions (`get`, `get_*`, `list`, `list_*`, `my`, `wiql`) on non-`*_write` tools pass |
| `agent-write-guard.sh` | `Bash` | Denies mutating `gh` and `az` commands (PR/issue writes, write-method `gh api`, ADO work-item and PR writes) unless the signature is in the command or a readable `--body-file` |
| `gh-bot-identity.sh` | `Bash` | Reruns mutating `gh` commands under the `earthandwater-beep` token |
| `secret-output-guard.sh` | `Bash` | Denies commands that print shapeless secrets (keychain `-w` to stdout, `printenv`/`env` dumps, echoing `$*TOKEN`-style variables, raw reads of credential files); rewrites every other command so stdout+stderr stream through `redact-output.pl`. Exit status and working directory are preserved. No bypass |
| `nightshift-decide-gate.sh` | `Bash` | Returns `permissionDecision: "ask"` for a `nightshift decide` or `copilot-ado-loop decide` command (binary path, `npx`/`pnpm dlx`/`node ...`, `bash -c`, or any `decide` with `--batch`/`--sha256`), with a reason saying it is a Stakeholder decision batch and listing every action in the `--batch` file; **denies** it when `--sha256` is missing or does not match the file, a flag repeats, the call is compound (`;` `&&` `\|` `$(...)`), or a field exceeds 4000 characters. A mention of the command inside a quoted string passes. See "Decision gate" below |
| `subagent-git-guard.sh` | `Bash` | Subagent calls only (hook input carries `agent_id`): denies `merge`, `rebase`, `reset`, `commit`, `cherry-pick`, `revert`, `pull`, `checkout`, `switch`, `stash` (not `list`/`show`), `am`, `clean`, `restore` when the target is a repo's main checkout. Linked worktrees pass. A `cd` earlier in the command, `--git-dir`/`--work-tree`, or a target that is not a repo also denies. Main-session calls pass. See "Subagent git guard" below |
| `credential-read-guard.sh` | `Read`, `Grep` | Denies whole-file `Read` (and content-mode `Grep`) of `.env*`, `.netrc`, `.npmrc`, `credentials*`, private keys and LaunchAgent plists; `*.example` passes |
| `mcp-output-redact.sh` | `PostToolUse` `mcp__.*` | Runs every MCP result through `redact-output.pl --json` and replaces it via `updatedMCPToolOutput` when anything was redacted |
| `redact-output.pl` | (helper) | Shape-based redactor: known token shapes, JWTs, Slack webhooks, Bearer creds, secret-named keys, and PII-named keys (email, phone, birthday, address, names). Not registered itself |

Both guards skip sessions with `NIGHTSHIFT_AGENT_SESSION` set, so a deny cannot stall a loop
stage run. `agent-write-guard.sh` also skips sessions whose working directory is inside
`LOOP_OWNED_CHECKOUT`, the checkout the loop daemon owns. It is empty by default: set it in the
environment Claude Code runs in, or loop-spawned sessions there will be denied too.

**jq is required, and its absence fails closed.** Every hook parses its payload with jq. Without
it they used to read empty input and allow everything, silently. Now each PreToolUse hook denies
the call with a message to install jq, and `mcp-output-redact.sh` (which cannot block) tells the
model the result was not redacted. With jq missing, every Bash, Read and Grep call is denied
until it is installed, and the loop's stage runs are no exception for the two secret guards
(only the attribution guards skip `NIGHTSHIFT_AGENT_SESSION`). `LOOP_OWNED_CHECKOUT` is read
from the payload, so it cannot exempt a session while jq is missing.

## Install

Copying a script here is not enough — hooks must also be registered. `settings.json` is not
vendored in this repo because it holds machine-specific MCP config and permissions.

1. Copy the scripts and make them executable:

   ```sh
   mkdir -p ~/.claude/hooks
   cp hooks/*.sh hooks/*.pl ~/.claude/hooks/   # includes _portable.sh, which the hooks source
   chmod +x ~/.claude/hooks/*.sh ~/.claude/hooks/*.pl
   ```

2. Merge into `~/.claude/settings.json` (additive — keep any existing `hooks` entries):

   ```json
   "hooks": {
     "PreToolUse": [
       {
         "matcher": "Bash",
         "hooks": [
           { "type": "command", "command": "/Users/<you>/.claude/hooks/gh-bot-identity.sh", "timeout": 10 },
           { "type": "command", "command": "/Users/<you>/.claude/hooks/agent-write-guard.sh", "timeout": 10 },
           { "type": "command", "command": "/Users/<you>/.claude/hooks/secret-output-guard.sh", "timeout": 10 },
           { "type": "command", "command": "/Users/<you>/.claude/hooks/nightshift-decide-gate.sh", "timeout": 10 },
           { "type": "command", "command": "/Users/<you>/.claude/hooks/subagent-git-guard.sh", "timeout": 10 }
         ]
       },
       {
         "matcher": "Read|Grep",
         "hooks": [
           { "type": "command", "command": "/Users/<you>/.claude/hooks/credential-read-guard.sh", "timeout": 10 }
         ]
       },
       {
         "matcher": "mcp__azure-devops__wit_work_item_comment_write",
         "hooks": [
           { "type": "command", "command": "/Users/<you>/.claude/hooks/ado-comment-signature.sh", "timeout": 10 }
         ]
       },
       {
         "matcher": "mcp__azure-devops__.*",
         "hooks": [
           { "type": "command", "command": "/Users/<you>/.claude/hooks/ado-mcp-write-guard.sh", "timeout": 10 }
         ]
       }
     ],
     "PostToolUse": [
       {
         "matcher": "mcp__.*",
         "hooks": [
           { "type": "command", "command": "/Users/<you>/.claude/hooks/mcp-output-redact.sh", "timeout": 15 }
         ]
       }
     ]
   }
   ```

   The `Bash` matcher deliberately carries no `if: "Bash(gh *)"` filter. That filter matches on
   command prefix, so `cd repo && gh pr create ...` would slip past it — and a large share of
   agent commands start with `cd`. Silently missing those costs more than running a script
   that exits in milliseconds.

3. Review or disable any hook later with `/hooks`.

### Windows (Git Bash)

The same scripts run under Git for Windows; `_portable.sh` (sourced by each hook, never
registered) handles the differences. To install:

- Install jq: `winget install jqlang.jq` (1.7+). The hooks find it in the winget folders even
  before Claude Code is restarted, and run it with `-b`. A native `jq.exe` otherwise writes
  CRLF, and the stray `\r` would corrupt multi-line commands and heredocs that
  `secret-output-guard.sh` rewrites. An older jq without `-b` (1.6) falls back to stripping `\r`.
- Large values reach jq on stdin, never as `--arg`: Windows caps a command line at ~32 KB, and
  a jq that fails to start leaves the hook silent, which lets the call through unguarded.
- Register each hook through Git Bash explicitly, with Windows paths. A bare `bash` can
  resolve to WSL's `bash.exe`, which cannot see the Windows home directory:

  ```json
  { "type": "command", "command": "\"C:/Program Files/Git/bin/bash.exe\" \"C:/Users/<you>/.claude/hooks/secret-output-guard.sh\"", "timeout": 10 }
  ```

- Keep the scripts LF. `.gitattributes` pins `*.sh`/`*.pl` to LF so `core.autocrlf=true`
  cannot convert them, but git does not rewrite files already checked out. In an existing
  clone, refresh them once before copying:
  `rm hooks/*.sh hooks/*.pl scripts/*.sh && git checkout -- hooks scripts`.
- Hooks that guard macOS-only commands (`security find-generic-password`, LaunchAgent plists)
  never fire on Windows, but nothing breaks.

## Verifying

Test a script directly by piping it the payload shape it expects:

```sh
echo '{"tool_name":"mcp__azure-devops__wit_work_item_comment_write","tool_input":{"action":"add","workItemId":1,"text":"hello"}}' \
  | ~/.claude/hooks/ado-comment-signature.sh | jq -r '.hookSpecificOutput.updatedInput.text'
```

For `gh-bot-identity.sh` the check that matters is behavioural, and it has **two** halves:

- an agent-authored PR must show `earthandwater-beep`
- the next **loop**-authored turnoverly PR must still show `rezmequick-dot`

The second is the one to watch. The copilot-ado-loop daemon has no token of its own, resolves
the keyring's active account live on every spawn, and its provider CLIs are Claude Code
sessions reading this same user-scope config — so a careless matcher flips the *loop's*
identity, which is the opposite of the intent. The script guards against this three ways
(loop env vars, an already-set `GH_TOKEN`, and the loop-owned checkout path) and is biased
toward doing nothing: a missed rewrite costs one manual prefix, a wrong one corrupts the
provenance of automated work.

To check the secret guards (fake values only), the first should print `gh_[REDACTED]`, the
second `deny`:

```sh
echo 'x ghp_FAKEfakeFAKEfakeFAKEfake1234' | perl ~/.claude/hooks/redact-output.pl
echo '{"tool_input":{"command":"printenv"}}' \
  | ~/.claude/hooks/secret-output-guard.sh | jq -r '.hookSpecificOutput.permissionDecision'
```

The redactor cannot see images (screenshots) or shapeless secrets printed with no key; see
`CLAUDE.md` Token and Secret Handling rule 7.

## Decision gate: `nightshift-decide-gate.sh`

The loop ignores agent-signed comments as Stakeholder decisions, because the signature is the
only thing separating an agent's words from his. `nightshift decide --batch <file>` is the
sanctioned relay, so it must never run without a human reading the batch. The hook forces that
prompt and puts the batch in it: approved words, then each action's kind, ADO id, expected rev
and full text (each field clipped at 1500 characters), plus the file's sha256.

**Approval is bound to the bytes.** The command must be `nightshift decide --batch <file>
--sha256 <hex>`. The hook snapshots the file, hashes the snapshot, renders the prompt from that
same snapshot, and **denies** (not asks) when `--sha256` is missing or differs, so a mismatched
batch cannot be approved by mistake. `nightshift decide` re-hashes the file it reads and refuses
a mismatch, so a batch swapped between the prompt and the run fails. Symlinks, non-regular
files, files over 256 KiB, unparseable JSON and a `--batch` path given as a shell variable are
denied too.

**What is shown is what runs.** The hook denies a command where `--batch` or `--sha256`
appears more than once anywhere (decide keeps the last value, so a repeat could show one batch
and queue another), and any decide call that is not a single simple command (`;`, `&&`, `||`,
pipes, redirects, newlines, command substitution), because those can carry a decoy flag. Every
text field is shown in full, JSON-quoted so a newline cannot draw a fake action line; a field
over 4000 characters is denied rather than clipped, matching decide's own cap. The gate matches
the `copilot-ado-loop` alias, and any `decide` word together with `--batch` or `--sha256`
whatever the binary is called.

**What the gate does not do.** It reads command text only. A script that calls `decide`
(`bash run.sh`, a Python one-liner) passes through, and `PATH=<dir>:$PATH nightshift decide ...`
shows the right batch but runs whatever `nightshift` is in that dir. So it guards against
mistakes and a drifting session, not against one set on getting around it. The binding that
holds regardless is the daemon side: the worker sandbox, the ledger, and `decide`'s own hash
check.

**Which modes prompt.** Per the Claude Code docs (hooks, "PreToolUse `ask` decisions in auto
mode"): "In auto mode, a PreToolUse hook's `"ask"` normally sends the tool call to the
permission prompt, and the classifier doesn't decide it." For `bypassPermissions` the docs say
only that the mode "skips permission prompts, except for the actions no mode auto-approves",
and that list names "tools matched by an explicit ask rule", not a hook's `ask`. So a hook
`ask` is documented to prompt in auto mode and **not documented** to prompt under bypass. Do
not rely on the hook alone: also add `ask` permission rules, which the docs say prompt "in any
mode, including `bypassPermissions`", and which still prompt when a hook returns `allow`:

```json
"permissions": {
  "ask": [
    "Bash(nightshift decide:*)",
    "Bash(*nightshift decide*)",
    "Bash(copilot-ado-loop decide:*)",
    "Bash(*copilot-ado-loop decide*)",
    "Bash(*decide --batch*)",
    "Bash(*decide*--sha256*)"
  ]
}
```

Merge into any existing `permissions.ask`. The rules are the floor (they prompt, with the plain
command); the hook adds the readable batch. Neither is skipped for `NIGHTSHIFT_AGENT_SESSION`,
so a loop stage run cannot relay a decision either (nobody answers the prompt, so a `-p` run
denies it).

Check it (prints `ask`, then `deny`, then nothing):

```sh
f=$(mktemp); echo '{"version":1,"approvedWords":"x","actions":[]}' >"$f"; h=$(shasum -a 256 "$f" | cut -d' ' -f1)
jq -n --arg c "nightshift decide --batch $f --sha256 $h" '{tool_input:{command:$c}}' \
  | ~/.claude/hooks/nightshift-decide-gate.sh | jq -r '.hookSpecificOutput.permissionDecision'
jq -n --arg c "nightshift decide --batch $f" '{tool_input:{command:$c}}' \
  | ~/.claude/hooks/nightshift-decide-gate.sh | jq -r '.hookSpecificOutput.permissionDecision'
echo '{"tool_input":{"command":"grep \"nightshift decide\" notes.md"}}' \
  | ~/.claude/hooks/nightshift-decide-gate.sh
```

`hooks/test-nightshift-decide-gate.sh` runs the ask, pass-through and deny payloads (missing,
wrong or stale hash, symlink, missing file, variable path, oversize, bad JSON, no `--batch`,
repeated flags, decoys in compound commands, over-length fields, other binary names), plus
checks that the reason carries the batch text, its hash, full-length fields and escaped
newlines.

## Subagent git guard: `subagent-git-guard.sh`

A review subagent asked to make its own scratch worktree ran
`git worktree add <dir> ; cd <dir> ; git merge pr/N`. The add failed, the `;` chain carried on,
and the merge landed in the application repo's real main checkout. A subagent never needs to move
HEAD or the index of a main checkout: the main session owns branches, pulls and merges there, and
a subagent that needs a checkout of its own is started with the Agent tool's
`isolation: "worktree"`.

Claude Code puts `agent_id` and `agent_type` in the hook input for calls made by a subagent and
leaves them out for the main session (checked by logging both kinds of call). The guard keys on
that, so `/feature-dev`, `/pr-merged` and the check-in's own merges are unaffected.

"Main checkout" means git-dir equals git-common-dir, so it needs no list of repos. The target is
`git -C <path>` when given, otherwise the call's cwd. After a `cd` in the same command the real
directory depends on whether the `cd` succeeded, so a mutating git there is denied with a
request to use `git -C`.

Not covered: commands assembled at run time, plumbing (`update-ref`, `read-tree`), aliases, and
file edits through Write/Edit.

`hooks/test-subagent-git-guard.sh` builds a throwaway repo with a main checkout and a linked
worktree and runs 16 deny cases (including the incident command), 10 subagent allow cases and 3
main-session cases.

## What hooks cannot cover

Structural ADO writes — hyperlinks, state transitions, field and link changes — carry no
comment, so no hook can sign them. The two guards stop them going out unsigned through the MCP
or `az`, but the signature itself still comes from the standing rule in `CLAUDE.md`: follow a
structural ADO write with a short comment saying what changed and why (or use
`az boards work-item update --discussion`, which writes both atomically).

To check `ado-mcp-write-guard.sh`, a read should print nothing and a write should print a deny:

```sh
echo '{"tool_name":"mcp__azure-devops__wit_work_item","tool_input":{"action":"get_batch","ids":[1,2]}}' \
  | ~/.claude/hooks/ado-mcp-write-guard.sh
echo '{"tool_name":"mcp__azure-devops__wit_work_item_write","tool_input":{"action":"update","id":1}}' \
  | ~/.claude/hooks/ado-mcp-write-guard.sh | jq -r '.hookSpecificOutput.permissionDecision'
```

## Status: `gh-bot-identity.sh` is not yet in this repo

Claude Code's permission classifier blocks the agent from authoring it — a script that
intercepts shell commands and substitutes a credential is exactly the kind of thing an agent
should not be able to write unreviewed, and that judgement is correct. It has to be added by
the Stakeholder, which also guarantees the security-relevant script gets read by a human
before it starts intercepting every command.
