#!/usr/bin/env bash
# Shared helpers: bring up the postgres-ha cluster (3 etcd, 3 Patroni/Postgres, 1 HAProxy) on one Docker host.
#
# Two networks, so a partial partition can be made:
#   ha  : etcd + Postgres nodes. Patroni, etcd and streaming replication use it (aliases <node>.ha).
#   cli : HAProxy, the Postgres nodes and the writer. Client traffic and HAProxy's health checks use it.
# Disconnecting a node from `ha` cuts it off from etcd and the other members while clients can still reach it.

set -euo pipefail
PG_IMAGE=${PG_IMAGE:-pgha-pg:18}
ETCD_IMAGE=${ETCD_IMAGE:-pgha-etcd}
HAP_IMAGE=${HAP_IMAGE:-pgha-haproxy}
P=${P:-drl}                       # name prefix
SYNC=${SYNC:-false}               # PATRONI_SYNCHRONOUS_MODE
LABEL="pgha-drill=1"

log() { printf '%s %s\n' "$(date +%H:%M:%S.%3N)" "$*" >&2; }

down() {
  docker ps -aq --filter "label=$LABEL" | xargs -r docker rm -f >/dev/null
  for net in "$P-cli" "$P-ha"; do  # unlabelled helpers (writer, psql) still attached
    docker network inspect "$net" -f '{{range $k,$v := .Containers}}{{$k}} {{end}}' 2>/dev/null | xargs -r docker rm -f >/dev/null 2>&1 || true
  done
  docker volume ls -q --filter "label=$LABEL" | xargs -r docker volume rm >/dev/null
  docker network rm "$P-ha" "$P-cli" >/dev/null 2>&1 || true
}

up() {
  down
  docker network create "$P-ha" >/dev/null
  docker network create "$P-cli" >/dev/null
  local ic="" hosts=""
  for i in 1 2 3; do ic+="${ic:+,}$P-etcd-$i=http://$P-etcd-$i:2380"; hosts+="${hosts:+,}$P-etcd-$i:2379"; done
  for i in 1 2 3; do
    n=$P-etcd-$i
    docker run -d --name "$n" --hostname "$n" --label "$LABEL" --network "$P-ha" \
      -e ETCD_NAME=$n -e ETCD_INITIAL_CLUSTER=$ic \
      -e ETCD_INITIAL_ADVERTISE_PEER_URLS=http://$n:2380 -e ETCD_LISTEN_PEER_URLS=http://0.0.0.0:2380 \
      -e ETCD_LISTEN_CLIENT_URLS=http://0.0.0.0:2379 -e ETCD_ADVERTISE_CLIENT_URLS=http://$n:2379 \
      -e ETCD_INITIAL_CLUSTER_TOKEN=$P-token -e ETCD_INITIAL_CLUSTER_STATE=new \
      "$ETCD_IMAGE" >/dev/null
  done
  local ee=(); for kv in ${PG_EXTRA_ENV:-}; do ee+=(-e "$kv"); done
  for i in 1 2 3; do
    n=$P-pg-$i
    docker volume create --label "$LABEL" "$n-vol" >/dev/null
    # on-failure restart, like Railway's default restart policy: the image exits on purpose when Patroni hangs
    docker run -d --restart on-failure:10 --name "$n" --hostname "$n" --label "$LABEL" --network "$P-ha" --network-alias "$n.ha" \
      -e PATRONI_ENABLED=true -e PATRONI_NAME=$n -e PATRONI_SCOPE=$P \
      -e RAILWAY_PRIVATE_DOMAIN=$n.ha -e PATRONI_ETCD3_HOSTS=$hosts \
      -e POSTGRES_PASSWORD=test -e PATRONI_REPLICATION_PASSWORD=replpass -e PATRONI_SUPERUSER_PASSWORD=test \
      -e PATRONI_SYNCHRONOUS_MODE=$SYNC "${ee[@]}" \
      -e PGDATA=/var/lib/postgresql/data/pgdata -v "$n-vol:/var/lib/postgresql/data" \
      "$PG_IMAGE" >/dev/null
    docker network connect --alias "$n.cli" "$P-cli" "$n"
  done
  docker run -d --name "$P-haproxy" --hostname "$P-haproxy" --label "$LABEL" --network "$P-cli" \
    -e POSTGRES_NODES="$P-pg-1.cli:5432:8008,$P-pg-2.cli:5432:8008,$P-pg-3.cli:5432:8008" \
    -e PGUSER=postgres -e PGPASSWORD=test \
    "$HAP_IMAGE" >/dev/null
  wait_healthy 300
}

# Patroni's view of the cluster, from any reachable member.
cluster_json() {
  for i in 1 2 3; do
    docker exec "$P-pg-$i" curl -sf --max-time 2 http://localhost:8008/cluster 2>/dev/null && return 0
  done
  return 1
}

leader() { cluster_json | python3 -c 'import sys,json;print(next(m["name"] for m in json.load(sys.stdin)["members"] if m["role"]=="leader"))'; }

# leader present, two replicas streaming, writer path through HAProxy works
wait_healthy() {
  local deadline=$(( $(date +%s) + ${1:-180} ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if cluster_json 2>/dev/null | python3 -c '
import sys,json
m=json.load(sys.stdin)["members"]
ok=sum(1 for x in m if x["role"]=="leader" and x["state"]=="running")==1 and sum(1 for x in m if x["role"] in ("replica","sync_standby") and x["state"]=="streaming")==2
sys.exit(0 if ok else 1)' 2>/dev/null && psql_cli "select 1" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  log "cluster not healthy after ${1:-180}s"; cluster_json >&2 || true; return 1
}

# run SQL through HAProxy from a throwaway container on the client network
psql_cli() {
  docker run --rm --network "$P-cli" -e PGPASSWORD=test --entrypoint psql "$PG_IMAGE" \
    -h "$P-haproxy" -U postgres -d postgres -At -c "$1"
}

ackcheck() {  # ackcheck <args...>, run on the client network with results in $OUT
  docker run --rm --network "$P-cli" -v "$HOME/hadrill:/w" -w /w --entrypoint /w/ackcheck \
    "$PG_IMAGE" "$@"
}

DSN() { echo "postgres://postgres:test@$P-haproxy:5432/postgres?sslmode=disable"; }
