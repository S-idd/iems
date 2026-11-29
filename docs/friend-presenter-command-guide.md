# DCG–IEMS friend presenter commands

This guide is for presenters using Siddarth's Mac. Paste commands into Terminal one code block at a time. Keep every command as one line when copying through Google Docs. Do not type the terminal prompt, replace straight quotes with smart quotes, add spaces to variable names, or add backslashes before `--` options.

AI labels and scores are advisory only. Deterministic DCG makes every final `PASS` or `FAIL` decision.

## 1. One-time terminal setup

```bash
cd /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems
```

```bash
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
```

```bash
export PATH="$JAVA_HOME/bin:$PATH"
```

```bash
export DCG_HOME=/Users/siddarthkanamadi/dcg-standalone-demo/dcg-4.0.0-phase2-service-advisory-dev.20260918-r3-macos-arm64
```

```bash
test -x "$DCG_HOME/bin/dcg" && test -f target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar && test -d .dcg/tools/node_modules/newman && echo READY
```

Expected: `READY`. If the JAR is missing, run this once:

```bash
mvn -B -ntp -DskipTests package
```

## 2. DCG with the real AI advisory model

```bash
export AI_SERVICE_EVIDENCE="$PWD/.dcg/rehearsals/phase2-service-friend-$(date +%Y%m%d-%H%M%S)"
```

```bash
DCG_AI_ENABLED=true python3 scripts/dcg/phase2_service_demo.py --dcg-home "$DCG_HOME" --evidence "$AI_SERVICE_EVIDENCE"
```

```bash
jq '{result,runs,cleanup}' "$AI_SERVICE_EVIDENCE/results.json"
```

Expected: the compatible proposal is deterministic `PASS`; the breaking proposal is deterministic `FAIL`; real advisory records are `AVAILABLE`. The runner uses dynamic ports and stops its owned Java, Rust and webhook processes.

If interrupted, run:

```bash
python3 scripts/dcg/phase2_service_demo.py --evidence "$AI_SERVICE_EVIDENCE" --cleanup
```

## 3. IEMS with deterministic DCG and no AI

```bash
export PHASE1_EVIDENCE="$PWD/.dcg/rehearsals/phase1-integrated-friend-$(date +%Y%m%d-%H%M%S)"
```

```bash
DCG_AI_ENABLED=false python3 scripts/dcg/phase1_integrated_demo.py --dcg-home "$DCG_HOME" --evidence "$PHASE1_EVIDENCE"
```

```bash
jq '{overall_result,current_stage,scenarios,ports_released,task_process_released}' "$PHASE1_EVIDENCE/results.json"
```

Expected: `overall_result` is `PASS`; baseline and recovery return HTTP 200; Newman runs 55 requests and 107 assertions with zero failures; breaking contracts block IEMS before Java dispatch; the SQLite migration gate passes its safe case and blocks its breaking case.

If interrupted, run:

```bash
python3 scripts/dcg/phase1_integrated_demo.py --evidence "$PHASE1_EVIDENCE" --cleanup
```

## 4. IEMS with DCG and AI advisory

```bash
export PHASE2_EVIDENCE="$PWD/.dcg/rehearsals/phase2-integrated-friend-$(date +%Y%m%d-%H%M%S)"
```

```bash
python3 scripts/dcg/phase2_integrated_demo.py --dcg-home "$DCG_HOME" --evidence "$PHASE2_EVIDENCE"
```

```bash
jq '{overall_result,current_stage,scenarios,cleanup}' "$PHASE2_EVIDENCE/results.json"
```

Expected: all 13 indexed scenarios pass. This includes the no-AI IEMS baseline, real-model CLI and service advisory, deterministic startup and Maven blocking, model-unavailable behavior, runtime validation, migration governance and final IEMS recovery. Allow about 5–15 minutes.

If interrupted, run:

```bash
python3 scripts/dcg/phase2_integrated_demo.py --evidence "$PHASE2_EVIDENCE" --cleanup
```

## 5. Show accepted PostgreSQL, MySQL and SQLite evidence

Do not run the Linux x86-64 package on the Mac. PostgreSQL and MySQL were accepted under AlmaLinux WSL2, and their copied result is already on this Mac.

Verify the copied WSL2 result:

```bash
shasum -a 256 /Users/siddarthkanamadi/Downloads/database-matrix-wsl2-20260923-run5-results.json
```

Expected SHA-256:

```text
2fc5c297e9397fd55e542cad22f2e2c086b7917460b0e1135467f8f7c5d539c6
```

Show PostgreSQL and MySQL results:

```bash
jq '{result,phase,engines,preservation,cleanup}' /Users/siddarthkanamadi/Downloads/database-matrix-wsl2-20260923-run5-results.json
```

Expected: PostgreSQL and MySQL are `PASS`, each has IEMS HTTP 200, Newman 55 requests/107 assertions/zero failures, six DCG history rows, safe migration exit 0 and breaking migration exit 1. Containers and application ports are released.

Show the accepted SQLite result from the latest completed deterministic run:

```bash
jq '{overall_result,sqliteMigration:.scenarios.migration_gate,ports_released,task_process_released}' /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems/.dcg/rehearsals/phase1-integrated-20260926-095131/results.json
```

Expected: overall `PASS`; safe SQL executor count 1; breaking SQL executor count 0; SQLite schema, database hashes and sentinel remain unchanged after rejection.

## 6. Fast presentation using accepted evidence

If there is not enough time to rerun the long rehearsals, show the verified retained results:

```bash
jq '{overall_result,current_stage,scenarios,ports_released,task_process_released}' /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems/.dcg/rehearsals/phase1-integrated-20260926-095131/results.json
```

```bash
jq '{overall_result,current_stage,cleanup}' /Users/siddarthkanamadi/Personal_Projects/livedemoerp/iems/.dcg/rehearsals/phase2-integrated-20260919-final/results.json
```

```bash
jq '{result,phase,engines,preservation,cleanup}' /Users/siddarthkanamadi/Downloads/database-matrix-wsl2-20260923-run5-results.json
```

These commands only read retained evidence and do not start a service, expose credentials, or change a database.
