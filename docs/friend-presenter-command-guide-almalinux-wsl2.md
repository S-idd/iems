# DCG–IEMS friend presenter commands: AlmaLinux under WSL2

This guide is for the Windows laptop running AlmaLinux x86-64 under WSL2 as user `sidd`. Run commands inside the AlmaLinux terminal, not PowerShell or Command Prompt. Paste one code block at a time. Do not type the `[sidd@Siddarth ...]$` prompt, remove `$` signs, join separate commands, or add backslashes before `--` options.

AI labels and scores are advisory only. Deterministic DCG makes every final `PASS` or `FAIL` decision.

## 1. One-time terminal setup

```bash
cd /home/sidd/projects/iems-postgres-mysql-wsl2
```

```bash
export JAVA_HOME=/home/sidd/jdk21/jdk-21.0.12.1+1
```

```bash
export PATH="$JAVA_HOME/bin:$PATH"
```

```bash
export DCG_HOME=/home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/runtime/accepted-linux-package/dcg-4.0.0-phase1-phase2-dev.20260920-linux-x64
```

Verify the host, Java and package:

```bash
test "$(uname -s)" = Linux && test "$(uname -m)" = x86_64 && grep -qi microsoft /proc/sys/kernel/osrelease && echo WSL2-READY
```

```bash
java -version
```

```bash
test -x "$DCG_HOME/bin/dcg" && test -x "$DCG_HOME/bin/dcgaimodel" && test -f "$DCG_HOME/SHA256SUMS" && echo DCG-PACKAGE-READY
```

```bash
(cd "$DCG_HOME" && sha256sum --check SHA256SUMS)
```

Verify IEMS prerequisites:

```bash
test -f target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar && test -d .dcg/tools/node_modules/newman && echo IEMS-READY
```

If the IEMS JAR is missing, run:

```bash
mvn -B -ntp -DskipTests package
```

If Newman is missing, run:

```bash
npm install --prefix .dcg/tools --save-exact newman@6.2.2
```

For container demonstrations, use this Podman-compatible readiness check. Do not use Docker's Go-template `--format` option on this machine:

```bash
docker info >/dev/null && echo CONTAINER-ENGINE-READY
```

## 2. DCG deterministic service without AI

Check that the package ports are free. Output showing no listeners is expected:

```bash
ss -ltnp | grep -E ':(8080|8081)\b' || echo PORTS-8080-8081-FREE
```

Create isolated service state:

```bash
export DCG_DATA_DIR=$(mktemp -d /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/dcg-no-ai-friend-XXXXXX)
```

Start, inspect and check health:

```bash
DCG_AI_ENABLED=false "$DCG_HOME/bin/start"
```

```bash
"$DCG_HOME/bin/status"
```

```bash
curl --noproxy '*' -fsS http://127.0.0.1:8080/actuator/health
```

Expected: Java `RUNNING`, deterministic enforcement `ACTIVE`, AI `DISABLED`, Rust `STOPPED`, and health `UP`.

Stop using the same package and `DCG_DATA_DIR`:

```bash
"$DCG_HOME/bin/stop"
```

```bash
ss -ltnp | grep -E ':(8080|8081)\b' || echo PORTS-RELEASED
```

## 3. DCG with the real AI advisory model

The bounded CLI rehearsal is the safest way to show actual labels and scores because it chooses a free model port and stops its owned Rust process.

```bash
export AI_CLI_EVIDENCE=$(mktemp -d /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/ai-cli-friend-XXXXXX)
```

```bash
DCG_AI_ENABLED=true python3 scripts/dcg/advisory_rehearsal.py --scenario all --output "$AI_CLI_EVIDENCE/results.json"
```

```bash
jq . "$AI_CLI_EVIDENCE/results.json"
```

Expected: the compatible proposal is deterministic `PASS`, the breaking proposal is deterministic `FAIL`, and each has three real advisory predictions. The model may disagree, but it cannot change the deterministic result.

To show the packaged lifecycle with AI on ports 8080 and 8081:

```bash
ss -ltnp | grep -E ':(8080|8081)\b' || echo PORTS-8080-8081-FREE
```

```bash
export DCG_DATA_DIR=$(mktemp -d /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/dcg-ai-friend-XXXXXX)
```

```bash
DCG_AI_ENABLED=true "$DCG_HOME/bin/start"
```

```bash
"$DCG_HOME/bin/status"
```

Expected: Java `RUNNING`, deterministic enforcement `ACTIVE`, and AI advisory `AVAILABLE`. If the model is unavailable, deterministic enforcement remains active and the status must truthfully say `UNAVAILABLE`.

Stop it before continuing:

```bash
"$DCG_HOME/bin/stop"
```

## 4. IEMS with deterministic DCG

Run these setup commands in Terminal A:

```bash
export IEMS_DEMO_STATE=$(mktemp -d /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/iems-deterministic-friend-XXXXXX)
```

```bash
export IEMS_JDBC_URL="jdbc:sqlite:$IEMS_DEMO_STATE/iems.sqlite"
```

```bash
export DCG_SQLITE_PATH="$IEMS_DEMO_STATE/dcg-checks.sqlite"
```

```bash
export IEMS_JWT_SECRET=$(openssl rand -hex 40)
```

```bash
export IEMS_DEMO_ADMIN_PASSWORD=$(openssl rand -hex 24)
```

```bash
export IEMS_PORT=8090
```

```bash
ss -ltnp | grep -E ':8090\b' || echo PORT-8090-FREE
```

Start IEMS in the foreground:

```bash
DCG_AI_ENABLED=false scripts/database/run_demo.sh sqlite
```

