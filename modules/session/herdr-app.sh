# modules/session/herdr-app.sh — the Herdr desktop app adapter. The only file
# in hk3 that calls hc (herdr-core, which runs the terminals) or herdr-app
# (the window, which shows them in spaces and tabs). It gives the operations
# of herdr.sh; callers name tabs and spaces by label.
#
# A member is one hc terminal. Its core labels are the record:
#   hk3.label=<label>         found by this label, so a renamed tab still works
#   hk3.team=<team label>     its team; a new member joins that space
#   herdr.space, herdr.tab    the app shows the terminal in this space and tab
# The app closes a tab when its terminal's program exits, and a space with
# its last tab. A finished terminal stays readable (hc read) until hc rm.
#
# hc run gives a program the core's environment, not the caller's, so
# open_agent passes the caller's PATH; the launch passes the settings.
#
# HK3_HERDR_MACHINE=<m> (hc machine ls) runs the agents on machine <m>: hc run
# --on <m>, through a login shell so the machine's own PATH finds hk3 and
# claude. The project and hk3 must have the same path there (a Lima VM mounts
# ~/dev). Addresses are <m>/tN, and the app shows that machine's spaces and
# tabs as <m>/<id> (the labels hold the bare id). An agent runs on its own
# machine, so the launch gives it HK3_HERDR_MACHINE empty (session/main).
#
# Requires hc and jq. Without herdr-app (an agent's hk3 on the VM, where only
# hc runs) the agents still start in their team's space; only the window
# names are skipped, so a new tab shows its number.
MACHINE="${HK3_HERDR_MACHINE:-}"

# Lines of history hc read returns above the screen: Claude's own screen
# can push the launch line off the visible part.
READ_LINES=2000

# _app_read <t>: the terminal's screen and history.
_app_read() { hc read --lines "$READ_LINES" "$1" 2>/dev/null || true; }

_app_rand() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }

