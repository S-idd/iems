# shellcheck shell=bash
# Sourced by demo.sh: ./demo.sh prepare and ./demo.sh story [--no-pause].
# Uses demo.sh's helpers (say, info, ok, err, die, section, step, env_value, image_for, newman_collection, ...).
#
# The compile story: IEMS built live from this checkout, WITHOUT and WITH DCG.
#
#   Step 1  mvn package (no DCG in the build) -> jar has no DCG -> run it -> Newman green.
#   Step 2  A developer renames "purpose" -> "reason" in ScholarshipDto (and in the request
#           contract) -> mvn package -> BUILD SUCCESS.
#   Step 3  Restart with that jar -> Newman red on "01 Apply"; a client that still sends "purpose"
#           gets HTTP 200 and the row is saved with purpose NULL in SQLite.
#   Step 4  Revert. mvn package -Pdcg (starter + contract-maven-plugin) -> jar has DCG -> run it
#           with the runtime guard on -> Newman green; DCG's checks and guard at work.
#   Step 5  The same rename -> mvn package -Pdcg -> BUILD FAILURE naming the field; also when the
#           developer forgets the contract (the schema generated from the Java class catches it).
#           No jar, the running app untouched, Newman still green.
#
# Every compile runs in the pinned Maven container (no Java on this machine), offline
# (--network none), with the Maven volume that ./demo.sh prepare filled. The app runs from a copy
# of the jar (demo/run/iems.jar, git-ignored), so `mvn clean` cannot pull the file away from it.
# The app and Newman share an internal Docker network (no internet, no host port): the story never
# uses the ports of ./demo.sh up and can run next to it.
#
# The developer's edits are the patches in demo/compile-story/. They are applied to the real
# checkout (so `git diff` shows them) and always reverted: after each step that ends a scenario,
# on any failure, on Ctrl-C and on exit. The story refuses to start when those files have local
# changes, and checks at the end that `git status` is what it was before.

STORY_M2_VOLUME=iems-story-m2
STORY_NET=iems-story-net
STORY_APP=iems-story-app
STORY_DATA_VOLUME=iems-story-data
STORY_RUN_DIR="$DEMO_DIR/run"
STORY_PATCH_DIR="$DEMO_DIR/compile-story"
STORY_PATCH_JAVA=rename-purpose-java.patch
STORY_PATCH_CONTRACT=rename-purpose-contract.patch
# The files the patches touch: they must be unchanged before the story, and are restored after.
STORY_EDIT_FILES='src/main/java/com/iems/model/dto/ScholarshipDto.java src/main/java/com/iems/service/ScholarshipService.java api-contracts/iems.scholarship.request/candidate.json'
STORY_JAR_NAME=inclusive-education-management-system-1.0.0-SNAPSHOT.jar
DCG_PLUGIN_VERSION=4.0.0-rc.1
# The story of demo-2026-12.2 (three chapters) used this compose project; reset still removes it.
STORY_LEGACY_PROJECT=iems-story
STORY_STATE="$DEMO_DIR/.env.story-student"

