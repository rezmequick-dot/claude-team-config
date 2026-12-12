#!/usr/bin/env bash
#
# PreToolUse/Read|Grep — refuse to load credential-bearing files whole into the transcript.
#
# WHY
#   CLAUDE.md rule 6: never read a file that could hold a credential by structure; select
#   named keys. The Read tool returns the whole file, and Grep with content output returns
#   whole lines, so both bypass the Bash redactor (secret-output-guard.sh). A plist holding
#   CLAUDE_CODE_OAUTH_TOKEN sat in a transcript for eight weeks after one broad read.
#
# BEHAVIOUR
#   Denies Read of .env*, .netrc, .npmrc, .pypirc, credentials(.json), SSH/TLS private keys,
#   and LaunchAgent plists, and Grep in content mode on the same paths. Grep with
#   files_with_matches / count output is allowed. The denial names the safe alternative.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Fail closed without jq: every check below parses the payload with jq, and with no jq they
# would all read empty input and allow the call. type -P (not command -v) so the Windows jq
# shim function in _portable.sh cannot stand in for a missing binary.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by credential-read-guard: jq is not installed or not on PATH, so this guard cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

input=$(cat)
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty')
path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.path // empty')
[ -n "$path" ] || exit 0
# Windows paths arrive as C:\Users\...\.env; the patterns below match on '/'.
path=${path//\\//}
# Match on a normalised copy. NTFS and APFS are case-insensitive, so `.ENV` opens `.env`.
# Windows also ignores trailing dots/spaces (`.env.`) and opens the main stream for
# `.env::$DATA`, so strip those there. (tr, not ${x,,}: macOS ships bash 3.2.)
m=$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')
case "${OSTYPE:-}" in
  msys* | cygwin*)
    [[ "$m" =~ ^(.*/[^/:]*):[^/]*$ ]] && m=${BASH_REMATCH[1]}
    while [[ "$m" == *. || "$m" == *" " ]]; do m=${m%?}; done
    ;;
esac

CRED='(^|/)(\.env(\.[a-z0-9_-]+)?|\.netrc|\.npmrc|\.pypirc|credentials(\.json)?|id_(rsa|ed25519|ecdsa)|[^/]+\.(pem|key|p12|pfx))$|launchagents/[^/]+\.plist$'
[[ "$m" =~ $CRED ]] || exit 0

if [ "$tool" = "Grep" ]; then
  mode=$(printf '%s' "$input" | jq -r '.tool_input.output_mode // "files_with_matches"')
  [ "$mode" = "content" ] || exit 0
fi

# Example files hold placeholders by convention and are safe to read.
[[ "$m" =~ \.(example|sample|template)$ ]] && exit 0

reason="Blocked by credential-read-guard: $path can hold credentials, and $tool would copy it whole into the transcript (CLAUDE.md rule 6). Extract only the named key you need through Bash, reporting presence/length rather than the value: plutil -extract EnvironmentVariables.FOO raw \"$path\" | wc -c, jq '.foo | length' \"$path\", or grep -c '^FOO=' \"$path\"."
jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
