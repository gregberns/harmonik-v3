#!/usr/bin/env bash
# Regression smoke of hk3 session on the terminal Herdr after the backend
# switch. Throwaway herdr session hk3tindia, prefix oc, scratch repo.
set -uo pipefail
REPO=~/dev/harmonik-v3.worktrees/herdr-app
HK3="$REPO/harmonik-v3"
for v in $(compgen -e | grep -E '^(HK3_|KEEPER_|HC_|HERDR_)'); do unset "$v"; done
SESS=hk3tindia
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hk3t-term.XXXXXX")" && pwd -P)"
proj="$work/proj" bin="$work/bin" log="$work/log" zdot="$work/zdot"
mkdir -p "$proj/.harmonik-v3" "$bin" "$log" "$zdot"
git -C "$proj" init -q
echo HK3_PROJECT_PREFIX=oc > "$proj/.harmonik-v3/config.env"
cat > "$bin/claude" <<'EOF'
#!/bin/bash
id="${HK3_AGENT_ID:-unnamed}"
{ echo "cwd=$PWD"; printf 'arg %s\n' "$@"; env | grep -E '^(CLAUDE|HK3_|KEEPER_|HARMONIK)' | sort; } > "$FAKE_LOG/$id.env"
cat "$FAKE_LOG/$id.env"
case "$id" in
  *crash*) echo "claude: error: crashed" >&2; exit 1 ;;
  *quit*) exit 0 ;;
esac
trap 'echo ctrl+c >> "$FAKE_LOG/$id.keys"' INT
while true; do
  IFS= read -r line; rc=$?
  [[ $rc -gt 128 ]] && continue; [[ $rc -ne 0 ]] && exit 0
  echo "$line" >> "$FAKE_LOG/$id.keys"
  [[ "$line" == /exit ]] || continue
  case "$id" in
    *stuck*) ;;
    *dialog*) read -r _; echo enter >> "$FAKE_LOG/$id.keys"; exit 0 ;;
    *) exit 0 ;;
  esac
done
EOF
chmod +x "$bin/claude"
printf 'export PATH=%q:$PATH FAKE_LOG=%q\n' "$bin" "$log" > "$zdot/.zprofile"
export ZDOTDIR="$zdot" PATH="$bin:$PATH" FAKE_LOG="$log" HK3_HERDR_SESSION=$SESS HK3_PROJECT_DIR="$proj"
export HK3_TEAM=leak HK3_AGENT_ID=leak KEEPER_ENABLED=leak HARMONIK_AGENT=leak KEEPER_RESTART_TOKEN_COUNT=777
cleanup() { herdr session stop $SESS >/dev/null 2>&1; herdr session delete $SESS >/dev/null 2>&1; rm -rf "$work"; }
trap cleanup EXIT
pass=0 fail=0
check() { local n="$1"; shift; if "$@"; then echo "PASS $n"; pass=$((pass+1)); else echo "FAIL $n"; fail=$((fail+1)); fi; }
hk3() { "$HK3" "$@"; }
tabs() { herdr --session $SESS tab list 2>/dev/null | jq -r '.result.tabs[]?.label'; }
wss() { herdr --session $SESS workspace list 2>/dev/null | jq -r '.result.workspaces[]?.label'; }

out="$(hk3 session start --team alpha --name builder 2>&1)"; rc=$?
check "start member" test $rc -eq 0; [[ $rc -eq 0 ]] || echo "$out"
check "message names herdr session" grep -q "started oc-alpha--builder in herdr session $SESS, workspace oc-alpha" <<<"$out"
e="$(cat "$log/oc-alpha--builder.env" 2>/dev/null)"
check "env: team, id, 777, cwd" bash -c 'grep -qx HK3_TEAM=alpha <<<"$1" && grep -qx HK3_AGENT_ID=oc-alpha--builder <<<"$1" && grep -qx KEEPER_RESTART_TOKEN_COUNT=777 <<<"$1" && grep -qx "cwd=$2" <<<"$1" && ! grep -q "=leak$" <<<"$1"' _ "$e" "$proj"
hk3 session start --team alpha --name tester >/dev/null 2>&1
hk3 session start --name bravo >/dev/null 2>&1
check "tabs" test "$(hk3 session tabs | sort | tr '\n' ' ')" = "oc-alpha--builder oc-alpha--tester oc-bravo "
check "workspaces" test "$(wss | sort | tr '\n' ' ')" = "oc-alpha oc-bravo "
p="say \$HOME 'q' \"d\" & done"
hk3 session start --team alpha --name prompt1 --prompt "$p" >/dev/null 2>&1
check "prompt verbatim" grep -qxF "arg $p" "$log/oc-alpha--prompt1.env"
hk3 session start --team alpha --name builder >/dev/null 2>&1; rc=$?
check "repeat refused" test $rc -eq 1
out="$(hk3 session start --name crash 2>&1)"; rc=$?
check "crash: exit 1, tab stays open" bash -c 'test $1 -eq 1 && [[ "$2" == *"launch failed"*"its tab stays open"* ]]' _ $rc "$out"
out="$(hk3 session start --name quit 2>&1)"; rc=$?
check "quit: tab closed message" bash -c 'test $1 -eq 1 && [[ "$2" == *"its tab closed right after the launch" ]]' _ $rc "$out"
hk3 session stop oc-crash >/dev/null 2>&1
out="$(hk3 session stop oc-alpha--tester 2>&1)"; rc=$?
check "stop sends ctrl+c /exit" test $rc -eq 0 -a "$(tr '\n' ' ' < "$log/oc-alpha--tester.keys")" = "ctrl+c /exit "
hk3 session start --team alpha --name dialog >/dev/null 2>&1
hk3 session stop oc-alpha--dialog >/dev/null 2>&1
check "dialog extra enter" test "$(tail -1 "$log/oc-alpha--dialog.keys")" = enter
hk3 session start --team alpha --name stuck >/dev/null 2>&1
out="$(hk3 session stop oc-alpha--stuck 2>&1)"
check "stuck closed" bash -c '[[ "$1" == *"still open after /exit"* ]] && ! grep -qx oc-alpha--stuck <<<"$2"' _ "$out" "$(tabs)"
out="$(hk3 session stop oc-nosuch 2>&1)"; rc=$?
check "unknown stop notice" bash -c 'test $1 -eq 0 && [[ "$2" == *"no tab oc-nosuch in herdr session"* ]]' _ $rc "$out"
for l in oc-alpha--builder oc-alpha--prompt1 oc-bravo; do hk3 session stop $l >/dev/null 2>&1; done
check "workspaces gone" test -z "$(wss | grep oc- || true)"
check "label-here outside herdr" bash -c 'out="$("$1" session label-here a b 2>&1)" && test -z "$out"' _ "$HK3"
echo "passed $pass, failed $fail"
