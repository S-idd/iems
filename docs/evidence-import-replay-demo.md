# Evidence import and replay demo

Run the Gradle gate first, then import its exact compatible report into an isolated DCG service. The runner proves a new `202 VERIFIED` import, an exact idempotent replay through `dcgReplayEvidence`, and a controlled `409` conflict when different bytes reuse the same idempotency key.

```bash
cd /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
export DCG_HOME=/Users/siddarthkanamadi/dcg-standalone-demo/dcg-4.0.0-phase2-service-advisory-dev.20260918-r3-macos-arm64
export GRADLE_EVIDENCE="$(find "$PWD/.dcg/rehearsals" -maxdepth 1 -type d -name 'gradle-gate-*' | sort | tail -1)"
export REPLAY_EVIDENCE="$PWD/.dcg/rehearsals/evidence-replay-$(date +%Y%m%d-%H%M%S)"
python3 scripts/dcg/evidence_replay_demo.py \
  --dcg-home "$DCG_HOME" \
  --gradle-evidence "$GRADLE_EVIDENCE" \
  --evidence "$REPLAY_EVIDENCE"
jq . "$REPLAY_EVIDENCE/results.json"
```

AI is disabled. Credentials are generated in memory and are not written to results. Basic authentication is deliberately limited to this local demo; production evidence ingestion requires OIDC. The isolated service stops automatically, and evidence is private and disposable. Remove only this rehearsal with `rm -rf "$REPLAY_EVIDENCE"`.
