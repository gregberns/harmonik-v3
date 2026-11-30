# Spike results: hk3 agents in the Herdr desktop app

Measured 2026-11-30 on the Mac, herdr-app 0.1.18, hc 0.1.22, with throwaway
spaces `zz-hk3t-*`, labels `hk3t-zz-*` and a fake agent that echoes
`hk3: claude fake started` and logs each line it reads. Every test terminal
was ended and removed afterwards. Result: go, with a change to the design
(start through `hc run`, not `space.new --argv`).

## Facts

1. `herdr-app do space.new --name N --tab L --folder D --argv A --focus false`
   prints `{"space": "sp…", "tab": "tb…", "terminal": "t12"}`.
2. **An argv from `space.new` or `tab.new` is wrapped in a login shell**:
   `["/bin/zsh","-lic","\"$@\"; exec \"$0\" -li","/bin/zsh", …argv]`. After the
   agent exits, the terminal stays `live` with foreground `zsh -li`, and the
   tab stays open.
3. **`hc run` with the app's labels avoids the wrapper.**
   `hc run --bg --json --keep --no-parent --cwd D --label herdr.space=<id>
   --label herdr.tab=<id> --label hk3.label=<label> -- bash -c …` runs the argv
   directly. The ids can be chosen by hk3 (`tbzzhk3tspike2`, `spzzhk3tnew2`):
   an unknown tab id becomes a new tab in the space, and an unknown space id
   becomes a new space. Both start unnamed (tab "2"; space named after its
   folder). `herdr-app do tab.rename --id … --name …` and `space.rename` name them.
4. When that program exits, its tab closes, and the space closes with its last
   tab. The terminal stays in `hc ls --all` as `finished` with its `exit_code`
   and labels until `hc rm`.
5. `hc read <t>` prints the output, also of a finished terminal
   (`hk3: launch failed (exit 3)` read after exit 3).
6. `hc ls --json --label hk3.label=<label>` finds the terminal by its core
   label. The list output has no labels; `hc get <t> --json` has them.
7. `hc keys <t> ctrl+c` sends SIGINT (the fake's INT trap ran). `hc send <t>
   hello` and `hc send <t> /exit` delivered the lines, and `/exit` ended the fake.
8. `herdr-app do tab.close --id <tab> --confirmed true` returns `{"ok": true}`,
   ends the tab's terminal, and closes the space when it was the last tab.
9. `hc run` gives the program the core's environment, not the caller's: a
   variable exported by the caller is missing, and PATH is the core's. Every
   `hc` terminal has `HC_TERMINAL_ID=<address>` and `HC_SCOPE`.

## Not measured

- The window closed: whether `hc run` with labels shows up when the window
  opens again, and whether `tab.rename` fails. The operator's window was not
  closed for this spike. Ticket 4 handles a failed rename as a warning, not an
  error, because the terminal still runs.
- Machine `vm` (`--on vm`, `vm/tN` addresses): ticket 6.
