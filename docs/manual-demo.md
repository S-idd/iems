# Manual demo: DCG catches breaking API changes at build time

Every step is a command a developer types (`mvn`, `java -jar`, `git`, `sqlite3`, `ls`, `cp`,
`jar`), a click in the Postman app, or an edit in the IDE. No shell scripts. (`./demo.sh` and
`demo/story.sh` stay in the repo for CI and as a backup; they are not used here.)

What it shows:

1. IEMS built and run **without** DCG: a renamed field silently loses data (HTTP 200, `purpose` NULL).
2. IEMS built **with** DCG (`mvn clean package -Pdcg`): the same rename fails the build, no jar is
   made, and the running app is untouched.
3. Any change to any API class (all 10 DTOs) is checked; the answer sheet at the end lists what is
   and is not caught.
4. Governance: approved schemas are immutable and owner-only; CI checks against `main`'s approved
   schemas, so editing a DTO **and** its schema in a PR passes locally but fails CI.

Commands are for macOS and WSL2 Ubuntu (bash/zsh). Run everything from the IEMS repo root
unless a step says otherwise. Timings are from a MacBook (arm64) with a warm `~/.m2`.

---

## Before the demo (once per machine)

### Tools

| Tool | macOS (Homebrew) | WSL2 Ubuntu |
|---|---|---|
| JDK 21 | `brew install openjdk@21` | `sudo apt update && sudo apt install -y openjdk-21-jdk-headless` |
| Maven 3.9 | `brew install maven` | `sudo apt install -y maven` (or `sdk install maven 3.9.12` with sdkman) |
| sqlite3 | preinstalled (`/usr/bin/sqlite3`) | `sudo apt install -y sqlite3` |
| git | preinstalled (Xcode CLT) | `sudo apt install -y git` |
| Postman | `brew install --cask postman` | Windows app: `winget install Postman.Postman` (reaches WSL2 on `localhost`) |

Check: `java -version` (21), `mvn -v` (its "Java version" line must say **21**), `sqlite3 --version`.
Homebrew's `maven` brings its own newest JDK (25) and uses it unless `JAVA_HOME` is set; on JDK 25
the `-Pdcg` tests fail (`Java 25 (69) is not supported by the current version of Byte Buddy`). So
every terminal of the demo starts with `export JAVA_HOME=...` (see "Right before the demo").
With sdkman instead of apt: `curl -s https://get.sdkman.io | bash`, then
`sdk install java 21.0.10-tem` and `sdk install maven 3.9.12`.

### Maven mirror (no credentials)

Maven Central rate-limits busy networks; IEMS CI uses Google's mirror. Put this in
`~/.m2/settings.xml` (same file on macOS and WSL2). The id is `central`, so artifacts already in
`~/.m2` stay valid offline.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<settings xmlns="http://maven.apache.org/SETTINGS/1.2.0"
          xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
          xsi:schemaLocation="http://maven.apache.org/SETTINGS/1.2.0 https://maven.apache.org/xsd/settings-1.2.0.xsd">
  <mirrors>
    <mirror>
      <id>central</id>
      <name>Maven Central mirror</name>
      <mirrorOf>central</mirrorOf>
      <url>https://maven-central.storage-download.googleapis.com/maven2/</url>
    </mirror>
  </mirrors>
</settings>
```

### Code

```sh
git clone https://github.com/S-idd/iems.git                      # or your existing clone
git clone https://github.com/S-idd/data-contract-governance.git dcg-ref   # next to iems/
cd iems
git switch main && git pull
```

### Warm-up (so the live builds take seconds, not minutes)

```sh
mvn clean package                                                   # downloads IEMS dependencies
cd ../dcg-ref && git checkout "$(cat ../iems/.dcg-ref)" \
  && mvn -DskipTests install -pl contract-validation-spring-boot-starter,contract-maven-plugin -am
