# hk3 agents in the Herdr desktop app

`hk3 session` and `hk3 crew` start and stop agents only in the terminal
Herdr (`herdr`, session `$HK3_HERDR_SESSION`). The operator moved the agents
to the Herdr desktop app (herdr-app 0.1.18, herdr-core `hc` 0.1.22). A team
captain there still starts its members in the old Herdr. This plan adds a
second backend, so the same commands start and stop agents in the desktop
app. The terminal Herdr keeps working.

Requested by the operator through the conductor on 2026-11-30.

## What stays the same

- The commands, flags, labels and messages: `hk3 session start|stop|tabs|label-here`,
  `hk3 crew start|add|roster|stop`. Labels stay `<prefix>-<team>` and
  `<prefix>-<team>--<member>`.
- The clean launch: the scrub list, the per-agent settings and the
  `hk3: claude ...` / `hk3: launch failed` lines that start waits for.
- `modules/crew/main` does not change. It calls only `hk3 session`.
- Only one file per backend calls the backend. Today that is
  `modules/session/herdr.sh` for `herdr`.

## Design

### One backend switch

`HK3_HERDR_BACKEND` selects the backend: `terminal` (the terminal Herdr) or
`app` (herdr-core and the desktop app). The value is read in
`modules/session/main`, which sources `herdr.sh` or `herdr-app.sh`. Both files
give the same operations (the list at the top of `herdr.sh`). An unknown value
stops with an error.

Default: `terminal`, so nothing changes until a project or the operator sets
`app` in `.harmonik-v3/config.env`. When the switch works, the operator can
make `app` the default (an open decision, below).

### The map

| hk3 | terminal Herdr | desktop app |
|---|---|---|
| team | workspace, label `<team label>` | space, name `<team label>` |
| member | tab, label `<label>` | tab, name `<label>`, one terminal |
| find a member | `tab list`, match the label | `hc ls --label hk3.label=<label>` |
| start | `tab create`, then type the launch | `space.new` or `tab.new` with `argv` = the launch |
| type, keys | `pane run`, `pane send-keys` | `hc send`, `hc keys` |
| wait for output | `pane wait-output --regex` | `hc read`, polled (see below) |
| close | `tab close` | `herdr-app do tab.close --confirmed` |
| view hint | `herdr session attach ...` | "the Herdr app, space `<team label>`" |

A member is found through a core label on its terminal, `hk3.label=<label>`,
not through the tab name. A person can rename a tab, and the core label stays.
The tab name is set to the label so the window shows it.

### Start

1. Find the space whose name is the team label (`herdr-app ls`).
2. No space: `herdr-app do space.new --name <team label> --tab <label>
   --folder <project dir> --argv <launch> --focus false`. A space exists:
   `herdr-app do tab.new --space <id> --name <label> --folder <project dir>
   --argv <launch> --focus false`.
3. Read the terminal address from the reply and set `hk3.label=<label>` on it
   with `hc label`.
4. Wait for the launch line, as today.

The launch is the argv `["bash","-c",<launch command>]`, not text typed into a
shell. So the 1024-byte typed-line limit (`PROMPT_WAIT`) does not apply here.

The `--machine` choice: a project's `config.env` can set `HK3_HERDR_MACHINE`
(for example `vm`). On another machine the argv is
`["bash","-lc",<launch command>]`, so PATH has hk3 and claude (the operator's
VM notes). The default is this computer.

### Stop

The same steps as today: ctrl+c, `/exit`, an extra Enter after 2 s, then close
after 5 s. The app runs an argv agent inside a login shell that stays after
the program ends (`zsh -lic "$@"; exec zsh -li`, seen on terminal t2). So after
Claude exits, the tab does not close by itself. The app backend therefore
waits for the agent to leave (the terminal foreground is no longer `claude`, or
the terminal ended), and then always closes the tab. This must be measured in
ticket 1: if `space.new --argv` with our own `bash -c` argv is not wrapped,
the tab closes as in the terminal Herdr.

### Tabs

`hc ls --label` lists terminals with the label key. `session tabs` prints the
`hk3.label` values that start with the project prefix. A tab without a core
label (made by hand) is not listed, as today.

### Wait for output

`hc wait --output` matches plain text, not a regex, and only output printed
after the wait started. start needs a regex over output that may already be
there. So the app backend polls `hc read <t>` every 0.25 s and matches the
regex line by line, until the timeout. Ticket 1 checks whether `hc read` gives
the full history of a short-lived terminal.

### label-here

`hk3 new agent` runs `label-here` inside its own pane. In the app,
`HC_TERMINAL_ID` names the terminal. The app backend sets `hk3.label` on it,
reads `herdr.tab` and `herdr.space` from `hc get`, renames the tab, and renames
the space when the tab is its only one. This makes an agent that the operator
starts with `space.new --argv '["hk3","resume",...]'` visible to
`session tabs` and to `crew roster`.

### Lock

The start lock is per backend: `/tmp/hk3-<uid>-session-app.lock` for the app.

## What hk3 needs from the app (ticket 1 measures each one)

1. `space.new` and `tab.new` with `--focus false` return the new terminal
   address, and the space and tab ids.
2. An argv agent: is it wrapped in a login shell, and does its tab stay after
   the program exits?
3. `herdr-app ls` and `do` work while the window is open. What happens when the
   window is closed: do the commands fail, or start the window?
4. `hc read` returns the lines `hk3: claude ...` and `hk3: launch failed`.
5. `hc send` to a program that reads lines (the fake claude) delivers `/exit`.
   `hc keys ctrl+c` delivers an interrupt.
6. `tab.close --confirmed` closes without a dialog, and closing the last tab
   closes the space.
7. On machine `vm`: `--machine vm` and `hc ... <vm/tN>` addresses.

## Tickets

| # | Ticket | Blocked by |
|---|---|---|
| 1 | Spike: measure the seven facts above with throwaway names; write `spike-results.md` | none |
| 2 | Tests first: an app-backend check script, `tests/session-app.sh`, that runs the behavior list of `docs/testing.md` ("Session module") against the app with a fake claude; it fails now | 1 |
| 3 | Backend switch in `modules/session/main`; `herdr.sh` unchanged | 2 |
| 4 | `modules/session/herdr-app.sh`: every operation; the script from ticket 2 passes | 3 |
| 5 | `crew start|add|roster|stop` on the app backend, live with a fake claude, then one real-Claude team of two | 4 |
| 6 | Machine `vm`: a throwaway team on the VM | 4 |
| 7 | Docs: `docs/testing.md`, `docs/configuration.md`, the session usage text | 5 |

Each ticket gets a review by a separate subagent before its commit.

## Test rules

- Throwaway names only: a scratch project with prefix `hk3t`, so no label can
  match an `oc-*` agent. Team names `zz*`.
- Never stop, send to, or close a terminal that has no `hk3.label=hk3t-*`
  label. The check script refuses any other target.
- Every space a test makes uses `--focus false`, and the script closes it at
  the end, also on failure (a trap).
- Agent `mike` on the VM is working. Ticket 6 makes its own space on `vm` and
  touches nothing else there.
- The terminal backend checks in `docs/testing.md` run again after ticket 3,
  to prove it still works.

## Open decisions for the operator

- After ticket 5: make `app` the default backend? Recommendation: yes for this
  project (`config.env`), keep `terminal` as the hk3 default.
- When the `sec` team moves from the old Herdr to the app: the operator decides
  the time, because the move stops and restarts its agents.