# Tool images, pinned by multi-arch index digest (linux/amd64 + linux/arm64). Not in
# demo/images.env, which scripts/dev/update-images.sh rewrites for the five demo images.
#   maven:3.9-eclipse-temurin-21 (Maven 3.9.16, Temurin 21.0.12), resolved 2026-12-17
#   keinos/sqlite3:3.55.0, resolved 2026-12-17
MAVEN_IMAGE=${MAVEN_IMAGE:-maven:3.9-eclipse-temurin-21@sha256:99e61abcff91a9b1333463bd8451fb18495d6eba9250ac66a338b518f8278320}
SQLITE_IMAGE=${SQLITE_IMAGE:-keinos/sqlite3@sha256:0138718854c2b65d4134b2f835e9feede6245f72064efbc86a0dc702f7850329}
STORY_MAVEN_MIRROR_URL=${MAVEN_MIRROR_URL-https://maven-central.storage-download.googleapis.com/maven2/}

# Print a command for the audience before running it.
show_cmd() { printf '%s$ %s%s\n' "$C_BLD" "$*" "$C_OFF"; }

# Remove the story's containers (down) and also its data volume and network (reset).
story_down() {
  docker rm -f "$STORY_APP" >/dev/null 2>&1 || true
  docker compose -p "$STORY_LEGACY_PROJECT" -f "$COMPOSE_FILE" down --remove-orphans >/dev/null 2>&1 || true
}
story_reset() {
  story_down
  docker volume rm "$STORY_DATA_VOLUME" >/dev/null 2>&1 || true
  docker network rm "$STORY_NET" >/dev/null 2>&1 || true
  docker compose -p "$STORY_LEGACY_PROJECT" -f "$COMPOSE_FILE" down -v --remove-orphans >/dev/null 2>&1 || true
  rm -rf "$STORY_RUN_DIR" "$STORY_STATE"
}

# ---------------------------------------------------------------------------------------------
# prepare

# Fingerprint of what the Maven volume was prepared for: the DCG commit and pom.xml.
story_m2_key() {
  printf '%s %s\n' "$(tr -d '[:space:]' < "$ROOT/.dcg-ref")" "$(cksum < "$ROOT/pom.xml" | tr -s ' ' '-')"
}

# The script run in the Maven container by prepare (online). It builds DCG's starter and Maven
# plugin from the commit in .dcg-ref into the volume's ~/.m2 (once per commit), then runs the
# story's builds once on a copy of the sources (both ways, with clean, and one unit test for
# surefire's JUnit provider), so every plugin the story needs is in the volume.
# shellcheck disable=SC2016  # expands in the container
STORY_M2_SCRIPT='
set -eu
M=/root/.m2
R=$M/repository
sh /src/scripts/ci/write-maven-settings.sh "$MIRROR" "$M/settings.xml"
MARK=$R/com/ideas/contracts/contract-maven-plugin/$PLUGIN_VERSION/.iems-dcg-ref
if [ "$(cat "$MARK" 2>/dev/null || true)" = "$REF" ]; then
  echo "DCG starter + contract-maven-plugin $PLUGIN_VERSION already built from $REF"
else
  echo "Building DCG starter + contract-maven-plugin $PLUGIN_VERSION from S-idd/data-contract-governance@$REF"
  mkdir -p /tmp/dcg
  curl -fsSL --retry 3 "https://codeload.github.com/S-idd/data-contract-governance/tar.gz/$REF" |
    tar -xz -C /tmp/dcg --strip-components=1
  (cd /tmp/dcg && mvn -B -ntp -q -DskipTests \
    -Daether.connector.http.retryHandler.count=5 -Daether.transport.http.retryHandler.count=5 \
    install -pl contract-validation-spring-boot-starter,contract-maven-plugin -am)
  echo "$REF" > "$MARK"
fi
mkdir -p /work
for d in pom.xml src contracts api-contracts runtime-contracts; do cp -R "/src/$d" /work/; done
cd /work
echo "Resolving the story builds: mvn clean package, mvn clean package -Pdcg, one -Pdcg unit test"
mvn -B -ntp -q -DskipTests clean package
mvn -B -ntp -q -DskipTests clean package -Pdcg
mvn -B -ntp -q -Pdcg test -Dtest=ScholarshipAppliedEventBoundaryTest -Dsurefire.failIfNoSpecifiedTests=false
echo "$KEY" > "$R/.iems-compile-story"
echo "the volume has everything the story builds need"
'

# Proof that the story builds need no network: both builds again, offline, --network none.
# shellcheck disable=SC2016  # expands in the container
STORY_OFFLINE_SCRIPT='
set -eu
mkdir -p /work
for d in pom.xml src contracts api-contracts runtime-contracts; do cp -R "/src/$d" /work/; done
cd /work
mvn -o -B -ntp -q -DskipTests clean package && echo "offline: mvn -o clean package: BUILD SUCCESS"
mvn -o -B -ntp -q -DskipTests clean package -Pdcg && echo "offline: mvn -o clean package -Pdcg: BUILD SUCCESS"
'

story_prepare_m2() {
  local ref
  ref=$(tr -d '[:space:]' < "$ROOT/.dcg-ref")
  case $ref in *[!0-9a-f]*|'') die "$E_FAIL" ".dcg-ref must hold a commit SHA" ;; esac
  info "volume $STORY_M2_VOLUME (~/.m2), image $MAVEN_IMAGE, DCG $ref (.dcg-ref)"
  docker run --rm -v "$ROOT:/src:ro" -v "$STORY_M2_VOLUME:/root/.m2" --tmpfs /work:rw,exec \
    -e REF="$ref" -e PLUGIN_VERSION="$DCG_PLUGIN_VERSION" -e MIRROR="$STORY_MAVEN_MIRROR_URL" \
    -e KEY="$(story_m2_key)" --entrypoint sh "$MAVEN_IMAGE" -c "$STORY_M2_SCRIPT" ||
    die "$E_FAIL" "preparing the Maven volume failed (network? see the Maven output above)"
  info "offline check: the same builds with --network none"
  docker run --rm --network none -v "$ROOT:/src:ro" -v "$STORY_M2_VOLUME:/root/.m2" --tmpfs /work:rw,exec \
    --entrypoint sh "$MAVEN_IMAGE" -c "$STORY_OFFLINE_SCRIPT" ||
    die "$E_FAIL" "the Maven volume does not work offline (see the Maven output above)"
}

story_m2_ready() {
  docker volume inspect "$STORY_M2_VOLUME" >/dev/null 2>&1 || return 1
  [ "$(docker run --rm --network none -v "$STORY_M2_VOLUME:/m:ro" --entrypoint cat "$MAVEN_IMAGE" \
    /m/repository/.iems-compile-story 2>/dev/null)" = "$(story_m2_key)" ]
}

story_pull_tools() {
  local img
  for img in "$MAVEN_IMAGE" "$SQLITE_IMAGE" "$(image_for newman)"; do
    if docker image inspect "$img" >/dev/null 2>&1 || docker pull -q "$img" >/dev/null; then
      ok "$img"
    else
      die "$E_PULL" "could not pull $img"
    fi
  done
}

