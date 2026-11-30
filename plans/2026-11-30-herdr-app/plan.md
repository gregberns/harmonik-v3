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

When `HK3_HERDR_BACKEND` is not set, hk3 uses the Herdr the caller runs in:
`terminal` in a terminal-Herdr pane (`HERDR_ENV=1`, checked first, because
herdr can run inside an app terminal), `app` in a desktop-app terminal
(`HC_TERMINAL_ID`), else `terminal`. So the members that a team lead starts
join the lead's own Herdr, and a plain shell still gets the terminal Herdr.
A detected value is not exported, so the launch does not pass it on.
`label-here` always acts on the caller's own Herdr. Both backends stay
first-class (decision log, below).

### The map

| hk3 | terminal Herdr | desktop app |
|---|---|---|
| team | workspace, label `<team label>` | space, name `<team label>` |
| member | tab, label `<label>` | tab, name `<label>`, one terminal |
| find a member | `tab list`, match the label | `hc ls --label hk3.label=<label>` |
| start | `tab create`, then type the launch | `hc run --bg --keep` with labels `herdr.space`, `herdr.tab`, `hk3.label`; then `tab.rename` (and `space.rename` for a new space) |
| type, keys | `pane run`, `pane send-keys` | `hc send`, `hc keys` |
| wait for output | `pane wait-output --regex` | `hc read`, polled (see below) |
| close | `tab close` | `herdr-app do tab.close --confirmed` |
| view hint | `herdr session attach ...` | "the Herdr app, space `<team label>`" |

A member is found through a core label on its terminal, `hk3.label=<label>`,
not through the tab name. A person can rename a tab, and the core label stays.
The tab name is set to the label so the window shows it.

### Start

Measured in the spike (`spike-results.md`): an argv given to `space.new` or
`tab.new` runs inside a login shell that stays after the agent exits. `hc run`
with the app's labels runs the argv directly, and the tab closes when it exits,
as in the terminal Herdr. So start uses `hc run`:

1. Find the team's space: a live terminal with `hk3.team=<team label>` gives
   its `herdr.space` id. No such terminal: a new id, `sp<random hex>`.
2. `hc run --bg --json --keep --no-parent --cwd <project dir>
   --label herdr.space=<id> --label herdr.tab=tb<random hex>
   --label hk3.label=<label> --label hk3.team=<team label>
   -- /bin/bash -c <launch script> …` (the launch argv of today, without `&& exit`).
3. `herdr-app do tab.rename` to the label, and `space.rename` to the team label
   for a space the window did not show before the start. A space the window
   shows keeps its name, also one the operator renamed. A failed rename is a
   warning: the agent still runs.
4. Wait for the launch line by polling `hc read`. On `launch failed`, or when
   the terminal finished, print its last lines in the error and `hc rm` it. The
   tab is already gone, unlike in the terminal Herdr, so the error goes to the
   caller instead.

`hc run` passes the core's environment, not the caller's (spike fact 9). The
launch argv therefore carries every setting the terminal backend passes
(`HK3_*`, `KEEPER_*` except the per-agent list) and also the caller's `PATH`,
so the agent finds the same `claude` as the caller. The scrub list still runs
inside the launch.

There is no typed line, so the 1024-byte limit (`PROMPT_WAIT`) does not apply.

The agent gets the core's environment plus the caller's `PATH` and the hk3
settings. Other caller variables (for example `CLAUDE_CONFIG_DIR`) do not
reach it; the terminal Herdr passes the caller's environment at server
start. No hk3 setting needs one today.

