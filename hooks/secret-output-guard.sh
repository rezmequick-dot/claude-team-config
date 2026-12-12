#!/usr/bin/env bash
#
# PreToolUse/Bash — keep secrets and personal data out of tool output, and so out of the
# transcript that Claude Code persists to ~/.claude/projects/*.jsonl.
#
# WHY
#   Written rules ("never print a secret", CLAUDE.md Token and Secret Handling) depend on the
#   model remembering them, and twice on 2026-12-08 it did not: a network sniffer printed raw
#   authenticated API responses, putting the Stakeholder's address, phone, birthday, a sign-in
#   code and an access token into the transcript. This hook does not rely on memory.
#
# BEHAVIOUR
#   1. DENY, with the safe alternative, commands whose whole purpose is printing a secret that
#      has no recognisable shape (so redaction could not catch it): keychain -w/-g to stdout,
#      printenv/env/export -p dumps, echoing a $*TOKEN/*SECRET/... variable, and dumping known
#      credential files (.env, LaunchAgent plists, .netrc, keys, credentials.json).
#   2. REWRITE every other command so its stdout+stderr stream through redact-output.pl, which
#      removes secrets by shape and PII by key. The original command runs unchanged inside
#      (base64-carried, so quoting and heredocs survive); exit status and working directory
#      are preserved.
#
# NO BYPASS
#   There is deliberately no env var or flag to turn this off. If redaction mangles output you
#   genuinely need, write it to a file and inspect named fields from there.
#
# KNOWN GAPS
#   - Only Bash. Read/Grep of credential files is handled by credential-read-guard.sh. MCP tool
#     output (browser page text, network logs) is not redacted; CLAUDE.md rule 7 covers it.
#   - Shapeless secrets printed some way this hook does not recognise still pass through.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Fail closed without jq: every check below parses the payload with jq, and with no jq they
# would all read empty input and allow the call. type -P (not command -v) so the Windows jq
# shim function in _portable.sh cannot stand in for a missing binary.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by secret-output-guard: jq is not installed or not on PATH, so this guard cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

REDACTOR="$HOME/.claude/hooks/redact-output.pl"

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
[ -n "$cmd" ] || exit 0

deny() {
  jq -n --arg r "Blocked by secret-output-guard: $1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

SP='[[:space:]]'
START="(^|[;&|(\`]|$SP)"

# 1a. Keychain value printed to stdout. Allowed only when consumed: captured by $(...), piped,
#     or redirected.
if [[ "$cmd" =~ security${SP}+find-(generic|internet)-password ]] && [[ "$cmd" =~ ${SP}-[a-zA-Z]*[wg]([[:space:]]|$) ]]; then
  CAPTURED="\\\$\\(${SP}*security"
  CONSUMED='find-(generic|internet)-password[^|>]*[|>]'
  if ! [[ "$cmd" =~ $CAPTURED ]] && ! [[ "$cmd" =~ $CONSUMED ]]; then
    deny "this prints a keychain secret into the transcript. Consume it instead: pipe it into a check that reports only length/prefix/hash, or capture it with \$(...) and pass it on without echoing."
  fi
fi

# 1b. Whole-environment dumps.
if [[ "$cmd" =~ ${START}(printenv|env|export${SP}+-p|set)${SP}*($|[;&|]) ]]; then
  deny "dumping the environment prints every token in it. Test one named variable instead, e.g. echo \"\${FOO:+set}\" or echo \"\${#FOO}\"."
fi

# 1c. Echoing a secret-named variable's value. ${VAR:+...} and ${#VAR} are fine.
stripped=$(printf '%s' "$cmd" | sed -E 's/\$\{#[A-Za-z_][A-Za-z0-9_]*\}//g; s/\$\{[A-Za-z_][A-Za-z0-9_]*:\+[^}]*\}//g')
SECRET_VAR='\$\{?[A-Za-z_]*(TOKEN|SECRET|PASSWORD|PASSWD|_PAT|PAT_|API_KEY|APIKEY|WEBHOOK|PRIVATE_KEY|CREDENTIAL)[A-Za-z0-9_]*'
if [[ "$stripped" =~ ${START}(echo|printf|print)${SP}[^\;\&\|]*${SECRET_VAR} ]]; then
  deny "this echoes a secret-named variable. Report presence or length only: echo \"\${VAR:+set}\" or echo \"\${#VAR}\"."
fi

# 1d. Dumping a credential-bearing file with a text tool (CLAUDE.md rule 6).
CRED_FILE='(\.env(\.[A-Za-z0-9_-]+)?|\.netrc|\.npmrc|\.pypirc|credentials(\.json)?|id_(rsa|ed25519|ecdsa)|[A-Za-z0-9_-]+\.(pem|key|p12|pfx)|LaunchAgents/[^[:space:]]+\.plist)'
if [[ "$cmd" =~ ${START}(cat|less|more|head|tail|bat|strings|xxd|od|grep|egrep|rg|sed|awk|cut|sort|uniq|nl)${SP}[^\;\&\|]*${CRED_FILE}([[:space:]\"\']|$) ]]; then
  # Counting or listing is harmless.
  if ! [[ "$cmd" =~ (grep|rg)${SP}+-[a-zA-Z]*[clL] ]]; then
    deny "this reads a credential-bearing file as raw text (CLAUDE.md rule 6). Extract only the named key you need: plutil -extract EnvironmentVariables.FOO raw <plist> | wc -c, jq '.foo | length', or grep -c '^FOO=' .env."
  fi
fi

# 2. Rewrite: run the original command with all output streamed through the redactor.
[ -r "$REDACTOR" ] || deny "redactor $REDACTOR is missing; refusing to run unredacted."
[[ "$cmd" == *__zr_d* ]] && exit 0   # already wrapped

b64=$(printf '%s' "$cmd" | base64 | tr -d '\n')
wrapped="__zr_d=\$(mktemp \"\${TMPDIR:-/tmp}/zr.XXXXXX\"); setopt pipefail 2>/dev/null || set -o pipefail
{ eval \"\$(printf %s '$b64' | base64 --decode)\"; __zr_rc=\$?; pwd >| \"\$__zr_d\" 2>/dev/null; exit \$__zr_rc; } 2>&1 | /usr/bin/perl '$REDACTOR'
__zr_rc=\$?; [ -s \"\$__zr_d\" ] && cd \"\$(cat \"\$__zr_d\")\" 2>/dev/null; rm -f \"\$__zr_d\"; (exit \$__zr_rc)"

# Values go to jq on stdin, never as --arg/--argjson: a native Windows jq.exe fails with
# "Argument list too long" past ~32 KB, the hook then prints nothing, and the command runs
# unredacted (fail-open).
{ printf '%s' "$input" | jq -c '.tool_input'; printf '%s' "$wrapped" | jq -Rs .; } |
  jq -s '{hookSpecificOutput:{hookEventName:"PreToolUse",updatedInput:(.[0] + {command:.[1]})}}'
