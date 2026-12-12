#!/usr/bin/env bash
#
# PreToolUse/mcp__azure-devops__* — refuse unsigned structural ADO writes made via the MCP.
#
# WHY
#   Complements ado-comment-signature.sh, which signs comments. State transitions, field
#   edits, links and creates made through the MCP carry no comment, so they leave no trace
#   of the actor. Those tools have no comment field to rewrite, so this hook cannot sign
#   them; it denies and points the agent at `az boards work-item update --discussion`,
#   which writes the change and the signed comment atomically (and is checked by
#   agent-write-guard.sh).
#
# CLASSIFICATION
#   The live MCP splits each family into a read tool and a separate `*_write` tool (checked
#   2026-12-05: wit_work_item's actions are get/get_batch/list_comments/my/list_revisions/
#   list_for_iteration/get_type; writes live on wit_work_item_write). A read-shaped action
#   on a non-`*_write` tool is allowed outright. Everything else falls to the verb match
#   below, which errs towards denying. The verb match alone denied `get_batch` because
#   "batch" is in the list, blocking a read in three spec reviews.
#
# A call whose input already contains the signature is allowed (e.g. a comment-bearing tool).
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Loop stage runs are exempt (see README); checked first because it needs no jq.
[ -z "${NIGHTSHIFT_AGENT_SESSION:-}" ] || exit 0
# Fail closed without jq: every check below parses the payload with jq, and with no jq they
# would all read empty input and allow the call. type -P (not command -v) so the Windows jq
# shim function in _portable.sh cannot stand in for a missing binary.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by ado-mcp-write-guard: jq is not installed or not on PATH, so this guard cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

MARKER='on behalf of Jason Anthony'
SIG='Posted by Claude Code on behalf of Jason Anthony.'


input=$(cat)
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty')
action=$(printf '%s' "$input" | jq -r '.tool_input.action // empty')

# The comment tool is signed by ado-comment-signature.sh.
case "$tool" in *wit_work_item_comment_write) exit 0 ;; esac

# Read actions on read tools. A `*_write` tool never qualifies, whatever its action says.
case "$tool" in
  *_write) ;;
  *) case "$action" in get|get_*|list|list_*|my|wiql) exit 0 ;; esac ;;
esac

if ! [[ "$tool $action" =~ (_write|upsert|upload|update|create|add|link|unlink|delete|remove|set|transition|batch|assign|close|reopen|move) ]]; then
  exit 0
fi

printf '%s' "$input" | jq -r '.tool_input | tostring' | grep -qF -- "$MARKER" && exit 0

reason="Unsigned ADO write blocked ($tool${action:+ / $action}). Structural ADO writes carry no comment, so nothing records that an AI session made them. Make the change with: az boards work-item update --id N <fields> --discussion \"<what changed and why> $SIG\" (atomic, and checked by the Bash guard), or include \"$SIG\" in the tool input if it has a text field."

jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
