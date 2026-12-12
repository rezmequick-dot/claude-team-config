#!/usr/bin/env bash
#
# PreToolUse/Bash — force a Stakeholder prompt for every `nightshift decide` batch.
#
# WHY
#   The loop drops every agent-signed comment as a decision, because ADO and GitHub attribute
#   agent writes to the Stakeholder and the signature is the only thing that tells them apart.
#   `nightshift decide --batch <file>` is the sanctioned way to relay a decision made in a
#   session: the daemon posts it with provenance and then treats it as the Stakeholder's own
#   words. That makes the command the one place an agent could invent an approval, so a human
#   must read and approve each batch. This hook is that gate.
#
# BEHAVIOUR
#   Returns permissionDecision "ask" with a reason that says this is a Stakeholder decision
#   batch, prints every action in full and the file's sha256, so the prompt itself carries what
#   is being approved. Returns "deny" when the batch cannot be shown and bound to the approval
#   (no --batch, missing or mismatched --sha256, symlink, oversize, bad JSON). Anything that is
#   not a `nightshift decide` invocation passes through untouched (no output, exit 0).
#
#   Recognised: `nightshift decide` or `copilot-ado-loop decide`, a path to either binary, `npx|bunx|pnpm dlx|yarn dlx|
#   npm exec nightshift decide`, `node <path containing nightshift> ... decide`, env-var and
#   sudo/env/time prefixes, and any of these after `&&`, `||`, `;`, `|`, a newline, inside
#   `$(...)` or backticks, or inside `bash -c` / `sh -c` / `eval`.
#   Also any bare `decide` word together with --batch or --sha256, whatever the binary.
#   A recognised call is then DENIED unless it is a single simple command with each flag once.
#   Not recognised (by design): the text appearing inside a quoted string, such as
#   `grep "nightshift decide" notes.md` or `echo 'nightshift decide'`.
#
# SCOPE AND KNOWN GAPS
#   - Not skipped for NIGHTSHIFT_AGENT_SESSION: a loop stage run must never relay a decision,
#     and with nobody to answer the prompt an "ask" is denied in a `-p` run.
#   - "ask" is documented to prompt in auto mode. Under bypassPermissions the docs do not say a
#     hook "ask" prompts; they say an explicit `ask` PERMISSION RULE does. Register the rule in
#     hooks/README.md alongside this hook so the gate holds in every mode.
#   - The approval is bound to the file's bytes: the command must carry `--sha256 <hex>` of the
#     batch, this hook denies a missing or mismatched hash, and `nightshift decide` re-hashes the
#     file it reads and refuses a mismatch. A batch swapped after approval therefore fails.
#     Symlinks, non-regular files and files over 256 KiB are denied, matching decide.
#   - A command line assembled at run time (`$CMD`, `eval "$x"` with a variable) cannot be seen.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Fail closed without jq: with no jq the payload reads as empty and the gate would allow the call.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by nightshift-decide-gate: jq is not installed or not on PATH, so this gate cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
[ -n "$cmd" ] || exit 0
# Cheap exit for the overwhelming majority of Bash calls.
[[ "$cmd" == *decide* ]] || exit 0

SP='[[:space:]]'

# Does one simple command (already split on separators, quotes blanked) run `nightshift decide`?
is_decide_segment() {
  local -a w=()
  read -r -a w <<<"$1"
  local i=0 n=${#w[@]} base
  # Skip leading assignments and transparent prefixes.
  while [ "$i" -lt "$n" ]; do
    case "${w[$i]}" in
      [A-Za-z_]*=* | sudo | env | command | exec | time | nohup | nice | then | do | else | if | '!') i=$((i + 1)) ;;
      -*) # options of the prefix just skipped (sudo -E, env -i, nice -n ...)
        i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 1
  base="${w[$i]##*/}"
  i=$((i + 1))
  case "$base" in
    nightshift | nightshift.js | nightshift.mjs | nightshift.cjs | copilot-ado-loop | copilot-ado-loop.js | copilot-ado-loop.mjs | copilot-ado-loop.cjs)
      : ;;
    npx | bunx | pnpx | pnpm | yarn | npm | bun | node | tsx | ts-node | deno)
      # Runner: find the nightshift entry point among the words, then require `decide` after it.
      local found=0 j
      for ((j = i; j < n; j++)); do
        if [ "$found" -eq 0 ]; then
          case "${w[$j]}" in
            *nightshift* | *copilot-ado-loop*) found=1 ;;
          esac
        fi
      done
      [ "$found" -eq 1 ] || return 1
      # Drop everything up to and including the nightshift word.
      while [ "$i" -lt "$n" ]; do
        case "${w[$i]}" in
          *nightshift* | *copilot-ado-loop*) i=$((i + 1)); break ;;
        esac
        i=$((i + 1))
      done
      ;;
    *) return 1 ;;
  esac
  # Global flags may sit between the binary and the subcommand.
  while [ "$i" -lt "$n" ] && [[ "${w[$i]}" == -* ]]; do i=$((i + 1)); done
  [ "$i" -lt "$n" ] && [ "${w[$i]}" = "decide" ]
}

