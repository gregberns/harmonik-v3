# modules/session/herdr.sh — the herdr adapter. The only file in hk3 that
# calls herdr. Callers name tabs and workspaces by label; herdr ids, JSON
# shapes and flags stay in this file. Replacing herdr means rewriting this
# file and nothing else.
#
# Every call names the herdr session ($HK3_HERDR_SESSION) explicitly, so the
# same command works from a plain terminal or from a pane inside herdr. ids
# are looked up by label on every call and never kept: herdr never reuses
# them.
#
# Operations:
#   ensure_server [<command prefix>...]   start the server if it is not running
#   tab_labels                            every tab label, one per line
#   tab_exists <label>
#   open_agent <team label> <label> <cwd> <argv...>
#                                         a new tab in the team's workspace
#                                         that runs argv and closes when it
#                                         exits 0
#   type_line <label> <text>              type text, then Enter
#   send_keys <label> <key>...            keys such as ctrl+c, enter
#   wait_output <label> <regex> <seconds> print the first output line matching
#   close_tab <label>
#   forget_tab <label>                    drop what is left of a closed tab
#   gone_output <label>                   what is left of an agent whose tab
#                                         closed, as text after "; "
#   view_hint                             how the operator views the tabs
#   where_text                            "herdr session <name>", for messages
#   team_word                             what a team is called here
#   lock_name                             one start lock per name
#   label_here <label> <workspace label>  name the tab this process runs in
#
# Requires herdr and jq.

_herdr() { herdr --session "$HK3_HERDR_SESSION" "$@"; }

# _herdr_call <args...>: run a herdr command and print its JSON result; on
# failure print herdr's error message and return 1.
_herdr_call() {
  local out msg
  if out="$(_herdr "$@" 2>&1)"; then
    printf '%s\n' "$out"
  else
    msg="$(jq -r '.error.message // empty' <<<"$out" 2>/dev/null || true)"
    echo "hk3: herdr $1 $2: ${msg:-$out}" >&2
    return 1
  fi
}

_herdr_running() {
  _herdr status server --json 2>/dev/null | jq -e '.running == true' >/dev/null 2>&1
}

# ensure_server [<command prefix>...]: start the session's server
# detached, unless it is running, and wait until it reports running. The
# prefix (e.g. env -u NAME ...) wraps the server command, so the caller
# decides the server's environment.
ensure_server() {
  command -v herdr >/dev/null || die "herdr not found on PATH"
  _herdr_running && return 0
  # An hc terminal's own variables must not reach the panes: their agents
  # would act on that terminal (label-here, the backend choice).
  local v hc_unset=()
  for v in $(compgen -e | grep '^HC_' || true); do hc_unset+=(-u "$v"); done
  # The whole background group gets /dev/null: a shell left holding the
  # caller's output would keep a $(hk3 session start) from returning.
  ( (cd "$HOME" && "$@" env ${hc_unset[@]+"${hc_unset[@]}"} nohup herdr --session "$HK3_HERDR_SESSION" server) </dev/null >/dev/null 2>&1 &)
  for v in $(seq 1 50); do
    _herdr_running && return 0
    sleep 0.2
  done
  die "herdr server for session $HK3_HERDR_SESSION did not start"
}

# _herdr_tab_id <label>: the id of the tab with this label, or nothing.
_herdr_tab_id() {
  _herdr tab list 2>/dev/null |
    jq -r --arg l "$1" 'first(.result.tabs[]? | select(.label == $l) | .tab_id) // empty' 2>/dev/null || true
}

# _herdr_pane_id <label>: the id of the first pane in the tab with this label.
_herdr_pane_id() {
  local tab
  tab="$(_herdr_tab_id "$1")"
  [[ -n "$tab" ]] || { echo "hk3: no herdr tab $1" >&2; return 1; }
  _herdr pane list 2>/dev/null |
    jq -er --arg t "$tab" 'first(.result.panes[] | select(.tab_id == $t) | .pane_id)'
}

tab_labels() {
  _herdr tab list 2>/dev/null | jq -r '.result.tabs[]?.label' 2>/dev/null || true
}

tab_exists() {
  [[ -n "$(_herdr_tab_id "$1")" ]]
}

