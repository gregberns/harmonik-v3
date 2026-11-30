#!/usr/bin/env bash
# tests/crew-app.sh — check `hk3 crew` on the Herdr desktop app backend with a
# fake claude: add, roster, start from a crew file, stop, and a team lead in
# an app terminal whose members join its space. Needs hc, herdr-app (window
# open), jq, yq and git. Safety rules: tests/app-lib.sh.
set -uo pipefail

# shellcheck source=tests/app-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-lib.sh"
echo "run $RUN, labels hk3t-$Z..."
# The crew checks run outside a session: drop the leak values of app-lib.
unset HK3_TEAM HK3_AGENT_ID HK3_AGENT_NAME HK3_ROLE

# Each member records the roster it sees at its start.
printf '#!/bin/bash\nexec %q crew roster\n' "$HK3" > "$work/roster"
chmod +x "$work/roster"

roster_file() { echo "$proj/.harmonik-v3/teams/$1.yaml"; }
# is_live_row <roster output> <label>: the label's row says live (not "not live").
is_live_row() { awk -F'\t' -v l="  $2" '$1 == l && $3 == "live" {f=1} END {exit !f}' <<<"$1"; }
# one_space <label>...: every label has a live terminal, all in one space id.
one_space() {
  local l t ids=""
  for l in "$@"; do
    t="$(live "$l")"; [[ -n "$t" ]] || return 1
    ids+="$(label_of "$t" herdr.space)"$'\n'
  done
  [[ "$(grep -v '^$' <<<"$ids" | sort -u | wc -l | tr -d ' ')" == 1 ]]
}
# stopped <label>: no terminal of the label, live or finished, is left.
stopped() { test -z "$(any_term "$1")"; }

# --- crew add / roster / stop from outside a session ----------------------------

T="${Z}a" TL="hk3t-${Z}a"
out="$(hk3 crew add tester --team "$T" 2>&1)"; rc=$?
check "crew add tester --team $T exits 0" test $rc -eq 0
[[ $rc -eq 0 ]] || printf '  %s\n' "$out"
tt="$(live "$TL--tester")"
check "the member runs in the app" test -n "$tt"
check "... in space $TL" wait_true 3 'test "$(space_name "$(label_of "$tt" herdr.space)")" = "$TL"'
check "the roster lists it" grep -q "$TL--tester" "$(roster_file "$T")"

out="$(hk3 crew add builder --team "$T" 2>&1)" && out="$(hk3 crew add builder --team "$T" 2>&1)"; rc=$?
check "two builder adds give builder and builder-2" \
  test $rc -eq 0 -a -n "$(live "$TL--builder")" -a -n "$(live "$TL--builder-2")"
check "all members share one space" one_space "$TL--tester" "$TL--builder" "$TL--builder-2"
check "a member sees itself live in its roster" \
  wait_true 15 'is_live_row "$(cat "$log/$TL--builder-2.roster" 2>/dev/null)" "$TL--builder-2"'

out="$(hk3 crew roster --team "$T" 2>&1)"; rc=$?
check "crew roster shows the members live" \
  eval 'test $rc -eq 0 && is_live_row "$out" "$TL--tester" && is_live_row "$out" "$TL--builder" && is_live_row "$out" "$TL--builder-2"'
[[ $rc -eq 0 ]] || printf '  %s\n' "$out"

out="$(hk3 crew stop builder-2 --team "$T" 2>&1)"; rc=$?
check "crew stop builder-2 exits 0" test $rc -eq 0
check "... ends it" wait_gone "$TL--builder-2" 3
check "... through /exit" grep -qx /exit "$log/$TL--builder-2.keys"
check "... leaves no finished terminal" stopped "$TL--builder-2"
check "... and takes it off the roster, keeping the others" \
  eval 'test -f "$(roster_file "$T")" && ! grep -q "$TL--builder-2" "$(roster_file "$T")" && grep -q "$TL--tester" "$(roster_file "$T")" && grep -q "$TL--builder\$" "$(roster_file "$T")"'

