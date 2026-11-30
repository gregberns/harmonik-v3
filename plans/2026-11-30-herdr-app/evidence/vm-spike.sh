set -u
R=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n'); SP=spzzvm$R TB=tbzzvm$R L=hk3t-zzvm$R
cleanup(){ [[ -n "${T:-}" ]] && { hc kill "$T" >/dev/null 2>&1; sleep 0.5; hc rm "$T" >/dev/null 2>&1; }; herdr-app do space.close --id $SP --confirmed true >/dev/null 2>&1; }
trap cleanup EXIT
echo "== run"; out=$(hc run --on vm --bg --json --keep --no-parent --cwd /Users/greg.berns/dev/harmonik-v3.worktrees/herdr-app \
  --label herdr.space=$SP --label herdr.tab=$TB --label hk3.label=$L --label hk3.team=$L \
  -- bash -lc 'echo PWD=$PWD; echo PATH=$PATH; command -v hk3 claude; env | grep -E "^(HC_|HK3_|HERDR_)"; echo ready; while IFS= read -r x; do echo got:$x; [[ $x == quit ]] && exit 3; done' 2>&1); echo "$out"
T=$(jq -r .address <<<"$out"); echo T=$T
sleep 2
echo "== ls --label"; hc ls --json --label hk3.label=$L | jq -c '.terminals'
echo "== ls (vm ones)"; hc ls --json | jq -c '[.terminals[] | select(.address|startswith("vm"))] | length'
echo "== get"; hc get "$T" --json | jq -c '{address,state,labels}'
echo "== read"; hc read --lines 50 "$T"
echo "== send/keys"; hc send "$T" hello >/dev/null; echo send=$?; hc keys "$T" ctrl+c >/dev/null; echo keys=$?; sleep 1; hc read --lines 50 "$T" | tail -3
echo "== app"; herdr-app ls | jq -c --arg s $SP '.spaces[] | select(.id==$s) | {id,name,tabs:[.tabs[]|{id,name,terminals}]}'
echo "== rename"; herdr-app do tab.rename --id $TB --name $L; echo
echo "== label"; hc label "$T" x.test=1; echo label=$?
echo "== exit"; hc send "$T" quit >/dev/null; sleep 2; hc get "$T" --json | jq -c '{state,exit_code}'
echo "== ls --all --label"; hc ls --all --json --label hk3.label=$L | jq -c '.terminals'
echo "== app after"; herdr-app ls | jq -c --arg s $SP '[.spaces[] | select(.id==$s)] | length'
echo "== rm"; hc rm "$T"; echo rm=$?; T=""