The `--machine` choice: a project's `config.env` can set `HK3_HERDR_MACHINE`
(for example `vm`). Then `hc run --on vm`, terminal addresses `vm/tN`, and the
argv `["bash","-lc",…]` so PATH has hk3 and claude (the operator's VM notes).
The default is this computer.

### Stop

The same steps as today: `hc keys ctrl+c`, `hc send /exit`, an extra Enter
after 2 s, then `herdr-app do tab.close --confirmed true` after 5 s. The tab
closes by itself when Claude exits, as in the terminal Herdr.

A stop removes the finished terminal (`hc rm`), so `hc ls --all` keeps no
record of a stopped agent.

### Tabs

`hc ls --label` lists terminals with the label key. `session tabs` prints the
`hk3.label` values that start with the project prefix. A tab without a core
label (made by hand) is not listed, as today.

### Wait for output

`hc wait --output` matches plain text, not a regex, and only output printed
after the wait started. start needs a regex over output that may already be
there. So the app backend polls `hc read --lines 2000 <t>` (the screen only,
without `--lines`, can lose the launch line under Claude's screen) every 0.25 s and matches the
regex line by line, until the timeout. `hc read` also reads a finished
terminal (spike fact 5).

### label-here

`hk3 new agent` runs `label-here` inside its own pane. In the app,
`HC_TERMINAL_ID` names the terminal. The app backend sets `hk3.label` on it,
reads `herdr.tab` and `herdr.space` from `hc get`, renames the tab, and renames
the space when the tab is its only one. This makes an agent that the operator
starts with `space.new --argv '["hk3","resume",...]'` visible to
`session tabs` and to `crew roster`.

### Lock

The start lock is per backend: `/tmp/hk3-<uid>-session-app.lock` for the app.

## What hk3 needs from the app

Ticket 1 measured these on 2026-11-30: `spike-results.md`. Items 3 (window closed) and 7 (`vm`) are still open.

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
| 1 | Spike: measure the seven facts above with throwaway names; write `spike-results.md` (done 2026-11-30: go) | none |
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

## Progress

- Ticket 2 (2026-11-30): `tests/session-app.sh`, reviewed by a subagent. It
  makes every name unique per run and touches only terminals it made.
- Tickets 3 and 4 (2026-11-30): the backend switch, `herdr-app.sh`, and the
  router runs `label-here` in an app terminal too. Reviewed by a subagent;
  findings fixed (label-here inside herdr-in-app, `hc read --lines`, no
  export of a detected backend, space names kept, finished terminals
  removed). `tests/session-app.sh`: 63 pass (`evidence/session-app-run2.log`).
- Terminal backend regression: `evidence/terminal-smoke.sh`, 15 pass
  (`evidence/terminal-smoke-run.log`). It found an older bug, fixed:
  `ensure_server` left a shell that held the caller's output pipe, so
  `out="$(hk3 session start ...)"` never returned when it started the server.
- Ticket 5 (done 2026-11-30): the shared setup moved to `tests/app-lib.sh`.
  `tests/crew-app.sh` covers crew add/roster/stop, crew start from a crew
  file, and a lead in an app terminal with no backend setting, whose member
  joins the lead's space. Reviewed by a subagent; findings fixed (checks
  that passed with members missing or "not live", space compared by id, roster
  contents, `/exit` in the keys, the lead terminal's environment cleared of
  hk3 and herdr values so `HERDR_ENV` from the core can never reach the
  operator's terminal Herdr). Results: `crew-app.sh` 30 pass
  (`evidence/crew-app-run3.log`), `session-app.sh` 63 pass
  (`evidence/session-app-run4.log`).
- Real Claude (2026-11-30): `evidence/real-team.sh`, a throwaway team of two
  in a trusted project: one space, a member ran `hk3 crew roster` from inside
  and saw both live, `crew stop --all` ended both through `/exit`. 12 pass
  (`evidence/real-team-run1.log`).
- Known, not changed (test review): the start lock is per machine for the
  app backend and waits 10 s, so many parallel starts can time out; a Ctrl-C
  during `hc run --bg` can leave one test terminal behind.
- Ticket 6 (done 2026-11-30): `HK3_HERDR_MACHINE=<m>` runs app agents with
  `hc run --on <m>` under `bash -lc` (the machine's PATH). Spike
  (`evidence/vm-spike*.log`): addresses `vm/tN`; the app shows that machine's
  spaces and tabs as `vm/<label id>`; `~/dev` is mounted on the VM at the same
  path; the VM has no `herdr-app`. Each launched agent gets
  `HK3_HERDR_MACHINE` empty (its machine is local to it). Without `herdr-app`
  (an agent's hk3 on the VM) members still start in the team's space; only the
  window names are skipped. Only the choice of the team's space is per
  machine; lookups by label see every machine the core sees. Reviewed by a
  subagent; fixed: a per-machine `tab_labels` made a team on two machines drop
  a live agent from its roster; the tests' herdr session is now per run.
  `tests/vm-app.sh` (real Claude; red first, `evidence/vm-app-run1-red.log`):
  16 pass (`evidence/vm-app-run3.log`). Regression after it: session 63,
  crew 30, terminal 15 (`evidence/*-run-vm3.log`).
- Known, not changed (VM review): an agent on the VM sees only the VM's core,
  so keep a team on one machine (a VM member's `crew stop --all` would take a
  Mac lead off the roster). The start lock is per machine, so a Mac start and
  a VM start into one team are not serialized. On the VM a plain `hk3` is the
  main checkout until this branch merges.
- Ticket 7 (done 2026-11-30): `docs/testing.md` (the app scripts),
  `docs/configuration.md` (`HK3_HERDR_MACHINE`), `docs/architecture.md`,
  `README.md`.
- Real-agent proofs (2026-11-30): a real Claude on the terminal Herdr
  (`evidence/real-terminal.sh`) failed: the typed launch line is longer than
  the 1024 bytes macOS keeps before the shell's line editor starts, with this
  project's long `config.env` settings. `main` builds the same line, so the
  bug is older than this branch (the control on `main` hung on the older
  `ensure_server` pipe bug instead). Fixed here with the prompt wait the
  other lane wrote, in `herdr.sh` `open_agent`: 6 pass
  (`evidence/real-terminal-run2.log`). Real-Claude app team on the Mac after
  the VM change: 12 pass (`evidence/real-team-run2.log`).
- Whole-diff review (2026-11-30): fixed: app agents drop `HERDR_*` from the
  core's environment; `docs/testing.md` sets `HK3_HERDR_BACKEND=terminal`
  for the terminal checks; `docs/architecture.md` covers label-here in the
  app. Known, not changed: `hk3 new agent` run from inside an agent's shell
  labels the parent terminal (the terminal Herdr does the same through
  `HERDR_ENV`). Ticket 3 moved the typed launch into `herdr.sh` after all.
- Merge note: the main checkout has an uncommitted change (not this work)
  that waits for the shell prompt before the typed launch (`PROMPT_WAIT`). On
  this branch the typed launch is in `herdr.sh` `open_agent`; that wait goes
  there.
- Known, not changed: the typed launch now quotes every word, and it is typed
  while the start lock is held. The same label can run once in each backend.

## Decision log

- 2026-11-30, the operator: the plan is approved.
- 2026-11-30, the operator: support both backends. Both stay first-class.
  The hk3 default stays `terminal`, and this project does not switch its
  default to `app`.
- 2026-11-30, the operator: the `sec` team moves after the app backend works
  and is tested. The operator moves those sessions. The agent does not.