out="$(hk3 crew stop --all --team "$T" 2>&1)"; rc=$?
check "crew stop --all exits 0" test $rc -eq 0
check "... ends every member" eval 'wait_gone "$TL--tester" 3 && wait_gone "$TL--builder" 3 && stopped "$TL--tester" && stopped "$TL--builder"'
check "... deletes the roster" test ! -e "$(roster_file "$T")"

# --- crew start from a crew file --------------------------------------------------

mkdir -p "$proj/.harmonik-v3/crews"
cat > "$proj/.harmonik-v3/crews/zzcrew.yaml" <<'EOF'
description: A throwaway test crew.
members:
  - role: general
  - role: tester
  - role: reviewer
EOF
T="${Z}s" TL="hk3t-${Z}s"
out="$(hk3 crew start zzcrew --team "$T" 2>&1)"; rc=$?
check "crew start exits 0" test $rc -eq 0
[[ $rc -eq 0 ]] || printf '  %s\n' "$out"
check "the lead and both members run" \
  test -n "$(live "$TL")" -a -n "$(live "$TL--tester")" -a -n "$(live "$TL--reviewer")"
check "... in one space" one_space "$TL" "$TL--tester" "$TL--reviewer"
check "... named $TL" wait_true 3 'test "$(space_name "$(label_of "$(live "$TL")" herdr.space)")" = "$TL"'
r="$(roster_file "$T")"
check "the roster names the crew, the lead and both roles" \
  eval 'grep -q "crew: zzcrew" "$r" && grep -q "label: $TL\$" "$r" && grep -q "role: tester" "$r" && grep -q "role: reviewer" "$r"'
out="$(hk3 crew stop --all --team "$T" 2>&1)"; rc=$?
check "crew stop --all ends the crew" \
  eval 'test $rc -eq 0 && wait_gone "$TL" 3 && wait_gone "$TL--tester" 3 && wait_gone "$TL--reviewer" 3'
check "... and deletes the roster" test ! -e "$r"

# --- A team lead in an app terminal, no backend setting -----------------------------
# The project does not set a backend: the lead's members join the lead's
# own Herdr (the app) and its space.

grep -v '^HK3_HERDR_BACKEND=' "$proj/.harmonik-v3/config.env" > "$work/config.env"
mv "$work/config.env" "$proj/.harmonik-v3/config.env"
T="${Z}l" TL="hk3t-${Z}l"
sp_l="spzz${RUN}l$RANDOM"
tl="$(app_term lead "$sp_l" "tbzz${RUN}l1" "\"$HK3\" session label-here $TL $TL; HK3_AGENT_ID=$TL HK3_AGENT_NAME=$T HK3_ROLE=general \"$HK3\" crew add tester > '$log/lead-add.out' 2>&1; echo rc=\$? >> '$log/lead-add.out'")"
wait_true 40 grep -qs '^rc=' "$log/lead-add.out"
check "crew add from a lead in the app exits 0" grep -qx 'rc=0' "$log/lead-add.out"
grep -qx 'rc=0' "$log/lead-add.out" || sed 's/^/  /' "$log/lead-add.out"
tm="$(live "$TL--tester")"
check "the member runs in the app" test -n "$tm"
check "... in the lead's space" test "$(label_of "$tm" herdr.space)" = "$sp_l"
check "... and the space keeps the lead's name" test "$(space_name "$sp_l")" = "$TL"
check "the app shows both tabs in the lead's space" wait_true 3 'test "$(space_tabs "$sp_l")" = 2'
check "the roster lists the lead and the member" \
  eval 'grep -q "label: $TL\$" "$(roster_file "$T")" && grep -q "label: $TL--tester\$" "$(roster_file "$T")"'
# The test shell is outside the app, and config.env no longer sets a backend.
HK3_HERDR_BACKEND=app hk3 session stop "$TL--tester" >/dev/null 2>&1; rc=$?
check "session stop of the member (app backend) exits 0 and ends it" eval 'test $rc -eq 0 && wait_gone "$TL--tester" 3'
drop "$tl"

echo "passed $pass, failed $fail"
[[ $fail -eq 0 ]]