cd ../iems && mvn clean package -Pdcg                               # downloads victools etc.
```

First run of each: about 2 minutes; afterwards seconds.

### Postman

Import `postman/iems-api-collection.json` and
`postman/iems-manual-demo.postman_environment.json`, select the environment
**IEMS Manual Demo (local-demo-only)**. You use only the **Manual demo** folder: requests 01-06 in
order, 07 only in step 4. Each request's **Tests** tab saves the token/ID for the next one (show it
once if asked).

### Right before the demo

Open two terminals in the repo root: **T1** for builds, **T2** for the running app. In **both**:

```sh
export JAVA_HOME=$(/usr/libexec/java_home -v 21)        # macOS
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64     # WSL2 Ubuntu (apt); sdkman sets it itself
mvn -v                                                  # "Java version: 21..."
```

Then in T1:

```sh
docker compose -p iems-demo down        # frees ports 8080/8090 if the Docker demo stack is running
cd ~/Personal_Projects/livedemoerp/iems  # WSL2: your clone's path
git status                               # nothing under src/, api-contracts/, pom.xml
```

---

## Step 1: IEMS without DCG, data in SQLite

**Say:** "This is the plain IEMS build. No DCG anywhere: not in the pom's default build, not in the jar."

T1:

```sh
rm -rf run && mkdir run
mvn clean package
jar tf target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar | grep -c BOOT-INF/lib/contract-
cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar
cat src/main/resources/application-manual-demo.properties
```

Expect: `BUILD SUCCESS` (about 9 s, 22 tests), the `grep -c` prints **0** (no DCG jars). The
properties file shows the local-demo values: loopback address, port 8080, SQLite at `run/iems.db`,
fake `local-demo-only` secrets. **Say:** "These values are fake and public on purpose; the app
refuses to start with them on anything but 127.0.0.1."

T2:

```sh
java -jar run/iems.jar --spring.profiles.active=manual-demo
```

Expect: `Started IemsApplication in ~4 seconds`, Tomcat on `127.0.0.1:8080`.

Postman, folder **Manual demo**: click **01 Login demo admin**, **02 Create school**,
**03 Register student user**, **04 Login student**, **05 Create student profile**, **06 Apply**.
Each returns HTTP 200; 06 returns `"purpose": "Assistive equipment"` and all its tests are green.

T1:

```sh
sqlite3 -header -column run/iems.db "SELECT id, scholarship_name, amount_requested, quote(purpose) AS purpose, status FROM scholarship_applications;"
```

Expect: one row, `purpose` = `'Assistive equipment'`, `status` = `PENDING`.

## Step 2: rename a field by hand, no DCG: the build passes

**Say:** "A developer renames `purpose` to `reason` in the API class. Nothing else."

IDE: in `src/main/java/com/iems/model/dto/ScholarshipDto.java` rename the field `purpose` to
`reason`, with its getter and setter (`getReason`, `setReason`), and fix the three callers in
`src/main/java/com/iems/service/ScholarshipService.java` (`dto.getPurpose()` twice,
`dto.setPurpose(` once). IntelliJ: *Rename* on the field and accept "rename getters/setters".
VS Code: F2 on the field, then F2 on the getter and the setter.

T1:

```sh
git diff --stat src
mvn clean package
```

Expect: 2 files changed (`ScholarshipDto.java`, `ScholarshipService.java`); `BUILD SUCCESS`. **Say:** "The compiler and the tests are happy."

## Step 3: run it: HTTP 200, but the data is lost

T2: stop the app (Ctrl+C), then

```sh
cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar
java -jar run/iems.jar --spring.profiles.active=manual-demo
```

(The copy can run in T1 while T2 is stopped; either order works.)

Postman: click **06 Apply** again (same request, same token: the JWT secret did not change).
Expect: HTTP **200**, the response has `"reason": null` and no `purpose`; the test
`result.purpose === 'Assistive equipment'` is **red**.

T1:

```sh
sqlite3 -header -column run/iems.db "SELECT id, quote(purpose) AS purpose, status FROM scholarship_applications ORDER BY id DESC LIMIT 2;"
```

Expect: the new row has `purpose` = **NULL**. **Say:** "Old clients still send `purpose`; Jackson
ignores it, the API says 200, and the data is gone. Nobody noticed at build time."

## Step 4: add DCG; same app, now with the contract checks and the runtime guard

T1:

```sh
git restore src
git status --short
```

Expect: no changes under `src/`.

**Say:** "DCG is a normal Maven dependency and plugin. I build it from source and install it into
my local Maven repository, so you see where it comes from."

```sh
rm -rf ~/.m2/repository/com/ideas          # optional: shows DCG arriving in ~/.m2 live
cd ../dcg-ref
git checkout "$(cat ../iems/.dcg-ref)"
git log --oneline -1
mvn -DskipTests install -pl contract-validation-spring-boot-starter,contract-maven-plugin -am
ls ~/.m2/repository/com/ideas/contracts/contract-validation-spring-boot-starter/4.0.0-rc.1/ ~/.m2/repository/com/ideas/contracts/contract-maven-plugin/4.0.0-rc.1/
cd ../iems
```

Expect: `BUILD SUCCESS` for 5 modules (about 5 s warm), then the two folders each list a
`...-4.0.0-rc.1.jar` and `.pom`.

Show where IEMS uses it (the `dcg` profile in `pom.xml`):

```sh
grep -n -B2 -A2 "contract-validation-spring-boot-starter\|<artifactId>contract-maven-plugin\|<artifactId>jsonschema-maven-plugin" pom.xml
```

**Say:** "Profile `dcg`: the starter (runtime guard), victools (generates a JSON Schema from every
API class), and DCG's Maven plugin, which compares each generated schema with its approved version
in `api-contracts/`."

```sh
mvn clean package -Pdcg
jar tf target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar | grep BOOT-INF/lib/contract-
cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar
```

Expect: 15 lines `DCG local compatibility: PASS` (5 at `validate`, 10 at `process-classes`, one per
DTO), `BUILD SUCCESS` (about 13 s, 36 tests), then two jars:
`contract-validation-spring-boot-starter-4.0.0-rc.1.jar` and `contract-core-4.0.0-rc.1.jar`.

T2: Ctrl+C, then start with the runtime guard on:

```sh
java -jar run/iems.jar --spring.profiles.active=manual-demo --contract.validation.enabled=true
```

Postman: **06 Apply** → HTTP 200, all tests green. **07 Empty purpose (runtime guard)** → HTTP
**422** `CONTRACT_PAYLOAD_INVALID`, field `$.purpose` (the guard checks the APPLIED event against
`runtime-contracts/iems.scholarship.applied/v2.json`; it is read from the repo root, so start the
jar there).

## Step 5: the same rename with DCG: BUILD FAILURE, no jar, running app untouched

IDE: the same rename as in step 2 (field, getter, setter, three callers).

T1:

```sh
mvn clean package -Pdcg
ls target/*.jar
ls -l run/
```

Expect:

```
[INFO] --- contract:4.0.0-rc.1:check-compat (dcg-iems-scholarship-dto-generated) ...
[ERROR] Failed to execute goal com.ideas.contracts:contract-maven-plugin:4.0.0-rc.1:check-compat (dcg-iems-scholarship-dto-generated) ...: DCG compatibility failed: [Field removed: purpose]
[INFO] BUILD FAILURE
ls: target/*.jar: No such file or directory
```

(about 4 s; it fails right after compiling, before tests and packaging). `run/iems.jar` still has
the step-4 timestamp. Postman: **06 Apply** → HTTP 200, all tests green: the running app is the
good build. **Say:** "The broken change never became a jar."

T1: `git restore src`

## Step 6: the professor's change, in any DTO

The 10 checked classes are in `src/main/java/com/iems/model/dto/` (all except `ApiResponse`,
`PageResponse`, `SchoolRequestDTO`; see `api-contracts/README.md`). Make any change, then:

```sh
mvn clean package -Pdcg
```

Read the result against the answer sheet below (which DTO, which message). Then `git restore src`.
If the change does not compile (for example a deleted field still used in a service), that is the
compiler, not DCG; fix the callers and build again.

## Step 7: "cheating": edit the DTO and its approved schema

**Say:** "What if a developer also edits the approved schema so the local build passes?"

```sh
git switch -c cheat-demo
```

IDE: in `StudentDto.java` rename `major` to `fieldOfStudy` (field, getter, setter) and fix the
callers in `StudentService.java` (`dto.getMajor()`, `dto.setMajor(`). In
`api-contracts/iems.dto.StudentDto/v1.json` rename the property `"major"` to `"fieldOfStudy"`.

```sh
mvn clean package -Pdcg
```

Expect: `BUILD SUCCESS`: locally the branch's own copy of the schema is the base.

Now check against the approved schemas on `main`, the way CI does (a second, read-only checkout
of `origin/main` with `git worktree`):

```sh
git fetch origin
git worktree add --detach ../iems-main-baseline origin/main
mvn clean package -Pdcg -Ddcg.baseline.dir=../iems-main-baseline
git worktree remove ../iems-main-baseline
```

Expect: `check-compat (dcg-api-StudentDto) ... DCG compatibility failed: [Field removed: major]`,
`BUILD FAILURE`.

On GitHub (a PR from such a branch; the proof PR is linked in the PR description of this change):

- **Approved schemas are immutable**: FAIL, `M api-contracts/iems.dto.StudentDto/v1.json`.
- **Build and Test (with-dcg)**: FAIL, `Field removed: major` (base schemas from `origin/main`).
- Merge blocked: `api-contracts/` and the DTO's approved schema are owned by @S-idd
  (`.github/CODEOWNERS`; enforced by branch protection "Require review from Code Owners").

If the baseline is older than the approved schema a check names (for example an old `main`),
the build fails closed with `DCG execution failed ... v2.json` (base schema not found), never passes.

Clean up:

```sh
git restore src api-contracts
git switch main
git branch -D cheat-demo
```

## Step 8 (optional): DCG's web UI, one PASS and one FAIL check, each with the AI's advice

DCG (8090) and the advisory AI model (no host port) in Docker; not the Dockerized IEMS (the jar
from step 4 keeps 8080). DCG decides PASS/FAIL; the AI only advises and its answer is shown next
to DCG's.

**Why "review mode" here, and only here.** DCG's default is strict mode: it refuses to register a
breaking version (HTTP 422), so no FAIL check exists for the AI to look at.
`demo/compose.review-mode.yaml` turns strict mode off for DCG only so the breaking version is
stored as a proposal; it then also becomes the latest registered version, so it is not for real use.

### Before the demo (once per machine; needs Docker Desktop, or Docker in WSL2)

```sh
demo/init-env.sh        # creates demo/.env (DCG user dcg-demo-admin + random password); never prints it
grep '^DCG_APP_PASSWORD=' demo/.env | cut -d= -f2 | pbcopy      # macOS: password to the clipboard
grep '^DCG_APP_PASSWORD=' demo/.env | cut -d= -f2 | clip.exe    # WSL2
```

Postman (fallback): import `postman/dcg-governance-collection.json` and
`postman/dcg-governance-environment.json`; in that environment set `dcg_base_url` to
`http://127.0.0.1:8090`, `dcg_username` to `dcg-demo-admin` and `dcg_password` to the password.
Do it off the projector. Use only the folders **Manual demo step 8 ...** and **... step 8c ...**.

The stack keeps its data in Docker volumes. `docker compose -p iems-demo down -v` deletes them (DCG
contracts, check history, and the Dockerized IEMS's data): the next start is a fresh laptop again,
with only the v1 schemas. Without `-v`, everything done below is still there next time.

### Start DCG in review mode

```sh
docker compose -f demo/compose.yaml -f demo/compose.review-mode.yaml \
  --env-file demo/images.env --env-file demo/.env up -d --wait dcg dcgaimodel
docker compose -p iems-demo ps          # dcg and dcgaimodel: healthy
```

Publish the compatible scholarship v2 (v1 plus an optional field `sourceSystem`). Postman:
**Publish compatible scholarship v2 (skip if v2 already exists)** → HTTP 201. HTTP 400 "New version
must be greater than existing latest version v2" means it is already there: skip. Backup:

```sh
set -a; . demo/.env; set +a             # loads the credentials into this shell; prints nothing
jq -n --slurpfile s contracts/iems.scholarship/v1.json \
  '{version:"v2",schema:($s[0]|.properties.sourceSystem={type:"string"})}' \
| curl -s -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  --data @- http://127.0.0.1:8090/contracts/iems.scholarship/versions -w '\nHTTP %{http_code}\n'
```

### 8a: PASS, in the browser

1. Open <http://127.0.0.1:8090/ui>. The browser asks for a login: `dcg-demo-admin` and the password.
2. **Contracts** → `iems.scholarship` → Base `v1`, Candidate `v2` → **Run Check**.
3. The check page opens. Reload after 2-5 s until the **AI Advisory** box is filled (before that it
   says "Advisory disabled or pending").

Expected: Status **PASS**, no breaking changes; AI Advisory: Status AVAILABLE, Prediction **SAFE**
(SAFE ≈ 0.99999), Relationship **AGREES**.

![PASS check with AI advisory SAFE / AGREES](img/manual-demo-step8-pass.png)

### 8b: FAIL, in the browser

Propose the breaking enrollment v2 (`studentId` integer → string, `scripts/dcg/fixtures/breaking.json`).
Postman: **Propose breaking enrollment v2 (review mode)** → HTTP 201. HTTP 400 "must be greater than
... v2": already proposed in this volume, skip. HTTP 422 `COMPATIBILITY_FAILED`: DCG runs in strict
mode, so it was started without `-f demo/compose.review-mode.yaml`. Backup:

```sh
jq -n --slurpfile s scripts/dcg/fixtures/breaking.json '{version:"v2",schema:$s[0]}' \
| curl -s -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  --data @- http://127.0.0.1:8090/contracts/iems.enrollment/versions -w '\nHTTP %{http_code}\n'
```

Then in the browser: **Contracts** → `iems.enrollment` → Base `v1`, Candidate `v2` → **Run Check**,
reload until the AI Advisory is filled.

Expected: Status **FAIL**, Breaking Changes `Field type changed: studentId (integer -> string)`;
AI Advisory: Prediction **BREAKING** (BREAKING ≈ 0.9999998), Relationship **AGREES**: the model
flags the breaking schema on its own, and agrees with DCG.

![FAIL check with AI advisory BREAKING / AGREES](img/manual-demo-step8-fail.png)

Postman instead of the browser: the same folder, in order: **PASS: submit ...**, **PASS:
deterministic result** (click again while `QUEUED`), **PASS: AI advisory** (click again on HTTP
204), then the same three **FAIL: ...** requests. Each request's Tests tab shows the expected result.

Do not worry about two things on the check page:
- The **API Command** box shows `curl "http://localhost:8080/checks/..."`: that is DCG's port inside
  its container. On this machine DCG is 8090 (8080 is IEMS). Ignore it.
- The probabilities may show in scientific notation (`1.19e-13`, `3.17E-7`) right after the page
  loads, and as decimals after a refresh. Same numbers.

### 8c (optional): strict mode, the default, rejects the breaking change

```sh
docker compose -f demo/compose.yaml --env-file demo/images.env --env-file demo/.env up -d --wait dcg
```

(Same command without the override: DCG restarts in strict mode; the volumes are kept.) Postman,
folder **Manual demo step 8c (Docker, strict mode) ...**: **Strict mode: propose breaking enrollment
v3** → HTTP **422** `COMPATIBILITY_FAILED`, "Breaking changes: Field removed: courseName"; **Enrollment
versions (v3 absent)** → not stored. Backup:

```sh
jq -n --slurpfile s scripts/dcg/fixtures/breaking.json '{version:"v3",schema:($s[0]|del(.properties.courseName))}' \
| curl -s -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  --data @- http://127.0.0.1:8090/contracts/iems.enrollment/versions -w '\nHTTP %{http_code}\n'
```

v3 is v2 **without `courseName`**: strict mode compares a new version with the latest one (here the
v2 proposal), so the change must break against v2. A v3 equal to v2 would be accepted (HTTP 201).

Stop: `docker compose -p iems-demo stop dcg dcgaimodel`. Reset to a fresh laptop:
`docker compose -p iems-demo down -v`.

## After the demo

T2: Ctrl+C. Then `rm -rf run` (the jar and the SQLite database), `git status`.

---

## Answer sheet

### Test matrix (each row is a real `mvn clean package -Pdcg` on a temporary edit, reverted after)

Run on this branch (JDK 21, warm `~/.m2`). "Check" is the failing execution id shown in the Maven output.

| # | DTO | Change | Expected | Result | Check | DCG message | Time |
|---|---|---|---|---|---|---|---|
| S1 | ScholarshipDto | rename `purpose` → `reason` (field, getter, setter, callers) | FAIL | **FAIL** | `dcg-iems-scholarship-dto-generated` | `Field removed: purpose` | 3.9s |
| S2 | ScholarshipDto | delete `justification` | FAIL | **FAIL** | `dcg-iems-scholarship-dto-generated` | `Field removed: justification` | 3.7s |
| S3 | ScholarshipDto | `financialNeedScore` Integer → String | FAIL | **FAIL** | `dcg-iems-scholarship-dto-generated` | `Field type changed: financialNeedScore (integer -> string)` | 3.6s |
| S4 | ScholarshipDto | add `@NotNull` to existing `purpose` | FAIL | **FAIL** | `dcg-iems-scholarship-dto-generated` | `Required field added: purpose` | 3.8s |
| S5 | ScholarshipDto | add new optional field `referenceCode` | PASS | **PASS** | — | 15 checks PASS | 12.8s |
| S6 | ScholarshipDto | change only method logic (`setPurpose` trims) | PASS | **PASS** | — | 15 checks PASS | 12.5s |
| T1 | StudentDto | rename `major` → `fieldOfStudy` | FAIL | **FAIL** | `dcg-api-StudentDto` | `Field removed: major` | 3.9s |
| T2 | StudentDto | delete `assistiveTechnology` | FAIL | **FAIL** | `dcg-api-StudentDto` | `Field removed: assistiveTechnology` | 3.9s |
| T3 | StudentDto | `gpa` Double → String | FAIL | **FAIL** | `dcg-api-StudentDto` | `Field type changed: gpa (number -> string)` | 3.8s |
| T4 | StudentDto | add `@NotNull` to existing `studentNumber` | FAIL | **FAIL** | `dcg-api-StudentDto` | `Required field added: studentNumber` | 3.7s |
| T5 | StudentDto | add new optional field `nationality` | PASS | **PASS** | — | 15 checks PASS | 12.9s |
| T6 | StudentDto | change only method logic (`getGpa` rounds) | PASS | **PASS** | — | 15 checks PASS | 12.4s |
| N1 | NotificationDto (record) | rename component `title` → `subject` | FAIL | **FAIL** | `dcg-api-NotificationDto` | `Field removed: title` | 3.9s |
| N2 | NotificationDto (record) | delete component `type` | FAIL | **FAIL** | `dcg-api-NotificationDto` | `Field removed: type` | 3.8s |
| N3 | NotificationDto (record) | `isRead` Boolean → String | FAIL | **FAIL** | `dcg-api-NotificationDto` | `Field type changed: isRead (boolean -> string)` | 3.8s |
| N4 | NotificationDto (record) | add `@NotNull` to existing `message` | FAIL | **FAIL** | `dcg-api-NotificationDto` | `Required field added: message` | 3.9s |
| N5 | NotificationDto (record) | add new optional component `category` | PASS | **PASS** | — | 15 checks PASS | 13.0s |
| N6 | NotificationDto (record) | change only method logic (`from()` trims title) | PASS | **PASS** | — | 15 checks PASS | 12.4s |

Every FAIL stops at `process-classes` (after compiling, before tests): no jar.

More changes a professor might try (also real runs):

| # | Where | Change | Result | DCG message | Note |
|---|---|---|---|---|---|
| X1 | ScholarshipDto | rename only the getter/setter (`getReason`/`setReason`); field still `purpose` | **FAIL** | `Field removed: purpose` | caught (the JSON property really changes to `reason`) |
| X14 | SchoolDto | rename only the private field `website` → `websiteUrl`; getter/setter keep `getWebsite` | **FAIL** | `Field removed: website` | **false positive**: the JSON still has `"website"` (checked with Jackson); victools drops a field with no matching accessor. Safe direction: fails, never silently passes |
| X2 | ScholarshipDto | `@JsonProperty("reason")` on field `purpose` | **FAIL** | `Field removed: purpose` | caught |
| X10 | ScholarshipDto | `@JsonIgnore` on `justification` | **FAIL** | `Field removed: justification` | caught |
| X3 | ScholarshipDto | `@Size(max = 10)` on `purpose` | **FAIL** | `Constraint tightened: purpose.maxLength (unbounded -> 10)` | caught |
| X8 | ScholarshipDto | `amountRequested` BigDecimal → Long | **FAIL** | `Field type changed: amountRequested (number -> integer)` | caught |
| X9 | ScholarshipDto | `applicationDate` LocalDate → LocalDateTime | **FAIL** | `Constraint tightened: applicationDate.format ("date" -> "date-time")` | caught |
| E1 | ScholarshipStatus | remove an enum value of `status` (simulated: the approved schema has one more value) | **FAIL** | `Enum value removed: status.ARCHIVED` | caught |
| X4 | ScholarshipStatus | add enum value `ON_HOLD` to `ScholarshipStatus` | PASS | 15 checks PASS | not caught (see 2 below) |
| X7 | ScholarshipDto | remove `@NotNull` from `studentId` | PASS | 15 checks PASS | not caught (see 3 below) |
| X12 | StudentDto | StudentDto `currentYear` Integer → Long | PASS | 15 checks PASS | correct: same JSON type `integer` |
| X6 | ScholarshipApplication (entity) | entity `ScholarshipApplication`: `@Column(name = "reason")` on `purpose` | PASS | 15 checks PASS | not caught (see 1 below) |
| X11 | ScholarshipController | remove `@Valid` from the POST body in `ScholarshipController` | PASS | 15 checks PASS | not caught (see 4 below) |
| X13 | ScholarshipController | path `/api/scholarships` → `/api/scholarship-applications` | test failure | — | DCG passes; 3 existing tests failed (see 5 below) |
| X5 | ScholarshipStatus | remove enum constant `CANCELLED` (used in the service) | compile error | — | compile error before DCG (see 9 below) |

### What DCG does NOT catch (honest list)

DCG compares JSON Schemas generated from the API classes in `com.iems.model.dto`. Anything that
does not change those schemas is invisible to it:

1. **Entity / database changes** (X6): renaming a column or changing an entity does not touch the
   DTO schema. DCG PASS; the app then fails at startup (Hibernate `ddl-auto=validate` against the
   Flyway schema), or a migration breaks data. Database migrations have their own gate (the
   approved migration checksums, `ApprovedDemoMigrationsTest`), not the API contract check.
2. **New enum values** (X4): adding a constant widens the schema's `enum`; BACKWARD treats that as
   compatible. A client with a strict enum can still break on the new value in a response.
3. **Looser rules** (X7): removing `@NotNull`/`@Size` is compatible for requests (BACKWARD), but a
   response field that used to be guaranteed may now be missing for readers.
4. **Validation no longer enforced** (X11): removing `@Valid` (or a custom validator) leaves the
   schema saying `required` while the server stops checking.
5. **Endpoint changes** (X13): path, HTTP method, query and path parameters, status codes and
   headers are not in the body schemas. (Here the existing tests caught the path change.)
6. **Same JSON, different meaning** (by design, not run): units (rupees → paise), semantics of a
   status, default values, rounding. X12 (Integer → Long) is correctly not flagged: the JSON is the
   same.
7. **Global Jackson configuration** (by design, not run): `spring.jackson.property-naming-strategy`
   (snake_case), `default-property-inclusion` (`NON_NULL`), date formats, custom `ObjectMapper`
   modules, custom serializers, `@JsonFormat(pattern = ...)` (the schema keeps `format: date`).
8. **Types outside the checked classes**: the generic envelope `ApiResponse<T>` (its
   `success/message/data/timestamp` fields), Spring's `Page<T>` structure, `Map<String, Object>`
   statistics responses, scalar responses, and the DCG webhook's raw `JsonNode`. A new DTO class is
   not silently skipped: `ApiContractCoverageTest` fails until it has an approved schema and a check.
9. **Changes that do not compile** are stopped by the compiler, not DCG (for example removing an
   enum constant that is used, or deleting a field a service still calls).
10. **Event and runtime contracts** are checked separately (`contracts/` at `validate`,
    `runtime-contracts/` by the runtime guard), only when their files change; a Java change to the
    Kafka event class `ScholarshipEvent` is not compared with `contracts/iems.scholarship`.

And one **false positive** (DCG fails although the API did not change): renaming only a private
field while its getter and setter keep the old name (X14). Jackson still writes the old property
name (from the getter); victools reads fields and drops a field without a matching accessor, so the
schema loses the property. It fails, it never silently passes; rename the accessors too (as an IDE
rename does) or keep the field name.

### Governance answers

- **Who may change an approved schema?** Only the owner: `contracts/`, `api-contracts/`,
  `runtime-contracts/`, `pom.xml` and `.github/` are owned by @S-idd (`.github/CODEOWNERS`); with
  branch protection "Require review from Code Owners" nobody else can merge such a change.
- **Are approved versions immutable?** Yes: CI job "Approved schemas are immutable" fails a PR that
  modifies, renames or deletes an existing `<id>/v<N>.json`. A change is a new `v<N+1>.json`.
- **Which baseline does CI use?** `main`'s: on a PR the with-dcg job extracts `contracts/`,
  `api-contracts/` and `runtime-contracts/` from `origin/main` (`git archive`) and builds with
  `-Ddcg.baseline.dir` pointing at it. The PR's own copies are never the base.
- **How does an approved change get in?** PR 1: the new schema file `v<N+1>.json` (owner review).
  PR 2: the code change and the pom moving that check to `v<N+1>` (CI now finds it on `main`).
- **Why `iems.scholarship.dto/v2.json`?** v2 only records `required: [amountRequested,
  scholarshipName, studentId]`, rules `@Valid` already enforced (a request without them got HTTP
  400 before v2 existed). Not an API change; v1 is unchanged.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `Port 8080 was already in use` | `docker compose -p iems-demo down`, or stop the other `java -jar` (Ctrl+C in T2). |
| `The manual-demo profile ... must listen on a loopback address` | Something set `SERVER_ADDRESS`/`server.address`; unset it. The guard is intentional. |
| `cannot run together with other profiles` | Use only `--spring.profiles.active=manual-demo`. |
| `Could not resolve ... contract-validation-spring-boot-starter:4.0.0-rc.1` with `-Pdcg` | Run the DCG install of step 4. |
| Postman 401/403 | Run 01-05 again (03 needs 02's school; 06 needs 04's student token). |
| `[SQLITE_CANTOPEN]` at startup | Start the jar from the repo root, after `mkdir run`. |
| `Java 25 (69) is not supported by the current version of Byte Buddy` (13 test errors with `-Pdcg`) | Maven runs on JDK 25: `export JAVA_HOME=...` (JDK 21) in that terminal, `mvn -v`. |
| Maven `Non-resolvable parent POM ... offline` | Use the settings.xml above (mirror id `central`). |
