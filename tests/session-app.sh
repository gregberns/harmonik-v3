#!/usr/bin/env bash
# tests/session-app.sh — check `hk3 session` on the Herdr desktop app backend
# (HK3_HERDR_BACKEND=app) with a fake claude. Needs hc, herdr-app (window
# open), jq and git. Run from anywhere: tests/session-app.sh
#
# Safety: every label is hk3t-zz<run id>..., unique per run, so two runs do
# not touch each other's terminals. The script ends, removes or renames only a
# terminal that did not exist when it started AND carries this run's label
# (hk3.label=hk3t-zz<run>... or hk3t.test=<run>). It never sends to any other
# terminal.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HK3="$REPO/harmonik-v3"

# The caller's settings beat config.env (lib/hk3.sh), and the caller may run
# inside a Herdr pane or an hc terminal: drop all of them, so no start goes to
# the caller's project prefix, backend, machine or own tab.
for v in $(compgen -e | grep -E '^(HK3_|KEEPER_|HC_|HERDR_)'); do unset "$v"; done

RUN="$(printf '%04x' $((RANDOM % 65536)))"
Z="zz$RUN"
# Terminals that exist now; the script never touches one of them.
BEFORE=" $(hc ls --all --json 2>/dev/null | jq -r '.terminals[]?.address' | tr '\n' ' ') "

work="$(mktemp -d "${TMPDIR:-/tmp}/hk3t-app.XXXXXX")"
work="$(cd "$work" && pwd -P)"
proj="$work/proj"
bin="$work/bin"
log="$work/log"
mkdir -p "$proj/.harmonik-v3" "$bin" "$log"
git -C "$proj" init -q
cat > "$proj/.harmonik-v3/config.env" <<'EOF'
HK3_PROJECT_PREFIX=hk3t
HK3_HERDR_BACKEND=app
EOF
export HK3_PROJECT_DIR="$proj"
# A missing backend switch falls back to the terminal Herdr: keep that in a
# throwaway herdr session, never the operator's.
export HK3_HERDR_SESSION=hk3test

# The fake claude. hc runs programs with the core's environment, not the
# caller's, so the fake finds its log folder from its own path.
cat > "$bin/claude" <<'EOF'
#!/bin/bash
log="$(cd "$(dirname "$0")/../log" && pwd)"
id="${HK3_AGENT_ID:-unnamed}"
{ echo "cwd=$PWD"; printf 'arg %s\n' "$@"; env | grep -E '^(CLAUDE|HK3_|KEEPER_|HARMONIK)' | sort; } > "$log/$id.env.tmp"
mv "$log/$id.env.tmp" "$log/$id.env"
cat "$log/$id.env"
case "$id" in
  *crash*) echo "claude: error: crashed" >&2; exit 1 ;;
  *quit*) exit 0 ;;
esac
trap 'echo ctrl+c >> "$log/$id.keys"' INT
while true; do
  IFS= read -r line; rc=$?
  [[ $rc -gt 128 ]] && continue; [[ $rc -ne 0 ]] && exit 0
  echo "$line" >> "$log/$id.keys"
  [[ "$line" == /exit ]] || continue
  case "$id" in
    *stuck*) ;;
    *dialog*) read -r _; echo enter >> "$log/$id.keys"; exit 0 ;;
    *) exit 0 ;;
  esac
done
EOF
chmod +x "$bin/claude"
export PATH="$bin:$PATH"

# Values the launch must never pass on (the caller's Claude and hk3
# identity), and one it must pass on.
export CLAUDECODE=1 CLAUDE_CODE_CHILD_SESSION=1 CLAUDE_PID=4242 \
  HK3_TEAM=leak HK3_AGENT_ID=leak HK3_AGENT_NAME=leak HK3_ROLE=leak \
  KEEPER_ENABLED=leak HARMONIK_AGENT=leak KEEPER_RESTART_TOKEN_COUNT=777

pass=0 fail=0
ok() { echo "PASS $1"; pass=$((pass + 1)); }
no() { echo "FAIL $1${2:+: $2}"; fail=$((fail + 1)); }
# check <name> <command...>: PASS when the command succeeds.
check() { local n="$1"; shift; if "$@"; then ok "$n"; else no "$n"; fi; }
not() { ! "$@"; }
has() { [[ "$2" == *"$1"* ]]; }  # has <text> <in>

hk3() { "$HK3" "$@"; }

# --- hc helpers -------------------------------------------------------------