matched=0

# 1. Wrappers that run a string as shell: scan the whole string. Over-matching only costs a prompt.
if [[ "$cmd" =~ (^|[\;\&\|\(\`]|$SP)(bash|sh|zsh|dash|eval)($SP+-[A-Za-z]+)*$SP+[^\;\&\|]*nightshift[^\;\&\|\"\']*$SP+decide($SP|[\"\'\;\&\|\)]|$) ]]; then
  matched=1
# 2. Command substitution inside double quotes survives quote-blanking below, so look for it first.
elif [[ "$cmd" =~ (\$\(|\`)$SP*[^\)\`]*nightshift[^\)\`]*$SP+decide($SP|[\)\`]|$) ]]; then
  matched=1
fi

if [ "$matched" -eq 0 ]; then
  # Blank quoted strings so a mention of the command inside text does not count, then split into
  # simple commands. Perl picks whichever quote opens first; without perl keep the raw text and
  # accept over-matching.
  if type -P perl >/dev/null 2>&1; then
    blanked=$(printf '%s' "$cmd" | perl -0pe 's/"(?:\\.|[^"\\])*"|\x27[^\x27]*\x27/""/g')
  else
    blanked="$cmd"
  fi
  segments=$(printf '%s' "$blanked" | tr ';&|(){}`\n' '\n\n\n\n\n\n\n\n\n')
  while IFS= read -r seg; do
    [ -n "${seg// /}" ] || continue
    if is_decide_segment "$seg"; then matched=1; break; fi
  done <<<"$segments"
fi

# 3. Whatever the binary is called (an alias, `npm run cli --`, a dist path), a bare `decide` word
#    together with --batch or --sha256 is treated as a decide call. Over-matching only costs a prompt.
if [ "$matched" -eq 0 ]; then
  bl=$(printf '%s' "$cmd" | perl -0pe 's/"(?:\\.|[^"\\])*"|\x27[^\x27]*\x27/""/g' 2>/dev/null || printf '%s' "$cmd")
  if [[ "$bl" =~ (^|[[:space:]\;\&\|\(\`])decide([[:space:]]|$) ]] && [[ "$cmd" == *--batch* || "$cmd" == *--sha256* ]]; then
    matched=1
  fi
fi

[ "$matched" -eq 1 ] || exit 0

deny() {
  jq -n --arg reason "Blocked by nightshift-decide-gate: $1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$reason}}'
  exit 0
}

# What is shown must be what runs. A repeated flag lets the prompt show one batch while decide
# (which keeps the last value) queues another, and a compound command can hide a decoy flag in
# another segment or in quoted text. So: each flag exactly once, anywhere in the raw text, and the
# decide call must be a single simple command.
nb=$(printf '%s' "$cmd" | grep -o -- '--batch' | wc -l | tr -d ' ')
ns=$(printf '%s' "$cmd" | grep -o -- '--sha256' | wc -l | tr -d ' ')
[ "$nb" -le 1 ] && [ "$ns" -le 1 ] ||
  deny "--batch or --sha256 appears more than once in the command, so the batch shown could differ from the batch queued. Pass each exactly once."
case "$cmd" in
  *';'* | *'&'* | *'|'* | *'`'* | *'$('* | *'<'* | *'>'* | *$'\n'*)
    deny "run nightshift decide as a single simple command, with no ; && || | pipes, redirects, newlines or command substitution: nightshift decide --batch <file> --sha256 <hex>" ;;
esac

# Pull the --batch path out of the original command so the prompt can show the batch itself.
batch=""
if [[ "$cmd" =~ --batch[=[:space:]]+\"([^\"]+)\" ]] || [[ "$cmd" =~ --batch[=[:space:]]+\'([^\']+)\' ]] \
  || [[ "$cmd" =~ --batch[=[:space:]]+([^[:space:]\;\&\|\)]+) ]]; then
  batch="${BASH_REMATCH[1]}"
fi
case "$batch" in "~/"*) batch="$HOME/${batch#\~/}" ;; esac

# The approval must be bound to the exact bytes the Stakeholder reads. `nightshift decide`
# requires --sha256 and re-hashes the file it reads, so a batch swapped between this prompt and
# the command fails there. Here: hash a private snapshot, render the prompt from that same
# snapshot, and refuse (deny, not ask) when the command's hash is missing or different, so a
# mismatched batch cannot be approved by mistake.
[ -n "$batch" ] || deny "no --batch file in the command. Write the batch to a file and pass --batch <file> --sha256 <hex>."
[[ "$batch" != *'$'* ]] || deny "the --batch path uses a shell variable, so the batch cannot be shown for approval. Pass a literal path."
# Mirror decide's O_NOFOLLOW + regular-file rule; a symlink could be repointed after approval.
{ [ -f "$batch" ] && [ ! -L "$batch" ] && [ -r "$batch" ]; } ||
  deny "the batch file $batch is missing, unreadable, a symlink or not a regular file."

snap=$(mktemp "${TMPDIR:-/tmp}/ns-decide-gate.XXXXXX") || deny "could not create a private snapshot of the batch."
trap 'rm -f "$snap"' EXIT
# 256 KiB + 1 byte: decide's cap is 256 KiB, so reading one more byte detects an oversize file.
head -c 262145 "$batch" >"$snap" 2>/dev/null || deny "could not read the batch file $batch."
[ "$(wc -c <"$snap" | tr -d ' ')" -le 262144 ] || deny "the batch file is larger than 256 KiB."
if type -P shasum >/dev/null 2>&1; then
  actual=$(shasum -a 256 "$snap" | cut -d' ' -f1)
elif type -P sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "$snap" | cut -d' ' -f1)
else
  deny "neither shasum nor sha256sum is available, so the batch cannot be bound to the approval."
fi

given=""
if [[ "$cmd" =~ --sha256[=[:space:]]+[\"\']?([0-9A-Fa-f]{64})[\"\']? ]]; then
  given=$(printf '%s' "${BASH_REMATCH[1]}" | tr 'A-F' 'a-f')
fi
[ -n "$given" ] || deny "the command has no --sha256. Re-run it as: nightshift decide --batch $batch --sha256 $actual"
[ "$given" = "$actual" ] || deny "--sha256 does not match the batch file (file is $actual). The batch changed after the hash was taken; re-read it, show it to the Stakeholder again, and re-run with the new hash."

reason="NIGHTSHIFT STAKEHOLDER DECISION BATCH. This command records decisions that the loop will treat as the Stakeholder's own words, and acts on them. Read the batch below before approving; approve only if every action is what you decided. If it is not, deny."

# Every field is shown in full or the batch is denied: a clipped tail would still be queued.
# 4000 matches decide's MAX_RELAYED_FIELD_CHARS. Strings are shown JSON-quoted, so an embedded
# newline prints as \n and cannot draw a fake action line in the prompt.
toolong=$(jq -r '[.approvedWords, ((.actions // [])[]? | .text, .feedback, .reason)]
    | map(select(type == "string" and length > 4000)) | length' "$snap" 2>/dev/null) || toolong=""
[ -n "$toolong" ] || deny "the batch file $batch is not valid batch JSON, so it cannot be shown for approval."
[ "$toolong" -eq 0 ] || deny "a text field in the batch is longer than 4000 characters, too long to show in full for approval. Split it or shorten it."
body=$(jq -r '
    "Your approved words (verbatim): " + ((.approvedWords // "(missing)") | tojson),
    "Session: " + ((.sessionId // "(none)") | tojson),
    ((.actions // [])[] | "\n- " + (.kind // "?" | tostring) + " ADO-" + (.adoId | tostring)
      + (if .expectedRev != null then " (expectedRev " + (.expectedRev | tostring) + ")" else "" end)
      + (if .state then "\n  state: " + (.state | tojson) else "" end)
      + (if .reason then "\n  reason: " + (.reason | tojson) else "" end)
      + (if .text then "\n  text: " + (.text | tojson) else "" end)
      + (if .feedback then "\n  feedback: " + (.feedback | tojson) else "" end))
  ' "$snap" 2>/dev/null) || body=""

[ -n "$body" ] || deny "the batch file $batch is not valid batch JSON, so it cannot be shown for approval."
reason="$reason"$'\n\n'"Batch file: $batch"$'\n'"sha256: $actual (nightshift decide refuses the batch if the file no longer matches)"$'\n'"$body"

jq -n --arg reason "$reason" \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$reason}}'
exit 0
