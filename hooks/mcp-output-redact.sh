#!/usr/bin/env bash
#
# PostToolUse/mcp__.* — redact secrets and PII from MCP tool results before Claude sees them.
#
# WHY
#   secret-output-guard.sh only covers Bash. Browser and connector tools (page text, network
#   logs, API reads) return the same kind of authenticated data, and their results are
#   persisted to the transcript too. CLAUDE.md rule 7.
#
# BEHAVIOUR
#   Runs every string in the tool result through redact-output.pl (--json mode). If anything
#   changed, returns the redacted result as updatedMCPToolOutput so the original never reaches
#   the model. If nothing changed, does nothing.
#
# KNOWN GAPS
#   - Images (screenshots) cannot be redacted. Don't screenshot pages showing secrets.
#   - If redaction fails (unparseable result), the original passes through: blocking every
#     MCP call on a parser error would be worse. The failure is noted to the model.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Without jq this hook cannot read the result, and a PostToolUse hook cannot block it. Say so,
# rather than passing it on silently. type -P: see secret-output-guard.sh.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"mcp-output-redact: jq is not installed or not on PATH, so this tool result was NOT redacted. Do not repeat any secret or personal data it contains, and tell the user to install jq."}}'; exit 0; }

REDACTOR="$HOME/.claude/hooks/redact-output.pl"
input=$(cat)

orig=$(printf '%s' "$input" | jq -c '.tool_response // empty' 2>/dev/null)
[ -n "$orig" ] && [ "$orig" != "null" ] || exit 0

if ! red=$(printf '%s' "$orig" | /usr/bin/perl "$REDACTOR" --json 2>/dev/null); then
  jq -n '{hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:"mcp-output-redact: could not parse this tool result, so it was NOT redacted. Do not repeat any secret or personal data it contains."}}'
  exit 0
fi

# Compare canonical forms so key order alone doesn't count as a change.
[ "$(printf '%s' "$orig" | jq -cS .)" = "$(printf '%s' "$red" | jq -cS .)" ] && exit 0

# Via stdin, not --argjson: large results overflow the Windows command line (see secret-output-guard.sh).
printf '%s' "$red" | jq '{hookSpecificOutput:{hookEventName:"PostToolUse",updatedMCPToolOutput:.}}'
