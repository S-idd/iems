# Inclusive Education Management System (IEMS)

## Manual demo (no scripts)

[docs/manual-demo.md](docs/manual-demo.md): IEMS built and run by hand (`mvn`, `java -jar`,
Postman, `sqlite3`), first without DCG (a renamed field silently loses data), then with
`mvn clean package -Pdcg` (the same change fails the build). Every API class is checked; the runbook
ends with the answer sheet of what DCG catches and what it does not.

## Demo in 3 commands

IEMS, the DCG contract-service and the dcgaimodel advisory model, on Docker (macOS arm64 or
Linux / Windows WSL2 amd64). Needs Docker with Compose v2, ports 8080 and 8090 free, and about
4 GB of memory for Docker.

```bash
git clone https://github.com/S-idd/iems.git && cd iems
./demo.sh up      # preflight, pull the public GHCR images, start, wait until healthy
./demo.sh check   # compatible change PASS, breaking change FAIL, AI model vs DCG
./demo.sh run     # the presenter walkthrough: 6 acts, then a summary table
```

IEMS is then on http://127.0.0.1:8080 and DCG on http://127.0.0.1:8090.

| Command | What it does |
|---|---|
| `./demo.sh help` | Every command, one line each, and the exit codes |
| `./demo.sh preflight` | Check Docker, Compose, memory and ports 8080/8090 without starting anything (should take a second or two; `up` prints how long preflight, environment, pull and start each took) |
| `./demo.sh pull` | Download every image (including the DCG CLI and Newman images) without starting anything |
| `./demo.sh run [--no-pause]` | The presenter walkthrough below; pauses for Enter between acts in a terminal |
| `./demo.sh prepare` | Fetch everything `story` needs (pinned images, Maven volume with every plugin of the story's builds); afterwards the story runs offline |
| `./demo.sh story [--no-pause]` | The compile story: IEMS built live without and with DCG, in five steps ([Presenting the story](#presenting-the-story)) |
| `./demo.sh challenge` | "Let the panel break it": pick a DTO or a `contracts/*/candidate.json`, edit it, and the `-Pdcg` build says whether DCG lets it through ([Challenge mode](#challenge-mode)) |
| `./demo.sh cheat` | Manual demo step 7: rename `StudentDto.major` AND its approved schema on a throwaway branch; local build passes, the build against `origin/main` fails ([Cheat, AI, tour](#cheat-ai-and-tour)) |
| `./demo.sh ai [--strict]` | Manual demo step 8: a PASS and a FAIL check with the AI model's advice in one table; `--strict` shows the 422 |
| `./demo.sh tour [--no-pause]` | The demo in order, one title card per chapter: status, story, challenge, cheat, run (4 acts) |
| `./demo.sh check --contract <id>` | The live DCG check for another contract of `contracts/` (default `iems.enrollment`) |
| `./demo.sh cli <args...>` | The DCG CLI image with `contracts/` read-only at `/work/contracts`, e.g. `./demo.sh cli lint -p /work/contracts/iems.enrollment` |
| `./demo.sh versions` | Each image in use, where it came from (env, `demo/.env`, `demo/images.env` or default) and its source commit |
| `./demo.sh status` | Containers with health, plus the last shadow-inference line from DCG (`failure_stage`, and `error_code` when the model returned an error) |
| `./demo.sh logs [service]` | Follow logs (`iems`, `dcg`, `dcgaimodel`, `demo-init`; default all) |
| `./demo.sh check --model-off` | Stop the model, re-run the compatible check, show DCG failing open, restart the model |
| `./demo.sh creds` | Print the demo usernames and passwords (the only command that prints secrets) |
| `./demo.sh down` | Stop the containers, keep the data |
| `./demo.sh reset [--yes]` | Remove containers and data volumes (asks first unless `--yes`) |

Every image is pinned to a multi-arch digest in [demo/images.env](demo/images.env), resolved from
`ghcr.io/s-idd/{iems,dcg-contract-service,dcgaimodel,dcg-contract-cli}:main` and
`postman/newman:6.1.3-alpine`. Use another image (for example a local build) with `IEMS_IMAGE`,
`DCG_IMAGE`, `DCGAIMODEL_IMAGE`, `DCG_CLI_IMAGE` or `NEWMAN_IMAGE`, in the shell or in `demo/.env`,
e.g. `DCGAIMODEL_IMAGE=dcgaimodel:local ./demo.sh up`. Order: shell, `demo/.env`,
`demo/images.env`, then the `:main` default.
Move the host ports with `IEMS_HOST_PORT` / `DCG_HOST_PORT`. Details: [demo/README.md](demo/README.md).

### Updating the demo images

1. `scripts/dev/update-images.sh` re-pins `demo/images.env` to the current `:main` digests and prints old → new.
2. `./demo.sh reset --yes && ./demo.sh run --no-pause` checks the new images end to end.
3. Commit `demo/images.env` and open a PR; the weekly "demo-e2e (latest :main)" workflow warns before you need to.

### Presenting the demo

Tip: run `./demo.sh pull` (or `up`) once before presenting; the first download can take ~8 minutes on a fresh machine.
`./demo.sh run` then plays these acts in order (about 20 s of commands in all):

1. **Stack health**: three healthy containers; the AI model has no host port, only DCG can reach it.
2. **IEMS API (Newman)**: the Postman collection logs in and drives schools, students, scholarships and reports; the Notifications folder is skipped (it needs seeded data).
3. **Contracts with the DCG CLI**: all 4 event contracts lint and stay compatible; a breaking fixture fails (EXPECTED FAIL) and `explain` says why and how to fix it.
4. **DCG service check + AI table**: DCG decides PASS; three model seeds give advisory labels next to it.
5. **Strict mode**: DCG refuses to store a breaking version (HTTP 422, EXPECTED FAIL), so it can never become "latest".
6. **Fail-open**: with the model stopped, DCG still decides PASS; the AI is advisory and never blocks.

It ends with this table (times from a MacBook with the images already pulled):

```text
== Summary ==
  #  ACT                                      EXPECTED       RESULT         TIME
  1  Stack health                             PASS           PASS           1s
  2  IEMS API smoke tests (Newman)            PASS           PASS           2s
  3  Contracts with the DCG CLI               EXPECTED FAIL  EXPECTED FAIL  3s
  4  DCG service check + AI shadow table      PASS           PASS           2s
  5  Strict mode rejects a breaking version   EXPECTED FAIL  EXPECTED FAIL  0s
  6  Fail-open: model off                     PASS           PASS           12s
  total 20s
OK  every act gave its expected result
```

### Presenting the story

`./demo.sh story` builds IEMS **live from this checkout**, first without DCG and then with it,
and shows what a field rename does in each case. Every compile runs in the pinned
`maven:3.9-eclipse-temurin-21` container with `~/.m2` in the `iems-story-m2` volume (no Java on
the machine), offline (`--network none`). `./demo.sh run` is not changed by it.

```bash
./demo.sh prepare          # once, online: pinned images, Maven volume (DCG from .dcg-ref + all plugins)
./demo.sh story            # five steps, Enter between them (--no-pause: no prompts)
```

| Step | What happens | Expected |
|---|---|---|
| 1 Build and run WITHOUT DCG | `mvn package`: no DCG starter, no plugin. `jar tf` shows no DCG (no `BOOT-INF/lib/contract-*` jar, no `com/iems/dcg/validation` class). The jar runs on the demo SQLite profile; Newman is green; a student applies and `purpose` is stored. | PASS |
| 2 Rename `purpose` -> `reason` | A developer renames the field in `ScholarshipDto` (and the service) and in the request contract (`demo/compile-story/*.patch`, applied with `git apply`). `mvn package`: BUILD SUCCESS. | BUILD SUCCESS |
| 3 The real failure at run time | The app restarts with that jar. Newman goes red on "01 Apply" (`result.purpose`); a client that still sends `purpose` gets HTTP 200, `"reason": null`, and the row has `purpose` NULL in SQLite. | BREAK SHOWN |
| 4 Build and run WITH DCG | Revert. `mvn package -Pdcg`: six DCG checks PASS (four event contracts, the request contract, the schema generated from `ScholarshipDto`). `jar tf` shows the starter, contract-core and the guard classes. The app runs with the runtime guard on; Newman is green; a client that sends `reason` gets HTTP 422 naming `$.purpose`, nothing saved. | PASS |
| 5 The same rename WITH DCG | `mvn package -Pdcg` fails at `validate`: `DCG compatibility failed: [Field removed: purpose]`. With only the Java rename (contract forgotten), the generated-schema check fails the same way after compiling. `ls target/`: no jar. The running app is the same container with the same jar; Newman still green. | BUILD FAILURE |

How it is built:

- **Profile `dcg`** (`pom.xml`): the DCG starter, `src/dcg/java` (runtime guard, its validator
  config and the 422 handler) and `src/test-dcg/java`, and `contract-maven-plugin`. Without it,
  `ScholarshipService` publishes the APPLIED event directly (`DirectScholarshipAppliedPublisher`).
  CI builds and tests both ways; the published image, the Dockerfile and `./demo.sh run` use
  `-Pdcg`.
- **`api-contracts/`**: the `POST /api/scholarships` request contract (BACKWARD, checked in `dcg`
  and `dcg-demo`), and the JSON Schema generated from `ScholarshipDto` by victools 4.38.0, committed
  as the approved base. `ScholarshipDto` is the request and the response body, so response fields
  (`id`, `status`, `studentName`, ...) are checked too, which is right: removing or renaming a field
  a client reads breaks that client. See [api-contracts/README.md](api-contracts/README.md).
- **The running app** uses a copy of the jar (`demo/run/iems.jar`, git-ignored), so `mvn clean`
  cannot take the file away from it. It runs in the Maven image on an internal Docker network
  (`iems-story-net`, no internet, no host port) with Newman, so it does not clash with
  `./demo.sh up`. SQLite is read with `keinos/sqlite3` (pinned digest), read-only.
- **The developer's edits** are reverted after the scenario, on failure, on Ctrl-C and on exit;
  the story refuses to start when the edited files have local changes and checks at the end that
  `git status` is what it was before. Logs of every build and Newman run: `demo/run/`.

`./demo.sh down` stops the story's app, `./demo.sh reset` also deletes its data volume and
`demo/run/` (the Maven volume is kept).

Not in the Docker demo: the timeout / invalid-output / disagreement test adapters, the webhook, the Maven/Gradle gate, migrations, evidence replay and backup; those stay in the older native guides ([docs/iems-command-demo-dcg](docs/iems-command-demo-dcg/README.md)).

### Challenge mode

`./demo.sh challenge` lets the audience try to break the contracts themselves (after
`./demo.sh prepare`, offline):

1. **Pick a file**: type part of its name (case-insensitive; with [fzf](https://github.com/junegunn/fzf)
   installed the list filters live). Several matches: "N files match, pick a number:" and a
   numbered list. `q` quits (at the name and at the number prompt); an empty line asks again;
   Ctrl-D and Ctrl-C quit too. Keys typed during the editor or the build are discarded before
   each prompt. Editable: `src/main/java/com/iems/model/dto/*.java` (except `ApiResponse`,
   `PageResponse` and `SchoolRequestDTO`, which DCG does not check) and
   `contracts/*/candidate.json`. Approved versions (`contracts/*/v*.json`, `api-contracts/`,
   `runtime-contracts/`) are refused: they change only through an owner-reviewed PR.
2. **Edit it** in `$EDITOR` (default `code --wait`, else `nano`); save and close. The `git diff` is shown.
3. **Build** `mvn clean package -Pdcg -DskipTests` in the story's Maven container (tests are
   skipped here only, for speed). Verdict: `✓ BUILD SUCCESS` with the number of DCG checks passed,
   `✗ BUILD FAILURE` with the DCG check and its message, or `compile error (not DCG)` when Java
   itself does not compile (fix the callers, or use an IDE rename).
4. **Undo** (`[Y/n]`), then **another challenge** (`[y/N]`). Every edit is reverted when it ends,
   also on Ctrl-C; a file with earlier local changes is refused; `git status` is checked at the end.

Non-interactive (tests, CI): `DEMO_CHALLENGE_FILE=<name> EDITOR=<command> ./demo.sh challenge`,
optionally `DEMO_CHALLENGE_EXPECT=success|dcg|compile|refused` and `DEMO_CHALLENGE_FZF=0`.
`scripts/dev/test-challenge.sh` runs every case (demo-e2e runs it on amd64 and arm64).

### Cheat, AI and tour

- **`./demo.sh cheat`** (after `prepare`): on a throwaway branch `cheat-demo` it applies
  `demo/compile-story/cheat-rename-major-*.patch` (`StudentDto` `major` -> `fieldOfStudy`, the
  `dto.` calls in `StudentService`, and `api-contracts/iems.dto.StudentDto/v1.json` to match).
  The `-Pdcg` build passes; the same build with `-Ddcg.baseline.dir` pointing at a `git worktree`
  of `origin/main` fails with `Field removed: major`. PR #24 is the GitHub proof. The edits, the
  branch and the worktree are always removed; `git status` is checked.
- **`./demo.sh ai [--strict]`** (needs `demo/.env`): starts `dcg` + `dcgaimodel` with
  `demo/compose.review-mode.yaml` in their **own compose project `iems-demo-ai`, DCG on
  127.0.0.1:8091** (`DEMO_AI_PORT`), so its breaking enrollment v2 never meets the compatible v2
  that `run`/`check` register on 8090. Publishes scholarship v2 (compatible) and enrollment v2
  (breaking; HTTP 400 "must be greater" = already there), runs both checks, waits for the advisory
  and prints one table: DCG decision and breaking changes, AI label, P(SAFE/WARNING/BREAKING),
  the 3 seeds, AGREES/DISAGREES, and the two `/ui/checks/<id>` links. `--strict` restarts DCG in
  strict mode and shows the breaking v3 refused (HTTP 422, not stored). `down`/`reset` include it.
- **`./demo.sh tour [--no-pause]`**: status -> story -> challenge (`s` skips; skipped with
  `--no-pause`) -> cheat -> run, each after a title card with "What this shows" and three
  one-line notes ([Spring], [TOC], [8051]). The tour's run shows 4 acts (health, DCG CLI, service
  check + AI table, strict mode); `./demo.sh run` on its own keeps all 6. `ai` is not in the tour.

### Troubleshooting the demo

| Problem | What to do |
|---|---|
| `Docker daemon not reachable` (exit 3) | Start Docker Desktop and wait until it says running, then retry. |
| `port 8080 (for iems) is already in use` (or 8090 for dcg; exit 3) | Stop whatever uses it, or move the demo: `IEMS_HOST_PORT=18080 DCG_HOST_PORT=18090 ./demo.sh up`. |
| First `up` is slow | The first image pull can take ~8 minutes on a fresh WSL2 machine. Run `./demo.sh pull` before presenting; later starts take seconds. |
| Windows / WSL2 | Clone into the Linux home (`~/iems`), not under `/mnt/c` (much slower, and scripts can lose their executable bit). In Docker Desktop turn on Settings > Resources > WSL integration for your distro, and give it at least 4 GB of memory (`memory=` in `%UserProfile%\.wslconfig`). |
| What is running? | `./demo.sh versions` (images and source commits), `./demo.sh status` (health and the last model call), `./demo.sh logs [service]`. Start over with `./demo.sh reset --yes && ./demo.sh up`. |


A comprehensive school/college ERP system designed to support inclusive education with scholarships, accessibility reports, multi-tenant access, and real-time analytics.

## Architecture

- **Backend**: Spring Boot 3.x with Java 17
- **Database**: PostgreSQL with Flyway migrations
- **Caching**: Redis
- **Messaging**: RabbitMQ for commands, Kafka for events
- **Stream Processing**: Apache Flink
- **Monitoring**: Prometheus, Grafana, Zipkin
- **Containerization**: Docker Compose

## Features

- **Authentication & Authorization**: JWT-based with role-based access control
- **User Management**: Multi-role support (Admin, Teacher, Student, Parent, Support)
- **Accessibility Support**: Disability accommodations, accessibility reports
- **Scholarship Management**: Application processing with approval workflows
- **Event-Driven Architecture**: Real-time notifications and analytics
- **Comprehensive Monitoring**: Metrics, tracing, and dashboards

## Quick Start

### Prerequisites

- Java 17+
- Maven 3.8+
- Docker & Docker Compose
- WSL2 (for Windows users)

### Setup

1. **Clone and setup**:
```bash
git clone <repository-url>
cd iems
```

2. **Start infrastructure services**:
```bash
# Copy environment template
cp .env.example .env

# Start all services
docker compose up -d

# Wait for services to be ready (check logs)
docker compose logs -f
```

3. **Build and run the application**:

With `-Pdcg`, IEMS uses `com.ideas.contracts:contract-validation-spring-boot-starter` and
`contract-maven-plugin`, which are not published to a remote Maven repository. Install them into
`~/.m2` first. `.dcg-ref` in the repo
root holds the DCG commit IEMS builds and tests against (one full SHA of
[data-contract-governance](https://github.com/S-idd/data-contract-governance)); CI builds the
starter from that commit too.

```bash
# Install the pinned DCG starter (needs git and JDK 21; macOS and Linux/WSL2).
# Uses ../../dcg/data-contract-governance if present, through a detached worktree in .dcg/
# so your DCG branch is never changed; otherwise clones DCG into .dcg/src.
# Safe to re-run: it does nothing when that commit is already installed (--force rebuilds).
./scripts/dev/install-dcg-starter.sh

# Build the main application: without DCG, or with DCG (starter + runtime guard + contract checks)
mvn clean package -DskipTests
mvn clean package -DskipTests -Pdcg

# Run the application
mvn spring-boot:run

# Or run with Docker (dev profile + debug port 5005).
# docker-compose.dev.yml is an override file: always pass BOTH files, in this order.
# The image build needs the DCG starter in ~/.m2 first (scripts/dev/install-dcg-starter.sh).
# Plain `docker build` also needs: --build-context dcg-m2=$HOME/.m2/repository/com/ideas
# Host ports are bound to 127.0.0.1 only.
docker compose -f docker-compose.yml -f docker-compose.dev.yml up -d app
```

**Pre-built image.** `.github/workflows/publish-image.yml` publishes `ghcr.io/s-idd/iems` for
linux/amd64 and linux/arm64 on every push to `main` (tags `sha-<7>` and `main`) and on `v*` tags
(the version). Pull requests only build and smoke-test both architectures. To smoke-test an image
locally (it starts with the `db-demo,db-sqlite` profiles, no external services):

```bash
docker buildx build --load --build-context dcg-m2=$HOME/.m2/repository/com/ideas -t iems-smoke:local .
./scripts/ci/smoke-image.sh iems-smoke:local
```

4. **Build and deploy Flink job**:
```bash
cd flink-jobs
mvn clean package
docker build -t iems-flink-job .
```

5. **Verify setup**:
```bash
# Check application health
curl http://localhost:8080/actuator/health

# Check Kafka topics
docker compose exec kafka kafka-topics.sh --bootstrap-server localhost:9092 --list

# Check RabbitMQ
curl -u admin:admin123 http://localhost:15672/api/overview
```

## API Documentation

Once running, access:
- **Swagger UI**: http://localhost:8080/swagger-ui.html
- **API Docs**: http://localhost:8080/v3/api-docs

## Monitoring & Observability

- **Grafana**: http://localhost:3000 (admin/admin123)
- **Prometheus**: http://localhost:9090
- **Zipkin**: http://localhost:9411
- **RabbitMQ Management**: http://localhost:15672 (admin/admin123)
- **Kafdrop (Kafka UI)**: http://localhost:9000

## Testing

```bash
# Run unit tests
mvn test

# Run integration tests
mvn verify

# Run specific test profile
mvn test -Dspring.profiles.active=test
```

## Sample Usage Flow

1. **Register Admin User**:
```bash
curl -X POST http://localhost:8080/api/auth/register \
  -H "Content-Type: application/json" \
  -d '{"username":"admin","password":"admin123","email":"admin@school.com","role":"ADMIN"}'
```

2. **Login and Get Token**:
```bash
curl -X POST http://localhost:8080/api/auth/login \
  -H "Content-Type: application/json" \
  -d '{"username":"admin","password":"admin123"}'
```

3. **Create School**:
```bash
curl -X POST http://localhost:8080/api/schools \
  -H "Authorization: Bearer <token>" \
  -H "Content-Type: application/json" \
  -d '{"name":"Inclusive High School","address":"123 Main St","phone":"555-0123"}'
```

## Development

### Running in Development Mode

```bash
# Start only infrastructure
docker compose up -d postgres redis rabbitmq kafka zookeeper

# Run app with dev profile
mvn spring-boot:run -Dspring.profiles.active=dev
```

### Database Migrations

```bash
# Check migration status
mvn flyway:info

# Run migrations
mvn flyway:migrate

# Rollback (if needed)
mvn flyway:undo
```

## Production Deployment

See [docs/production-hardening.md](docs/production-hardening.md) for production deployment guidelines.

## Troubleshooting

See [docs/troubleshooting.md](docs/troubleshooting.md) for common issues and solutions.

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make changes with tests
4. Submit a pull request

## License

Copyright © 2024 IEMS Project. All rights reserved.
## DCG contract CLI (binary integration)

Run IEMS event-contract checks and record history in SQLite, PostgreSQL or MySQL
using the packaged DCG binary. See [the live-demo walkthrough](docs/dcg-cli-demo.md)
for installation, database settings, PASS/FAIL demos and the optional build gate.

```bash
./scripts/dcg.sh lint
./scripts/dcg.sh check sqlite
./scripts/dcg.sh demo sqlite
```

## PostgreSQL, MySQL, SQLite and DCG AI demo

See [the database and AI walkthrough](docs/database-ai-demo.md) for the three
local IEMS database profiles, guarded migrations, DCG check history, API smoke,
and the packaged advisory model demo.