terms_all() { hc ls --all --json 2>/dev/null | jq -r '.terminals[]?.address'; }
labels() { hc get "$1" --json 2>/dev/null | jq -c '.labels // {}'; }
label_of() { hc get "$1" --json 2>/dev/null | jq -r --arg k "$2" '.labels[$k] // empty'; }
state_of() { hc get "$1" --json 2>/dev/null | jq -r '.state // empty'; }
# live <label>: the address of the live terminal with hk3.label=<label>.
live() { hc ls --json --label "hk3.label=$1" 2>/dev/null | jq -r '.terminals[]?.address' | head -1; }
# any_term <label>: a terminal with hk3.label=<label>, finished ones too.
any_term() { hc ls --all --json --label "hk3.label=$1" 2>/dev/null | jq -r '.terminals[]?.address' | head -1; }
space_name() { herdr-app ls 2>/dev/null | jq -r --arg s "$1" '.spaces[] | select(.id == $s) | .name'; }
tab_name() { herdr-app ls 2>/dev/null | jq -r --arg t "$1" '.spaces[].tabs[] | select(.id == $t) | .name'; }
space_exists() { [[ -n "$(space_name "$1")" ]]; }
space_tabs() { herdr-app ls 2>/dev/null | jq -r --arg s "$1" '.spaces[] | select(.id == $s) | .tabs | length'; }

# ours <t>: true only for a terminal this run made.
ours() {
  [[ "$BEFORE" != *" $1 "* ]] || return 1
  jq -e --arg p "hk3t-$Z" --arg r "$RUN" \
    '((.["hk3.label"] // "") | startswith($p)) or (.["hk3t.test"] == $r)' <<<"$(labels "$1")" >/dev/null
}
# drop <t>: end and remove one of our terminals; refuse any other.
drop() {
  ours "$1" || { echo "refused: $1 is not a test terminal" >&2; return 1; }
  [[ "$(state_of "$1")" == live ]] && hc kill "$1" >/dev/null 2>&1
  for _ in $(seq 1 20); do [[ "$(state_of "$1")" == live ]] || break; sleep 0.25; done
  hc rm "$1" >/dev/null 2>&1 || true
}
cleanup() {
  local t
  # Background starts may still make terminals: wait for them first.
  wait 2>/dev/null
  for t in $(terms_all); do ours "$t" && drop "$t"; done
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

wait_gone() { # <label> <seconds>
  local i
  for i in $(seq 1 $(($2 * 4))); do [[ -z "$(live "$1")" ]] && return 0; sleep 0.25; done
  return 1
}
wait_file() { # <path> <seconds>
  local i
  for i in $(seq 1 $(($2 * 4))); do [[ -s "$1" ]] && return 0; sleep 0.25; done
  return 1
}
# wait_true <seconds> <command text>: retry the command text (evaluated
# again each time) until it succeeds.
wait_true() {
  local i n=$(($1 * 4)); shift
  for i in $(seq 1 "$n"); do eval "$*" && return 0; sleep 0.25; done
  return 1
}
envfile() { wait_file "$log/$1.env" 3; cat "$log/$1.env" 2>/dev/null; }
keys() { cat "$log/$1.keys" 2>/dev/null; }
# app_term <name> <space id> <tab id> <script>: a terminal like one the
# operator starts in the app, running <script> with hk3 on PATH.
app_term() {
  hc run --bg --json --no-parent --cwd "$proj" --label "hk3t.test=$RUN" \
    --label "herdr.space=$2" --label "herdr.tab=$3" -- \
    /bin/bash -c "export PATH='$PATH' HK3_PROJECT_DIR='$proj'; $4; sleep 300" | jq -r .address
}

echo "run $RUN, labels hk3t-$Z..."

# --- Preflight: the backend switch exists -------------------------------------
# Without it every start would go to the terminal Herdr, so stop here.

out="$(HK3_HERDR_BACKEND=bogus hk3 session tabs 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *HK3_HERDR_BACKEND* ]]; then
  ok "unknown backend value is refused"
else
  no "unknown backend value is refused" "exit $rc: $out"
  echo "The app backend is not there yet; stopping before any start."
  echo "passed $pass, failed $fail"
  exit 1
fi

# --- Only the adapter calls hc and herdr-app ----------------------------------

calls="$(cd "$REPO" && grep -rnwE '(hc|herdr-app)' modules scripts lib harmonik-v3 2>/dev/null |
  grep -v '^modules/session/herdr-app.sh:' | grep -vE ':[0-9]+:\s*#' |
  grep -vE 'source "\$ROOT/modules/session/herdr-app\.sh"' || true)"
