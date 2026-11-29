# Backup and recovery demo

This deterministic rehearsal starts an isolated packaged DCG service, creates one completed check, takes a consistent live SQLite backup, simulates loss only inside the rehearsal directory, restores the backup, restarts the service, and fetches the exact original run.

```bash
cd /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
export DCG_HOME=/Users/siddarthkanamadi/dcg-standalone-demo/dcg-4.0.0-phase2-service-advisory-dev.20260918-r3-macos-arm64
export RECOVERY_EVIDENCE="$PWD/.dcg/rehearsals/backup-recovery-$(date +%Y%m%d-%H%M%S)"
python3 scripts/dcg/backup_recovery_demo.py \
  --dcg-home "$DCG_HOME" \
  --evidence "$RECOVERY_EVIDENCE"
jq . "$RECOVERY_EVIDENCE/results.json"
```

Expected result: both SQLite integrity checks are `ok`, the restored run matches exactly, both task-owned services stop, and the accepted package remains unchanged. AI is disabled. Normal IEMS data is never opened. The backup, restored database, and quarantined rehearsal database are private and disposable. Remove only this rehearsal with `rm -rf "$RECOVERY_EVIDENCE"`.
