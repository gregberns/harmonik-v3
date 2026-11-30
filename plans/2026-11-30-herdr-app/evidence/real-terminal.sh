#!/usr/bin/env bash
# A real Claude on the terminal Herdr after the backend change: hk3 session
# start with a first prompt, the agent runs it, hk3 session stop ends it
# through /exit. Throwaway herdr session hk3treal<rand> (deleted at the end)
# in a project Claude already trusts (arg 1); never the operator's default.
set -uo pipefail
PROJ="${1:?project dir}"
WT="${HK3T_WT:-$(cd "$(dirname "$0")/../../.." && pwd -P)}"
for v in $(compgen -e | grep -E '^(HK3_|KEEPER_|HC_|HERDR_)'); do unset "$v"; done
work="$(mktemp -d "${TMPDIR:-/tmp}/hk3t-realterm.XXXXXX")"
ln -s "$WT/harmonik-v3" "$work/hk3"
R="$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"; S="hk3treal$R"
export PATH="$work:$PATH" HK3_PROJECT_DIR="$PROJ" HK3_HERDR_BACKEND=terminal HK3_HERDR_SESSION="$S"
prefix="$(sed -n 's/^HK3_PROJECT_PREFIX=//p' "$PROJ/.harmonik-v3/config.env")"
L="$prefix-zzrt$R" res="$work/ran.out"
pass=0 fail=0
check() { local n="$1"; shift; if "$@"; then echo "PASS $n"; pass=$((pass+1)); else echo "FAIL $n"; fail=$((fail+1)); fi; }
wait_for() { local i; for i in $(seq 1 $(($1*2))); do eval "$2" && return 0; sleep 0.5; done; return 1; }
cleanup() { herdr session stop "$S" >/dev/null 2>&1; herdr session delete "$S" >/dev/null 2>&1; rm -rf "$work"; }
trap cleanup EXIT
echo "herdr session $S, agent $L"

out="$(hk3 session start --name "zzrt$R" --prompt "Run this exact shell command and nothing else, then reply done: echo ran-$R > $res" 2>&1)"; rc=$?
echo "$out" | sed 's/^/  start| /'
check "start exits 0" test $rc -eq 0
check "... in herdr session $S" bash -c '[[ "$1" == *"in herdr session $2"* ]]' _ "$out" "$S"
check "session tabs lists it" bash -c 'hk3 session tabs | grep -qx "$1"' _ "$L"
check "the real Claude ran its first prompt" wait_for 240 'grep -qx "ran-$R" "$res" 2>/dev/null'
sleep 5
out="$(hk3 session stop "$L" 2>&1)"; rc=$?
echo "$out" | sed 's/^/  stop| /'
check "stop exits 0 through /exit" bash -c 'test $1 -eq 0 && [[ "$2" == *"stopped $3"* && "$2" != *"still open after /exit"* ]]' _ $rc "$out" "$L"
check "... tab gone" wait_for 10 '! hk3 session tabs | grep -qx "$L"'
echo "passed $pass, failed $fail"
[[ $fail -eq 0 ]]