# _app_id <id> [<address>]: the window's id of a space or tab of the
# terminal at <address> (default: one on MACHINE).
_app_id() {
  local m="$MACHINE"
  [[ $# -lt 2 ]] || { m=""; [[ "$2" != */* ]] || m="${2%%/*}"; }
  echo "${m:+$m/}$1"
}

# _app_window: true when herdr-app runs here.
_app_window() { command -v herdr-app >/dev/null; }

# jq filter: the terminals of MACHINE (local addresses have no machine/).
# Only the team's space is chosen per machine. Every lookup by label sees
# all machines this core sees, so a team on two machines keeps its roster
# and a label stays unique across them. (An agent on the VM sees only the
# VM's core: keep a team on one machine.)
_APP_ON='select(if $m == "" then (.address | contains("/") | not) else (.address | startswith($m + "/")) end)'

# _app_get <t> <key>: the value of one label of terminal <t>, or nothing.
_app_get() {
  hc get "$1" --json 2>/dev/null | jq -r --arg k "$2" '.labels[$k] // empty' 2>/dev/null || true
}

# _app_live <label>: the live terminal with hk3.label=<label>, or nothing.
_app_live() {
  hc ls --json --label "hk3.label=$1" 2>/dev/null |
    jq -r 'first(.terminals[]?.address) // empty' 2>/dev/null || true
}

# _app_term <label>: the live terminal with the label, else the last finished
# one (its output stays readable).
_app_term() {
  hc ls --all --json --label "hk3.label=$1" 2>/dev/null |
    jq -r '[.terminals[]?] | ((map(select(.state == "live")) | first) // last) | .address // empty' 2>/dev/null || true
}

# _app_finished <label>: every finished terminal with the label.
_app_finished() {
  hc ls --all --json --label "hk3.label=$1" 2>/dev/null |
    jq -r '.terminals[]? | select(.state != "live") | .address' 2>/dev/null || true
}

# _app_ended <t> <seconds>: wait until terminal <t> is no longer live.
_app_ended() {
  local i
  for i in $(seq 1 $(($2 * 4))); do
    [[ "$(hc get "$1" --json 2>/dev/null | jq -r '.state // empty')" != live ]] && return 0
    sleep 0.25
  done
  return 1
}

# _app_do <command> <args...>: a herdr-app command; on failure print its
# error and return 1.
_app_do() {
  local out
  if out="$(herdr-app do "$@" 2>&1)" && ! jq -e '.error? // empty' <<<"$out" >/dev/null 2>&1; then
    return 0
  fi
  echo "hk3: herdr-app $1: $out" >&2
  return 1
}

# _app_rename <tab.rename|space.rename> <id> <name>: name a tab or space.
# The window may show a new terminal a moment after hc run, so retry for a
# second. A failed rename is a warning: the agent runs either way.
_app_rename() {
  local i
  _app_window || return 0
  for i in 1 2 3 4; do
    herdr-app do "$1" --id "$2" --name "$3" >/dev/null 2>&1 && return 0
    sleep 0.25
  done
  _app_do "$1" --id "$2" --name "$3" ||
    echo "hk3: warning: could not name ${1%%.*} $2 $3 in the Herdr app; the agent runs" >&2
  return 0
}

ensure_server() {
  command -v hc >/dev/null || die "hc (herdr-core) not found on PATH"
  _app_window ||
    echo "hk3: note: herdr-app is not on this machine; the agent starts in its team's space, and its tab shows a number, not its label" >&2
}

# tab_labels: the hk3.label of every live terminal (hc ls shows no labels,
# so each terminal is read).
tab_labels() {
  local t
  for t in $(hc ls --json 2>/dev/null | jq -r '.terminals[]?.address' 2>/dev/null); do
    _app_get "$t" hk3.label
  done | grep -v '^$' || true
}

tab_exists() {
  [[ -n "$(_app_live "$1")" ]]
}

# open_agent <team label> <label> <cwd> <argv...>: run argv in a new tab of
# the team's space (a new space when no live member has one).
open_agent() {
  local team="$1" label="$2" cwd="$3" t space="" shown tab out
  shift 3
  # A finished terminal of a stopped or failed agent would answer
  # wait_output for the new one.
  for t in $(_app_finished "$label"); do hc rm "$t" >/dev/null 2>&1 || true; done
  # A space belongs to one machine: join a member on MACHINE only.
  t="$(hc ls --json --label "hk3.team=$team" 2>/dev/null |
    jq -r --arg m "$MACHINE" "first(.terminals[]? | $_APP_ON | .address) // empty" 2>/dev/null || true)"
  [[ -n "$t" ]] && space="$(_app_get "$t" herdr.space)"
  [[ -n "$space" ]] || space="sp$(_app_rand)"
  shown="$(herdr-app ls 2>/dev/null | jq -r --arg s "$(_app_id "$space")" 'first(.spaces[]? | select(.id == $s) | .id) // empty' 2>/dev/null || true)"
  tab="tb$(_app_rand)"
  # The core's environment may carry a terminal Herdr pane's HERDR_* values
  # (a core started from one): an agent with them would rename that pane.
  local no_herdr='for v in $(compgen -e); do [[ $v == HERDR_* ]] && unset "$v"; done; exec "$@"'
  local on=() run=(/usr/bin/env "PATH=$PATH" /bin/bash -c "$no_herdr" hk3-app)
  # On another machine the caller's PATH means nothing: use its login shell's.
  [[ -z "$MACHINE" ]] || { on=(--on "$MACHINE"); run=(bash -lc "$no_herdr" hk3-login); }
  out="$(hc run ${on[@]+"${on[@]}"} --bg --json --keep --no-parent --cwd "$cwd" \
    --label "herdr.space=$space" --label "herdr.tab=$tab" \
    --label "hk3.label=$label" --label "hk3.team=$team" \
    -- "${run[@]}" "$@" 2>&1)" || { echo "hk3: hc run: $out" >&2; return 1; }
  _app_rename tab.rename "$(_app_id "$tab")" "$label"
  # Name only a space the window did not show before: a new one, or one whose
  # last member closed it since the lookup (hc then made a new, unnamed
  # space with the same id). A space the window shows keeps its name.
  [[ -n "$shown" ]] || _app_rename space.rename "$(_app_id "$space")" "$team"
}

type_line() {
  local t
  t="$(_app_live "$1")"
  [[ -n "$t" ]] || { echo "hk3: no Herdr app tab $1" >&2; return 1; }
  hc send "$t" "$2" >/dev/null
}

send_keys() {
  local t
  t="$(_app_live "$1")"
  [[ -n "$t" ]] || { echo "hk3: no Herdr app tab $1" >&2; return 1; }
  shift
  hc keys "$t" "$@" >/dev/null
}

# wait_output <label> <regex> <seconds>: poll the terminal's output (hc wait
# matches only plain text printed after it starts) until a line matches the
# extended regex; print the line. A failed launch exits right after its
# line, so on that line wait for the terminal to end: callers then see the
# tab gone, as it is a moment later.
wait_output() {
  local i t out line
  for i in $(seq 1 $(($3 * 4))); do
    t="$(_app_term "$1")"
    # Read all, then match: grep -m1 in the pipe could end hc read early.
    [[ -n "$t" ]] && out="$(_app_read "$t")" || out=""
    if line="$(grep -E -m1 -- "$2" <<<"$out")"; then
      [[ "$line" == *"launch failed"* ]] && _app_ended "$t" 2
      printf '%s\n' "$line"
      return 0
    fi
    sleep 0.25
  done
  return 1
}

# gone_output <label>: the last lines of a finished agent, then remove it.
gone_output() {
  local t lines
  for t in $(_app_finished "$1"); do
    lines="$(_app_read "$t" | grep -v '^[[:space:]]*$' | tail -5 | paste -sd '|' - | sed 's/|/ | /g' || true)"
    hc rm "$t" >/dev/null 2>&1 || true
  done
  [[ -z "${lines:-}" ]] || printf '; its output: %s' "$lines"
}

# close_tab <label>: close the tab (which ends its terminal); a tab already
# gone is success. Without the window, end the terminal itself.
close_tab() {
  local t tab
  t="$(_app_live "$1")"
  [[ -n "$t" ]] || return 0
  tab="$(_app_get "$t" herdr.tab)"
  [[ -n "$tab" ]] && _app_window && _app_do tab.close --id "$(_app_id "$tab" "$t")" --confirmed true 2>/dev/null && _app_ended "$t" 2 && return 0
  hc kill "$t" >/dev/null 2>&1 || true
  _app_ended "$t" 2 || { echo "hk3: hc kill $t: still running" >&2; return 1; }
}

# forget_tab <label>: remove the finished terminals of a stopped agent.
forget_tab() {
  local t
  for t in $(_app_finished "$1"); do hc rm "$t" >/dev/null 2>&1 || true; done
}

view_hint() {
  echo "the Herdr app (herdr-app), one space per team${MACHINE:+, machine $MACHINE}"
}
where_text() { echo "the Herdr app${MACHINE:+ on machine $MACHINE}"; }
team_word() { echo space; }
lock_name() { echo "app${MACHINE:+-$MACHINE}"; }

# label_here <label> <team label>: label the hc terminal this process runs in
# (HC_TERMINAL_ID), name its tab, and its space too when that tab is the
# space's only one (a shared space keeps its name). Outside an hc terminal
# it does nothing.
label_here() {
  [[ -n "${HC_TERMINAL_ID:-}" ]] || return 0
  local t="$HC_TERMINAL_ID" out tab space tabs
  out="$(hc label "$t" "hk3.label=$1" "hk3.team=$2" 2>&1)" || { echo "hk3: hc label: $out" >&2; return 1; }
  tab="$(_app_get "$t" herdr.tab)"
  space="$(_app_get "$t" herdr.space)"
  # A terminal outside the app's spaces has no tab to name.
  [[ -n "$tab" && -n "$space" ]] && _app_window || return 0
  _app_rename tab.rename "$tab" "$1"
  tabs="$(herdr-app ls 2>/dev/null |
    jq --arg s "$space" '[.spaces[] | select(.id == $s) | .tabs[]] | length' 2>/dev/null || true)"
  [[ "$tabs" == 1 ]] || return 0
  _app_rename space.rename "$space" "$2"
}
