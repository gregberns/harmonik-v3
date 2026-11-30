#!/usr/bin/env bash
# A real-Claude team of two on the app backend: two crew members start in
# one space, a member runs hk3 from inside, and crew stop --all ends both
# through /exit. Throwaway team zzreal<rand> in a project Claude already
# trusts (arg 1), with this worktree's hk3 first on PATH. Never touches
# another team.
set -uo pipefail
PROJ="${1:?project dir}"
WT="$(cd "$(dirname "$0")/../../.." && pwd -P)"
for v in $(compgen -e | grep -E '^(HK3_|KEEPER_|HC_|HERDR_)'); do unset "$v"; done
bin="$(mktemp -d "${TMPDIR:-/tmp}/hk3t-real.XXXXXX")"
ln -s "$WT/harmonik-v3" "$bin/hk3"; ln -s "$WT/harmonik-v3" "$bin/harmonik-v3"
export PATH="$bin:$PATH" HK3_PROJECT_DIR="$PROJ" HK3_HERDR_BACKEND=app
R="$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"; T="zzreal$R"
prefix="$(sed -n 's/^HK3_PROJECT_PREFIX=//p' "$PROJ/.harmonik-v3/config.env")"
TL="$prefix-$T" out_file="$bin/roster.out"
pass=0 fail=0
check() { local n="$1"; shift; if "$@"; then echo "PASS $n"; pass=$((pass+1)); else echo "FAIL $n"; fail=$((fail+1)); fi; }
live() { hc ls --json --label "hk3.label=$1" 2>/dev/null | jq -r 'first(.terminals[]?.address) // empty'; }
screen() { hc read --lines 200 "$(live "$1")" 2>/dev/null; }
wait_for() { local i; for i in $(seq 1 $(($1*2))); do eval "$2" && return 0; sleep 0.5; done; return 1; }
cleanup() {
  hk3 crew stop --all --team "$T" >/dev/null 2>&1
  for l in "$TL--a" "$TL--b"; do t="$(live "$l")"; [[ -n "$t" ]] && hc kill "$t" >/dev/null 2>&1; done
  rm -rf "$bin"
}
trap cleanup EXIT
echo "team $T ($TL), hk3 $WT"

hk3 crew add general --name a --team "$T"; rc_a=$?
hk3 crew add general --name b --team "$T"; rc_b=$?
check "both adds exit 0" test $rc_a -eq 0 -a $rc_b -eq 0
ta="$(live "$TL--a")" tb="$(live "$TL--b")"
check "both run in the app" test -n "$ta" -a -n "$tb"
sa="$(hc get "$ta" --json | jq -r '.labels["herdr.space"]')"
sb="$(hc get "$tb" --json | jq -r '.labels["herdr.space"]')"
check "... in one space" test -n "$sa" -a "$sa" = "$sb"
check "... named $TL" test "$(herdr-app ls | jq -r --arg s "$sa" '.spaces[]|select(.id==$s)|.name')" = "$TL"
# Claude's input box footer: the agent is up, not just launched.
check "a shows Claude" wait_for 90 'screen "$TL--a" | grep -qE "shortcuts|auto mode|bypass permissions"'
check "b shows Claude" wait_for 90 'screen "$TL--b" | grep -qE "shortcuts|auto mode|bypass permissions"'
# Let the onboarding turn finish before typing.
wait_for 180 '! screen "$TL--b" | grep -qE "esc to interrupt"'
hc send "$tb" "Run this exact shell command and nothing else, then reply done: hk3 crew roster > $out_file 2>&1" >/dev/null
sleep 1; hc keys "$tb" Enter >/dev/null
check "b ran hk3 crew roster from inside" wait_for 240 'grep -q "$TL--a" "$out_file" 2>/dev/null'
[[ -f "$out_file" ]] && sed 's/^/  roster| /' "$out_file"
out="$(hk3 crew stop --all --team "$T" 2>&1)"; rc=$?
echo "$out" | sed 's/^/  stop| /'
check "crew stop --all exits 0" test $rc -eq 0
check "... through /exit, no forced close" bash -c '! grep -q "still open after /exit" <<<"$1"' _ "$out"
check "... both gone" wait_for 10 'test -z "$(live "$TL--a")" -a -z "$(live "$TL--b")"'
check "... roster deleted" test ! -e "$PROJ/.harmonik-v3/teams/$T.yaml"
check "... space gone" wait_for 10 'test -z "$(herdr-app ls | jq -r --arg s "$sa" ".spaces[]|select(.id==\$s)|.id")"'
echo "passed $pass, failed $fail"
[[ $fail -eq 0 ]]
