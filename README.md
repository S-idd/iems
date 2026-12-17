# Inclusive Education Management System (IEMS)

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
| `./demo.sh prepare [--build-local]` | Fetch everything `story` needs (pinned images, Maven volume); afterwards the story runs offline. `--build-local` also builds IEMS from this checkout |
| `./demo.sh story [1\|2\|3] [--no-pause]` | "DCG as an IEMS dependency" in three chapters ([Presenting the story](#presenting-the-story)) |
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

`./demo.sh story` tells one story in three chapters: **DCG enters IEMS as a dependency**. It
runs in its own compose project (`iems-story`, own volumes), so it never touches the data of
`./demo.sh run`; both use ports 8080/8090, so stop one before the other (`./demo.sh down`).

```bash
./demo.sh prepare          # once, online: pinned images, Maven volume with DCG's plugin
./demo.sh story            # all three chapters, Enter between them (--no-pause: no prompts)
./demo.sh story 2          # one chapter on its own
```

After `prepare` the story needs no network: images are local, compose runs with `--pull never`
and the Maven gate runs with `--network none`. No Java is needed on the machine: the gate runs in
`maven:3.9-eclipse-temurin-21` with `~/.m2` in the `iems-story-m2` volume, where `prepare` built
DCG's starter and `contract-maven-plugin` from the commit in `.dcg-ref`.

1. **IEMS on its own.** Only `iems` (+ `demo-init`) starts. A demo student (created like the
   Newman collection; the password stays in `demo/.env.story-student` and is never printed)
   applies for a scholarship. The row is shown through the API and straight from the SQLite file
   in the `iems_data` volume, read-only (`keinos/sqlite3`, pinned digest).
2. **IEMS breaks without DCG.** IEMS restarts with DEBUG for two Spring MVC loggers only (it logs
   nothing per request at INFO; `demo/story-debug.yaml`). *Loud:* `"amountRequested": "five
   thousand"` gets a generic HTTP 400 from Java's type check. *Silent:* `purpose` renamed to
   `reason` gets HTTP 200, and the API and SQLite both show `purpose` NULL: the data is gone
   and nothing noticed.
3. **IEMS protected by DCG.** *Build time:* the Maven plugin (`-Pdcg-demo`) fails
   `mvn -o validate` on the type change (`amount (number -> string)`, the fixture
   `scripts/dcg/fixtures/multiple-breaking/scholarship.json`, copied into the container only;
   `contracts/` is never changed), while plain `mvn -o validate` passes. Then DCG and the AI model
   join the running IEMS on the same volumes (the iems container is not touched). *Run time:* IEMS
   restarts with the DCG starter's guard on (`demo/story-guard.yaml`, contract
   `runtime-contracts/iems.scholarship.applied/v2.json` mounted read-only); the same rename now
   gets HTTP 422 naming `$.purpose`, one WARN line, and SQLite shows no new row.

Contract v2 adds an optional `purpose` that must be a non-empty string when present. DCG checks
v1 -> v2 as compatible in BACKWARD mode; the first design, with `purpose` required, failed
(`Required field added: purpose`), so the design changed, not the rule.

The story uses the pinned IEMS image (`IEMS_IMAGE` from `demo/images.env`, or your shell or
`demo/.env`), which has the guard; `prepare` builds nothing. To try changes in this checkout, opt
in to a local build: `./demo.sh prepare --build-local` (or `DEMO_STORY_IEMS_IMAGE=local ./demo.sh
prepare`), then `DEMO_STORY_IEMS_IMAGE=local ./demo.sh story`; the story then says
`LOCAL BUILD of this checkout` wherever it names the image. `DEMO_STORY_IEMS_IMAGE=<image>` uses
any other image.

On a MacBook (arm64), after `./demo.sh reset --yes` (which keeps the `iems-story-m2` volume),
`prepare` took 113 s (images 110 s, Maven volume 2 s, no IEMS build); from a fully cold machine add
about 275 s for the Maven volume. The local IEMS build (`--build-local`) adds about 476 s. Then the
story ends with:

```text
== Story summary ==
  IEMS image: ghcr.io/s-idd/iems@sha256:b44db87ebe8a... (images.env, commit 8e144014dc13)
  #  CHAPTER                    EXPECTED       RESULT         TIME
  1  IEMS on its own            PASS           PASS           8s
  2  IEMS breaks without DCG    BREAKS SHOWN   BREAKS SHOWN   10s
  3  IEMS protected by DCG      PROTECTED      PROTECTED      18s
  total 36s
OK  every chapter behaved as expected
```

Not in the Docker demo: the timeout / invalid-output / disagreement test adapters, the webhook, the Maven/Gradle gate, migrations, evidence replay and backup; those stay in the older native guides ([docs/iems-command-demo-dcg](docs/iems-command-demo-dcg/README.md)).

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

IEMS depends on `com.ideas.contracts:contract-validation-spring-boot-starter`, which is not
published to a remote Maven repository. Install it into `~/.m2` first. `.dcg-ref` in the repo
root holds the DCG commit IEMS builds and tests against (one full SHA of
[data-contract-governance](https://github.com/S-idd/data-contract-governance)); CI builds the
starter from that commit too.

```bash
# Install the pinned DCG starter (needs git and JDK 21; macOS and Linux/WSL2).
# Uses ../../dcg/data-contract-governance if present, through a detached worktree in .dcg/
# so your DCG branch is never changed; otherwise clones DCG into .dcg/src.
# Safe to re-run: it does nothing when that commit is already installed (--force rebuilds).
./scripts/dev/install-dcg-starter.sh

# Build the main application
mvn clean package -DskipTests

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
