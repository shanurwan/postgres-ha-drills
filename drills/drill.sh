#!/usr/bin/env bash
# One drill on a fresh cluster:  drill.sh <fault> <run-id>
#   faults: switchover | stop | kill | partition | pause | etcd-quorum
# Timeline: writers start at 0 s, the fault at FAULT_AT, healing at HEAL_AT, writers stop at DURATION.
# Then the cluster must become healthy again and ackcheck verifies every acknowledged write through HAProxy.
source "$(dirname "$0")/lib.sh"
FAULT=$1; RUN=$2
FAULT_AT=${FAULT_AT:-30}; HEAL_AT=${HEAL_AT:-90}; DURATION=${DURATION:-150}
WORKERS=${WORKERS:-8}; RATE=${RATE:-100}
OUT=$HOME/hadrill/results/$RUN; mkdir -p "$OUT"
exec > >(tee "$OUT/drill.log") 2>&1

log "run=$RUN fault=$FAULT sync=$SYNC image=$PG_IMAGE workers=$WORKERS rate=$RATE/s each"
up
L=$(leader); log "leader=$L"
cluster_json > "$OUT/cluster-before.json"

# ackcheck writes results relative to /w (= ~/hadrill)
ackcheck run -dsn "$(DSN)" -run "$RUN" -workers "$WORKERS" -rate "$RATE" -timeout 2s \
  -duration "${DURATION}s" -out "results/$RUN" > "$OUT/ackcheck-run.log" 2>&1 &
WPID=$!
T0=$(date +%s.%N)
at() { local s; s=$(python3 -c "import time;print(max(0,$T0+$1-time.time()))"); sleep "$s"; }

at "$FAULT_AT"; log "FAULT $FAULT on $L"
case $FAULT in
  switchover)
    R=$(cluster_json | python3 -c 'import sys,json;print(next(m["name"] for m in json.load(sys.stdin)["members"] if m["role"]!="leader"))')
    docker exec "$L" curl -s -X POST -H 'Content-Type: application/json' \
      -d "{\"leader\":\"$L\",\"candidate\":\"$R\"}" http://localhost:8008/switchover; echo ;;
  stop)        docker stop "$L" >/dev/null ;;
  kill)        docker kill -s KILL "$L" >/dev/null ;;
  partition)   docker network disconnect "$P-ha" "$L" ;;
  pause)       docker pause "$L" >/dev/null ;;
  etcd-quorum) docker kill -s KILL "$P-etcd-1" "$P-etcd-2" >/dev/null ;;
  *) log "unknown fault"; exit 2 ;;
esac

# who is leader, as seen by Patroni and by HAProxy-routed SQL, once a second until healing
for _ in $(seq 1 $((HEAL_AT - FAULT_AT))); do
  echo "$(date +%H:%M:%S) $(cluster_json 2>/dev/null | python3 -c 'import sys,json;print(" ".join(m["name"][-4:]+":"+m["role"][:4]+"/"+m["state"][:4] for m in json.load(sys.stdin)["members"]))' 2>/dev/null)" >> "$OUT/roles.log"
  sleep 1
done

at "$HEAL_AT"; log "HEAL $FAULT"
case $FAULT in
  stop|kill)   docker start "$L" >/dev/null ;;
  partition)   docker network connect --alias "$L.ha" "$P-ha" "$L" ;;
  pause)       docker unpause "$L" >/dev/null ;;
  etcd-quorum) docker start "$P-etcd-1" "$P-etcd-2" >/dev/null ;;
esac

wait $WPID || true
log "writers done"
wait_healthy 300 || log "WARNING: not healthy after heal"
cluster_json > "$OUT/cluster-after.json" || true
log "leader after: $(leader 2>/dev/null)"

ackcheck verify -dsn "$(DSN)" -run "$RUN" -out "results/$RUN" > "$OUT/verify.json" 2>"$OUT/verify.err" || true
python3 - "$OUT/verify.json" <<'EOF'
import json,sys
s=json.load(open(sys.argv[1]))
print("RESULT acked=%d lost_acked=%d ambiguous=%d (present %d) failed=%d failed_present=%d outages=%s" % (
  s["acked"], s["lost_acked"], s["ambiguous"], s["ambiguous_present"], s["failed"], s["failed_present"],
  [round(o["seconds"],1) for o in (s.get("outages") or [])]))
EOF
for c in $(docker ps -a --filter "label=$LABEL" --format '{{.Names}}'); do docker logs "$c" > "$OUT/$c.log" 2>&1 || true; done
[ "${KEEP:-0}" = 1 ] || down
