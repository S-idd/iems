# Manual demo: DCG catches breaking API changes at build time

## What this demo proves

1. Without DCG, renaming one API field compiles, passes the tests, and silently loses data (HTTP 200, `purpose` = NULL).
2. With DCG (`mvn clean package -Pdcg`), the same rename fails the build: no jar is made, and the running app is untouched.
3. Every API class (10 DTOs) is checked. The answer sheet (Part E) lists exactly what is and is not caught.
4. A runtime guard rejects an invalid event payload (HTTP 422) even when the code compiles.
5. Governance: approved schemas are owner-only and immutable, and CI checks against `main`'s copy, so "cheating" passes locally but fails on GitHub.
6. DCG's web UI shows a PASS and a FAIL check; an AI model independently says SAFE / BREAKING and agrees with DCG. It only advises; DCG decides.

## Contents

- [Part A: One-time setup](#part-a-one-time-setup) (A1 Java 21, A2 Maven mirror, A3 folders and code, A4 demo/.env, A5 Postman, A6 warm-up, A7 before you present)
- [Part B: The demo](#part-b-the-demo) (steps 1-8)
- [Part C: Troubleshooting](#part-c-troubleshooting)
- [Part D: Reset and cleanup](#part-d-reset-and-cleanup)
- [Part E: Answer sheet](#part-e-answer-sheet)

How to read the commands:

- Every command in Part B is the same on macOS and on Windows WSL2 (Ubuntu). Only Part A has separate macOS and WSL2 sections.
- Every action names where it happens:
  - **[T1 build terminal]**: builds and checks.
  - **[T2 app terminal]**: the running app (and only that).
  - **[IDE]**, **[Postman]**, **[Browser]**.
- Both terminals always stay in `~/demo/iems`.
- Timings are from a MacBook (arm64) with a warm `~/.m2`.

---

# Part A: One-time setup

This is preparation, done once per machine, not part of the demo. A1-A6 take about 20 minutes the
first time. A7 is the checklist for right before you present.

## A1. Java 21, permanently

Every terminal must use JDK 21: Maven, `java` and `javac`. The demo fails in confusing ways on any
other JDK (see Part C).

### macOS

Docker Desktop, Postman and Homebrew are assumed. Install JDK 21, Maven and git:

```sh
brew install openjdk@21 maven git
sudo ln -sfn "$(brew --prefix)/opt/openjdk@21/libexec/openjdk.jdk" /Library/Java/JavaVirtualMachines/openjdk-21.jdk
```

(If `/usr/libexec/java_home -V` already lists a 21, for example an Oracle JDK 21, skip the `ln` line.)
`sqlite3` is preinstalled on macOS.

Make JDK 21 the default in every new terminal (zsh):

```sh
grep -q 'java_home -v 21' ~/.zshrc || echo 'export JAVA_HOME=$(/usr/libexec/java_home -v 21)' >> ~/.zshrc
source ~/.zshrc
```

Why: Homebrew's `maven` brings its own newest JDK (25) and uses it unless `JAVA_HOME` is set. On
JDK 25 the `-Pdcg` build has 13 test errors (`Java 25 (69) is not supported by the current version
of Byte Buddy`).

### Windows WSL2 (Ubuntu)

Install Docker Desktop for Windows and turn on *Settings → Resources → WSL integration* for your
Ubuntu. Install Postman for Windows (`winget install Postman.Postman`); it reaches WSL2 on
`127.0.0.1`. Then, in the Ubuntu terminal:

```sh
sudo apt update && sudo apt install -y openjdk-21-jdk-headless maven sqlite3 git jq curl
```

Install the `-jdk-` package, not `-jre-`: `javac` must exist. `jq` and `curl` are used in step 8.

Make JDK 21 the default in every new terminal (bash):

```sh
grep -q 'java-21-openjdk-amd64' ~/.bashrc || echo 'export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64' >> ~/.bashrc
grep -q 'PATH="$JAVA_HOME/bin' ~/.bashrc || echo 'export PATH="$JAVA_HOME/bin:$PATH"' >> ~/.bashrc
source ~/.bashrc
sudo update-alternatives --config java
sudo update-alternatives --config javac
```

In both `update-alternatives` menus, pick the `java-21-openjdk` entry. If it says "There is only one
alternative", that is fine.

Why: with only a JRE, or with another JDK first on the `PATH`, Maven fails with
`release version 21 not supported` or cannot find `javac`.

### Check (both)

```sh
java -version
javac -version
mvn -v
```

Expect: `java -version` says `21.x`, `javac -version` says `javac 21.x`, and the `Java version:` line
of `mvn -v` says `21.x`. Open a **new** terminal and check again; it must still say 21.

## A2. Maven mirror (no credentials)

Maven Central rate-limits busy networks, so IEMS CI uses Google's mirror. Create
`~/.m2/settings.xml` (the same file on macOS and WSL2; `mkdir -p ~/.m2` first). The id is
`central`, so artifacts already in `~/.m2` stay valid offline.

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

## A3. Folders and code

The layout is the same on both systems: `~/demo/iems` (the app) and `~/demo/dcg-ref` (DCG's source)
side by side. On WSL2, keep them in the Linux home (`~`), not under `/mnt/c`.

```sh
mkdir -p ~/demo
cd ~/demo
git clone https://github.com/S-idd/iems.git
git clone https://github.com/S-idd/data-contract-governance.git dcg-ref
```

Check out the release of IEMS that contains this guide:

```sh
cd ~/demo/iems
git checkout demo-2026-12.5
```

If git says `pathspec 'demo-2026-12.5' did not match`, that release is not tagged yet; use
`git checkout ui-breaking-advisory` instead.

Check out the DCG commit IEMS is pinned to (its file `.dcg-ref`; tag `demo-2026-12.2`):

```sh
cd ~/demo/dcg-ref
git checkout "$(cat ~/demo/iems/.dcg-ref)"
git log --oneline -1
```

Expect: `c7b3ac5 Merge pull request #71 from S-idd/maven-mirror-ci`.

## A4. demo/.env (DCG credentials)

This is setup, not the demo. It creates `demo/.env` with a DCG user `dcg-demo-admin` and a random
password, used by the Docker DCG in step 8. It never prints a secret and never overwrites an
existing file.

```sh
cd ~/demo/iems
demo/init-env.sh
```

Expect: `Created demo/.env (mode 600) ...` (or `demo/.env already exists; leaving it unchanged.`).
You need the password in A5 and A7. Copy it to the clipboard without showing it on screen:

macOS:

```sh
grep '^DCG_APP_PASSWORD=' demo/.env | cut -d= -f2 | pbcopy
```

Windows WSL2:

```sh
grep '^DCG_APP_PASSWORD=' demo/.env | cut -d= -f2 | clip.exe
```

## A5. Postman

In Postman, *Import* these four files from `~/demo/iems/postman/`. On Windows, the WSL2 folder is
`\\wsl$\Ubuntu\home\<you>\demo\iems\postman`.

- `iems-api-collection.json`
- `iems-manual-demo.postman_environment.json`
- `dcg-governance-collection.json`
- `dcg-governance-environment.json`

Each collection needs its own environment; pick it in the environment drop-down (top right) before
sending:

| Used in | Collection | Environment (top-right drop-down) | Folder |
|---|---|---|---|
| Steps 1, 3, 4, 5 | IEMS API (`iems-api-collection.json`) | **IEMS Manual Demo (local-demo-only)** | **Manual demo** |
| Step 8 | IEMS DCG Governance Service Demo (`dcg-governance-collection.json`) | **IEMS DCG local isolated service** | **Manual demo step 8 ...** and **Manual demo step 8c ...** |

Do not use the environment **IEMS Demo (local)** (from `iems-demo.postman_environment.json`) or any
other folder: their URLs and passwords are for other setups.

Set the values. Open the environment, type in the **Current value** column, and save with
Cmd+S (macOS) or Ctrl+S (Windows):

- **IEMS Manual Demo (local-demo-only)**: nothing to change. `baseUrl` = `http://127.0.0.1:8080`;
  `adminPassword` is already filled in with the public, local-only demo value.
- **IEMS DCG local isolated service**:
  - `dcg_base_url` = `http://127.0.0.1:8090` (the default `8080` is wrong for this demo)
  - `dcg_username` = `dcg-demo-admin`
  - `dcg_password` = paste the password from A4

## A6. Warm-up builds and DCG install (once, so the live builds take seconds)

```sh
cd ~/demo/iems
mvn clean package
```

```sh
cd ~/demo/dcg-ref
mvn -DskipTests install -pl contract-validation-spring-boot-starter,contract-maven-plugin -am
```

```sh
cd ~/demo/iems
mvn clean package -Pdcg
docker compose -f demo/compose.yaml --env-file demo/images.env --env-file demo/.env pull dcg dcgaimodel
```

Expect: `BUILD SUCCESS` three times (the first run of each takes about 2 minutes), then the two
Docker images are pulled.

## A7. Before you present (checklist)

1. Docker Desktop is running: `docker version` shows a Server section.
2. Port 8080 is free: `curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/` prints `000`. If not, run `docker compose -p iems-demo stop iems`, or stop the other `java -jar`.
3. DCG is running in review mode (it is used only in step 8; same command as step 8, action 1):
   `cd ~/demo/iems && docker compose -f demo/compose.yaml -f demo/compose.review-mode.yaml --env-file demo/images.env --env-file demo/.env up -d --wait dcg dcgaimodel`
4. You are logged in to the DCG UI: open <http://127.0.0.1:8090/ui> and sign in as `dcg-demo-admin` with the password from A4.
5. The IDE is opened on the folder `~/demo/iems`. On WSL2, use VS Code with the WSL extension: `code ~/demo/iems`.
6. Two terminals, T1 and T2, both in `~/demo/iems`. In each, `java -version` and `mvn -v` say 21.
7. In Postman, the environment **IEMS Manual Demo (local-demo-only)** is selected and the **Manual demo** folder is open.
8. `git status --short` prints nothing.

---

# Part B: The demo

The deploy sequence. Every time the code changes, the running app changes only after all four
actions, in this order:

| # | Where | Action |
|---|---|---|
| 1 | [T1 build terminal] | `mvn clean package` (or `mvn clean package -Pdcg`) |
| 2 | [T1 build terminal] | `cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar` |
| 3 | [T2 app terminal] | Ctrl+C |
| 4 | [T2 app terminal] | `java -jar run/iems.jar --spring.profiles.active=manual-demo ...` |

Forgetting the copy or the restart is the most common mistake: the app keeps running the old code.
Each step below spells the sequence out.

### Step 1 — IEMS without DCG, data in SQLite

**Goal:** build and run plain IEMS, and store one scholarship application. · **Say:** "This is the plain IEMS build. No DCG anywhere: not in the pom's default build, not in the jar."

1. [T1 build terminal] Build without DCG, check the jar, deploy it:

   ```sh
   rm -rf run && mkdir run
   mvn clean package
   jar tf target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar | grep -c BOOT-INF/lib/contract-
   cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar
   ```

   Expect: `BUILD SUCCESS` (about 9 s, 22 tests). `grep -c` prints **0**: no DCG jars.

2. [T1 build terminal] Show the local-demo settings:

   ```sh
   cat src/main/resources/application-manual-demo.properties
   ```

   Expect: loopback address, port 8080, SQLite at `run/iems.db`, fake `local-demo-only` secrets.
   **Say:** "These values are fake and public on purpose; the app refuses to start with them on
   anything but 127.0.0.1."

3. [T2 app terminal] Start the app:

   ```sh
   java -jar run/iems.jar --spring.profiles.active=manual-demo
   ```

   Expect: `Tomcat started on port 8080 (http)` and `Started IemsApplication in ~4 seconds`.

4. [Postman] Environment **IEMS Manual Demo (local-demo-only)**, folder **Manual demo**. Send each of
   these **once**, in this order: **01 Login demo admin**, **02 Create school**, **03 Register
   student user**, **04 Login student**, **05 Create student profile**, **06 Apply**.

   Expect: each returns HTTP 200 with all tests green. 06 returns `"purpose": "Assistive equipment"`.

5. [T1 build terminal] Look in the database:

   ```sh
   sqlite3 -header -column run/iems.db "SELECT id, scholarship_name, amount_requested, quote(purpose) AS purpose, status FROM scholarship_applications;"
   ```

**Expect:** one row, `purpose` = `'Assistive equipment'`, `status` = `PENDING`. · **If it goes wrong:** [Part C](#part-c-troubleshooting): Postman rows, `0 rows`, `Port 8080`.

### Step 2 — Rename a field by hand, no DCG: the build passes

**Goal:** a developer renames `purpose` to `reason` in the API class; the build still passes. · **Say:** "A developer renames `purpose` to `reason` in the API class. Nothing else."

1. [IDE] In `src/main/java/com/iems/model/dto/ScholarshipDto.java`, rename the **DTO field**
   `purpose` to `reason`. Recommended: IDE refactoring on the field.
   - IntelliJ: right-click the field → *Refactor → Rename*, type `reason`, accept "rename getters and setters".
   - VS Code: F2 on the field, then F2 on `getPurpose` (→ `getReason`) and on `setPurpose` (→ `setReason`).

   The result must be exactly these changes. Rule: **only calls on `dto.` change; calls on the
   entity (`scholarship.`, `saved.`) stay `Purpose`.**

   | File | Line | Before | After |
   |---|---|---|---|
   | `model/dto/ScholarshipDto.java` | 31 | `private String purpose;` | `private String reason;` |
   | `model/dto/ScholarshipDto.java` | 111-112 | `public String getPurpose() { return purpose;` | `public String getReason() { return reason;` |
   | `model/dto/ScholarshipDto.java` | 115-116 | `public void setPurpose(String purpose) { this.purpose = purpose;` | `public void setReason(String reason) { this.reason = reason;` |
   | `service/ScholarshipService.java` | 100 | `scholarship.setPurpose(dto.getPurpose());` | `scholarship.setPurpose(dto.getReason());` |
   | `service/ScholarshipService.java` | 139 | `scholarship.setPurpose(dto.getPurpose());` | `scholarship.setPurpose(dto.getReason());` |
   | `service/ScholarshipService.java` | 336 | `dto.setPurpose(scholarship.getPurpose());` | `dto.setReason(scholarship.getPurpose());` |
   | `service/ScholarshipService.java` | 115 | `event.setPurpose(saved.getPurpose());` | unchanged (event and entity) |

2. [T1 build terminal] Build:

   ```sh
   git diff --stat src
   mvn clean package
   ```

**Expect:** 2 files changed (`ScholarshipDto.java`, `ScholarshipService.java`); `BUILD SUCCESS`. **Say:** "The compiler and the tests are happy." · **If it goes wrong:** `cannot find symbol` in [Part C](#part-c-troubleshooting).

### Step 3 — Deploy it: HTTP 200, but the data is lost

**Goal:** run the renamed build and show that an existing client's data silently disappears. · **Say:** "Old clients still send `purpose`. Let's deploy and see."

1. [T2 app terminal] Stop the app: Ctrl+C.
2. [T1 build terminal] Copy the new jar (from step 2) into place:

   ```sh
   cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar
   ```

3. [T2 app terminal] Start it again:

   ```sh
   java -jar run/iems.jar --spring.profiles.active=manual-demo
   ```

4. [Postman] Send **06 Apply** once. Do not resend 01-05; the token is still valid because the JWT
   secret did not change.

   Expect: HTTP **200**. The response has `"reason": null` and no `purpose`, and the test
   `result.purpose === 'Assistive equipment'` is **red**.

5. [T1 build terminal] Look in the database:

   ```sh
   sqlite3 -header -column run/iems.db "SELECT id, quote(purpose) AS purpose, status FROM scholarship_applications ORDER BY id DESC LIMIT 2;"
   ```

**Expect:** the new row has `purpose` = **NULL**. **Say:** "Old clients still send `purpose`; Jackson ignores it, the API says 200, and the data is gone. Nobody noticed at build time." · **If it goes wrong:** "new code not taking effect" in [Part C](#part-c-troubleshooting).

### Step 4 — Add DCG: same app, now with contract checks and a runtime guard

**Goal:** build the same app with DCG and show the runtime guard. · **Say:** "DCG is a normal Maven dependency and plugin. I build it from source and install it into my local Maven repository, so you see where it comes from."

1. [T1 build terminal] Undo the rename:

   ```sh
   git restore src
   git status --short
   ```

   Expect: no changes under `src/`.

2. [T1 build terminal] Optional, to show DCG arriving in `~/.m2` live: delete it first.

   ```sh
   rm -rf ~/.m2/repository/com/ideas
   ```

3. [T1 build terminal] Build DCG from source and install it (the same install as A6):

   ```sh
   cd ~/demo/dcg-ref
   git checkout "$(cat ~/demo/iems/.dcg-ref)"
   git log --oneline -1
   mvn -DskipTests install -pl contract-validation-spring-boot-starter,contract-maven-plugin -am
   ls ~/.m2/repository/com/ideas/contracts/contract-validation-spring-boot-starter/4.0.0-rc.1/ ~/.m2/repository/com/ideas/contracts/contract-maven-plugin/4.0.0-rc.1/
   cd ~/demo/iems
   ```

   Expect: `BUILD SUCCESS` for 5 modules (a few seconds warm); each of the two folders lists a
   `...-4.0.0-rc.1.jar` and a `.pom`.

4. [T1 build terminal] Show where IEMS uses DCG (the `dcg` profile in `pom.xml`):

   ```sh
   grep -n -B2 -A2 "contract-validation-spring-boot-starter\|<artifactId>contract-maven-plugin\|<artifactId>jsonschema-maven-plugin" pom.xml
   ```

   **Say:** "Profile `dcg`: the starter (runtime guard); victools, which generates a JSON Schema from
   every API class; and DCG's Maven plugin, which compares each generated schema with its approved
   version in `api-contracts/`."

5. [T1 build terminal] Build with DCG, check the jar, and copy it into place:

   ```sh
   mvn clean package -Pdcg
   jar tf target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar | grep BOOT-INF/lib/contract-
   cp target/inclusive-education-management-system-1.0.0-SNAPSHOT.jar run/iems.jar
   ```

   Expect:
   - 15 lines `DCG local compatibility: PASS`: 5 at `validate` and 10 at `process-classes`, one per DTO.
   - `BUILD SUCCESS` (about 13 s, 36 tests).
   - Two jars: `contract-validation-spring-boot-starter-4.0.0-rc.1.jar` and `contract-core-4.0.0-rc.1.jar`.

6. [T2 app terminal] Stop the app: Ctrl+C.
7. [T2 app terminal] Start it with the runtime guard on:

   ```sh
   java -jar run/iems.jar --spring.profiles.active=manual-demo --contract.validation.enabled=true
   ```

8. [Postman] Send **06 Apply** once → HTTP 200, all tests green.
9. [Postman] Send **07 Empty purpose (runtime guard)** once → HTTP **422**.

**Expect:** 07 returns `CONTRACT_PAYLOAD_INVALID`, field `$.purpose`. The guard checks the APPLIED event against `runtime-contracts/iems.scholarship.applied/v2.json`, read from the folder the jar was started in, so start it in `~/demo/iems`. · **If it goes wrong:** `Could not resolve ... contract-validation-spring-boot-starter`, 13 test errors in [Part C](#part-c-troubleshooting).

### Step 5 — The same rename with DCG: BUILD FAILURE, no jar, running app untouched

**Goal:** the rename from step 2 now stops the build. · **Say:** "Same rename, same developer, now with DCG."

1. [IDE] Make exactly the same rename as in step 2: the DTO field, getter and setter, and the three
   `dto.` calls. Use the same table.
2. [T1 build terminal] Build with DCG:

   ```sh
   mvn clean package -Pdcg
   ```

   Expect (about 4 s; it fails right after compiling, before tests and packaging):

   ```
   [INFO] --- contract:4.0.0-rc.1:check-compat (dcg-iems-scholarship-dto-generated) ...
   [ERROR] Failed to execute goal com.ideas.contracts:contract-maven-plugin:4.0.0-rc.1:check-compat (dcg-iems-scholarship-dto-generated) ...: DCG compatibility failed: [Field removed: purpose]
   [INFO] BUILD FAILURE
   ```

3. [T1 build terminal] Show that there is no new jar, and that the deployed one is the old one:

   ```sh
   ls target/*.jar
   ls -l run/
   ```

   Expect: `zsh: no matches found: target/*.jar` (zsh, macOS) or
   `ls: cannot access 'target/*.jar': No such file or directory` (bash, WSL2). `run/iems.jar` still
   has the step-4 time.

4. Do **not** copy or restart: there is nothing to deploy.
5. [Postman] Send **06 Apply** once → HTTP 200, all tests green: the running app is still the good build.
   **Say:** "The broken change never became a jar."
6. [T1 build terminal] Undo the rename:

   ```sh
   git restore src
   ```

**Expect:** `BUILD FAILURE` with `Field removed: purpose`, no jar, 06 still green. · **If it goes wrong:** a `BUILD SUCCESS` here means the rename was not made or `-Pdcg` was missing; see [Part C](#part-c-troubleshooting).

### Step 6 — The professor's change, in any DTO

**Goal:** let the professor pick any change in any API class. · **Say:** "Pick any API class and change anything."

1. [IDE] Make the change in one of the 10 checked classes in `src/main/java/com/iems/model/dto/`:
   every class there except `ApiResponse`, `PageResponse` and `SchoolRequestDTO` (see
   `api-contracts/README.md`).
2. [T1 build terminal] Build with DCG:

   ```sh
   mvn clean package -Pdcg
   ```

3. Read the result against the answer sheet ([Part E](#part-e-answer-sheet)): which DTO, which message.
4. [T1 build terminal] Undo the change:

   ```sh
   git restore src
   ```

**Expect:** the row of the answer sheet for that kind of change. No copy or restart in this step. · **If it goes wrong:** if the change does not compile (for example, a deleted field still used in a service), that is the compiler, not DCG; fix the callers and build again.

#### The whole demo in one command: `./demo.sh tour`

`./demo.sh tour` runs status, story, challenge (`s` skips it), cheat and run in order, with a
title card per chapter: what it shows plus a [Spring], a [TOC] and an [8051] note. Enter starts each
chapter; `--no-pause` runs them all and skips the interactive challenge. The tour's run has 4 acts
(health, DCG CLI, service check + AI table, strict mode); `./demo.sh run` on its own keeps all 6.
`./demo.sh ai` (step 8) is not in the tour: run it on its own if you show step 8.

#### Step 6, scripted: `./demo.sh challenge`

The same step with no Java on the laptop (Docker only, after `./demo.sh prepare`):

```sh
./demo.sh challenge
```

Type part of a file name (a DTO, or `contracts/*/candidate.json`; several matches give a numbered
list, `q` quits, an empty line asks again), edit it in `$EDITOR` (default
`code --wait`, else `nano`), save and close. It shows the `git diff`, builds
`mvn clean package -Pdcg -DskipTests` offline in the story's Maven container (tests skipped only
here) and prints one verdict: `✓ BUILD SUCCESS` (not a breaking change, N DCG checks passed),
`✗ BUILD FAILURE` (the DCG check and its message), or `compile error (not DCG)`. Approved files
(`contracts/*/v*.json`, `api-contracts/`, `runtime-contracts/`) are refused. Answer `Y` to undo and
`y` for another round; every edit is reverted at the end, also on Ctrl-C.

### Step 7 — "Cheating": edit the DTO and its approved schema

**Goal:** show that editing the approved schema too passes locally but fails against `main` and on GitHub. · **Say:** "What if a developer also edits the approved schema so the local build passes?"

Nothing is pushed in this step. Everything happens on a throwaway local branch; the GitHub part is
shown with an existing PR.

1. [T1 build terminal] Make a throwaway branch:

   ```sh
   git switch -c cheat-demo
   ```

2. [IDE] In `src/main/java/com/iems/model/dto/StudentDto.java`, rename the DTO field `major` to
   `fieldOfStudy` (IDE Refactor → Rename, with the getter and setter). Rule: **only calls on `dto.`
   change; calls on `student.` and the entity `StudentProfile` stay `Major`.**

   | File | Line | Before | After |
   |---|---|---|---|
   | `model/dto/StudentDto.java` | 25 | `private String major;` | `private String fieldOfStudy;` |
   | `model/dto/StudentDto.java` | 158-159 | `public String getMajor() { return major;` | `public String getFieldOfStudy() { return fieldOfStudy;` |
   | `model/dto/StudentDto.java` | 162-163 | `public void setMajor(String major) { this.major = major;` | `public void setFieldOfStudy(String fieldOfStudy) { this.fieldOfStudy = fieldOfStudy;` |
   | `service/StudentService.java` | 108 | `student.setMajor(dto.getMajor());` | `student.setMajor(dto.getFieldOfStudy());` |
   | `service/StudentService.java` | 159 | `if (dto.getMajor() != null) {` | `if (dto.getFieldOfStudy() != null) {` |
   | `service/StudentService.java` | 160 | `student.setMajor(dto.getMajor());` | `student.setMajor(dto.getFieldOfStudy());` |
   | `service/StudentService.java` | 232 | `dto.setMajor(student.getMajor());` | `dto.setFieldOfStudy(student.getMajor());` |
   | `service/StudentService.java` | 207 | `s.getMajor()` (a `StudentProfile`) | unchanged |

3. [IDE] In `api-contracts/iems.dto.StudentDto/v1.json` (line 56), rename the property `"major"` to
   `"fieldOfStudy"`.
4. [T1 build terminal] Build with DCG:

   ```sh
   mvn clean package -Pdcg
   ```

   Expect: `BUILD SUCCESS`. Locally, the branch's own copy of the schema is the base.

5. [T1 build terminal] Check against the approved schemas on `main`, the way CI does. This uses a
   second, read-only checkout of `origin/main` made with `git worktree`:

   ```sh
   git fetch origin
   git worktree add --detach ../iems-main-baseline origin/main
   mvn clean package -Pdcg -Ddcg.baseline.dir=../iems-main-baseline
   git worktree remove ../iems-main-baseline
   ```

   Expect: `check-compat (dcg-api-StudentDto) ... DCG compatibility failed: [Field removed: major]`, `BUILD FAILURE`.

6. [Browser] The same change, pushed as a PR: <https://github.com/S-idd/iems/pull/24>
   ("DO NOT MERGE: cheating proof"; closed, never merged). Open its **Checks**:
   - **Approved schemas are immutable**: fail, `M api-contracts/iems.dto.StudentDto/v1.json`.
   - **Build and Test (with-dcg)**: fail, `Field removed: major` (the base schemas come from `origin/main`).
   - Merge is blocked anyway: `api-contracts/` and the DTO's approved schema are owned by @S-idd
     (`.github/CODEOWNERS`, enforced by the branch protection rule "Require review from Code Owners").
7. [T1 build terminal] Clean up and go back to the release you checked out:

   ```sh
   git restore src api-contracts
   git checkout -
   git branch -D cheat-demo
   ```

**Scripted:** `./demo.sh cheat` does actions 1-7 (fixture patches, both builds in the story's
Maven container, PR #24 link, clean-up), with no Java on the laptop.

**Expect:** local `BUILD SUCCESS`, then `BUILD FAILURE` against `main`; PR #24 shows both checks red. No copy or restart in this step. If the baseline is older than an approved schema a check names (for example, an old `main`), the build fails closed with `DCG execution failed ... v2.json` (base schema not found); it never passes. · **If it goes wrong:** `fatal: '../iems-main-baseline' already exists` → `git worktree remove --force ../iems-main-baseline`, then repeat action 5.

### Step 8 — DCG's web UI: one PASS and one FAIL check, each with the AI's advice

**Goal:** the professor sees DCG decide PASS/FAIL, and the AI model independently say SAFE / BREAKING. · **Say:** "DCG also runs as a service with a web UI. Next to each decision, an AI model gives its own opinion; it is only advice, DCG decides."

DCG (port 8090) and the AI model (no host port) run in Docker. The IEMS jar from step 4 keeps
running on 8080.

Why "review mode", and only here: DCG's default is strict mode, which refuses to register a
breaking version (HTTP 422), so no FAIL check would exist for the AI to look at.
`demo/compose.review-mode.yaml` turns strict mode off for DCG only, so the breaking version is
stored as a proposal; it then also becomes the latest registered version, so it is not for real use.

1. [T1 build terminal] Make sure DCG runs in review mode (the same command as A7; it is harmless if
   DCG is already running):

   ```sh
   docker compose -f demo/compose.yaml -f demo/compose.review-mode.yaml \
     --env-file demo/images.env --env-file demo/.env up -d --wait dcg dcgaimodel
   docker compose -p iems-demo ps
   ```

   Expect: `dcg` and `dcgaimodel` are `healthy`.

2. [Postman] Environment **IEMS DCG local isolated service**, folder **Manual demo step 8 (Docker,
   review mode) ...**. Send **Publish compatible scholarship v2 (skip if v2 already exists)** once.

   Expect: HTTP 201. HTTP 400 `New version must be greater than existing latest version v2` means it
   is already there from an earlier run: fine, go on (the request's tests are red then; ignore them). (This v2 is v1 plus an optional field
   `sourceSystem`: compatible.)

3. [Browser] Open <http://127.0.0.1:8090/ui>. If asked, sign in as `dcg-demo-admin` with the
   password from A4.
4. [Browser] **Contracts** → `iems.scholarship` → Base `v1`, Candidate `v2` → **Run Check**.
5. [Browser] The check page opens. Reload it every few seconds until the **AI Advisory** box is
   filled; until then it says "Advisory disabled or pending". This takes 2-5 s.

   Expect: Status **PASS**, "No breaking changes recorded." In AI Advisory: Status `AVAILABLE`,
   Prediction **SAFE** (SAFE ≈ 0.99999), Relationship **AGREES**.

   ![PASS check with AI advisory SAFE / AGREES](img/manual-demo-step8-pass.png)

6. [Postman] Same folder: send **Propose breaking enrollment v2 (review mode)** once. It changes
   `studentId` from integer to string.

   Expect: HTTP 201. HTTP 400 `must be greater than ... v2` means it was already proposed in an
   earlier run: fine, go on (tests red; ignore them). HTTP 422 `COMPATIBILITY_FAILED` means DCG runs in strict mode: redo
   action 1 (the command with `-f demo/compose.review-mode.yaml`).

7. [Browser] **Contracts** → `iems.enrollment` → Base `v1`, Candidate `v2` → **Run Check**. Reload
   until the AI Advisory box is filled.

   Expect: Status **FAIL**, Breaking Changes `Field type changed: studentId (integer -> string)`. In
   AI Advisory: Prediction **BREAKING** (BREAKING ≈ 0.9999998), Relationship **AGREES**.
   **Say:** "The model flags the breaking schema on its own, and agrees with DCG."

   ![FAIL check with AI advisory BREAKING / AGREES](img/manual-demo-step8-fail.png)

Two harmless quirks on the check page (do not be surprised on stage):

- The **API Command** box shows `curl "http://localhost:8080/checks/..."`. That is DCG's port
  inside its container; on this machine DCG is 8090, and 8080 is IEMS. Ignore it.
- The probabilities may show in scientific notation (`1.19e-13`, `3.17E-7`) right after the page
  loads, and as decimals after a refresh. They are the same numbers.

**Fallback: Postman instead of the browser.** In the same folder, after action 2 send these in
order:

1. **PASS: submit iems.scholarship v1→v2 check** → 202, `"status": "QUEUED"`
2. **PASS: deterministic result (expect PASS; click again while QUEUED)** → 200, `"status": "PASS"`
3. **PASS: AI advisory (expect SAFE, AGREES; click again on 204)** → 200, `"predictionLabel": "SAFE"`, `"agreement": "AGREES"`
4. **Propose breaking enrollment v2 (review mode)** → 201, or 400 (already there; skip)
5. **FAIL: submit iems.enrollment v1→v2 check** → 202, `"status": "QUEUED"`
6. **FAIL: deterministic result (expect FAIL; click again while QUEUED)** → 200, `"status": "FAIL"`, `Field type changed: studentId (integer -> string)`
7. **FAIL: AI advisory (expect BREAKING, AGREES; click again on 204)** → 200, `"predictionLabel": "BREAKING"`, `"agreement": "AGREES"`

Send each **submit** once. Click a **result** request again while it says `QUEUED` or `RUNNING`, and
an **advisory** request again while it returns HTTP 204 (not ready yet). Do not resubmit: that starts
a new run. The Tests tab shows the expected values.

**Backup: curl instead of Postman** for actions 2 and 6. In T1, load the credentials into the shell
first; this prints nothing:

```sh
set -a; . demo/.env; set +a
```

Action 2, publish the compatible scholarship v2:

```sh
jq -n --slurpfile s contracts/iems.scholarship/v1.json \
  '{version:"v2",schema:($s[0]|.properties.sourceSystem={type:"string"})}' \
| curl -s -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  --data @- http://127.0.0.1:8090/contracts/iems.scholarship/versions -w '\nHTTP %{http_code}\n'
```

Action 6, propose the breaking enrollment v2:

```sh
jq -n --slurpfile s scripts/dcg/fixtures/breaking.json '{version:"v2",schema:$s[0]}' \
| curl -s -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  --data @- http://127.0.0.1:8090/contracts/iems.enrollment/versions -w '\nHTTP %{http_code}\n'
```

**Scripted:** `./demo.sh ai` publishes, checks and prints both results with the AI's advice in one
table, plus the two check-page links; `./demo.sh ai --strict` adds step 8c. It runs its own DCG on
<http://127.0.0.1:8091/ui> (compose project `iems-demo-ai`), so it does not touch the DCG on 8090.

**Expect:** a PASS page with SAFE/AGREES and a FAIL page with BREAKING/AGREES, as in the screenshots. · **If it goes wrong:** advisory 204, `ECONNREFUSED`, `demo/.env` missing, wrong Postman folder in [Part C](#part-c-troubleshooting).

#### Step 8c (optional) — Strict mode, the default, rejects the breaking change

**Goal:** show that outside review mode a breaking version never gets in. · **Say:** "In normal operation DCG refuses the breaking version at the door."

1. [T1 build terminal] Restart DCG **without** the override. This is strict mode; the data is kept.

   ```sh
   docker compose -f demo/compose.yaml --env-file demo/images.env --env-file demo/.env up -d --wait dcg
   ```

2. [Postman] Folder **Manual demo step 8c (Docker, strict mode) ...**: send **Strict mode: propose
   breaking enrollment v3 (expect 422, not stored)** once.

   Expect: HTTP **422** `COMPATIBILITY_FAILED`, `Breaking changes: Field removed: courseName`.

3. [Postman] Send **Enrollment versions (v3 absent)** once.

   Expect: HTTP 200 `["v1","v2"]`: v3 was not stored.

Backup with curl (after `set -a; . demo/.env; set +a`):

```sh
jq -n --slurpfile s scripts/dcg/fixtures/breaking.json '{version:"v3",schema:($s[0]|del(.properties.courseName))}' \
| curl -s -u "$DCG_APP_USERNAME:$DCG_APP_PASSWORD" -H 'Content-Type: application/json' \
  --data @- http://127.0.0.1:8090/contracts/iems.enrollment/versions -w '\nHTTP %{http_code}\n'
```

**Expect:** 422, and v3 not stored. v3 is v2 **without `courseName`**: strict mode compares a new version with the latest one (here the v2 proposal), so the change must break against v2. A v3 equal to v2 would be accepted (HTTP 201). · **If it goes wrong:** HTTP 201 means DCG still runs in review mode; repeat action 1.

---

# Part C: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `-Pdcg` build: 13 test errors, `Java 25 (69) is not supported by the current version of Byte Buddy` | Maven runs on JDK 25 (Homebrew's `maven` default) | A1 (macOS): `JAVA_HOME` to JDK 21 in `~/.zshrc`, new terminal, `mvn -v` says 21. |
| `release version 21 not supported`, or `javac: command not found` (WSL2) | Only a JRE is installed, or another JDK is first | A1 (WSL2): install `openjdk-21-jdk-headless`, set `JAVA_HOME`/`PATH` in `~/.bashrc`, `update-alternatives` for java **and** javac. |
| macOS: `mvn` says `The JAVA_HOME environment variable is not defined correctly`; `echo $JAVA_HOME` shows `/usr/lib/jvm/java-21-openjdk-amd64` | The WSL2 line was copied into the Mac's `~/.zshrc` | Remove that line from `~/.zshrc`; keep only `export JAVA_HOME=$(/usr/libexec/java_home -v 21)`; open a new terminal. |
| Postman URL shows `127.0.0.1:8090/api/...` for IEMS, or `8080` for DCG; or "No Environment" in the top right | Wrong environment selected, or none | A5 table: **IEMS Manual Demo (local-demo-only)** for the IEMS requests; **IEMS DCG local isolated service** (with `dcg_base_url` = `http://127.0.0.1:8090`) for step 8. Save with Cmd/Ctrl+S. |
| `Set adminPassword in the IEMS Demo environment before running.` | 01 was sent with the environment **IEMS Demo (local)** or none | Select **IEMS Manual Demo (local-demo-only)** (its `adminPassword` is filled in), send 01 again, then 02-06 once each. |
| HTTP 400 and `Cannot read properties of undefined (reading 'id')` (in 02, 05 or 06) | Requests out of order or sent twice; e.g. 02 twice gives a duplicate school code. 01 also resets every saved ID. | Send **01**, then **02, 03, 04, 05, 06** once each, in order. |
| Postman 401/403 | Token or ID from an earlier run is missing | Same: send 01, then 02-06 once each. |
| `sqlite3` shows 0 rows (or `no such table`) | Only 01 was sent; or the app was started from another folder, so it writes another `run/iems.db` | Send 02-06; start the jar in `~/demo/iems` (T2 `pwd`). |
| `[SQLITE_CANTOPEN]` at startup | No `run/` folder in the current folder | In `~/demo/iems`: `mkdir -p run`, start again. |
| New code does not take effect (06 behaves as before) | The jar was not copied, or the app not restarted; or the IDE edits another clone | The deploy sequence (Part B): build → `cp` → Ctrl+C → `java -jar`. IDE: *File → Open* `~/demo/iems`; `git status` in T1 shows your edit. |
| `cannot find symbol ... getMajor()` / `setPurpose(` / `getReason()` | Callers not updated, or the **entity** method was renamed too | Only `dto.` calls change (tables in steps 2 and 7); `git restore src` and redo with IDE Refactor → Rename on the DTO field. |
| Step 5 shows `BUILD SUCCESS` | The rename was not made, or `-Pdcg` is missing | `git diff --stat src` shows 2 files; build with `mvn clean package -Pdcg`. |
| `Could not resolve ... contract-validation-spring-boot-starter:4.0.0-rc.1` with `-Pdcg` | DCG not installed in `~/.m2` (or deleted in step 4, action 2) | Step 4, action 3 (or A6). |
| Maven `Non-resolvable parent POM ... offline`, or HTTP 429 from Maven Central | No mirror | A2 `settings.xml` (mirror id `central`). |
| `Port 8080 was already in use` | The Docker IEMS or another `java -jar` runs | `docker compose -p iems-demo stop iems`, or Ctrl+C the other app. |
| `The manual-demo profile ... must listen on a loopback address` | `SERVER_ADDRESS`/`server.address` is set | Unset it; the guard is intentional. |
| `cannot run together with other profiles` | Extra Spring profiles | Use only `--spring.profiles.active=manual-demo`. |
| `couldn't find env file: .../demo/.env`, or `required variable DCG_APP_PASSWORD is missing a value: run demo/init-env.sh first` | `demo/.env` missing (or the command lacks `--env-file demo/.env`) | A4: `demo/init-env.sh` in `~/demo/iems`. |
| DCG advisory: HTTP 204, or the UI says "Advisory disabled or pending" | The AI answer is not stored yet (2-5 s; longer right after DCG starts) | Wait and click the advisory request / reload the page again. Do **not** submit the check again (that starts a new run). |
| DCG requests: `Register iems....` errors, `Retrieve enrollment v2` 404, or tests expecting other versions | A DCG folder for another setup (Register and check, Verify, Phase 2.2 native package) | Use only **Manual demo step 8 ...** and **Manual demo step 8c ...**. |
| DCG requests: `Error: connect ECONNREFUSED 127.0.0.1:8080` | `dcg_base_url` is still the default 8080 | Set `dcg_base_url` = `http://127.0.0.1:8090` (Current value), Cmd/Ctrl+S. |
| DCG `ECONNREFUSED 127.0.0.1:8090`, or the browser cannot open `:8090/ui` | DCG not started | Step 8, action 1; `docker compose -p iems-demo ps`. |
| Propose breaking enrollment v2 → HTTP 422 `COMPATIBILITY_FAILED` | DCG runs in strict mode | Step 8, action 1 (with `-f demo/compose.review-mode.yaml`). |
| Browser keeps asking for the DCG login | Wrong password | Password = `DCG_APP_PASSWORD` in `~/demo/iems/demo/.env` (A4 copies it). |

---

# Part D: Reset and cleanup

After the demo:

1. [T2 app terminal] Ctrl+C.
2. [T1 build terminal] Remove the jar and the SQLite database, and check that the code is unchanged:

   ```sh
   rm -rf run
   git status
   ```

3. [T1 build terminal] Stop DCG and the AI model. Their data is kept for next time:

   ```sh
   docker compose -p iems-demo stop dcg dcgaimodel
   ```

4. [T1 build terminal] Only if step 7 was interrupted:

   ```sh
   git worktree remove --force ../iems-main-baseline
   git restore src api-contracts
   git checkout -
   git branch -D cheat-demo
   ```

Full reset to a fresh machine. This deletes the Docker volumes: DCG's contracts and check history,
and the Dockerized IEMS's data. The next start has only the v1 schemas, so step 8's two publishes
return 201 again:

```sh
docker compose -p iems-demo down -v
```

Without `-v`, everything from step 8 is still there next time; the two publishes then return
HTTP 400 ("skip").

---

# Part E: Answer sheet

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
