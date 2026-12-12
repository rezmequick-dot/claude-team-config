#!/usr/bin/env bash
#
# PreToolUse/mcp__azure-devops__wit_work_item_comment_write — sign agent-written ADO comments.
#
# WHY
#   Azure DevOps authenticates as the Stakeholder (AAD-as-Jason). System.CreatedBy,
#   ChangedBy and ActivatedBy all read "Jason Anthony" for agent writes too — verified
#   2026-09-13, when an agent's own hyperlink write on ADO-533 was recorded as
#   ChangedBy: Jason Anthony. Unlike GitHub, there is no second identity available and no
#   way to add one, so the only place provenance can live is the comment body itself.
#
#   This is not cosmetic. On 2026-09-13 an agent read ADO attribution as proof of human
#   action and told the Stakeholder they had hand-authored work they had never touched.
#
# SCOPE
#   Fires only on comments written through the ADO MCP tool, which by definition means an
#   agent wrote them. The copilot-ado-loop daemon is unaffected: it performs its ADO writes
#   through its own harness client (AzCliAdoClient), never through this tool — the agent was
#   deliberately taken out of the ADO write path. So no loop-session guard is needed here.
#
# NOT COVERED — and this is the gap to remember
#   Structural writes (hyperlinks, state transitions, field and link changes) carry no
#   comment, so this hook cannot mark them. Nothing mechanical can. That case is an ambient
#   rule in CLAUDE.md: follow a structural ADO write with a short comment saying what changed
#   and why. The ADO-533/534 hyperlink backfill is the worked example — a silent structural
#   write, indistinguishable from a Stakeholder edit.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Fail closed without jq: every check below parses the payload with jq, and with no jq they
# would all read empty input and allow the call. type -P (not command -v) so the Windows jq
# shim function in _portable.sh cannot stand in for a missing binary.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by ado-comment-signature: jq is not installed or not on PATH, so this guard cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

SIGNATURE_TEXT="Posted by Claude Code on behalf of Jason Anthony."

input=$(cat)

text=$(printf '%s' "$input" | jq -r '.tool_input.text // empty')
[ -n "$text" ] || exit 0

# Idempotent: an `update` action re-sends existing body text, so never sign twice.
# Only an UNQUOTED signature counts as this comment's own. A signature inside a quote
# belongs to the comment being quoted; skipping on it sent an agent's reply out unsigned,
# and nightshift then read that reply as the Stakeholder's answer. Strip Markdown `>`
# lines and <blockquote> content (innermost first, so nesting works; an unclosed tag
# quotes to the end) before looking. Erring here signs too often, never too rarely.
unquoted=$(printf '%s' "$text" | perl -0777 -pe '
  1 while s{<blockquote\b[^>]*>(?:(?!<blockquote\b).)*?</blockquote>}{}gis;
  s{<blockquote\b.*}{}gis;
  s{^[ \t]*>.*$}{}mg;
')
case "$unquoted" in *"$SIGNATURE_TEXT"*) exit 0 ;; esac

# Close any <blockquote> the body left open, or the footer would land inside the quote:
# a sanitiser that closes it at the end then hides the agent's only signature from
# nightshift, which ignores quoted signatures. Markdown passes raw HTML through, so this
# applies to both formats. Empty when every quote is closed, so the footer is unchanged.
text=$(printf '%s' "$text" | perl -0777 -pe '
  my $open  = () = /<blockquote\b/gi;
  my $close = () = /<\/blockquote\s*>/gi;
  $_ .= "</blockquote>" x ($open - $close) if $open > $close;
')

# The tool accepts Markdown (its default) or Html; emit a separator valid in whichever is set.
format=$(printf '%s' "$input" | jq -r '.tool_input.format // "Markdown"')
if [ "$format" = "Html" ]; then
  signed="$text<br /><br /><hr /><em>$SIGNATURE_TEXT</em>"
else
  signed="$text

---
_${SIGNATURE_TEXT}_"
fi

# Via stdin, not --arg: long comments overflow the Windows command line (see secret-output-guard.sh).
{ printf '%s' "$input" | jq -c '.tool_input'; printf '%s' "$signed" | jq -Rs .; } |
  jq -c -s '{hookSpecificOutput:{hookEventName:"PreToolUse",updatedInput:(.[0] + {text:.[1]})}}'
