#!/usr/bin/env bash
# Re-clone a replica of a ~1.2 GB database while it is in steady state, ROUNDS times.
#   reclone.sh <run-id> [extra env for every Postgres node, e.g. PATRONI_MAX_HEALTH_FAILURES=100000]
# A replica re-clone is what POST /reinitialize does (patronictl reinit, and the image's own self-heal).
# Records, per round: container restarts, the image's health-loop exit, incomplete-clone wipes and the
# wipe-attempt counter on the volume, and how long until the replica streams again.
source "$(dirname "$0")/lib.sh"
RUN=$1; shift || true
EXTRA_ENV=("$@")
ROUNDS=${ROUNDS:-4}; SCALE=${SCALE:-80}; WAIT=${WAIT:-900}
OUT=$HOME/hadrill/results/$RUN; mkdir -p "$OUT"
exec > >(tee "$OUT/drill.log") 2>&1

if [ ${#EXTRA_ENV[@]} -gt 0 ]; then
  # lib.sh's up() takes no extra env; recreate nodes with it after the first boot
  export PG_EXTRA_ENV="${EXTRA_ENV[*]}"
fi
log "run=$RUN rounds=$ROUNDS pgbench scale=$SCALE extra_env=${EXTRA_ENV[*]:-none}"
up
L=$(leader); log "leader=$L"
docker exec -u postgres "$L" pgbench -i -q -s "$SCALE" -h /var/run/postgresql postgres 2>&1 | tail -1
docker exec -u postgres "$L" psql -h /var/run/postgresql -Atc "select pg_size_pretty(pg_database_size('postgres'))" | sed 's/^/db size: /'
wait_healthy 600
R=$(cluster_json | python3 -c 'import sys,json;print(sorted(m["name"] for m in json.load(sys.stdin)["members"] if m["role"]!="leader")[-1])')
log "target replica=$R"

ackcheck run -dsn "$(DSN)" -run "$RUN" -workers 4 -rate 50 -timeout 2s -duration 60m -out "results/$RUN" > "$OUT/ackcheck-run.log" 2>&1 &
WPID=$!

restarts() { docker inspect -f '{{.RestartCount}}' "$R"; }
wipes() { docker exec "$R" cat /var/lib/postgresql/data/.railway_clone_wipe_attempts 2>/dev/null || echo 0; }
state() { cluster_json 2>/dev/null | python3 -c "import sys,json;print(next((m['state'] for m in json.load(sys.stdin)['members'] if m['name']=='$R'),'absent'))" 2>/dev/null || echo unknown; }

for round in $(seq 1 "$ROUNDS"); do
  sleep 20
  r0=$(restarts); t0=$(date +%s)
  log "round $round: reinitialize $R (restarts=$r0 wipe_attempts=$(wipes))"
  docker exec "$R" curl -s -X POST -H 'Content-Type: application/json' -d '{"force":true}' http://localhost:8008/reinitialize; echo
  # wait until the replica has really left "streaming" (Patroni's view lags the API call)
  for _ in $(seq 1 60); do [ "$(state)" != streaming ] && break; sleep 1; done
  ok=0
  while [ $(( $(date +%s) - t0 )) -lt "$WAIT" ]; do
    s=$(state)
    # streaming, and no container restart in the last 20 s
    if [ "$s" = streaming ] && sleep 20 && [ "$(state)" = streaming ]; then ok=1; break; fi
    sleep 3
  done
  r1=$(restarts)
  log "round $round: $( [ $ok = 1 ] && echo "streaming after $(( $(date +%s) - t0 ))s" || echo "NOT streaming after ${WAIT}s (state=$(state))" ) container_restarts=+$((r1 - r0)) wipe_attempts=$(wipes)"
  docker logs --since "${t0}" "$R" 2>&1 | grep -E "Patroni unresponsive|Incomplete clone|refusing to wipe|system ID is invalid|clone_wipe|health-failures-exhausted|replica has been created" \
    | sed 's/\x1b\[[0-9;]*m//g' | cut -c1-220 | sed "s/^/  r$round | /"
  [ $ok = 1 ] || break
done

# stop the writer gracefully (SIGTERM to its container); ackcheck flushes its event log on exit
docker ps --filter "ancestor=$PG_IMAGE" --format '{{.ID}} {{.Command}}' | awk '/ackcheck/ {print $1}' | xargs -r docker stop -t 20 >/dev/null
wait "$WPID" 2>/dev/null || true
wait_healthy 300 || log "WARNING: not healthy at the end"
docker inspect -f '{{.Name}} restarts={{.RestartCount}}' "$P-pg-1" "$P-pg-2" "$P-pg-3" | sed 's/^/container /'
cluster_json > "$OUT/cluster-after.json" || true
ackcheck verify -dsn "$(DSN)" -run "$RUN" -out "results/$RUN" > "$OUT/verify.json" 2>"$OUT/verify.err" || true
python3 -c "import json;s=json.load(open('$OUT/verify.json'));print('RESULT acked=%d lost_acked=%d'%(s['acked'],s['lost_acked']))" || true
for c in $(docker ps -a --filter "label=$LABEL" --format '{{.Names}}'); do docker logs "$c" > "$OUT/$c.log" 2>&1 || true; done
[ "${KEEP:-0}" = 1 ] || down
