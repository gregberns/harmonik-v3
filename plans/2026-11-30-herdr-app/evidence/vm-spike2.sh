set -u
R=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n'); SP=sp$R$R TB=tb$R$R L=hk3t-zzvm$R
T=""
cleanup(){ [[ -n "$T" && "$(hc get "$T" --json 2>/dev/null | jq -r '.labels["hk3.label"]')" == "$L" ]] && { hc kill "$T" >/dev/null 2>&1; sleep 0.5; hc rm "$T" >/dev/null 2>&1; }; }
trap cleanup EXIT
T=$(hc run --on vm --bg --json --keep --no-parent --cwd /tmp --label herdr.space=$SP --label herdr.tab=$TB --label hk3.label=$L \
  -- bash -lc 'echo ready; read -r x; exit 0' | jq -r .address); echo T=$T
for i in 1 2 3 4 5 6 7 8; do s=$(herdr-app ls | jq -c --arg s vm/$SP '.spaces[]|select(.id==$s)|{id,name,tabs:[.tabs[].id]}'); [[ -n "$s" ]] && break; sleep 0.25; done
echo "app: $s (after $i polls)"
herdr-app do tab.rename --id vm/$TB --name $L; echo
herdr-app do space.rename --id vm/$SP --name zz-$L; echo
herdr-app ls | jq -c --arg s vm/$SP '.spaces[]|select(.id==$s)|{name,tabs:[.tabs[].name]}'
hc send "$T" bye >/dev/null; sleep 2
hc get "$T" --json | jq -c '{state,exit_code}'
echo "space left: $(herdr-app ls | jq --arg s vm/$SP '[.spaces[]|select(.id==$s)]|length')"
hc rm "$T" && T=""