check "only modules/session/herdr-app.sh calls hc or herdr-app" test -z "$calls"
[[ -z "$calls" ]] || printf '  %s\n' "$calls"

# --- Start ------------------------------------------------------------------------

A="hk3t-${Z}a"
out="$(hk3 session start --team "${Z}a" --name builder 2>&1)"; rc=$?
check "start --team ${Z}a --name builder exits 0" test $rc -eq 0
[[ $rc -eq 0 ]] || printf '  %s\n' "$out"
check "start reports the label" has "started $A--builder" "$out"
tb="$(live "$A--builder")"
check "builder has a live terminal" test -n "$tb"
sp_a="$(label_of "$tb" herdr.space)"
check "builder carries herdr.space, herdr.tab, hk3.team" \
  jq -e --arg t "$A" '.["herdr.space"] and .["herdr.tab"] and .["hk3.team"] == $t' <<<"$(labels "$tb")" >/dev/null
check "space is named $A" wait_true 3 'test "$(space_name "$sp_a")" = "$A"'
check "tab is named $A--builder" test "$(tab_name "$(label_of "$tb" herdr.tab)")" = "$A--builder"

e="$(envfile "$A--builder")"
check "agent cwd is the project" grep -qx "cwd=$proj" <<<"$e"
check "agent has HK3_TEAM=${Z}a" grep -qx "HK3_TEAM=${Z}a" <<<"$e"
check "agent has HARMONIK_AGENT=$A--builder" grep -qx "HARMONIK_AGENT=$A--builder" <<<"$e"
check "agent has HK3_AGENT_ID=$A--builder" grep -qx "HK3_AGENT_ID=$A--builder" <<<"$e"
check "agent gets KEEPER_RESTART_TOKEN_COUNT=777" grep -qx 'KEEPER_RESTART_TOKEN_COUNT=777' <<<"$e"
# hk3 itself sets HARMONIK_AGENT (the label) and the two CLAUDE_CODE_ values
# allowed here (harmonik-v3).
check "agent has no leaked value" bash -c '! grep -Eq "^(CLAUDECODE|CLAUDE_PID)=|=leak$" <<<"$1" &&
  ! grep -E "^CLAUDE_CODE_" <<<"$1" | grep -vqE "^CLAUDE_CODE_(ENABLE_FUNCTION_HOOKS=1|AUTO_COMPACT_WINDOW=[0-9]+)$"' _ "$e"

out="$(hk3 session start --team "${Z}a" --name tester 2>&1)"; rc=$?
check "second member starts" test $rc -eq 0
tt="$(live "$A--tester")"
check "second member joins space $A" test -n "$tt" -a "$(label_of "$tt" herdr.space)" = "$sp_a"
check "second member has its own tab" test "$(label_of "$tt" herdr.tab)" != "$(label_of "$tb" herdr.tab)"

out="$(hk3 session start --name "${Z}b" 2>&1)"; rc=$?
ts="$(live "hk3t-${Z}b")"
check "solo start gets its own space hk3t-${Z}b" \
  wait_true 3 'test $rc -eq 0 -a -n "$ts" -a "$(space_name "$(label_of "$ts" herdr.space)")" = "hk3t-${Z}b"'

out="$(hk3 session start --team "${Z}a" --name builder 2>&1)"; rc=$?
check "a repeated label is refused" test $rc -eq 1
check "the refused start made no second terminal" \
  test "$(hc ls --json --label "hk3.label=$A--builder" | jq '.terminals | length')" = 1

# A prompt with shell characters, and one over 1024 bytes (the terminal
# backend's typed-line limit).
p1="say \$HOME 'q' \"d\" & done"
p2="$(printf 'long%.0s' $(seq 1 300)) end"
out="$(hk3 session start --team "${Z}a" --name prompt1 --prompt "$p1" 2>&1)"; rc=$?
check "--prompt with shell characters reaches claude verbatim" \
  bash -c 'test "$1" -eq 0 && grep -qxF "arg $2" <<<"$3"' _ $rc "$p1" "$(envfile "$A--prompt1")"
out="$(hk3 session start --team "${Z}a" --name prompt2 --prompt "$p2" 2>&1)"; rc=$?
check "--prompt over 1024 bytes reaches claude" \
  bash -c 'test "$1" -eq 0 && grep -qxF "arg $2" <<<"$3"' _ $rc "$p2" "$(envfile "$A--prompt2")"
out="$(hk3 session start --team "${Z}a" --name role --role general 2>&1)"; rc=$?
check "a valid --role starts" test $rc -eq 0
for n in prompt1 prompt2 role; do hk3 session stop "$A--$n" >/dev/null 2>&1; done

