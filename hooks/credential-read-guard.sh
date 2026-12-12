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
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null || true

input=$(cat)
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty')
path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.path // empty')
[ -n "$path" ] || exit 0
# Windows paths arrive as C:\Users\...\.env; the patterns below match on '/'.
path=${path//\\//}

CRED='(^|/)(\.env(\.[A-Za-z0-9_-]+)?|\.netrc|\.npmrc|\.pypirc|credentials(\.json)?|id_(rsa|ed25519|ecdsa)|[^/]+\.(pem|key|p12|pfx))$|LaunchAgents/[^/]+\.plist$'
[[ "$path" =~ $CRED ]] || exit 0

if [ "$tool" = "Grep" ]; then
  mode=$(printf '%s' "$input" | jq -r '.tool_input.output_mode // "files_with_matches"')
  [ "$mode" = "content" ] || exit 0
fi

# Example files hold placeholders by convention and are safe to read.
[[ "$path" =~ \.(example|sample|template)$ ]] && exit 0

reason="Blocked by credential-read-guard: $path can hold credentials, and $tool would copy it whole into the transcript (CLAUDE.md rule 6). Extract only the named key you need through Bash, reporting presence/length rather than the value: plutil -extract EnvironmentVariables.FOO raw \"$path\" | wc -c, jq '.foo | length' \"$path\", or grep -c '^FOO=' \"$path\"."
jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
