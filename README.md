# postgres-ha-drills

Failure drills for the open-source [postgres-ha](https://github.com/railwayapp-templates/postgres-ha) image (Patroni, etcd and HAProxy): what a client sees when the leader is switched over, stopped, killed, frozen or cut off from the network, and whether every write the server acknowledged is still there afterwards.

This is an independent test lab, not an official project of the image's maintainers.

## Results

Images built from postgres-ha `3c5385d` with PostgreSQL 18 and the default settings (`PATRONI_TTL=45`, `LOOP_WAIT=10`, `RETRY_TIMEOUT=17`, `SYNCHRONOUS_MODE=false`, `FAILSAFE_MODE=true`). Eight writers through HAProxy, 100 inserts/s each. Fault at 30 s, healed at 90 s, writes stop at 150 s.

| Fault on the leader | Acknowledged | Lost | Writes stopped for |
|---|---|---|---|
| Switchover (`POST /switchover`) | 116,455 | 0 | 2.1 s |
| Stop (`docker stop`, SIGTERM) | 115,409 | 0 | 2.2 s |
| Kill (`docker kill -s KILL`) | 85,016 · 84,159 | 0 · 0 | 43.5 s · 44.3 s |
| Freeze (`docker pause`) | 85,189 | 0 | 41.8 s |
| Cut off from etcd and the replicas, still reachable by HAProxy | 103,291 · 101,559 · 101,457 | **18,414 · 18,021 · 19,247** | 20.5 s · 21.8 s · 20.9 s |
| 2 of 3 etcd nodes killed | 118,633 | 0 | none |

Every run, including latency and failed or ambiguous writes: [`results/SUMMARY.md`](results/SUMMARY.md).

**F1. After a crash, writes stop for about 44 s.** The dead leader's key stays in etcd until its 45 s TTL runs out, and only then is a replica promoted. A frozen leader behaves the same way. A switchover or a SIGTERM takes about 2 s, because the leader gives up its key. The image's README gives about 10 s for a crash ("T+8s Patroni elects new leader").

**F2. A leader cut off from etcd and the replicas acknowledges about 20 s of writes that are then lost.** HAProxy can still reach it, so clients keep writing to it until Patroni gives up on etcd and demotes it, about 22 s after the cut (`demoting self because DCS is not accessible and I was a leader`). Replication is asynchronous by default, so those writes never reach a replica, and the replica promoted about 44 s after the cut doesn't have them. This is Patroni's documented behaviour in asynchronous mode, not a defect in the image; `PATRONI_SYNCHRONOUS_MODE=true` is the existing option for users who can't lose acknowledged writes.

**Losing etcd quorum doesn't stop writes.** With `failsafe_mode`, the leader keeps serving while it can still reach every other member.

## How a run works

`drills/drill.sh <fault> <run-id>` builds a fresh cluster on one Docker host: 3 etcd, 3 Postgres/Patroni, 1 HAProxy, with `--restart on-failure` on the Postgres nodes. The image exits on purpose when Patroni stops answering and relies on the platform to restart it.

There are two Docker networks. `ha` carries etcd and replication; `cli` carries HAProxy and the client. Disconnecting a node from `ha` cuts it off from etcd and the other members while HAProxy can still reach it.

The client is [ackcheck](https://github.com/shanurwan/multigres-ackcheck). Every insert has a unique key and is logged as acknowledged, failed (rejected before it was sent), or ambiguous (connection lost after sending). Afterwards `ackcheck verify` reads the table on the new leader: an acknowledged row that is missing is lost; a failed row that is present would be a bug.

Each run keeps the drill log, Patroni's view of the cluster once a second (`roles.log`), the cluster before and after, the verify summary, and every write and container log in `raw.tar.gz`.

## Running it

On a Linux host with Docker, Go and Python 3:

```sh
git clone https://github.com/railwayapp-templates/postgres-ha && cd postgres-ha
docker build --build-arg POSTGRES_VERSION=18 -f postgres-patroni/Dockerfile -t pgha-pg:18 .
docker build -f etcd/Dockerfile -t pgha-etcd .
docker build -f haproxy/Dockerfile -t pgha-haproxy .

git clone https://github.com/shanurwan/multigres-ackcheck && (cd multigres-ackcheck && CGO_ENABLED=0 go build -o ~/hadrill/ackcheck .)
cp drills/*.sh drills/summarize.py ~/hadrill/ && cd ~/hadrill

SYNC=false ./drill.sh partition run1      # one drill
./campaign.sh                             # every fault, async and sync, twice
python3 summarize.py results > results/SUMMARY.md
```

A run takes 4 to 8 minutes. Results go to `~/hadrill/results/<run-id>/`.

## Limits

- One Docker host: no real network latency between nodes, and the partition is made with `docker network disconnect`.
- One HAProxy, no PgBouncer, PITR off.
- The runs named `part-async-*` and `kill-async-1b` came before `--restart on-failure` was added, so the old leader wasn't restarted after its exit. It doesn't change the lost-write counts, which come from the new leader.
- Not tested: an etcd failure during a leader failure, disk faults, and major-version upgrades.

## Layout

| Path | What it is |
|---|---|
| `drills/lib.sh` | brings the cluster up and down, Patroni and SQL helpers |
| `drills/drill.sh` | one run: cluster, writers, fault, heal, verify, logs |
| `drills/campaign.sh` | every fault in async and sync mode |
| `drills/summarize.py` | `results/*/verify.json` to the summary table |
| `results/` | one folder per run, and `SUMMARY.md` |

## License

Apache 2.0