# --- Failed launches ---------------------------------------------------------------

out="$(hk3 session start --name "${Z}crash" 2>&1)"; rc=$?
check "claude crash: start exits 1 with launch failed" bash -c 'test "$1" -eq 1 && [[ "$2" == *"launch failed"* ]]' _ $rc "$out"
check "claude crash: the error shows the agent's output" has crashed "$out"
check "claude crash: no terminal is left" test -z "$(any_term "hk3t-${Z}crash")"

out="$(hk3 session start --name "${Z}quit" 2>&1)"; rc=$?
check "claude exits at once: start exits 1" test $rc -eq 1
check "claude exits at once: no terminal is left" test -z "$(any_term "hk3t-${Z}quit")"

out="$(hk3 session start --name "${Z}role" --role nosuchrole 2>&1)"; rc=$?
check "unknown role: start exits 1 with launch failed" bash -c 'test "$1" -eq 1 && [[ "$2" == *"launch failed"* ]]' _ $rc "$out"
check "unknown role: no terminal is left" test -z "$(any_term "hk3t-${Z}role")"

# --- tabs ---------------------------------------------------------------------------

# A terminal with a label outside the prefix, made by hand.
other="$(hc run --bg --json --no-parent --cwd "$work" --label "hk3t.test=$RUN" \
  --label "hk3.label=${Z}x-other" -- sleep 300 | jq -r .address)"
got="$(hk3 session tabs | grep -F "$Z" | sort | tr '\n' ' ')"
check "session tabs lists the prefixed labels only" \
  test "$got" = "$A--builder $A--tester hk3t-${Z}b "

# A person renames a member's tab: hk3 still finds it by its core label.
herdr-app do tab.rename --id "$(label_of "$tt" herdr.tab)" --name renamed-by-hand >/dev/null 2>&1
check "a renamed tab is still listed by its label" grep -qx "$A--tester" <<<"$(hk3 session tabs)"

# --- Refusals -------------------------------------------------------------------------

out="$(hk3 session stop "${Z}x-other" 2>&1)"; rc=$?
check "stop of a label without the prefix exits 1" test $rc -eq 1
check "... and leaves that terminal live" test "$(state_of "$other")" = live
drop "$other"

out="$(hk3 session stop "hk3t-${Z}nosuch" 2>&1)"; rc=$?
check "stop of an unknown label exits 0 with a notice" \
  bash -c 'test "$1" -eq 0 && [[ "$2" == *"nothing to stop"* ]]' _ $rc "$out"

out="$(cd "$work" && env -u HK3_PROJECT_DIR HK3_HERDR_BACKEND=app "$HK3" session tabs 2>&1)"; rc=$?
check "without a prefix session commands are refused" \
  bash -c 'test "$1" -ne 0 && [[ "$2" == *"project prefix"* ]]' _ $rc "$out"

# --- Stop -------------------------------------------------------------------------------

out="$(hk3 session stop "$A--tester" 2>&1)"; rc=$?
check "stop tester (renamed tab) exits 0" test $rc -eq 0
check "stop sends ctrl+c then /exit" test "$(keys "$A--tester" | tr '\n' ' ')" = "ctrl+c /exit "
check "tester's terminal is gone" wait_gone "$A--tester" 3
check "... and stop leaves no finished terminal" test -z "$(any_term "$A--tester")"
check "space $A stays while builder runs" space_exists "$sp_a"

# The operator names the team's space by hand: a new member keeps that name.
herdr-app do space.rename --id "$sp_a" --name "$A-by-hand" >/dev/null 2>&1
out="$(hk3 session start --team "${Z}a" --name tester 2>&1)"; rc=$?
check "a stopped label starts again" test $rc -eq 0 -a -n "$(live "$A--tester")"
check "... and the space keeps the name set by hand" test "$(space_name "$sp_a")" = "$A-by-hand"
hk3 session stop "$A--tester" >/dev/null 2>&1

out="$(hk3 session start --team "${Z}a" --name dialog 2>&1)" &&
  out="$(hk3 session stop "$A--dialog" 2>&1)"; rc=$?
check "stop of a dialog member sends the extra Enter" \
  test $rc -eq 0 -a "$(keys "$A--dialog" | tail -1)" = enter
check "dialog member is gone" wait_gone "$A--dialog" 3