Expected: DCG checks all current IEMS contracts first; only deterministic `PASS` allows Java to start. Leave Terminal A running.

In Terminal B, check IEMS:

```bash
curl --noproxy '*' -fsS http://127.0.0.1:8090/actuator/health
```

Expected: `UP`. Press `Ctrl-C` in Terminal A to stop only this foreground IEMS process.

## 5. IEMS with DCG and AI advisory

Use the Linux-specific integrated acceptance runner. It validates the already accepted Linux archive and its acceptance report before exercising IEMS. Run from the same IEMS directory:

```bash
export LINUX_BUILD=/home/sidd/projects/dcg-development-linux-20260920T113540Z
```

```bash
export DCG_ARCHIVE=/home/sidd/projects/dcg-development-linux-20260920T113540Z/acceptance-handoff/dcg-4.0.0-phase1-phase2-dev.20260920-linux-x64.tar.gz
```

```bash
export DCG_ACCEPTANCE_REPORT=/home/sidd/projects/dcg-development-linux-20260920T113540Z/acceptance/acceptance-report.json
```

```bash
test -f "$DCG_ARCHIVE" && test -f "$DCG_ACCEPTANCE_REPORT" && test -f scripts/dcg/linux_integrated_acceptance.py && echo LINUX-INTEGRATION-READY
```

The runner creates its own evidence directory, so select a path that does not
already exist. Do not run `mkdir` or `mktemp -d` for this path.

```bash
export LINUX_INTEGRATED_EVIDENCE=/home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/phase2-integrated-linux-friend-$(date -u +%Y%m%dT%H%M%SZ)
```

```bash
test ! -e "$LINUX_INTEGRATED_EVIDENCE" && echo EVIDENCE-PATH-READY
```

```bash
python3 scripts/dcg/linux_integrated_acceptance.py --archive "$DCG_ARCHIVE" --acceptance-report "$DCG_ACCEPTANCE_REPORT" --evidence "$LINUX_INTEGRATED_EVIDENCE"
```

```bash
jq . "$LINUX_INTEGRATED_EVIDENCE/results.json"
```

Expected: overall `PASS`, authoritative deterministic results preserved during healthy AI and AI outage, IEMS integration passes, and owned processes and ports are released. If the readiness command says `scripts/dcg/linux_integrated_acceptance.py` is missing in this worktree, use `/home/sidd/projects/dcg-current-linux/iems` for this section and keep the same archive/report paths.

## 6. PostgreSQL, MySQL and SQLite matrix evidence

The PostgreSQL/MySQL runner uses Podman through the Docker-compatible command. First confirm readiness:

```bash
cd /home/sidd/projects/iems-postgres-mysql-wsl2
```

```bash
docker info >/dev/null && echo CONTAINER-ENGINE-READY
```

```bash
test -x "$DCG_HOME/bin/dcg" && test -f target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar && test -d .dcg/tools/node_modules/newman && echo MATRIX-READY
```

Create a new evidence path:

```bash
export MATRIX_EVIDENCE=/home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/database-matrix-wsl2-friend-20260926-run1
```

```bash
test ! -e "$MATRIX_EVIDENCE" && echo EVIDENCE-PATH-READY
```

Run the complete matrix command on one line:

```bash
python3 scripts/database/multidb_acceptance.py --dcg-home /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/runtime/accepted-linux-package/dcg-4.0.0-phase1-phase2-dev.20260920-linux-x64 --postgres-image docker.io/library/postgres:16 --mysql-image docker.io/library/mysql:8.0 --evidence /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/database-matrix-wsl2-friend-20260926-run1
```

```bash
jq '{result,phase,engines,preservation,cleanup}' /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/database-matrix-wsl2-friend-20260926-run1/results.json
```

Expected: PostgreSQL and MySQL both `PASS`; each returns IEMS HTTP 200, Newman 55 requests/107 assertions/zero failures, six DCG history rows, safe migration exit 0 and breaking migration exit 1. Containers and application ports are removed. SQLite is demonstrated by the deterministic IEMS section and the governed SQLite migration evidence.

## 7. Fast presentation using accepted evidence

Show the accepted Linux package report without starting anything:

```bash
jq '{status,archive,archive_sha256,compatibility_manifest_verified,java_build_commit,rust_commit,checks}' /home/sidd/projects/dcg-development-linux-20260920T113540Z/acceptance/acceptance-report.json
```

Show the already completed database matrix run without starting containers:

```bash
jq '{result,phase,engines,preservation,cleanup}' /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals/database-matrix-wsl2-20260926-run1/results.json
```

If that exact matrix directory has a different name, list only completed result files:

```bash
find /home/sidd/projects/iems-postgres-mysql-wsl2/.dcg/rehearsals -maxdepth 2 -path '*/database-matrix-wsl2-*/results.json' -print
```

These evidence commands are read-only. They do not start containers, Java, Rust or IEMS.

## 8. Safe final shutdown check

Package lifecycle processes must be stopped with the same `DCG_DATA_DIR` used to start them:

```bash
"$DCG_HOME/bin/stop" 2>/dev/null || true
```

Read-only inspection:

```bash
ss -ltnp | grep -E ':(8080|8081|8090)\b' || echo DEMO-PORTS-FREE
```

```bash
ps -ef | grep -E '[d]cgaimodel|[c]ontract-service' || echo NO-DCG-PROCESSES
```

Never use `pkill`, `killall`, broad `kill` commands, or container-wide deletion during the presentation. The maintained launchers and acceptance runners stop only processes and containers they own.
