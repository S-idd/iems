# shellcheck shell=bash
# Sourced by demo.sh: ./demo.sh prepare [--build-local] and ./demo.sh story [1|2|3] [--no-pause].
# Uses demo.sh's helpers (say, info, ok, err, die, section, env_value, image_for, pull_images, ...).
#
# The story runs in its own compose project (iems-story) with its own volumes, so it never touches
# the data of ./demo.sh up / run (project iems-demo). Both use the same host ports, so only one of
# the two stacks can run at a time.
#
#   Chapter 1  IEMS on its own: iems + demo-init only; a student applies; the row in the API and in
#              the SQLite file of the iems_data volume (read-only).
#   Chapter 2  Without DCG: a type change fails loudly (HTTP 400), a renamed field is lost silently
#              (HTTP 200, purpose null).
#   Chapter 3  With DCG as a dependency: the Maven plugin fails the build on the type change; DCG and
#              the AI model join on the same volumes; the starter in IEMS refuses the renamed field
#              (HTTP 422) and no row is saved.
#
# Everything the story needs is fetched by ./demo.sh prepare. After that, ./demo.sh story works
# without a network: images are local (compose --pull never), the Maven gate runs with
# --network none against the iems-story-m2 volume.

STORY_PROJECT=iems-story
STORY_M2_VOLUME=iems-story-m2
STORY_DATA_VOLUME=${STORY_PROJECT}_iems_data
# The demo student's username and password (random, never printed). Git-ignored (/demo/.env.*).
STORY_STATE="$DEMO_DIR/.env.story-student"
STORY_DEBUG_FILE="$DEMO_DIR/story-debug.yaml"
STORY_GUARD_FILE="$DEMO_DIR/story-guard.yaml"
STORY_FIXTURE_REL=scripts/dcg/fixtures/multiple-breaking/scholarship.json
DCG_PLUGIN_VERSION=4.0.0-rc.1

# Tool images, pinned by multi-arch index digest (linux/amd64 + linux/arm64). Not in
# demo/images.env, which scripts/dev/update-images.sh rewrites for the five demo images.
#   maven:3.9-eclipse-temurin-21 (Maven 3.9.16, Temurin 21.0.12), resolved 2026-12-17
#   keinos/sqlite3:3.55.0, resolved 2026-12-17 (the IEMS image has no sqlite3)
MAVEN_IMAGE=${MAVEN_IMAGE:-maven:3.9-eclipse-temurin-21@sha256:99e61abcff91a9b1333463bd8451fb18495d6eba9250ac66a338b518f8278320}
SQLITE_IMAGE=${SQLITE_IMAGE:-keinos/sqlite3@sha256:0138718854c2b65d4134b2f835e9feede6245f72064efbc86a0dc702f7850329}
STORY_MAVEN_MIRROR_URL=${MAVEN_MIRROR_URL-https://maven-central.storage-download.googleapis.com/maven2/}

# The IEMS image of the story. By default the pinned IEMS image (image_for iems: shell IEMS_IMAGE,
# demo/.env, demo/images.env, then the compose default), which has the runtime guard on contract v2.
# Opt-in local build of this checkout (iems-story:local): DEMO_STORY_IEMS_IMAGE=local, or
# ./demo.sh prepare --build-local (then run the story with DEMO_STORY_IEMS_IMAGE=local).
# DEMO_STORY_IEMS_IMAGE=<image> uses any other image.
STORY_LOCAL_IMAGE=iems-story:local
STORY_IEMS_IMAGE=''

# story_select_image [local]: set STORY_IEMS_IMAGE (called by prepare and story).
story_select_image() {
  case ${1:-${DEMO_STORY_IEMS_IMAGE:-}} in
    '') STORY_IEMS_IMAGE=$(image_for iems) ;;
    local|"$STORY_LOCAL_IMAGE") STORY_IEMS_IMAGE=$STORY_LOCAL_IMAGE ;;
    *) STORY_IEMS_IMAGE=$DEMO_STORY_IEMS_IMAGE ;;
  esac
}

story_image_note() {
  if [ "$STORY_IEMS_IMAGE" = "$STORY_LOCAL_IMAGE" ]; then
    local rev
    rev=$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
      "$STORY_LOCAL_IMAGE" 2>/dev/null || true)
    printf '%s (LOCAL BUILD of this checkout, commit %s; not the pinned IEMS image from demo/images.env)' \
      "$STORY_LOCAL_IMAGE" "${rev:-?}"
  elif [ -n "${DEMO_STORY_IEMS_IMAGE:-}" ]; then
    printf '%s (from DEMO_STORY_IEMS_IMAGE)' "$STORY_IEMS_IMAGE"
  else
    local rev
    rev=$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' \
      "$STORY_IEMS_IMAGE" 2>/dev/null || true)
    printf '%s (%s, commit %s)' "$STORY_IEMS_IMAGE" "$(image_source iems)" "$(printf '%s' "${rev:-?}" | cut -c1-12)"
  fi
}