hk3 session start --team "${Z}a" --name stuck >/dev/null 2>&1
t0=$SECONDS
out="$(hk3 session stop "$A--stuck" 2>&1)"; rc=$?
check "stop of a stuck member waits the grace period" test $rc -eq 0 -a $((SECONDS - t0)) -ge 6
check "... says so" has 'still open after /exit' "$out"
check "... and closes it" wait_gone "$A--stuck" 3

hk3 session stop "$A--builder" >/dev/null 2>&1
check "the last stop closes space $A" wait_true 5 'not space_exists "$sp_a"'

hk3 session stop "hk3t-${Z}b" >/dev/null 2>&1

# --- Stop and start in one team at once ---------------------------------------------------

R="hk3t-${Z}r"
hk3 session start --team "${Z}r" --name a >/dev/null 2>&1
hk3 session stop "$R--a" >/dev/null 2>&1 &
sleep 0.3
still="$(live "$R--a")"
out="$(hk3 session start --team "${Z}r" --name b 2>&1)"; rc=$?
wait
[[ -n "$still" ]] || echo "NOTE the stop ended $R--a before the start looked; the race was not exercised"
trb="$(live "$R--b")"
check "a start while the team's last member stops succeeds" test $rc -eq 0 -a -n "$trb"
check "... in a space named $R" wait_true 3 'test "$(space_name "$(label_of "$trb" herdr.space)")" = "$R"'
hk3 session stop "$R--b" >/dev/null 2>&1

# --- Starts at the same moment ------------------------------------------------------------

C="hk3t-${Z}c"
for n in c1 c2 c3 c4; do hk3 session start --team "${Z}c" --name "$n" >"$log/start-$n.out" 2>&1 & done
wait
spaces="$(for n in c1 c2 c3 c4; do t="$(live "$C--$n")"; [[ -n "$t" ]] && label_of "$t" herdr.space; done | sort -u)"
check "four starts at once all run" test "$(hk3 session tabs | grep -c "^$C--")" = 4
check "... in one space" test -n "$spaces" -a "$(wc -l <<<"$spaces" | tr -d ' ')" = 1
for n in c1 c2 c3 c4; do hk3 session stop "$C--$n" >/dev/null 2>&1; done

# --- label-here and hk3 new agent in an app terminal ------------------------------------------

out="$(hk3 session label-here "hk3t-${Z}l" "hk3t-${Z}l" 2>&1)"; rc=$?
check "label-here outside the app does nothing and exits 0" test $rc -eq 0 -a -z "$out"

L="hk3t-${Z}l"
sp_l="spzz${RUN}l$RANDOM"
tl="$(app_term l "$sp_l" "tbzz${RUN}l1" "\"$HK3\" session label-here $L $L > '$log/lh1.out' 2>&1; echo rc=\$? >> '$log/lh1.out'")"
wait_true 10 grep -q '^rc=' "$log/lh1.out"
check "label-here in the app exits 0" grep -qx 'rc=0' "$log/lh1.out"
check "label-here sets hk3.label" test "$(label_of "$tl" hk3.label)" = "$L"
check "label-here names the tab" wait_true 3 'test "$(tab_name "tbzz${RUN}l1")" = "$L"'
check "label-here names the space of its only tab" wait_true 3 'test "$(space_name "$sp_l")" = "$L"'
check "session tabs lists the labelled terminal" grep -qx "$L" <<<"$(hk3 session tabs)"

# A second tab in that space: label-here names only the tab.
tl2="$(app_term l2 "$sp_l" "tbzz${RUN}l2" "\"$HK3\" session label-here $L--two $L > '$log/lh2.out' 2>&1; echo rc=\$? >> '$log/lh2.out'")"
wait_true 10 grep -q '^rc=' "$log/lh2.out"
check "label-here in a second tab names the tab" wait_true 3 'test "$(tab_name "tbzz${RUN}l2")" = "$L--two"'
check "... and keeps the space name" test "$(space_name "$sp_l")" = "$L"
drop "$tl2"; drop "$tl"

# hk3 new agent, as the operator starts it in the app: the router labels it.
sp_n="spzz${RUN}n$RANDOM"
tn="$(app_term n "$sp_n" "tbzz${RUN}n1" "\"$HK3\" new agent claude --name ${Z}n")"
check "hk3 new agent in the app labels its terminal" wait_true 10 'test "$(label_of "$tn" hk3.label)" = "hk3t-${Z}n"'
check "... and names its space" wait_true 3 'test "$(space_name "$sp_n")" = "hk3t-${Z}n"'
drop "$tn"

echo "NOTE not checked here: a failed tab or space rename (only a warning)."
echo "passed $pass, failed $fail"
[[ $fail -eq 0 ]]