# open_tab <workspace label> <label> <cwd>: a new tab labelled <label>
# in the workspace labelled <workspace label>. A new workspace is created
# without focus; its root tab becomes the tab, so it has no stray tab. If
# the workspace goes away between the lookup and the tab create (a stop
# closed its last tab), it is created again.
open_tab() {
  local ws out tab msg
  ws="$(_herdr workspace list 2>/dev/null |
    jq -r --arg l "$1" 'first(.result.workspaces[] | select(.label == $l) | .workspace_id) // empty')"
  if [[ -n "$ws" ]]; then
    out="$(_herdr tab create --workspace "$ws" --cwd "$3" --label "$2" --no-focus 2>&1)" && return 0
    if [[ "$(jq -r '.error.code // empty' <<<"$out" 2>/dev/null)" != workspace_not_found ]]; then
      msg="$(jq -r '.error.message // empty' <<<"$out" 2>/dev/null || true)"
      echo "hk3: herdr tab create: ${msg:-$out}" >&2
      return 1
    fi
  fi
  out="$(_herdr_call workspace create --cwd "$3" --label "$1" --no-focus)" || return 1
  tab="$(jq -r '.result.tab.tab_id' <<<"$out")"
  _herdr_call tab rename "$tab" "$2" >/dev/null
}

# quote <word>: <word> in single quotes, for any POSIX-like shell.
quote() {
  local rest="$1" out=""
  while [[ "$rest" == *"'"* ]]; do
    out+="${rest%%"'"*}'\\''"
    rest="${rest#*"'"}"
  done
  printf "'%s'" "$out$rest"
}

# Seconds open_agent waits for a new tab's shell to print its prompt.
PROMPT_WAIT=10

# open_agent <workspace label> <label> <cwd> <argv...>: open the tab and
# type the argv into its shell, with && exit so the tab closes when the
# program exits normally.
open_agent() {
  local ws="$1" label="$2" cwd="$3" cmd="" word
  shift 3
  open_tab "$ws" "$label" "$cwd" || return 1
  for word in "$@"; do cmd+="${cmd:+ }$(quote "$word")"; done
  # Until the shell starts its line editor, the terminal keeps at most 1024
  # typed bytes (macOS MAX_CANON) and drops the rest, Enter included; the
  # launch line is longer. The prompt shows once the editor runs.
  wait_output "$label" '\S' "$PROMPT_WAIT" >/dev/null || true
  type_line "$label" "$cmd && exit"
}

type_line() {
  local pane
  pane="$(_herdr_pane_id "$1")" || return 1
  _herdr_call pane run "$pane" "$2" >/dev/null
}

send_keys() {
  local pane
  pane="$(_herdr_pane_id "$1")" || return 1
  shift
  _herdr_call pane send-keys "$pane" "$@" >/dev/null
}

# wait_output <label> <regex> <seconds>: wait for a line of the tab's
# output to match the regex (^ and $ match at line ends) and print the line;
# return 1 on timeout.
wait_output() {
  local pane out
  pane="$(_herdr_pane_id "$1")" || return 1
  out="$(_herdr pane wait-output "$pane" --source recent-unwrapped --regex "(?m)$2" --timeout "$(($3 * 1000))" 2>/dev/null)" ||
    return 1
  jq -r '.result.matched_line' <<<"$out"
}

# close_tab <label>: close the tab; a tab or workspace already gone is
# success. herdr closes a workspace itself when its last tab goes.
close_tab() {
  local tab out
  tab="$(_herdr_tab_id "$1")"
  [[ -n "$tab" ]] || return 0
  out="$(_herdr tab close "$tab" 2>&1)" && return 0
  case "$(jq -r '.error.code // empty' <<<"$out" 2>/dev/null)" in
    tab_not_found|workspace_not_found) return 0 ;;
  esac
  echo "hk3: herdr tab close: $out" >&2
  return 1
}

view_hint() {
  echo "herdr session attach $HK3_HERDR_SESSION"
}

# gone_output, forget_tab: herdr keeps nothing of a closed tab.
gone_output() { :; }
forget_tab() { :; }
where_text() { echo "herdr session $HK3_HERDR_SESSION"; }
team_word() { echo workspace; }
lock_name() { echo "$HK3_HERDR_SESSION"; }

# label_here <label> <workspace label>: name the tab this process runs in,
# and its workspace too when that tab is the workspace's only one (a shared
# workspace keeps its name). herdr sets HERDR_TAB_ID and HERDR_WORKSPACE_ID
# in every pane; a plain herdr call there reaches the pane's own server,
# whatever HK3_HERDR_SESSION says. Outside herdr it does nothing.
label_here() {
  [[ "${HERDR_ENV:-}" == 1 && -n "${HERDR_TAB_ID:-}" && -n "${HERDR_WORKSPACE_ID:-}" ]] || return 0
  local out tabs
  out="$(herdr tab rename "$HERDR_TAB_ID" "$1" 2>&1)" || { echo "hk3: herdr tab rename: $out" >&2; return 1; }
  tabs="$(herdr tab list 2>/dev/null |
    jq --arg w "$HERDR_WORKSPACE_ID" '[.result.tabs[] | select(.workspace_id == $w)] | length')" || return 1
  [[ "$tabs" == 1 ]] || return 0
  out="$(herdr workspace rename "$HERDR_WORKSPACE_ID" "$2" 2>&1)" || { echo "hk3: herdr workspace rename: $out" >&2; return 1; }
}
