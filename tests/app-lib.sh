# tests/app-lib.sh — setup and helpers for the Herdr desktop app checks
# (session-app.sh, crew-app.sh). Source it from bash with set -uo pipefail.
#
# Safety: every label is hk3t-zz<run id>..., unique per run, so two runs do
# not touch each other's terminals. ours/drop/cleanup end, remove or rename
# only a terminal that did not exist when the run started AND carries this
# run's label (hk3.label=hk3t-zz<run>... or hk3t.test=<run>).
#
# Gives: REPO HK3 RUN Z work proj bin log, a scratch project with prefix
# hk3t and HK3_HERDR_BACKEND=app, the fake claude first on PATH, the leak
# values exported, check/ok/no/not/has, the hc helpers, and the EXIT trap.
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
# crew-app.sh: what a member sees at its start.
[[ -x "$log/../roster" ]] && "$log/../roster" > "$log/$id.roster" 2>&1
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
# A check that falls back to the terminal backend starts herdr session
# hk3test; remove it at the end when this run made it.
had_hk3test=0
herdr session list 2>/dev/null | grep -q '^hk3test ' && had_hk3test=1
cleanup() {
  local t
  # Background starts may still make terminals: wait for them first.
  wait 2>/dev/null
  for t in $(terms_all); do ours "$t" && drop "$t"; done
  if [[ $had_hk3test == 0 ]]; then
    herdr session stop hk3test >/dev/null 2>&1
    herdr session delete hk3test >/dev/null 2>&1
  fi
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
# operator starts in the app, running <script> with hk3 on PATH. The core's
# environment is not the test's: clear any hk3 or herdr value it carries, so
# HERDR_ENV can never send the script's hk3 to the operator's terminal Herdr.
app_term() {
  hc run --bg --json --no-parent --cwd "$proj" --label "hk3t.test=$RUN" \
    --label "herdr.space=$2" --label "herdr.tab=$3" -- \
    /bin/bash -c "for v in \$(compgen -e | grep -E '^(HK3_|KEEPER_|HERDR_)'); do unset \$v; done
      export PATH='$PATH' HK3_PROJECT_DIR='$proj' HK3_HERDR_SESSION=hk3test; $4; sleep 300" | jq -r .address
}

