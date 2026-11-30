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
check "all members share one space" \
  test "$(for l in tester builder builder-2; do label_of "$(live "$TL--$l")" herdr.space; done | sort -u | wc -l | tr -d ' ')" = 1
check "a member sees itself live in its roster" \
  wait_true 5 'grep -qs "^You are $TL--builder-2\." "$log/$TL--builder-2.roster"'

out="$(hk3 crew roster --team "$T" 2>&1)"; rc=$?
check "crew roster shows the members live" \
  bash -c 'test "$1" -eq 0 && [[ $(grep -c "$2--.*live" <<<"$3") -ge 3 ]]' _ $rc "$TL" "$out"
[[ $rc -eq 0 ]] || printf '  %s\n' "$out"

out="$(hk3 crew stop builder-2 --team "$T" 2>&1)"; rc=$?
check "crew stop builder-2 exits 0" test $rc -eq 0
check "... ends it" wait_gone "$TL--builder-2" 3
check "... and takes it off the roster" not grep -q "$TL--builder-2" "$(roster_file "$T")"

out="$(hk3 crew stop --all --team "$T" 2>&1)"; rc=$?
check "crew stop --all exits 0" test $rc -eq 0
check "... ends every member" test -z "$(live "$TL--tester")" -a -z "$(live "$TL--builder")"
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
check "... in one space named $TL" \
  wait_true 3 'test "$(for l in "$TL" "$TL--tester" "$TL--reviewer"; do space_name "$(label_of "$(live "$l")" herdr.space)"; done | sort -u)" = "$TL"'
out="$(hk3 crew stop --all --team "$T" 2>&1)"; rc=$?
check "crew stop --all ends the crew" \
  test $rc -eq 0 -a -z "$(live "$TL")" -a -z "$(live "$TL--tester")" -a -z "$(live "$TL--reviewer")"

# --- A team lead in an app terminal, no backend setting -----------------------------
# The project does not set a backend: the lead's members join the lead's
# own Herdr (the app) and its space.

sed -i '' '/^HK3_HERDR_BACKEND=/d' "$proj/.harmonik-v3/config.env"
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
hk3 session stop "$TL--tester" >/dev/null 2>&1
drop "$tl"

echo "passed $pass, failed $fail"
[[ $fail -eq 0 ]]