# sdc [-f extra.yaml ...] ARGS...: docker compose for the story project, with the story's IEMS image.
sdc() {
  local files=(-f "$COMPOSE_FILE")
  while [ $# -gt 1 ] && [ "$1" = -f ]; do files+=(-f "$2"); shift 2; done
  IEMS_IMAGE=${STORY_IEMS_IMAGE:-$IEMS_IMAGE} docker compose -p "$STORY_PROJECT" "${files[@]}" "$@"
}

story_health() {
  sdc ps --status running --format '{{.Service}} {{.Health}}' 2>/dev/null |
    awk -v s="$1" '$1 == s { print $2 }' || true
}

story_ps() {
  printf '  %-12s %-9s %-10s %s\n' SERVICE STATE HEALTH PORTS
  sdc ps -a --format '{{.Service}}\t{{.State}}\t{{.Health}}\t{{.Ports}}' 2>/dev/null |
    awk -F '\t' '{ printf "  %-12s %-9s %-10s %s\n", $1, $2, ($3 == "" ? "-" : $3), $4 }' || true
}

# Print a command for the audience before running it.
show_cmd() { printf '%s$ %s%s\n' "$C_BLD" "$*" "$C_OFF"; }

# ---------------------------------------------------------------------------------------------
# prepare

# The script run in the Maven container by prepare (online). It builds DCG's starter and Maven
# plugin from the commit in .dcg-ref into the volume's ~/.m2 (once per commit), then resolves
# everything `mvn validate` and `mvn validate -Pdcg-demo` need, so the story can run them offline.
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
mkdir -p /work && cp /src/pom.xml /work/ && cp -R /src/contracts /work/contracts && cd /work
mvn -B -ntp -q validate
mvn -B -ntp -q validate -Pdcg-demo
echo "mvn validate and mvn validate -Pdcg-demo resolved; the volume now works offline"
'

story_prepare_m2() {
  local ref
  ref=$(tr -d '[:space:]' < "$ROOT/.dcg-ref")
  case $ref in *[!0-9a-f]*|'') die "$E_FAIL" ".dcg-ref must hold a commit SHA" ;; esac
  info "volume $STORY_M2_VOLUME (~/.m2), image $MAVEN_IMAGE, DCG $ref (.dcg-ref)"
  docker run --rm -v "$ROOT:/src:ro" -v "$STORY_M2_VOLUME:/root/.m2" \
    -e REF="$ref" -e PLUGIN_VERSION="$DCG_PLUGIN_VERSION" -e MIRROR="$STORY_MAVEN_MIRROR_URL" \
    --entrypoint sh "$MAVEN_IMAGE" -c "$STORY_M2_SCRIPT" ||
    die "$E_FAIL" "preparing the Maven volume failed (network? see the Maven output above)"
}

story_m2_ready() {
  local ref
  ref=$(tr -d '[:space:]' < "$ROOT/.dcg-ref")
  docker volume inspect "$STORY_M2_VOLUME" >/dev/null 2>&1 || return 1
  [ "$(docker run --rm --network none -v "$STORY_M2_VOLUME:/m:ro" --entrypoint cat "$MAVEN_IMAGE" \
    "/m/repository/com/ideas/contracts/contract-maven-plugin/$DCG_PLUGIN_VERSION/.iems-dcg-ref" 2>/dev/null)" = "$ref" ]
}

