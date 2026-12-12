#!/usr/bin/env bash
# Pipes sample PreToolUse payloads into nightshift-decide-gate.sh and checks the decision.
# Usage: hooks/test-nightshift-decide-gate.sh   (exit 1 on any failure)
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
hook="$here/nightshift-decide-gate.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/batch.json" <<'JSON'
{"version":1,"approvedWords":"answer 3 yes, reject 5","sessionId":"s1","actions":[{"kind":"answer","adoId":652,"expectedRev":7,"text":"Use option B."},{"kind":"reject_spec","adoId":594,"expectedRev":3,"feedback":"Too broad."}]}
JSON
fail=0
check() { # expected(ask|pass) command
  local want=$1 cmd=$2 out got
  out=$(jq -n --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' | "$hook")
  if [ -z "$out" ]; then got=pass; else got=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision'); fi
  if [ "$got" = "$want" ]; then echo "ok   [$want] $cmd"; else echo "FAIL [want $want, got $got] $cmd"; fail=1; fi
}
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }
H=$(sha "$tmp/batch.json")
B="--batch $tmp/batch.json --sha256 $H"
# Positive: must ask
check ask "nightshift decide $B"
check ask "/usr/local/bin/nightshift decide $B"
check ask "npx nightshift decide $B"
check ask "npx -y nightshift@latest decide $B"
check ask "cd /repo && nightshift decide $B"
check ask "echo ready; nightshift decide $B"
check ask "FOO=1 sudo -E nightshift decide $B"
check ask "pnpm dlx nightshift decide $B"
check ask "node ./node_modules/nightshift/dist/cli.js decide $B"
check ask "bash -c \"nightshift decide $B\""
check ask "echo \"\$(nightshift decide $B)\""
check ask "true || nightshift decide $B | tee out.log"
# Negative: must pass through
check pass "grep 'nightshift decide' notes.md"
check pass "echo \"run nightshift decide later\""
check pass "git commit -m 'document nightshift decide'"
check pass "nightshift status"
check pass "nightshift run --once"
check pass "ls hooks && cat README.md"
check pass "git log --grep=decide"
check pass "node scripts/decide.js"
check pass "npx prettier --write ."
check pass "gh issue view 182 --repo org/nightshift"
# Approval binding: must deny
check deny "nightshift decide --batch $tmp/batch.json"
check deny "nightshift decide --batch $tmp/batch.json --sha256 $(printf '0%.0s' {1..64})"
cp "$tmp/batch.json" "$tmp/edited.json"; printf ' ' >>"$tmp/edited.json"
check deny "nightshift decide --batch $tmp/edited.json --sha256 $H"
ln -s "$tmp/batch.json" "$tmp/link.json"
check deny "nightshift decide --batch $tmp/link.json --sha256 $H"
check deny "nightshift decide --batch $tmp/missing.json --sha256 $H"
check deny "nightshift decide --batch \$F --sha256 $H"
head -c 300000 /dev/zero | tr '\0' 'a' >"$tmp/big.json"
check deny "nightshift decide --batch $tmp/big.json --sha256 $(sha "$tmp/big.json")"
printf 'not json' >"$tmp/bad.json"
check deny "nightshift decide --batch $tmp/bad.json --sha256 $(sha "$tmp/bad.json")"
check deny "nightshift decide --sha256 $H"
# Uppercase hex is the same hash
check ask "nightshift decide --batch $tmp/batch.json --sha256 $(printf '%s' "$H" | tr 'a-f' 'A-F')"
# Reason content
r=$(jq -n --arg c "nightshift decide $B" '{tool_input:{command:$c}}' | "$hook" | jq -r '.hookSpecificOutput.permissionDecisionReason')
for needle in "Stakeholder decision batch" "answer 3 yes, reject 5" "ADO-652" "Use option B." "Too broad." "sha256: $H"; do
  if grep -qiF "$needle" <<<"$r"; then echo "ok   reason contains: $needle"; else echo "FAIL reason missing: $needle"; fail=1; fi
done
exit "$fail"
