#!/usr/bin/env python3
"""Build results/SUMMARY.md from every results/<run>/verify.json and roles.log."""
import json, os, re, sys

root = sys.argv[1] if len(sys.argv) > 1 else "results"
rows = []
for run in sorted(os.listdir(root)):
    v = os.path.join(root, run, "verify.json")
    if not os.path.isfile(v):
        continue
    try:
        s = json.load(open(v))
    except ValueError:
        continue
    log = open(os.path.join(root, run, "drill.log")).read() if os.path.exists(os.path.join(root, run, "drill.log")) else ""
    m = re.search(r"fault=(\S+) sync=(\S+)", log)
    if not m:  # re-clone runs (reclone.sh) have their own table in the README
        continue
    fault, sync = m.group(1), ("sync" if m.group(2) == "true" else "async")
    out = ", ".join(f"{o['seconds']:.1f}" for o in (s.get("outages") or [])) or "none"
    lat = s.get("ok_latency_ms", {})
    rows.append((fault, sync, run, s["acked"], s["lost_acked"], s["ambiguous"], s["ambiguous_present"],
                 s["failed"], s["failed_present"], out, lat.get("p50", ""), lat.get("p99", "")))

order = ["switchover", "stop", "kill", "pause", "partition", "etcd-quorum"]
rows.sort(key=lambda r: (order.index(r[0]) if r[0] in order else 99, r[1], r[2]))
print("| Fault | Mode | Run | Acknowledged | Lost | Ambiguous (present) | Failed (present) | Writes stopped (s) | p50 / p99 ms |")
print("|---|---|---|---|---|---|---|---|---|")
for r in rows:
    print(f"| {r[0]} | {r[1]} | {r[2]} | {r[3]:,} | **{r[4]:,}** | {r[5]} ({r[6]}) | {r[7]:,} ({r[8]}) | {r[9]} | {r[10]} / {r[11]} |")