# Build iems-story:local from this checkout, with the DCG artifacts from the Maven volume as the
# Dockerfile's dcg-m2 build context (the same artifacts the Maven gate uses).
story_build_iems() {
  if [ "$STORY_IEMS_IMAGE" != "$STORY_LOCAL_IMAGE" ]; then
    info "not building IEMS (opt in: ./demo.sh prepare --build-local or DEMO_STORY_IEMS_IMAGE=local)"
    docker image inspect "$STORY_IEMS_IMAGE" >/dev/null 2>&1 || docker pull -q "$STORY_IEMS_IMAGE" >/dev/null ||
      die "$E_PULL" "could not pull $STORY_IEMS_IMAGE"
    ok "IEMS image for the story: $(story_image_note)"
    return 0
  fi
  local tmp rev log rc=0
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/iems-story.XXXXXX")
  rev=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)
  if [ -n "$(git -C "$ROOT" status --porcelain -- src pom.xml Dockerfile 2>/dev/null || true)" ]; then
    rev="$rev+uncommitted"
  fi
  mkdir -p "$tmp/m2"
  docker run --rm --network none -v "$STORY_M2_VOLUME:/m:ro" --entrypoint tar "$MAVEN_IMAGE" \
    -C /m/repository/com/ideas -cf - . | tar -xf - -C "$tmp/m2"
  info "docker build -t $STORY_LOCAL_IMAGE --build-context dcg-m2=<DCG artifacts from $STORY_M2_VOLUME> .   (commit $rev)"
  log="$tmp/build.log"
  docker build --progress=plain --build-context "dcg-m2=$tmp/m2" \
    --build-arg "MAVEN_MIRROR_URL=$STORY_MAVEN_MIRROR_URL" \
    --label "org.opencontainers.image.revision=$rev" \
    --label "io.github.s-idd.iems-demo.story=local-build" \
    -t "$STORY_LOCAL_IMAGE" "$ROOT" >"$log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    tail -n 40 "$log" >&2
    rm -rf "$tmp"
    die "$E_FAIL" "building $STORY_LOCAL_IMAGE failed (last lines above)"
  fi
  rm -rf "$tmp"
  ok "built $(story_image_note)"
}

story_pull_tools() {
  local img
  for img in "$MAVEN_IMAGE" "$SQLITE_IMAGE"; do
    if docker image inspect "$img" >/dev/null 2>&1 || docker pull -q "$img" >/dev/null; then
      ok "$img"
    else
      die "$E_PULL" "could not pull $img"
    fi
  done
}

cmd_prepare() {
  local mode=''
  case ${1:-} in
    '') ;;
    --build-local) mode=local; shift ;;
    *) die "$E_USAGE" "usage: ./demo.sh prepare [--build-local]" ;;
  esac
  [ $# -eq 0 ] || die "$E_USAGE" "usage: ./demo.sh prepare [--build-local]"
  story_select_image "$mode"
  local t_all=$SECONDS t0
  section "Docker"
  preflight_docker
  section "Environment"
  "$DEMO_DIR/init-env.sh"
  export_creds_sha
  t0=$SECONDS
  pull_images
  section "Story tool images"
  t0=$SECONDS
  story_pull_tools
  ok "tool images ready in $(elapsed "$t0")"
  section "Maven volume for the DCG gate (no Java needed on this machine)"
  t0=$SECONDS
  story_prepare_m2
  ok "Maven volume ready in $(elapsed "$t0")"
  section "IEMS image for the story"
  t0=$SECONDS
  story_build_iems
  ok "IEMS image ready in $(elapsed "$t0")"
  section "Prepared in $(elapsed "$t_all")"
  say "  Everything the story needs is on this machine; it runs without a network from here."
  if [ "$STORY_IEMS_IMAGE" = "$STORY_LOCAL_IMAGE" ] && [ -z "${DEMO_STORY_IEMS_IMAGE:-}" ]; then
    say "  Next: DEMO_STORY_IEMS_IMAGE=local ./demo.sh story   (the story uses the pinned IEMS image otherwise)"
  else
    say "  Next: ./demo.sh story   (or ./demo.sh story 1 | 2 | 3; --no-pause to skip the Enter prompts)"
  fi
}

# ---------------------------------------------------------------------------------------------
# IEMS API (as the demo student)

IEMS_STATUS=''
IEMS_BODY=''
STUDENT_TOKEN=''