cmd_prepare() {
  [ $# -eq 0 ] || die "$E_USAGE" "usage: ./demo.sh prepare"
  local t_all=$SECONDS t0
  section "Docker"
  preflight_docker
  section "Environment"
  "$DEMO_DIR/init-env.sh"
  export_creds_sha
  pull_images
  section "Story tool images"
  t0=$SECONDS
  story_pull_tools
  ok "tool images ready in $(elapsed "$t0")"
  section "Maven volume for the live compiles (no Java needed on this machine)"
  t0=$SECONDS
  story_prepare_m2
  ok "Maven volume ready in $(elapsed "$t0")"
  section "Prepared in $(elapsed "$t_all")"
  say "  Everything the story needs is on this machine; it runs without a network from here."
  say "  Next: ./demo.sh story   (--no-pause to skip the Enter prompts)"
}

# ---------------------------------------------------------------------------------------------
# The developer's edits (fixture patches) and the git checkout

story_git() { git -C "$ROOT" "$@"; }

# shellcheck disable=SC2086  # STORY_EDIT_FILES is a word list
story_edits_clean() { story_git diff --quiet HEAD -- $STORY_EDIT_FILES; }

# story_apply PATCH...: apply the developer's edits to the real checkout and show them.
story_apply() {
  local p
  for p in "$@"; do
    show_cmd "git apply demo/compile-story/$p"
    story_git apply "$STORY_PATCH_DIR/$p" || { err "could not apply $p"; return 1; }
  done
  show_cmd "git diff --stat"
  # shellcheck disable=SC2086
  story_git diff --stat -- $STORY_EDIT_FILES | sed 's/^/  /'
  # shellcheck disable=SC2086
  story_git diff -U0 -- $STORY_EDIT_FILES | grep -E '^[-+] ' | sed 's/^/    /' || true
}

# Put the files back as they are in HEAD (they had no local changes when the story started).
# shellcheck disable=SC2086
story_restore_edits() { story_git checkout -- $STORY_EDIT_FILES 2>/dev/null || true; }

story_revert() {
  show_cmd "git checkout -- <the files the patches changed>"
  story_restore_edits
  story_edits_clean && ok "the developer's edits are reverted: git diff is empty for those files"
}

STORY_GUARDED=0
story_on_exit() {
  [ "$STORY_GUARDED" -eq 1 ] || return 0
  STORY_GUARDED=0
  story_restore_edits
  if story_edits_clean; then
    printf '%s-->%s the developer edits are reverted (src/ and api-contracts/ as in git HEAD)\n' "$C_BLU" "$C_OFF" >&2
  else
    printf '%sERROR%s could not revert: %s (git checkout -- them)\n' "$C_RED" "$C_OFF" "$STORY_EDIT_FILES" >&2
  fi
}
story_interrupted() {
  printf '\n' >&2
  story_on_exit
  exit 130
}

# ---------------------------------------------------------------------------------------------
# Maven in the container, the jar

MVN_RC=0
MVN_TIME=''
MVN_LOG=''
# story_mvn LOG-NAME MAVEN-ARGS...: offline Maven on this checkout in the pinned container. The
# target/ files get this machine's user (the container runs as root). Prints DCG's checks, the
# build result and its errors; the whole log is in demo/run/<name>.log.
story_mvn() {
  local name=$1
  shift
  MVN_LOG="$STORY_RUN_DIR/$name.log"
  show_cmd "mvn $*"
  info "in $MAVEN_IMAGE, --network none, ~/.m2 = volume $STORY_M2_VOLUME, no Java on this machine"
  MVN_RC=0
  # shellcheck disable=SC2016  # expands in the container
  docker run --rm --network none -v "$ROOT:/src" -v "$STORY_M2_VOLUME:/root/.m2" -w /src \
    -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" --entrypoint sh "$MAVEN_IMAGE" -c \
    'mvn "$@"; rc=$?; if [ -d target ]; then chown -R "$HOST_UID:$HOST_GID" target; fi; exit $rc' \
    sh "$@" >"$MVN_LOG" 2>&1 || MVN_RC=$?
  awk '
    /--- contract:.*:check-compat \(/ { id = $0; sub(/.*check-compat \(/, "", id); sub(/\).*/, "", id) }
    /--- jsonschema:.*:generate/ { print "  victools: JSON schema generated from com.iems.model.dto.ScholarshipDto" }
    /DCG local compatibility: / { r = $0; sub(/.*DCG local compatibility: /, "", r); printf "  DCG check %-38s %s\n", id, r }
    /Building jar: / { j = $0; sub(/.*Building jar: \/src\//, "", j); print "  jar: " j }
    /COMPILATION ERROR|\[ERROR\] \/src\// { print "  " $0 }
    /BUILD (SUCCESS|FAILURE)/ { sub(/^\[INFO\] /, ""); print "  " $0 }
  ' "$MVN_LOG"
  grep -o 'DCG compatibility failed: .*\]' "$MVN_LOG" | sed 's/ -> \[Help 1\]$//; s/^/  [ERROR] /' || true
  MVN_TIME=$(sed -n 's/^\[INFO\] Total time: *//p' "$MVN_LOG" | tail -n 1)
  say "  exit $MVN_RC, Maven total time ${MVN_TIME:-?}  (log: demo/run/$name.log)"
}

JAR_LIBS=''
JAR_GUARD=''
JAR_IDEAS=''
# Inventory of target/<jar>: DCG jars (Spring Boot nests libraries in BOOT-INF/lib/) and classes.
story_jar_inventory() {
  local list
  list=$(docker run --rm --network none -v "$ROOT/target:/t:ro" --entrypoint jar "$MAVEN_IMAGE" \
    tf "/t/$STORY_JAR_NAME" 2>/dev/null) || { err "target/$STORY_JAR_NAME is missing"; return 1; }
  JAR_IDEAS=$(printf '%s\n' "$list" | grep -c 'com/ideas/contracts' || true)
  JAR_LIBS=$(printf '%s\n' "$list" | grep -c '^BOOT-INF/lib/contract-' || true)
  JAR_GUARD=$(printf '%s\n' "$list" | grep -c '^BOOT-INF/classes/com/iems/dcg/validation/.*\.class$' || true)
  show_cmd "jar tf target/$STORY_JAR_NAME | grep -c com/ideas/contracts"
  say "  $JAR_IDEAS"
  show_cmd "jar tf target/$STORY_JAR_NAME | grep -E '^BOOT-INF/lib/contract-|com/iems/dcg/validation/'"
  printf '%s\n' "$list" | grep -E '^BOOT-INF/lib/contract-|^BOOT-INF/classes/com/iems/dcg/validation/.*\.class$' |
    sed 's/^/  /' || say "  (nothing)"
}

# ---------------------------------------------------------------------------------------------
# The running app (a copy of the jar, on the story's internal network)

story_ls_target() {
  show_cmd "ls target/"
  if [ -d "$ROOT/target" ]; then
    (cd "$ROOT/target" && ls -1) | sed 's/^/  /'
  else
    say "  ls: target/: No such file or directory"
  fi
}

story_jar_present() { [ -f "$ROOT/target/$STORY_JAR_NAME" ]; }

story_install_jar() {
  show_cmd "cp target/$STORY_JAR_NAME demo/run/iems.jar"
  cp "$ROOT/target/$STORY_JAR_NAME" "$STORY_RUN_DIR/iems.jar"
}

# story_app_start LABEL [guard]: (re)start the app from demo/run/iems.jar on the SQLite data
# volume; "guard" also turns on the DCG runtime guard with runtime-contracts/ (read-only).
story_app_start() {
  local label=$1 guard=${2:-} t0=$SECONDS i=0 extra=''
  docker rm -f "$STORY_APP" >/dev/null 2>&1 || true
  docker network inspect "$STORY_NET" >/dev/null 2>&1 ||
    docker network create --internal "$STORY_NET" >/dev/null
  if [ "$guard" = guard ]; then
    extra="DCG_RUNTIME_VALIDATION_ENABLED=true, runtime-contracts/ at /opt/runtime-contracts (read-only)"
  fi
  show_cmd "java -jar demo/run/iems.jar   (profile db-demo,db-sqlite; SQLite in volume $STORY_DATA_VOLUME${extra:+; $extra})"
  # The secrets reach the container as environment variables; only their names are on the
  # docker command line.
  # shellcheck disable=SC2054  # the commas are part of a value (SPRING_PROFILES_ACTIVE)
  local args=(--name "$STORY_APP" --network "$STORY_NET" -d
    --label io.github.s-idd.iems-demo.story=compile
    -v "$STORY_DATA_VOLUME:/data" -v "$STORY_RUN_DIR:/opt/iems:ro"
    -e SPRING_PROFILES_ACTIVE=db-demo,db-sqlite -e SERVER_ADDRESS=0.0.0.0 -e IEMS_PORT=8080
    -e IEMS_JDBC_URL=jdbc:sqlite:/data/iems.db -e IEMS_JWT_SECRET -e IEMS_DEMO_ADMIN_PASSWORD)
  if [ "$guard" = guard ]; then
    args+=(-e DCG_RUNTIME_VALIDATION_ENABLED=true -e DCG_RUNTIME_CONTRACTS_ROOT=/opt/runtime-contracts
      -v "$ROOT/runtime-contracts:/opt/runtime-contracts:ro")
  fi
  IEMS_JWT_SECRET=$(env_value IEMS_JWT_SECRET) IEMS_DEMO_ADMIN_PASSWORD=$(env_value IEMS_DEMO_ADMIN_PASSWORD) \
    docker run "${args[@]}" --entrypoint java "$MAVEN_IMAGE" -Xmx512m -jar /opt/iems/iems.jar >/dev/null
  until docker exec "$STORY_APP" curl -fsS -o /dev/null http://127.0.0.1:8080/actuator/health 2>/dev/null; do
    if [ -z "$(docker ps -q --filter "name=^${STORY_APP}\$")" ]; then
      docker logs --tail 30 "$STORY_APP" 2>&1 | mask_jwts >&2
      err "the app ($label) stopped while starting"
      return 1
    fi
    i=$(( i + 1 ))
    if [ "$i" -gt "$UP_TIMEOUT" ]; then err "the app ($label) was not healthy within ${UP_TIMEOUT}s"; return 1; fi
    sleep 1
  done
  ok "IEMS ($label) is UP in $(elapsed "$t0"): $(docker logs "$STORY_APP" 2>&1 | grep -o 'Started IemsApplication in [0-9.]* seconds' | tail -n 1)"
}

story_app_id() { docker inspect --format '{{.Id}} {{.State.StartedAt}}' "$STORY_APP" 2>/dev/null || true; }

# story_newman WANT LOG-NAME: run the collection against the story's app. WANT is green or red.
story_newman() {
  local want=$1 name=$2
  show_cmd "newman run postman/iems-api-collection.json --env-var baseUrl=http://$STORY_APP:8080   ($(image_for newman))"
  newman_collection "$STORY_NET" "http://$STORY_APP:8080"
  printf '%s\n' "$NEWMAN_OUT" > "$STORY_RUN_DIR/$name.txt"
  # Each failure: the AssertionError line and the 3 lines after it (expected ..., at ..., inside "...").
  local esc
  esc=$(printf '\033')
  printf '%s\n' "$NEWMAN_OUT" | sed -E "s/${esc}\[[0-9;]*m//g" |
    awk '/AssertionError/ { n = 4 } n > 0 { sub(/ +$/, ""); print "  " $0; n-- }' | head -n 20 || true
  say "  Newman: requests ${NEWMAN_REQ:-?}; assertions ${NEWMAN_ASRT:-?}; exit $NEWMAN_RC  (output: demo/run/$name.txt)"
  [ -n "$NEWMAN_ASRT" ] || { err "Newman's JSON report had no run.stats"; return 1; }
  if [ "$want" = green ]; then
    if [ "$NEWMAN_RC" -eq 0 ]; then ok "Newman green"; return 0; fi
    err "Newman red, expected green"; return 1
  fi
  if [ "$NEWMAN_RC" -ne 0 ] && printf '%s\n' "$NEWMAN_OUT" | grep -q "result.purpose === 'Assistive equipment'"; then
    printf '%sNEWMAN RED%s  "01 Apply": result.purpose is not "Assistive equipment"\n' "$C_RED$C_BLD" "$C_OFF"
    return 0
  fi
  err "expected Newman to fail on result.purpose in 01 Apply"
  return 1
}

# ---------------------------------------------------------------------------------------------
# The IEMS API, called inside the app container (the network is internal)

IEMS_STATUS=''
IEMS_BODY=''
STUDENT_TOKEN=''
STUDENT_ID=''
STUDENT_USER=''
STUDENT_PW=''

# app_http TOKEN METHOD PATH [BODY]: the token goes to curl on stdin (-K -), never on a command
# line. Sets IEMS_STATUS and IEMS_BODY.
app_http() {
  local out
  out=$(printf 'header = "Authorization: Bearer %s"\n' "$1" |
    docker exec -i "$STORY_APP" curl -sS --max-time 20 -K - -X "$2" -H 'Content-Type: application/json' \
      ${4:+--data-binary "$4"} -w '\n%{http_code}' "http://127.0.0.1:8080$3") ||
    { err "cannot reach IEMS in $STORY_APP ($2 $3)"; return 1; }
  IEMS_STATUS=${out##*$'\n'}
  IEMS_BODY=${out%$'\n'*}
}

# app_login: the JSON body with the password on stdin. Prints the access token.
app_login() {
  docker exec -i "$STORY_APP" curl -sS --max-time 20 -H 'Content-Type: application/json' \
    --data-binary @- http://127.0.0.1:8080/api/auth/login | sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p'
}

# One JSON member's raw value ("text", number, null) from a flat object.
json_raw() { printf '%s' "$2" | sed -nE "s/.*\"$1\":(\"[^\"]*\"|[^,}]*).*/\1/p" | head -n 1; }

# Log in as the story's student, creating it first (like the Newman collection) if needed. The
# password is random, kept in this shell only and never printed.
story_student() {
  if [ -n "$STUDENT_USER" ]; then
    STUDENT_TOKEN=$(printf '{"username":"%s","password":"%s"}' "$STUDENT_USER" "$STUDENT_PW" | app_login)
    [ -n "$STUDENT_TOKEN" ] && return 0
  fi
  local admin pw run school uid sid
  pw=$(env_value IEMS_DEMO_ADMIN_PASSWORD)
  admin=$(printf '{"username":"demo-admin","password":"%s"}' "$pw" | app_login)
  [ -n "$admin" ] || { err "demo-admin cannot log in"; return 1; }
  run=$(date +%s)
  app_http "$admin" POST /api/schools \
    "{\"name\":\"Story School $run\",\"code\":\"S$run\",\"city\":\"Bengaluru\",\"state\":\"Karnataka\",\"district\":\"Bengaluru Urban\",\"active\":true}"
  school=$(printf '%s' "$IEMS_BODY" | sed -n 's/.*"data":{"id":\([0-9]*\).*/\1/p')
  [ -n "$school" ] || { err "creating a school returned HTTP $IEMS_STATUS"; return 1; }
  STUDENT_USER="student$run"
  STUDENT_PW="Story-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  app_http "$admin" POST /api/auth/register \
    "{\"username\":\"$STUDENT_USER\",\"password\":\"$STUDENT_PW\",\"email\":\"$STUDENT_USER@example.test\",\"role\":\"STUDENT\",\"firstName\":\"Demo\",\"lastName\":\"Student\",\"schoolId\":\"$school\"}"
  uid=$(json_raw id "$IEMS_BODY")
  if [ "$IEMS_STATUS" != 200 ] || [ -z "$uid" ]; then err "registering the student returned HTTP $IEMS_STATUS"; return 1; fi
  app_http "$admin" POST /api/students \
    "{\"userId\":\"$uid\",\"studentNumber\":\"N$run\",\"hasDisability\":true,\"disabilities\":[\"VISUAL\"],\"currentYear\":2,\"gpa\":3.5}"
  sid=$(printf '%s' "$IEMS_BODY" | sed -n 's/.*"data":{"id":\([0-9]*\).*/\1/p')
  if [ "$IEMS_STATUS" != 200 ] || [ -z "$sid" ]; then err "creating the student profile returned HTTP $IEMS_STATUS"; return 1; fi
  STUDENT_ID=$sid
  STUDENT_TOKEN=$(printf '{"username":"%s","password":"%s"}' "$STUDENT_USER" "$STUDENT_PW" | app_login)
  [ -n "$STUDENT_TOKEN" ] || { err "the new student cannot log in"; return 1; }
  ok "created the story's student $STUDENT_USER (password random, not shown)"
}

apply_body() { # apply_body PURPOSE-MEMBER-JSON
  printf '{"scholarshipName":"Access Fund","studentId":%s,"amountRequested":5000,%s}' "$STUDENT_ID" "$1"
}

# hl TEXT LITERAL COLOUR: TEXT with every LITERAL wrapped in COLOUR (unchanged without colours).
hl() {
  if [ -z "$C_OFF" ]; then printf '%s' "$1"; return 0; fi
  printf '%s' "${1//"$2"/$3$2$C_OFF}"
}

# apply LABEL JSON [dataloss]: POST /api/scholarships as the student; prints request, status and
# body. "dataloss" (step 3, on a colour terminal): the purpose sent in green, "reason":null red.
apply() {
  local mode=${3:-} resp
  if [ "$mode" = dataloss ]; then
    say "  request ($1): POST /api/scholarships $(hl "$2" '"purpose":"Assistive equipment"' "$C_GRN$C_BLD")"
  else
    say "  request ($1): POST /api/scholarships $2"
  fi
  app_http "$STUDENT_TOKEN" POST /api/scholarships "$2" || return 1
  resp=$(printf '%s' "$IEMS_BODY" | mask_jwts | cut -c1-400)
  if [ "$mode" = dataloss ]; then
    say "  response: HTTP $IEMS_STATUS $(hl "$resp" '"reason":null' "$C_RED$C_BLD")"
    if [ -n "$C_OFF" ]; then
      case $resp in
        *'"purpose":'*) ;;
        *) printf '  %s(no "purpose" key in the response)%s\n' "$C_RED" "$C_OFF" ;;
      esac
    fi
  else
    say "  response: HTTP $IEMS_STATUS $resp"
  fi
}

sqlite_value() {
  docker run --rm --network none -v "$STORY_DATA_VOLUME:/data:ro" "$SQLITE_IMAGE" \
    sqlite3 -readonly /data/iems.db "$1"
}

# show_row ID [dataloss]: the application row. Step 1 names the volume and image; step 3
# ("dataloss") says "same as step 1" instead, and on a colour terminal prints NULL in red.
show_row() {
  case $1 in ''|*[!0-9]*) say "  SQLite: no row to show"; return 0 ;; esac
  local null=NULL
  if [ "${2:-}" = dataloss ]; then
    say "  SQLite (the same volume and image as in step 1):"
    null="$C_RED${C_BLD}NULL$C_OFF"
  else
    say "  SQLite (volume $STORY_DATA_VOLUME, read-only, $SQLITE_IMAGE):"
  fi
  docker run --rm --network none -v "$STORY_DATA_VOLUME:/data:ro" "$SQLITE_IMAGE" \
    sqlite3 -readonly -header -column /data/iems.db \
    "SELECT id, scholarship_name, amount_requested, quote(purpose) AS purpose, status FROM scholarship_applications WHERE id = $1;" |
    sed "s/^/    /; 3s/  NULL  /  $null  /"
}

row_count() { sqlite_value 'SELECT count(*) FROM scholarship_applications;'; }

# ---------------------------------------------------------------------------------------------
# The five steps (each runs in a subshell with set -e; return 0 = behaved as expected)

story_step1() {
  step "A fresh start: only the story's own container, volume and copied jar are removed"
  story_reset
  mkdir -p "$STORY_RUN_DIR"
  story_mvn step1-mvn-package -o -B -ntp -DskipTests clean package
  [ "$MVN_RC" -eq 0 ] || { err "the build without DCG failed"; return 1; }

  step "No DCG inside the jar"
  story_jar_inventory
  if [ "$JAR_LIBS" -eq 0 ] && [ "$JAR_GUARD" -eq 0 ] && [ "$JAR_IDEAS" -eq 0 ]; then
    ok "no com/ideas/contracts classes, no DCG jars, no DCG code: IEMS is built without DCG"
  else
    err "the jar contains DCG ($JAR_LIBS jars, $JAR_GUARD classes)"; return 1
  fi

  step "Run that jar on the demo SQLite profile"
  story_install_jar
  story_app_start "built without DCG"

  step "Newman: the IEMS API end to end"
  story_newman green step1-newman

  step "A student applies; the purpose is stored"
  story_student
  apply "client sends purpose" "$(apply_body '"purpose":"Assistive equipment"')"
  [ "$IEMS_STATUS" = 200 ] || { err "HTTP $IEMS_STATUS"; return 1; }
  show_row "$(json_raw id "$IEMS_BODY")"
  [ "$(json_raw purpose "$IEMS_BODY")" = '"Assistive equipment"' ] || { err "purpose was not stored"; return 1; }
  ok "HTTP 200 and purpose \"Assistive equipment\" in the API and in SQLite"
}

story_step2() {
  step "The developer renames purpose -> reason in ScholarshipDto (and in the request contract)"
  story_apply "$STORY_PATCH_JAVA" "$STORY_PATCH_CONTRACT"

  step "Build without DCG"
  story_mvn step2-mvn-package -o -B -ntp -DskipTests clean package
  if [ "$MVN_RC" -eq 0 ] && story_jar_present; then
    ok "BUILD SUCCESS: Java compiles, and nothing in the build knows that clients still send \"purpose\""
  else
    err "expected BUILD SUCCESS"; return 1
  fi
}

story_step3() {
  step "Restart the app with the renamed jar (same SQLite data)"
  story_jar_present || { err "no jar from step 2"; return 1; }
  story_install_jar
  story_app_start "built without DCG, purpose renamed"

  step "Newman with the unchanged collection (clients still send and read \"purpose\")"
  story_newman red step3-newman

  step "A client that still sends \"purpose\""
  story_student
  local before after id
  before=$(row_count)
  apply "client sends purpose" "$(apply_body '"purpose":"Assistive equipment"')" dataloss
  id=$(json_raw id "$IEMS_BODY")
  show_row "$id" dataloss
  [ -z "$C_OFF" ] ||
    printf '%sDATA LOST: the client sent purpose, the API said 200, the database stored NULL.%s\n' "$C_RED$C_BLD" "$C_OFF"
  after=$(row_count)
  if [ "$IEMS_STATUS" = 200 ] && [ "$after" -eq $(( before + 1 )) ] &&
     [ "$(sqlite_value "SELECT quote(purpose) FROM scholarship_applications WHERE id = ${id:-0};")" = NULL ]; then
    printf '%sDATA LOST%s  HTTP 200, a new row (%s -> %s), "reason": null in the response, purpose NULL in SQLite.\n' \
      "$C_RED$C_BLD" "$C_OFF" "$before" "$after"
    say "  Spring ignores the unknown \"purpose\" member, purpose has no @NotBlank, so nothing complains."
  else
    err "expected HTTP 200 and a saved row with purpose NULL; got HTTP $IEMS_STATUS, rows $before -> $after"
    return 1
  fi
}

story_step4() {
  step "Revert the developer's edits"
  story_revert

  step "Build WITH DCG: mvn package -Pdcg (starter + contract-maven-plugin + generated DTO schema)"
  story_mvn step4-mvn-package-dcg -o -B -ntp -DskipTests clean package -Pdcg
  [ "$MVN_RC" -eq 0 ] || { err "the build with DCG failed"; return 1; }
  say "  DCG reports in target/dcg/: $(find "$ROOT/target/dcg" -name '*.json' -exec basename {} \; 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"

  step "DCG inside the jar"
  story_jar_inventory
  if [ "$JAR_LIBS" -eq 2 ] && [ "$JAR_GUARD" -ge 3 ]; then
    ok "the DCG starter and contract-core are in the jar, with the runtime guard classes"
    say "  (jar tf lists the nested jars, not the classes inside them, so com/ideas/contracts counts $JAR_IDEAS)"
  else
    err "expected 2 DCG jars and the guard classes, got $JAR_LIBS jars and $JAR_GUARD classes"; return 1
  fi

  step "Run that jar with the runtime guard on (contract iems.scholarship.applied v2)"
  story_install_jar
  story_app_start "built with DCG" guard

  step "Newman: the IEMS API end to end"
  story_newman green step4-newman

  step "DCG in the running app: a client that renames purpose -> reason"
  story_student
  local before after
  before=$(row_count)
  apply "client sends reason" "$(apply_body '"reason":"Assistive equipment"')"
  after=$(row_count)
  say "  SQLite: $before applications before, $after after"
  if [ "$IEMS_STATUS" = 422 ] && [ "$(json_raw field "$IEMS_BODY")" = '"$.purpose"' ] && [ "$before" = "$after" ]; then
    ok "HTTP 422 naming \$.purpose and the reason; nothing saved (the transaction was rolled back)"
  else
    err "expected HTTP 422 naming \$.purpose and no new row; got HTTP $IEMS_STATUS, rows $before -> $after"; return 1
  fi
}

story_step5() {
  local app_before app_after jar_before jar_after bad=0
  app_before=$(story_app_id)
  jar_before=$(cksum < "$STORY_RUN_DIR/iems.jar")

  step "The same rename, built with DCG"
  story_apply "$STORY_PATCH_JAVA" "$STORY_PATCH_CONTRACT"
  story_mvn step5-mvn-package-dcg -o -B -ntp -DskipTests clean package -Pdcg
  if [ "$MVN_RC" -ne 0 ] && grep -q 'check-compat (dcg-iems-scholarship-request).*DCG compatibility failed: \[Field removed: purpose\]' "$MVN_LOG"; then
    ok "BUILD FAILURE at validate, before compiling: iems.scholarship.request, Field removed: purpose"
  else
    err "expected BUILD FAILURE with Field removed: purpose (iems.scholarship.request)"; bad=1
  fi
  story_ls_target
  if story_jar_present; then err "a jar was produced"; bad=1; else ok "no jar produced"; fi
  story_revert

  step "The developer forgets the contract: only the Java rename"
  info "the schema generated from ScholarshipDto (victools) is checked against api-contracts/iems.scholarship.dto/v1.json"
  story_apply "$STORY_PATCH_JAVA"
  story_mvn step5b-mvn-package-dcg -o -B -ntp -DskipTests clean package -Pdcg
  if [ "$MVN_RC" -ne 0 ] && grep -q 'check-compat (dcg-iems-scholarship-dto-generated).*DCG compatibility failed: \[Field removed: purpose\]' "$MVN_LOG"; then
    ok "BUILD FAILURE after compiling, before the jar: iems.scholarship.dto, Field removed: purpose"
  else
    err "expected BUILD FAILURE with Field removed: purpose (iems.scholarship.dto)"; bad=1
  fi
  say "  ScholarshipDto is the request AND the response body, so its generated schema checks response"
  say "  fields too (id, status, studentName, ...). That is correct: a client that reads a field breaks"
  say "  when it is removed or renamed, just like a server that no longer reads one."
  story_ls_target
  if story_jar_present; then err "a jar was produced"; bad=1; else ok "no jar produced"; fi
  story_revert

  step "The running app was not touched"
  app_after=$(story_app_id)
  jar_after=$(cksum < "$STORY_RUN_DIR/iems.jar")
  say "  container before: $(printf '%s' "$app_before" | cut -c1-12) started ${app_before#* }"
  say "  container after:  $(printf '%s' "$app_after" | cut -c1-12) started ${app_after#* }"
  if [ -n "$app_before" ] && [ "$app_before" = "$app_after" ] && [ "$jar_before" = "$jar_after" ]; then
    ok "same container, same start time, same demo/run/iems.jar"
  else
    err "the app or its jar changed"; bad=1
  fi
  story_newman green step5-newman || bad=1
  return "$bad"
}

# ---------------------------------------------------------------------------------------------
# story

# number|function|title|what this shows|result when it behaves as expected
STEPS='1|story_step1|Build and run WITHOUT DCG|IEMS compiles and runs with no DCG code at all; the API works end to end.|PASS
2|story_step2|Rename purpose -> reason|A developer renames a field; without DCG the build has no reason to object.|BUILD SUCCESS
3|story_step3|The real failure at run time|Clients still send "purpose": HTTP 200, but the value is lost in SQLite and Newman goes red.|BREAK SHOWN
4|story_step4|Build and run WITH DCG|-Pdcg adds the starter, the Maven plugin and the runtime guard; the API still works end to end.|PASS
5|story_step5|The same rename WITH DCG|The build fails and names the field; no jar, the running app and its data are untouched.|BUILD FAILURE'

cmd_story() {
  local pause=1 a
  for a in "$@"; do
    case $a in
      --no-pause) pause=0 ;;
      *) die "$E_USAGE" "usage: ./demo.sh story [--no-pause]" ;;
    esac
  done
  if [ ! -t 0 ] || [ ! -t 1 ]; then pause=0; fi
  command -v git >/dev/null 2>&1 || die "$E_PREFLIGHT" "git is required for story"
  story_git rev-parse --git-dir >/dev/null 2>&1 || die "$E_PREFLIGHT" "the story needs a git checkout of IEMS"
  [ -f "$ENV_FILE" ] || die "$E_NOTUP" "demo/.env not found: run ./demo.sh prepare first"
  local img
  for img in "$MAVEN_IMAGE" "$SQLITE_IMAGE" "$(image_for newman)"; do
    docker image inspect "$img" >/dev/null 2>&1 || die "$E_NOTUP" "the story's image $img is not here: run ./demo.sh prepare first"
  done
  story_m2_ready || die "$E_NOTUP" "the Maven volume $STORY_M2_VOLUME is not prepared for this checkout: run ./demo.sh prepare"
  story_edits_clean || die "$E_PREFLIGHT" "these files have local changes; commit or stash them first: $STORY_EDIT_FILES"

  local status_before
  status_before=$(story_git status --porcelain)
  STORY_GUARDED=1
  trap story_on_exit EXIT
  trap story_interrupted INT TERM
  # shellcheck disable=SC2034  # read by step() in demo.sh: step headings are sub-headings
  IN_RUN=1

  local t_all=$SECONDS n fn title what expect rc t0 dt res rows='' bad=0 shown=0 total
  total=$(printf '%s\n' "$STEPS" | wc -l | tr -d ' ')
  while IFS='|' read -r n fn title what expect <&3; do
    if [ "$bad" -ne 0 ]; then
      rows="$rows$n|$title|$expect|SKIPPED|-
"
      continue
    fi
    if [ "$pause" -eq 1 ] && [ "$shown" -gt 0 ]; then
      printf '\n%sPress Enter for step %s/%s: %s%s ' "$C_BLD" "$n" "$total" "$title" "$C_OFF"
      read -r _ || true
    fi
    shown=$(( shown + 1 ))
    printf '\n%s%s=== Step %s/%s: %s ===%s\n' "$C_BLD" "$C_BLU" "$n" "$total" "$title" "$C_OFF"
    say "What this shows: $what"
    t0=$SECONDS
    set +e
    ( set -e; "$fn" )
    rc=$?
    set -e
    dt=$(( SECONDS - t0 ))
    if [ "$rc" -eq 0 ]; then res=$expect; else res=FAIL; bad=1; fi
    if [ "$res" = FAIL ]; then
      printf '\n%sStep %s: FAIL%s (expected %s; %ss)\n' "$C_RED$C_BLD" "$n" "$C_OFF" "$expect" "$dt"
      story_restore_edits
    else
      printf '\n%sStep %s: %s%s (%ss)\n' "$C_GRN$C_BLD" "$n" "$res" "$C_OFF" "$dt"
    fi
    rows="$rows$n|$title|$expect|$res|${dt}s
"
  done 3<<STEPS_EOF
$STEPS
STEPS_EOF

  story_on_exit
  section "Story summary"
  printf '  %-2s %-30s %-14s %-14s %s\n' '#' STEP EXPECTED RESULT TIME
  printf '%s' "$rows" | while IFS='|' read -r n title expect res dt; do
    [ -n "$n" ] || continue
    printf '  %-2s %-30s %-14s %-14s %s\n' "$n" "$title" "$expect" "$res" "$dt"
  done
  say "  total $(elapsed "$t_all")"
  if [ "$(story_git status --porcelain)" = "$status_before" ]; then
    if [ -z "$status_before" ]; then ok "git status: clean"
    else ok "git status: unchanged by the story (it had local changes before: $(printf '%s\n' "$status_before" | wc -l | tr -d ' ') files)"; fi
  else
    err "git status changed during the story:"
    story_git status --short >&2
    bad=1
  fi
  if [ "$bad" -ne 0 ]; then
    err "a step did not behave as expected (see above; logs in demo/run/)"
    exit "$E_CHECK"
  fi
  ok "every step behaved as expected"
  say "  The app keeps running from demo/run/iems.jar (container $STORY_APP). Stop: ./demo.sh down   Delete: ./demo.sh reset"
}
