# ackcheck

The write checker the drills use. Each writer inserts rows with a key nobody else uses (`run, worker, seq`) and logs the outcome of every attempt; `verify` then reads the table back.

| Outcome | Meaning | What verify checks |
|---|---|---|
| `ok` | the server acknowledged the commit | the row must be present; a missing row counts as **lost** |
| `failed` | rejected before the statement was sent, or answered with an error | the row must be absent |
| `ambiguous` | the connection broke after the statement was sent | either is allowed; verify reports how many were present |

```sh
CGO_ENABLED=0 go build -o ackcheck .
./ackcheck run    -dsn "$DSN" -run r1 -workers 8 -rate 100 -timeout 2s -duration 150s -out results
./ackcheck verify -dsn "$DSN" -run r1 -out results
```

`verify` prints a JSON summary (acknowledged, failed, ambiguous, lost, write outages, latency percentiles) and exits non-zero if any acknowledged write is lost.