# iems_call METHOD PATH [BODY]: as the demo student. The token goes to curl through a config file
# descriptor, never on a command line. Sets IEMS_STATUS and IEMS_BODY.
iems_call() {
  local out
  out=$(curl -sS --max-time 20 -K <(printf 'header = "Authorization: Bearer %s"\n' "$STUDENT_TOKEN") \
    -X "$1" -H 'Content-Type: application/json' ${3:+--data-binary "$3"} \
    -w '\n%{http_code}' "$IEMS_URL$2") || die "$E_CHECK" "cannot reach IEMS at $IEMS_URL ($1 $2)"
  IEMS_STATUS=${out##*$'\n'}
  IEMS_BODY=${out%$'\n'*}
}

# iems_as TOKEN METHOD PATH BODY: as another user (the admin, while creating the student).
iems_as() {
  local out
  out=$(curl -sS --max-time 20 -K <(printf 'header = "Authorization: Bearer %s"\n' "$1") \
    -X "$2" -H 'Content-Type: application/json' --data-binary "$4" \
    -w '\n%{http_code}' "$IEMS_URL$3") || die "$E_CHECK" "cannot reach IEMS at $IEMS_URL ($2 $3)"
  IEMS_STATUS=${out##*$'\n'}
  IEMS_BODY=${out%$'\n'*}
}

# login USER: password on stdin (printf is a builtin, so it never reaches a command line).
# Prints the access token.
iems_login() {
  curl -sS --max-time 20 -H 'Content-Type: application/json' --data-binary @- "$IEMS_URL/api/auth/login" |
    sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p'
}

# One JSON member's raw value ("text", number, null) from a flat object.
json_raw() { printf '%s' "$2" | sed -nE "s/.*\"$1\":(\"[^\"]*\"|[^,}]*).*/\1/p" | head -n 1; }

story_student_login() {
  [ -f "$STORY_STATE" ] || return 1
  local user pw
  user=$(sed -n 's/^STUDENT_USER=//p' "$STORY_STATE")
  pw=$(sed -n 's/^STUDENT_PASSWORD=//p' "$STORY_STATE")
  [ -n "$user" ] && [ -n "$pw" ] || return 1
  STUDENT_ID=$(sed -n 's/^STUDENT_PROFILE_ID=//p' "$STORY_STATE")
  [ -n "$STUDENT_ID" ] || return 1
  STUDENT_TOKEN=$(printf '{"username":"%s","password":"%s"}' "$user" "$pw" | iems_login)
  [ -n "$STUDENT_TOKEN" ] || return 1
  STUDENT_NAME=$user
}

STUDENT_NAME=''
STUDENT_ID=''
# Log in as the demo student, creating it first (like the Newman collection) if needed.
story_student() {
  if story_student_login; then
    ok "logged in as the demo student $STUDENT_NAME"
    return 0
  fi
  local admin pw run school uid user sid
  pw=$(env_value IEMS_DEMO_ADMIN_PASSWORD)
  [ -n "$pw" ] || die "$E_FAIL" "IEMS_DEMO_ADMIN_PASSWORD missing in demo/.env"
  admin=$(printf '{"username":"demo-admin","password":"%s"}' "$pw" | iems_login)
  [ -n "$admin" ] || die "$E_CHECK" "demo-admin cannot log in to IEMS (stale volume? ./demo.sh reset --yes)"
  run=$(date +%s)
  iems_as "$admin" POST /api/schools \
    "{\"name\":\"Story School $run\",\"code\":\"S$run\",\"city\":\"Bengaluru\",\"state\":\"Karnataka\",\"district\":\"Bengaluru Urban\",\"active\":true}"
  school=$(printf '%s' "$IEMS_BODY" | sed -n 's/.*"data":{"id":\([0-9]*\).*/\1/p')
  [ -n "$school" ] || die "$E_CHECK" "creating a school returned HTTP $IEMS_STATUS"
  user="student$run"
  pw="Story-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  iems_as "$admin" POST /api/auth/register \
    "{\"username\":\"$user\",\"password\":\"$pw\",\"email\":\"$user@example.test\",\"role\":\"STUDENT\",\"firstName\":\"Demo\",\"lastName\":\"Student\",\"schoolId\":\"$school\"}"
  uid=$(json_raw id "$IEMS_BODY")
  if [ "$IEMS_STATUS" != 200 ] || [ -z "$uid" ]; then
    die "$E_CHECK" "registering the student returned HTTP $IEMS_STATUS"
  fi
  iems_as "$admin" POST /api/students \
    "{\"userId\":\"$uid\",\"studentNumber\":\"N$run\",\"hasDisability\":true,\"disabilities\":[\"VISUAL\"],\"currentYear\":2,\"gpa\":3.5}"
  sid=$(printf '%s' "$IEMS_BODY" | sed -n 's/.*"data":{"id":\([0-9]*\).*/\1/p')
  if [ "$IEMS_STATUS" != 200 ] || [ -z "$sid" ]; then
    die "$E_CHECK" "creating the student profile returned HTTP $IEMS_STATUS"
  fi
  ( umask 077; printf 'STUDENT_USER=%s\nSTUDENT_PASSWORD=%s\nSTUDENT_PROFILE_ID=%s\n' "$user" "$pw" "$sid" > "$STORY_STATE" )
  story_student_login || die "$E_CHECK" "the new demo student cannot log in"
  ok "created and logged in as the demo student $STUDENT_NAME (password in demo/.env.story-student, not shown)"
}

# A scholarship application body: apply_body AMOUNT-JSON PURPOSE-MEMBER-JSON.
APPLY_PURPOSE='"purpose":"Assistive equipment"'
apply_body() {
  printf '{"scholarshipName":"Access Fund","studentId":%s,"amountRequested":%s,%s}' "$STUDENT_ID" "$1" "$2"
}

# apply LABEL JSON: POST /api/scholarships as the student; prints request, status and body.
apply() {
  say "  request ($1): POST /api/scholarships $2"
  iems_call POST /api/scholarships "$2"
  say "  response: HTTP $IEMS_STATUS $(printf '%s' "$IEMS_BODY" | mask_jwts)"
}

# read_back ID: GET /api/scholarships/ID, the fields that matter.
read_back() {
  iems_call GET "/api/scholarships/$1"
  say "  API   GET /api/scholarships/$1 -> HTTP $IEMS_STATUS: id=$(json_raw id "$IEMS_BODY") amountRequested=$(json_raw amountRequested "$IEMS_BODY") purpose=$(json_raw purpose "$IEMS_BODY") status=$(json_raw status "$IEMS_BODY")"
}

# sqlite SQL: run against iems.db in the story's iems_data volume, mounted read-only.
sqlite() {
  docker run --rm --network none -v "$STORY_DATA_VOLUME:/data:ro" "$SQLITE_IMAGE" \
    sqlite3 -readonly -header -column /data/iems.db "$1"
}

sqlite_value() {
  docker run --rm --network none -v "$STORY_DATA_VOLUME:/data:ro" "$SQLITE_IMAGE" \
    sqlite3 -readonly /data/iems.db "$1"
}

show_row() {
  case $1 in ''|*[!0-9]*) say "  SQLite: no row to show"; return 0 ;; esac
  say "  SQLite (volume $STORY_DATA_VOLUME, read-only, $SQLITE_IMAGE):"
  sqlite "SELECT id, scholarship_name, amount_requested, quote(purpose) AS purpose, status FROM scholarship_applications WHERE id = $1;" |
    sed 's/^/    /'
}

row_count() { sqlite_value 'SELECT count(*) FROM scholarship_applications;'; }

# Log marks: --since needs a time strictly after the previous request's lines.
LOG_SINCE=''
mark_logs() { sleep 1; LOG_SINCE=$(date -u +%Y-%m-%dT%H:%M:%SZ); }

# iems_log REGEX: the IEMS log lines since mark_logs that match, without the "--- [thread]" noise.
iems_log() {
  local i=0 lines=''
  while [ "$i" -lt 10 ]; do
    lines=$(sdc logs --no-color --no-log-prefix --since "$LOG_SINCE" iems 2>/dev/null | grep -E "$1" || true)
    [ -z "$lines" ] || break
    sleep 1; i=$(( i + 1 ))
  done
  if [ -z "$lines" ]; then say "  IEMS log: (no line)"; return 1; fi
  printf '%s\n' "$lines" | sed -E 's/ +[0-9]+ --- \[[^]]*\] / /; s/org\.springframework\.http\.converter\.//' | cut -c1-260 | mask_jwts | sed 's/^/  IEMS log: /'
}

# ---------------------------------------------------------------------------------------------
# Chapter helpers

story_require_prepared() {
  docker image inspect "$STORY_IEMS_IMAGE" >/dev/null 2>&1 ||
    die "$E_NOTUP" "the story's IEMS image $STORY_IEMS_IMAGE is not here: run ./demo.sh prepare first"
  local img
  for img in "$SQLITE_IMAGE" "$MAVEN_IMAGE"; do
    docker image inspect "$img" >/dev/null 2>&1 ||
      die "$E_NOTUP" "the story's tool image $img is not here: run ./demo.sh prepare first"
  done
  [ -f "$ENV_FILE" ] || die "$E_NOTUP" "demo/.env not found: run ./demo.sh prepare first"
  if [ -n "$(dc ps --status running -q 2>/dev/null || true)" ]; then
    die "$E_PREFLIGHT" "the ./demo.sh up stack (project iems-demo) is running on the same ports. Stop it first: ./demo.sh down   (its data is kept)"
  fi
}

# (Re)start iems with extra compose files (-f FILE ...); demo-init runs first, dcg is not touched.
story_iems_up() {
  show_cmd "docker compose -p $STORY_PROJECT -f demo/compose.yaml $(printf '%s ' "$@" | sed "s|$DEMO_DIR/|demo/|g")up -d --wait iems"
  sdc "$@" up -d --wait --wait-timeout "$UP_TIMEOUT" --pull never iems >/dev/null 2>&1 ||
    die "$E_UP" "iems did not become healthy (docker compose -p $STORY_PROJECT -f demo/compose.yaml logs iems)"
}

# Chapters 2 and 3 can run on their own: make sure IEMS runs and the student exists.
story_ensure_iems() {
  if [ "$(story_health iems)" != healthy ]; then
    info "IEMS of the story is not running: starting it (chapter 1's stack, data kept)"
    show_cmd "docker compose -p $STORY_PROJECT -f demo/compose.yaml up -d --wait iems"
    sdc up -d --wait --wait-timeout "$UP_TIMEOUT" --pull never iems >/dev/null ||
      die "$E_UP" "iems did not become healthy"
  fi
  story_student
}

expect_status() { # expect_status WANT WHAT
  if [ "$IEMS_STATUS" = "$1" ]; then ok "$2: HTTP $IEMS_STATUS, as expected"; return 0; fi
  err "$2: HTTP $IEMS_STATUS, expected $1"
  return 1
}

# ---------------------------------------------------------------------------------------------
# Chapter 1

story_ch1() {
  step "Fresh start: only the story's own containers and volumes are removed"
  show_cmd "docker compose -p $STORY_PROJECT -f demo/compose.yaml down -v"
  sdc down -v --remove-orphans >/dev/null 2>&1 || true
  rm -f "$STORY_STATE"

  step "IEMS alone: iems + demo-init, no DCG, no AI model"
  info "IEMS image: $(story_image_note)"
  show_cmd "docker compose -p $STORY_PROJECT -f demo/compose.yaml up -d --wait iems"
  sdc up -d --wait --wait-timeout "$UP_TIMEOUT" --pull never iems >/dev/null 2>&1 ||
    die "$E_UP" "iems did not become healthy within ${UP_TIMEOUT}s"
  story_ps
  [ -z "$(sdc ps --status running -q dcg dcgaimodel 2>/dev/null || true)" ] || { err "dcg is running"; return 1; }
  ok "IEMS runs on its own at $IEMS_URL; no DCG container exists"

  step "A student applies for a scholarship"
  story_student
  apply "valid" "$(apply_body 5000 "$APPLY_PURPOSE")"
  expect_status 200 "valid application" || return 1
  local id
  id=$(json_raw id "$IEMS_BODY")
  read_back "$id"
  show_row "$id"
  [ "$(json_raw purpose "$IEMS_BODY")" = '"Assistive equipment"' ] || { err "purpose was not stored"; return 1; }
  ok "the application is in the API and in the SQLite file, purpose included"
}

# ---------------------------------------------------------------------------------------------
# Chapter 2

story_ch2() {
  step "IEMS without DCG, with DEBUG for two Spring MVC loggers (to see each request)"
  story_iems_up -f "$STORY_DEBUG_FILE"
  story_student
  local bad=0 before after id

  step "Loud break: amountRequested sent as text"
  before=$(row_count)
  mark_logs
  apply "type changed" "$(apply_body '"five thousand"' "$APPLY_PURPOSE")"
  expect_status 400 "amountRequested \"five thousand\"" || bad=1
  iems_log 'Resolved \[.*HttpMessageNotReadableException' || bad=1
  after=$(row_count)
  say "  SQLite: $before applications before, $after after"
  ok "Java's type check refused it, but only with a generic 400: the client learns nothing about which field"

  step "Silent break: \"purpose\" renamed to \"reason\" by the client"
  before=$(row_count)
  mark_logs
  apply "field renamed" "$(apply_body 5000 '"reason":"Assistive equipment"')"
  expect_status 200 "purpose renamed to reason" || bad=1
  id=$(json_raw id "$IEMS_BODY")
  iems_log 'DispatcherServlet .*(POST "/api/scholarships"|Completed)' || bad=1
  read_back "$id"
  show_row "$id"
  after=$(row_count)
  if [ "$(json_raw purpose "$IEMS_BODY")" = null ] && [ "$after" -eq $(( before + 1 )) ]; then
    printf '%sDATA LOST%s  HTTP 200, a new row (%s -> %s) and its purpose is NULL. Nothing in IEMS noticed.\n' \
      "$C_RED$C_BLD" "$C_OFF" "$before" "$after"
  else
    err "expected a saved row with purpose null; got purpose=$(json_raw purpose "$IEMS_BODY"), rows $before -> $after"
    bad=1
  fi
  return "$bad"
}

# ---------------------------------------------------------------------------------------------
# Chapter 3

# Runs in the Maven container, offline: the real pom.xml and contracts/ are copied to a tmpfs and
# only the copy gets the breaking candidate.
# shellcheck disable=SC2016  # expands in the container
STORY_GATE_SCRIPT='
set -u
mkdir -p /work && cp /src/pom.xml /work/ && cp -R /src/contracts /work/contracts && cd /work
cp "/src/$FIXTURE" contracts/iems.scholarship/candidate.json
run() { # run LABEL CMD...
  label=$1; shift
  printf "\n$ %s\n" "$*"
  s=$(date +%s%N); "$@" >/tmp/mvn.log 2>&1; rc=$?; e=$(date +%s%N)
  grep -E "DCG evidence report|BUILD (SUCCESS|FAILURE)" /tmp/mvn.log | sed "s/^/  /"
  grep -o "DCG compatibility failed: .*\]" /tmp/mvn.log | sed "s/ -> \[Help 1\]\$//; s/^/  [ERROR] /"
  echo "@@gate $label exit=$rc ms=$(( (e - s) / 1000000 ))"
}
run plain mvn -B -ntp -o validate
run dcg mvn -B -ntp -o validate -Pdcg-demo
'

contracts_digest() {
  (cd "$ROOT" && find contracts -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done) | cksum
}

story_gate() {
  story_m2_ready || die "$E_NOTUP" "the Maven volume $STORY_M2_VOLUME is not prepared: run ./demo.sh prepare first"
  local before after out plain dcg
  before=$(contracts_digest)
  info "candidate: $STORY_FIXTURE_REL as contracts/iems.scholarship/candidate.json (amount: number -> string)"
  info "it is copied into the container's tmpfs only; contracts/ on this machine stays as it is"
  info "image $MAVEN_IMAGE, --network none, ~/.m2 = volume $STORY_M2_VOLUME (read-only), no Java on the host"
  out=$(docker run --rm --network none -v "$ROOT:/src:ro" -v "$STORY_M2_VOLUME:/root/.m2:ro" \
    --tmpfs /work:rw,exec -e FIXTURE="$STORY_FIXTURE_REL" --entrypoint sh "$MAVEN_IMAGE" -c "$STORY_GATE_SCRIPT" 2>&1) || true
  printf '%s\n' "$out" | grep -v '^@@gate'
  plain=$(printf '%s\n' "$out" | sed -n 's/^@@gate plain exit=\([0-9]*\) ms=\([0-9]*\)$/\1 \2/p')
  dcg=$(printf '%s\n' "$out" | sed -n 's/^@@gate dcg exit=\([0-9]*\) ms=\([0-9]*\)$/\1 \2/p')
  after=$(contracts_digest)
  say ""
  local bad=0
  if [ "${plain%% *}" = 0 ]; then ok "mvn -o validate: BUILD SUCCESS in ${plain#* } ms; without the DCG profile the breaking change goes through"
  else err "mvn -o validate exited ${plain%% *}, expected 0"; bad=1; fi
  if [ "${dcg%% *}" = 1 ] && printf '%s' "$out" | grep -q 'DCG compatibility failed: \[Field type changed: amount (number -> string)\]'; then
    ok "mvn -o validate -Pdcg-demo: BUILD FAILURE in ${dcg#* } ms, naming the change: amount (number -> string)"
  else err "mvn -o validate -Pdcg-demo exited ${dcg%% *}, expected 1 with the amount type change"; bad=1; fi
  if [ "$before" = "$after" ]; then ok "contracts/ on this machine is unchanged"
  else err "contracts/ changed during the gate"; bad=1; fi
  return "$bad"
}

story_ch3() {
  local bad=0 cid_before cid_after before after id

  step "Build time: DCG's Maven plugin (profile dcg-demo) checks the event contracts"
  story_gate || bad=1

  step "DCG and the AI model join the running IEMS, on the same volumes"
  story_ensure_iems
  cid_before=$(sdc ps -q iems)
  before=$(row_count)
  show_cmd "docker compose -p $STORY_PROJECT -f demo/compose.yaml up -d --wait dcg dcgaimodel"
  sdc up -d --wait --wait-timeout "$UP_TIMEOUT" --pull never dcg dcgaimodel >/dev/null 2>&1 ||
    die "$E_UP" "dcg / dcgaimodel did not become healthy within ${UP_TIMEOUT}s"
  story_ps
  cid_after=$(sdc ps -q iems)
  after=$(row_count)
  if [ "$cid_before" = "$cid_after" ]; then ok "the iems container was not touched"
  else err "the iems container was recreated"; bad=1; fi
  if [ "$before" = "$after" ]; then ok "the data is still there: $after applications in SQLite"
  else err "row count changed $before -> $after"; bad=1; fi

  step "Run time: IEMS restarts with the DCG starter's guard on (contract iems.scholarship.applied v2)"
  info "runtime-contracts/ is mounted read-only; v2: purpose optional, but a non-empty string when present"
  story_iems_up -f "$STORY_GUARD_FILE"
  story_student
  info "IEMS image: $(story_image_note)"

  step "The valid application still goes through"
  apply "valid" "$(apply_body 5000 "$APPLY_PURPOSE")"
  expect_status 200 "valid application with the guard on" || bad=1

  step "The silent rename again: \"purpose\" sent as \"reason\""
  before=$(row_count)
  mark_logs
  apply "field renamed" "$(apply_body 5000 '"reason":"Assistive equipment"')"
  expect_status 422 "purpose renamed to reason" || bad=1
  if [ "$(json_raw field "$IEMS_BODY")" = '"$.purpose"' ]; then ok "the response names the field ($.purpose) and the reason"
  else err "the 422 does not name \$.purpose"; bad=1; fi
  iems_log 'WARN .*DCG runtime guard rejected' || bad=1
  after=$(row_count)
  say "  SQLite: $before applications before, $after after"
  if [ "$before" = "$after" ]; then ok "no new row: the application was rolled back"
  else err "a row was saved ($before -> $after)"; bad=1; fi
  id=$(sqlite_value 'SELECT max(id) FROM scholarship_applications;')
  say "  The newest row is still the valid application from before:"
  show_row "$id"
  return "$bad"
}

# ---------------------------------------------------------------------------------------------
# story

# number|function|title|what this shows|result when it behaves as expected
CHAPTERS='1|story_ch1|IEMS on its own|IEMS without DCG: a student applies, and the row shows in the API and in the SQLite file.|PASS
2|story_ch2|IEMS breaks without DCG|A type change fails loudly (400), a renamed field is lost silently (200, purpose NULL in SQLite).|BREAKS SHOWN
3|story_ch3|IEMS protected by DCG|The Maven plugin fails the build on the type change; with the starter, the rename gets a 422 and no row.|PROTECTED'

cmd_story() {
  local pause=1 only='' a
  for a in "$@"; do
    case $a in
      --no-pause) pause=0 ;;
      1|2|3) [ -z "$only" ] || die "$E_USAGE" "give at most one chapter number"; only=$a ;;
      *) die "$E_USAGE" "usage: ./demo.sh story [1|2|3] [--no-pause]" ;;
    esac
  done
  if [ ! -t 0 ] || [ ! -t 1 ]; then pause=0; fi
  command -v curl >/dev/null 2>&1 || die "$E_PREFLIGHT" "curl is required for story"
  story_select_image
  story_require_prepared
  # shellcheck disable=SC2034  # read by step() in demo.sh: chapter steps are sub-headings
  IN_RUN=1

  local t_all=$SECONDS n fn title what expect rc t0 dt res rows='' bad=0 shown=0
  while IFS='|' read -r n fn title what expect <&3; do
    [ -z "$only" ] || [ "$only" = "$n" ] || continue
    if [ "$pause" -eq 1 ] && [ "$shown" -gt 0 ]; then
      printf '\n%sPress Enter for chapter %s/3: %s%s ' "$C_BLD" "$n" "$title" "$C_OFF"
      read -r _ || true
    fi
    shown=$(( shown + 1 ))
    printf '\n%s%s=== Chapter %s/3: %s ===%s\n' "$C_BLD" "$C_BLU" "$n" "$title" "$C_OFF"
    say "What this shows: $what"
    t0=$SECONDS
    set +e
    ( set -e; "$fn" )
    rc=$?
    set -e
    dt=$(( SECONDS - t0 ))
    if [ "$rc" -eq 0 ]; then res=$expect; else res=FAIL; bad=1; fi
    if [ "$res" = FAIL ]; then
      printf '\n%sChapter %s: FAIL%s (expected %s; %ss)\n' "$C_RED$C_BLD" "$n" "$C_OFF" "$expect" "$dt"
    else
      printf '\n%sChapter %s: %s%s (%ss)\n' "$C_GRN$C_BLD" "$n" "$res" "$C_OFF" "$dt"
    fi
    rows="$rows$n|$title|$expect|$res|${dt}s
"
  done 3<<CHAPTERS_EOF
$CHAPTERS
CHAPTERS_EOF

  section "Story summary"
  say "  IEMS image: $(story_image_note)"
  printf '  %-2s %-26s %-14s %-14s %s\n' '#' CHAPTER EXPECTED RESULT TIME
  printf '%s' "$rows" | while IFS='|' read -r n title expect res dt; do
    [ -n "$n" ] || continue
    printf '  %-2s %-26s %-14s %-14s %s\n' "$n" "$title" "$expect" "$res" "$dt"
  done
  say "  total $(elapsed "$t_all")"
  if [ "$bad" -ne 0 ]; then
    err "a chapter did not behave as expected (see above)"
    exit "$E_CHECK"
  fi
  ok "every chapter behaved as expected"
  say "  The story's stack keeps running (project $STORY_PROJECT). Stop it: ./demo.sh down   Delete it: ./demo.sh reset"
}
