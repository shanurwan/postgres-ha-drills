#!/usr/bin/env bash
# Run every fault in async and sync mode, REPS times each, one fresh cluster per run.
cd "$(dirname "$0")"
REPS=${REPS:-2}
for rep in $(seq 1 "$REPS"); do
  for sync in false true; do
    for f in switchover stop kill partition pause etcd-quorum; do
      tag=$([ "$sync" = true ] && echo sync || echo async)
      SYNC=$sync ./drill.sh "$f" "c-$f-$tag-$rep" 2>&1 | grep -E "RESULT|WARN|leader after" | sed "s/^/c-$f-$tag-$rep /"
    done
  done
done
echo CAMPAIGN_DONE
