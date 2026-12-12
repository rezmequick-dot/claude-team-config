#!/usr/bin/env bash
#
# PreToolUse/Bash — refuse unsigned agent writes to GitHub PRs/issues and to ADO work items/PRs.
#
# WHY
#   ADO and GitHub both attribute agent writes to the Stakeholder, so platform attribution
#   cannot say whether a human or an agent acted. The only place provenance can live is the
#   write itself. ado-comment-signature.sh signs ADO comments, but state changes, field and
#   link edits, PR creation/edits/reviews/merges and `az` calls were covered only by a
#   written rule — and a rule that depends on the model remembering fails silently.
#
# BEHAVIOUR
#   Unlike ado-comment-signature.sh this does NOT rewrite the command: rewriting a shell
#   string (quoting, heredocs, --body-file) is fragile, and a wrong rewrite corrupts the
#   action. It validates instead. A mutating gh/az command must contain the signature
#   somewhere the hook can see it (the command text, or a --body-file it can read). If it
#   cannot confirm that, the call is DENIED with the exact line to add. That includes
#   commands it cannot parse (stdin bodies, unreadable files): per Stakeholder decision,
#   unsignable writes block rather than pass.
#
#   Writes with no body (merge, close, label, `relation add`) satisfy the rule by carrying
#   a signed comment in the same command: `gh pr comment N --body "...SIG"` chained with &&,
#   or `az boards work-item update --id N --discussion "...SIG"`, which is atomic.
#
# SCOPE AND KNOWN GAPS
#   - Claude Code sessions only. Copilot, opencode and other bots never run this hook.
#   - Loop-spawned provider sessions read this same user-scope config. They are skipped
#     (exit 0) so a deny cannot stall a stage run: via NIGHTSHIFT_AGENT_SESSION, which the
#     daemon does NOT set yet (separate nightshift change), and meanwhile via the loop-owned
#     checkout path below. Loop agent writes therefore remain unsigned until that lands.
#   - Detection is regex over the command text, biased toward blocking. A string that merely
#     mentions `gh pr create` inside an echo will be denied; add the signature or rephrase.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Loop stage runs are exempt (see README); checked first because it needs no jq.
[ -z "${NIGHTSHIFT_AGENT_SESSION:-}" ] || exit 0
# Fail closed without jq: every check below parses the payload with jq, and with no jq they
# would all read empty input and allow the call. type -P (not command -v) so the Windows jq
# shim function in _portable.sh cannot stand in for a missing binary.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by agent-write-guard: jq is not installed or not on PATH, so this guard cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

MARKER='on behalf of Jason Anthony'
SIG='Posted by Claude Code on behalf of Jason Anthony.'
# A checkout the loop daemon owns (it hard-resets it); sessions running there are the
# daemon's, not hand-driven. Set LOOP_OWNED_CHECKOUT to its path; empty disables the skip.
LOOP_OWNED_CHECKOUT="${LOOP_OWNED_CHECKOUT:-}"

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
[ -n "$cmd" ] || exit 0

cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
if [ -n "$LOOP_OWNED_CHECKOUT" ]; then
  case "$cwd" in "$LOOP_OWNED_CHECKOUT"|"$LOOP_OWNED_CHECKOUT"/*) exit 0 ;; esac
fi

SP='[[:space:]]'
START="(^|[;&|(\`]|$SP)"
END="($SP|\$)"

is_write=0
what=""

# gh pr / issue subcommands that change state or content.
if [[ "$cmd" =~ ${START}gh${SP}+(pr|issue)${SP}+(create|edit|comment|review|merge|close|reopen|ready|lock|unlock|delete|update-branch)${END} ]]; then
  is_write=1; what="gh ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
elif [[ "$cmd" =~ ${START}gh${SP}+(release|label)${SP}+(create|edit|delete)${END} ]]; then
  is_write=1; what="gh ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
# gh api: an explicit write method, or any field flag (which makes gh default to POST).
elif [[ "$cmd" =~ ${START}gh${SP}+api${END} ]]; then
  # GraphQL is read-only unless it carries a mutation.
  if [[ "$cmd" =~ graphql ]] && ! [[ "$cmd" =~ mutation ]]; then
    :
  elif [[ "$cmd" =~ (-X|--method)[[:space:]=]*\"?(POST|PATCH|PUT|DELETE|post|patch|put|delete) ]] \
    || [[ "$cmd" =~ ${SP}(-f|-F|--field|--raw-field|--input)([[:space:]=]) ]]; then
    is_write=1; what="gh api (write)"
  fi
fi

# ADO writes through the Azure CLI.
if [ "$is_write" -eq 0 ]; then
  if [[ "$cmd" =~ ${START}az${SP}+boards${SP}+work-item${SP}+(create|update|delete)${END} ]]; then
    is_write=1; what="az boards work-item ${BASH_REMATCH[3]}"
  elif [[ "$cmd" =~ ${START}az${SP}+boards${SP}+work-item${SP}+relation${SP}+(add|remove)${END} ]]; then
    is_write=1; what="az boards work-item relation ${BASH_REMATCH[3]}"
  elif [[ "$cmd" =~ ${START}az${SP}+repos${SP}+pr${SP}+(create|update|set-vote|reviewer|work-item)${END} ]]; then
    is_write=1; what="az repos pr ${BASH_REMATCH[3]}"
  elif [[ "$cmd" =~ ${START}az${SP}+devops${SP}+invoke${END} ]] \
    && [[ "$cmd" =~ --http-method[[:space:]=]*\"?(POST|PATCH|PUT|DELETE|post|patch|put|delete) ]]; then
    is_write=1; what="az devops invoke (write)"
  fi
fi

[ "$is_write" -eq 1 ] || exit 0

# Signed inline (flag value, heredoc, or a chained signed comment)?
[[ "$cmd" == *"$MARKER"* ]] && exit 0

# Signed in a body file? Only a plainly readable path counts; stdin ('-') cannot be checked.
files=$(printf '%s\n' "$cmd" | grep -oE -- "(--body-file|--input)[ =]+[^ ;&|]+|${SP}-F[ ]+[^ =;&|]+" | sed -E 's/^(--body-file|--input)[ =]+//; s/^[[:space:]]*-F[ ]+//' | tr -d "\"'")
for f in $files; do
  [ "$f" = "-" ] && continue
  [ -r "$f" ] && grep -qF -- "$MARKER" "$f" && exit 0
done

reason="Unsigned agent write blocked ($what). Every update an AI session makes to a ticket or PR must be self-identifying, because ADO and GitHub attribute it to the Stakeholder. Add this exact line to the body or comment and retry: \"$SIG\". If the command has no body (merge, close, label, relation add), chain a signed comment in the same command: gh pr comment N --body \"<what changed and why> $SIG\", or for ADO use: az boards work-item update --id N --discussion \"<what changed and why> $SIG\". If the body comes from stdin or a file this hook cannot read, pass it inline or via a readable --body-file that contains the line."

jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
