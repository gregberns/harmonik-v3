#!/usr/bin/env bash
# tests/vm-app.sh <project dir> — the app backend on another machine
# (HK3_HERDR_MACHINE), with a real Claude: the Mac starts member a on the
# machine, a adds member b from inside the machine (its own hc, no
# herdr-app there), and crew stop --all from the Mac ends both.
#
# The project and this checkout must have the same path on the machine (a
# Lima VM mounts ~/dev), and Claude on the machine must trust the project.
# Throwaway team zzvm<rand>; touches no other terminal. HK3T_MACHINE picks
# the machine (default vm).
set -uo pipefail
PROJ="${1:?usage: tests/vm-app.sh <project dir>}"
M="${HK3T_MACHINE:-vm}"
WT="$(cd "$(dirname "$0")/.." && pwd -P)"
for v in $(compgen -e | grep -E '^(HK3_|KEEPER_|HC_|HERDR_)'); do unset "$v"; done
# Scratch in the checkout: the machine sees it at the same path.
work="$(mktemp -d "$WT/.hk3t-vm.XXXXXX")"
ln -s "$WT/harmonik-v3" "$work/hk3"
export PATH="$work:$PATH" HK3_PROJECT_DIR="$PROJ" HK3_HERDR_BACKEND=app HK3_HERDR_MACHINE="$M"
R="$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"; T="zzvm$R"
prefix="$(sed -n 's/^HK3_PROJECT_PREFIX=//p' "$PROJ/.harmonik-v3/config.env")"
TL="$prefix-$T"
pass=0 fail=0
check() { local n="$1"; shift; if "$@"; then echo "PASS $n"; pass=$((pass+1)); else echo "FAIL $n"; fail=$((fail+1)); fi; }
live() { hc ls --json --label "hk3.label=$1" 2>/dev/null | jq -r 'first(.terminals[]?.address) // empty'; }
lab() { hc get "$1" --json 2>/dev/null | jq -r --arg k "$2" '.labels[$k] // empty'; }
screen() { hc read --lines 200 "$(live "$1")" 2>/dev/null; }
app_space() { herdr-app ls | jq -c --arg s "$1" '.spaces[] | select(.id == $s) | {name, tabs: [.tabs[].name]}'; }
wait_for() { local i; for i in $(seq 1 $(($1*2))); do eval "$2" && return 0; sleep 0.5; done; return 1; }
cleanup() {
  hk3 crew stop --all --team "$T" >/dev/null 2>&1
  local l t
  for l in "$TL--a" "$TL--b"; do
    for t in $(hc ls --all --json --label "hk3.label=$l" 2>/dev/null | jq -r '.terminals[]?.address'); do
      hc kill "$t" >/dev/null 2>&1; sleep 0.3; hc rm "$t" >/dev/null 2>&1
    done
  done
  rm -rf "$work"
}
trap cleanup EXIT
echo "team $T ($TL) on $M, hk3 $WT"

out="$(hk3 crew add general --name a --team "$T" 2>&1)"; rc=$?
echo "$out" | sed 's/^/  add| /'
check "crew add a exits 0" test $rc -eq 0
ta="$(live "$TL--a")"
check "a runs on $M" test "${ta%%/*}" = "$M"
sp="$(lab "$ta" herdr.space)"
check "the app shows a's space $M/$sp named $TL, tab $TL--a" \
  wait_for 5 'test "$(app_space "$M/$sp")" = "{\"name\":\"$TL\",\"tabs\":[\"$TL--a\"]}"'
check "a shows Claude" wait_for 120 'screen "$TL--a" | grep -qE "shortcuts|auto mode|bypass permissions"'
wait_for 180 '! screen "$TL--a" | grep -qE "esc to interrupt"'

res="$work/add-b.out"
hc send "$ta" "Run this exact shell command and nothing else, then reply done: $WT/harmonik-v3 crew add general --name b > $res 2>&1; echo rc=\$? >> $res" >/dev/null
sleep 1; hc keys "$ta" Enter >/dev/null
check "a added b from inside $M" wait_for 240 'grep -q "^rc=" "$res" 2>/dev/null'
[[ -f "$res" ]] && sed 's/^/  a| /' "$res"
check "... exit 0" grep -qx 'rc=0' "$res"
tb="$(live "$TL--b")"
check "b runs on $M" test "${tb%%/*}" = "$M"
check "... in a's space" test -n "$tb" -a "$(lab "$tb" herdr.space)" = "$sp"
check "the app shows b's tab in that space" \
  wait_for 5 'app_space "$M/$sp" | jq -e ".tabs | length == 2" >/dev/null'

# Lookups by label see every machine: with no machine set, the Mac lists
# and stops a member on the VM.
check "session tabs with no machine set lists b" \
  bash -c 'HK3_HERDR_MACHINE= hk3 session tabs | grep -qx "$1"' _ "$TL--b"
out="$(HK3_HERDR_MACHINE= hk3 session stop "$TL--b" 2>&1)"; rc=$?
echo "$out" | sed 's/^/  stop b| /'
check "session stop b with no machine set exits 0 and ends it" \
  eval 'test $rc -eq 0 && [[ "$out" == *"stopped $TL--b"* ]] && wait_for 10 "test -z \"\$(live $TL--b)\""'

out="$(hk3 crew stop --all --team "$T" 2>&1)"; rc=$?
echo "$out" | sed 's/^/  stop| /'
check "crew stop --all from the Mac exits 0" test $rc -eq 0
check "... through /exit" bash -c '! grep -q "still open after /exit" <<<"$1"' _ "$out"
check "... both gone, no finished terminal left" \
  wait_for 10 'x="$(hc ls --all --json --label "hk3.team=$TL")" && test -z "$(jq -r ".terminals[]?.address" <<<"$x")"'
check "... space gone" wait_for 10 'herdr-app ls >/dev/null && test -z "$(app_space "$M/$sp")"'
check "... roster deleted" test ! -e "$PROJ/.harmonik-v3/teams/$T.yaml"
echo "passed $pass, failed $fail"
[[ $fail -eq 0 ]]
