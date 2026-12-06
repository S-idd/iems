#!/usr/bin/env bash
# demo.sh: the one entry point for the IEMS + DCG + AI model demo (demo/compose.yaml).
# Runs on macOS (bash 3.2) and Linux / WSL2. Run ./demo.sh help for the commands.
#
# Secrets live in demo/.env (created by demo/init-env.sh, mode 600, git-ignored). Only
# `./demo.sh creds` prints them. This script never runs `docker compose config`, which would.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
DEMO_DIR="$ROOT/demo"
COMPOSE_FILE="$DEMO_DIR/compose.yaml"
ENV_FILE="$DEMO_DIR/.env"
FIXTURES="$ROOT/scripts/dcg/fixtures"

IEMS_HOST_PORT=${IEMS_HOST_PORT:-8080}
DCG_HOST_PORT=${DCG_HOST_PORT:-8090}
IEMS_URL="http://127.0.0.1:$IEMS_HOST_PORT"
DCG_URL="http://127.0.0.1:$DCG_HOST_PORT"
UP_TIMEOUT=${DEMO_UP_TIMEOUT:-180}
CHECK_TIMEOUT=${DEMO_CHECK_TIMEOUT:-60}
LOG_WAIT=${DEMO_LOG_WAIT:-30}
CONTRACT_ID=iems.enrollment

# Exit codes
E_FAIL=1       # unexpected error
E_USAGE=2      # bad command line, or reset without confirmation
E_PREFLIGHT=3  # docker / compose / ports / memory not ready
E_PULL=4       # an image could not be pulled
E_UP=5         # services did not become healthy in time
E_CHECK=6      # the live DCG demo did not behave as expected
E_NOTUP=7      # the stack is not running (or not healthy)

# ---------------------------------------------------------------------------------------------
# Output
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_BLU=$'\033[34m'
  C_BLD=$'\033[1m'; C_OFF=$'\033[0m'
else
  C_RED=''; C_GRN=''; C_YEL=''; C_BLU=''; C_BLD=''; C_OFF=''
fi

say()     { printf '%s\n' "$*"; }
section() { printf '\n%s== %s ==%s\n' "$C_BLD" "$*" "$C_OFF"; }
info()    { printf '%s-->%s %s\n' "$C_BLU" "$C_OFF" "$*"; }
ok()      { printf '%sOK%s  %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn()    { printf '%sWARN%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }
err()     { printf '%sERROR%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; }
die()     { local code=$1; shift; err "$*"; exit "$code"; }

usage() {
  cat <<EOF
${C_BLD}./demo.sh${C_OFF}: IEMS + DCG contract-service + dcgaimodel on Docker (macOS arm64, Linux/WSL2 amd64)

Usage: ./demo.sh <command> [options]

  help               Show this screen (default).
  up                 Preflight checks, create demo/.env, pull images, start and wait until healthy.
  status             Containers with their health, plus the last shadow-inference line from DCG.
  logs [service]     Follow logs (all services, or one of: iems dcg dcgaimodel demo-init).
  check              Live DCG demo: compatible change PASS, breaking change FAIL, AI model vs DCG.
  check --model-off  Stop dcgaimodel, run the compatible check, show DCG failing open, restart it.
  creds              Print the demo usernames and passwords (the only command that shows secrets).
  down               Stop and remove the containers; keep the data volumes.
  reset [--yes]      Remove containers AND volumes (asks y/N unless --yes). demo/.env is kept.

URLs: IEMS $IEMS_URL   DCG $DCG_URL   (dcgaimodel has no host port)
Images (override with env vars): IEMS_IMAGE, DCG_IMAGE, DCGAIMODEL_IMAGE
Other env: IEMS_HOST_PORT, DCG_HOST_PORT, DEMO_UP_TIMEOUT (s, default 180), NO_COLOR
Exit codes: 0 ok, 1 error, 2 usage, 3 preflight, 4 pull, 5 not healthy in time, 6 check, 7 not running
EOF
}

# ---------------------------------------------------------------------------------------------
# Compose and demo/.env helpers

dc() {
  if [ -f "$ENV_FILE" ]; then
    docker compose -f "$COMPOSE_FILE" "$@"
  else
    # compose.yaml requires these variables to parse at all. Without demo/.env nothing of ours can
    # be running with real values, so placeholders are enough for ps / logs / down.
    IEMS_JWT_SECRET=unset IEMS_DEMO_ADMIN_PASSWORD=unset DCG_APP_USERNAME=unset \
      DCG_APP_PASSWORD=unset docker compose -f "$COMPOSE_FILE" "$@"
  fi
}

# Value of KEY in demo/.env, without sourcing the file or exporting anything.
env_value() {
  [ -f "$ENV_FILE" ] || return 0
  sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1
}

image_var() {
  case $1 in
    iems) echo IEMS_IMAGE ;;
    dcg) echo DCG_IMAGE ;;
    dcgaimodel) echo DCGAIMODEL_IMAGE ;;
  esac
}

default_image() {
  case $1 in
    iems) echo ghcr.io/s-idd/iems:main ;;
    dcg) echo ghcr.io/s-idd/dcg-contract-service:main ;;
    dcgaimodel) echo ghcr.io/s-idd/dcgaimodel:main ;;
  esac
}

# Same precedence as compose: shell environment, then demo/.env, then the default.
image_for() {
  local var value
  var=$(image_var "$1")
  value=$(eval "printf '%s' \"\${$var:-}\"")
  [ -n "$value" ] || value=$(env_value "$var")
  [ -n "$value" ] || value=$(default_image "$1")
  printf '%s\n' "$value"
}

# "running" services of this project, one per line.
running_services() {
  dc ps --status running --format '{{.Service}}' 2>/dev/null || true
}

# Health of one service ("healthy", "starting", "unhealthy", or "" if not running).
service_health() {
  dc ps --status running --format '{{.Service}} {{.Health}}' 2>/dev/null |
    awk -v s="$1" '$1 == s { print $2 }' || true
}

# Service / state / health / status / ports for every container of the project.
ps_table() {
  printf '  %-12s %-9s %-10s %-28s %s\n' SERVICE STATE HEALTH STATUS PORTS
  dc ps -a --format '{{.Service}}\t{{.State}}\t{{.Health}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null |
    awk -F '\t' '{ printf "  %-12s %-9s %-10s %-28s %s\n", $1, $2, ($3 == "" ? "-" : $3), $4, $5 }' || true
}

elapsed() { printf '%ss' "$(( SECONDS - $1 ))"; }

# ---------------------------------------------------------------------------------------------
# Preflight

port_holder() {
  local port=$1 out=''
  if [ "$(uname -s)" = Darwin ]; then
    out=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null || true)
  elif command -v ss >/dev/null 2>&1; then
    out=$(ss -Hltnp "sport = :$port" 2>/dev/null || true)
  elif command -v lsof >/dev/null 2>&1; then
    out=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null || true)
  fi
  if [ -z "$out" ] && (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
    out="something accepts connections on 127.0.0.1:$port (owner not visible; try: sudo lsof -nP -iTCP:$port -sTCP:LISTEN)"
  fi
  printf '%s' "$out"
}

check_port() {
  local port=$1 service=$2 holder containers
  if running_services | grep -qx "$service"; then
    ok "port $port is used by this demo's $service (already running)"
    return 0
  fi
  holder=$(port_holder "$port")
  if [ -z "$holder" ]; then
    ok "port $port is free"
    return 0
  fi
  err "port $port (for $service) is already in use:"
  printf '%s\n' "$holder" | sed 's/^/      /' >&2
  containers=$(docker ps --filter "publish=$port" --format '{{.Names}}' 2>/dev/null || true)
  [ -z "$containers" ] || err "held by container(s): $(printf '%s' "$containers" | tr '\n' ' ')(docker stop <name>)"
  return 1
}

preflight() {
  section "Preflight"
  command -v docker >/dev/null 2>&1 ||
    die "$E_PREFLIGHT" "docker not found. Install Docker Desktop (macOS/Windows+WSL2) or Docker Engine (Linux)."
  docker info >/dev/null 2>&1 ||
    die "$E_PREFLIGHT" "Docker daemon not reachable. Start Docker Desktop (WSL2: enable WSL integration for this distro) or 'sudo systemctl start docker', then retry."
  ok "docker daemon is running ($(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '?'))"

  local cv major
  cv=$(docker compose version --short 2>/dev/null || true)
  [ -n "$cv" ] ||
    die "$E_PREFLIGHT" "'docker compose' (Compose v2) is missing. Update Docker Desktop, or install the docker-compose-plugin package."
  cv=${cv#v}; major=${cv%%.*}
  case $major in ''|*[!0-9]*) die "$E_PREFLIGHT" "cannot read the Compose version ('$cv')." ;; esac
  [ "$major" -ge 2 ] ||
    die "$E_PREFLIGHT" "Compose $cv is too old; Compose v2 or newer is needed ('docker compose', not 'docker-compose')."
  ok "docker compose $cv"

  local arch
  arch=$(docker info --format '{{.Architecture}}' 2>/dev/null || echo '?')
  ok "host arch: $(uname -s) $(uname -m), Docker engine arch: $arch"

  # Docker Desktop reports a little less than its setting, so 3 GB / 4 GB settings show as about
  # 2.9 / 3.8 GiB here. Measured idle use is about 0.9 GiB (iems 510 MiB, dcg 350 MiB, model < 30 MiB).
  local bytes mib
  bytes=$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)
  case $bytes in ''|*[!0-9]*) bytes=0 ;; esac
  mib=$(( bytes / 1024 / 1024 ))
  if [ "$mib" -eq 0 ]; then
    warn "could not read Docker's memory limit; continuing"
  elif [ "$mib" -lt 2900 ]; then
    die "$E_PREFLIGHT" "Docker has ${mib} MiB of memory; at least 3 GB is needed. Raise it in Docker Desktop > Settings > Resources (WSL2: memory= in %UserProfile%\\.wslconfig)."
  elif [ "$mib" -lt 3800 ]; then
    warn "Docker has ${mib} MiB of memory; 4 GB or more is recommended."
  else
    ok "Docker memory: ${mib} MiB"
  fi

  local bad=0
  check_port "$IEMS_HOST_PORT" iems || bad=1
  check_port "$DCG_HOST_PORT" dcg || bad=1
  [ "$bad" -eq 0 ] ||
    die "$E_PREFLIGHT" "free the port(s) above, or move the demo: IEMS_HOST_PORT=18080 DCG_HOST_PORT=18090 ./demo.sh up"

  command -v curl >/dev/null 2>&1 || warn "curl not found: 'up' works, but 'check' needs curl."
}

# ---------------------------------------------------------------------------------------------
# up / pull

# In a terminal compose draws progress bars. Elsewhere (CI, pipes) it prints every byte-count
# update of every layer, so keep only the per-layer and per-image milestones there.
pull_with_progress() {
  if [ -t 1 ]; then
    dc pull
  else
    dc pull 2>&1 | { grep -vE ' (Downloading|Extracting|Waiting|Verifying Checksum|Download complete) ' || true; }
  fi
}

pull_images() {
  section "Pulling images (not counted in the ${UP_TIMEOUT}s start timeout)"
  local svc
  for svc in iems dcg dcgaimodel; do
    info "$svc: $(image_for "$svc")"
  done
  local t0=$SECONDS
  if pull_with_progress; then
    ok "images pulled in $(elapsed "$t0")"
    return 0
  fi

  warn "pull failed; trying each image on its own to find which one"
  local failed=0 img var
  for svc in iems dcg dcgaimodel; do
    img=$(image_for "$svc"); var=$(image_var "$svc")
    if docker pull "$img" >/dev/null 2>&1; then
      ok "$svc: $img"
    elif [ "$img" != "$(default_image "$svc")" ] && docker image inspect "$img" >/dev/null 2>&1; then
      warn "$svc: $var=$img is not in a registry; using the local image"
    else
      err "$svc: could not pull $img"
      err "    check your network / registry login, or point $var at another image, e.g."
      err "    $var=<image> ./demo.sh up"
      failed=1
    fi
  done
  [ "$failed" -eq 0 ] || exit "$E_PULL"
  ok "images ready in $(elapsed "$t0")"
}

cmd_up() {
  [ $# -eq 0 ] || die "$E_USAGE" "up takes no arguments"
  local t_all=$SECONDS
  preflight

  section "Environment"
  "$DEMO_DIR/init-env.sh"

  pull_images

  section "Starting (wait up to ${UP_TIMEOUT}s for healthy)"
  local t0=$SECONDS
  if ! dc up -d --wait --wait-timeout "$UP_TIMEOUT" --pull never; then
    err "services did not become healthy within ${UP_TIMEOUT}s:"
    ps_table >&2 || true
    err "see why with: ./demo.sh logs <service>   (raise the timeout with DEMO_UP_TIMEOUT=300)"
    exit "$E_UP"
  fi
  ok "all services healthy in $(elapsed "$t0") (total $(elapsed "$t_all"))"

  section "Ready"
  say "  IEMS  $IEMS_URL        (health: $IEMS_URL/actuator/health)"
  say "  DCG   $DCG_URL        (health: $DCG_URL/actuator/health)"
  say "  Credentials: $ENV_FILE   (show them with ./demo.sh creds)"
  say ""
  say "  Next: ./demo.sh check    ./demo.sh status    ./demo.sh down"
}

# ---------------------------------------------------------------------------------------------
# status / logs

# Short form of a shadow-inference log line.
field() { printf '%s\n' "$2" | sed -n "s/.*[ :]$1=\([^ ]*\).*/\1/p" | head -n 1; }

shadow_summary() {
  local line=$1 ts event
  ts=$(printf '%s' "$line" | awk '{ print $1 }')
  event=$(field event "$line")
  printf '  %s %s\n' "$ts" "$event"
  printf '  run_id=%s %s %s->%s authoritative_status=%s agreement=%s' \
    "$(field run_id "$line")" "$(field contract_id "$line")" "$(field base_version "$line")" \
    "$(field candidate_version "$line")" "$(field authoritative_status "$line")" "$(field agreement "$line")"
  if [ "$event" = shadow_inference_call_failed ]; then
    printf ' failure_stage=%s' "$(field failure_stage "$line")"
  else
    printf ' seeds=%s' "$(seed_labels "$line" | awk '{ printf "%s%s:%s", (NR>1?",":""), $1, $2 }')"
  fi
  printf '\n'
}

dcg_logs() { dc logs --no-color --no-log-prefix dcg 2>/dev/null || true; }

cmd_status() {
  [ $# -eq 0 ] || die "$E_USAGE" "status takes no arguments"
  section "Services (project iems-demo)"
  ps_table

  section "Last shadow-inference line from dcg"
  local line
  line=$(dcg_logs | grep 'event=shadow_inference_' | tail -n 1 || true)
  if [ -n "$line" ]; then shadow_summary "$line"; else say "  (none yet: run ./demo.sh check)"; fi

  local svc h bad=0
  for svc in iems dcg dcgaimodel; do
    h=$(service_health "$svc")
    [ "$h" = healthy ] || bad=1
  done
  if [ "$bad" -ne 0 ]; then
    say ""
    warn "not every service is running and healthy (./demo.sh up, or ./demo.sh logs <service>)"
    exit "$E_NOTUP"
  fi
}

cmd_logs() {
  [ $# -le 1 ] || die "$E_USAGE" "usage: ./demo.sh logs [service]"
  if [ $# -eq 1 ]; then
    case $1 in
      iems|dcg|dcgaimodel|demo-init) ;;
      *) die "$E_USAGE" "unknown service '$1' (iems, dcg, dcgaimodel, demo-init)" ;;
    esac
  fi
  dc logs -f --tail "${DEMO_LOG_TAIL:-200}" "$@"
}

# ---------------------------------------------------------------------------------------------
# DCG API

DCG_USER=''
DCG_PASS=''
HTTP_STATUS=''
HTTP_BODY=''

load_dcg_creds() {
  [ -f "$ENV_FILE" ] || die "$E_NOTUP" "demo/.env not found: run ./demo.sh up first"
  DCG_USER=$(env_value DCG_APP_USERNAME)
  DCG_PASS=$(env_value DCG_APP_PASSWORD)
  if [ -z "$DCG_USER" ] || [ -z "$DCG_PASS" ]; then
    die "$E_FAIL" "DCG_APP_USERNAME / DCG_APP_PASSWORD missing in demo/.env"
  fi
}

# api METHOD PATH [JSON-BODY]: sets HTTP_STATUS and HTTP_BODY. The credentials go to curl through
# a config file descriptor, so they never appear in the process list.
api() {
  local out
  if [ $# -ge 3 ]; then
    out=$(curl -sS --max-time 20 -K <(printf 'user = "%s:%s"\n' "$DCG_USER" "$DCG_PASS") \
      -X "$1" -H 'Content-Type: application/json' --data-binary "$3" \
      -w '\n%{http_code}' "$DCG_URL$2") || die "$E_CHECK" "cannot reach DCG at $DCG_URL ($1 $2)"
  else
    out=$(curl -sS --max-time 20 -K <(printf 'user = "%s:%s"\n' "$DCG_USER" "$DCG_PASS") \
      -X "$1" -w '\n%{http_code}' "$DCG_URL$2") || die "$E_CHECK" "cannot reach DCG at $DCG_URL ($1 $2)"
  fi
  HTTP_STATUS=${out##*$'\n'}
  HTTP_BODY=${out%$'\n'*}
}

# Top-level string field of a flat JSON object.
json_str() { printf '%s' "$2" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" | head -n 1; }

# Items of a JSON array of strings field, one per line.
json_str_array() {
  printf '%s' "$2" | sed -n "s/.*\"$1\":\[\([^]]*\)\].*/\1/p" | head -n 1 |
    grep -o '"[^"]*"' | tr -d '"' || true
}

list_versions() {
  api GET "/contracts/$CONTRACT_ID/versions"
  [ "$HTTP_STATUS" = 200 ] || die "$E_CHECK" "GET /contracts/$CONTRACT_ID/versions returned HTTP $HTTP_STATUS"
  printf '%s' "$HTTP_BODY" | grep -o '"v[0-9]*"' | tr -d '"' || true
}

latest_version() {
  printf '%s\n' "$1" | sed -n 's/^v\([0-9][0-9]*\)$/\1/p' | sort -n | tail -n 1
}

register_version() { # version fixture-file
  api POST "/contracts/$CONTRACT_ID/versions" "$(printf '{"version":"%s","schema":%s}' "$1" "$(cat "$2")")"
}

# start_check BASE CANDIDATE TRIGGER: sets RUN_ID.
RUN_ID=''
start_check() {
  api POST /checks "$(printf '{"contractId":"%s","baseVersion":"%s","candidateVersion":"%s","mode":"BACKWARD","commitSha":"demo-sh","triggeredBy":"%s"}' \
    "$CONTRACT_ID" "$1" "$2" "$3")"
  [ "$HTTP_STATUS" = 202 ] || [ "$HTTP_STATUS" = 200 ] || [ "$HTTP_STATUS" = 201 ] ||
    die "$E_CHECK" "POST /checks returned HTTP $HTTP_STATUS: $(json_str message "$HTTP_BODY")"
  RUN_ID=$(json_str runId "$HTTP_BODY")
  [ -n "$RUN_ID" ] || die "$E_CHECK" "POST /checks returned no runId"
}

# wait_check: polls GET /checks/$RUN_ID until it leaves QUEUED/RUNNING; sets CHECK_STATUS.
CHECK_STATUS=''
wait_check() {
  local t0=$SECONDS
  while :; do
    api GET "/checks/$RUN_ID"
    [ "$HTTP_STATUS" = 200 ] || die "$E_CHECK" "GET /checks/$RUN_ID returned HTTP $HTTP_STATUS"
    CHECK_STATUS=$(json_str status "$HTTP_BODY")
    case $CHECK_STATUS in
      QUEUED|RUNNING|PENDING|'') ;;
      *) return 0 ;;
    esac
    [ $(( SECONDS - t0 )) -lt "$CHECK_TIMEOUT" ] ||
      die "$E_CHECK" "check $RUN_ID still $CHECK_STATUS after ${CHECK_TIMEOUT}s"
    sleep 1
  done
}

# wait_log RUN_ID EVENT-REGEX: prints the dcg log line, or nothing after $LOG_WAIT seconds.
wait_log() {
  local t0=$SECONDS line
  while :; do
    line=$(dcg_logs | grep "run_id=$1 " | grep -E "event=($2) " | tail -n 1 || true)
    if [ -n "$line" ]; then printf '%s\n' "$line"; return 0; fi
    [ $(( SECONDS - t0 )) -lt "$LOG_WAIT" ] || return 0
    sleep 1
  done
}

# seed_labels LINE: "seed label p(safe) p(warning) p(breaking)" per seed.
seed_labels() {
  printf '%s' "$1" |
    grep -o '{"seed":"[0-9]*","label":"[A-Z]*","probabilities":{"safe":[^,]*,"warning":[^,]*,"breaking":[^}]*}' |
    sed 's/{"seed":"\([0-9]*\)","label":"\([A-Z]*\)","probabilities":{"safe":\([^,]*\),"warning":\([^,]*\),"breaking":\(.*\)/\1 \2 \3 \4 \5/' ||
    true
}

# ---------------------------------------------------------------------------------------------
# check

require_running() {
  local h
  h=$(service_health dcg)
  [ "$h" = healthy ] || die "$E_NOTUP" "DCG is not running and healthy (state: ${h:-not running}). Start the demo: ./demo.sh up"
  command -v curl >/dev/null 2>&1 || die "$E_PREFLIGHT" "curl is required for check"
}

# Step 1: register v2 if needed, check v1 -> v2, require PASS. Sets RUN_ID.
compatible_check() {
  local trigger=$1 versions
  versions=$(list_versions)
  if printf '%s\n' "$versions" | grep -qx v2; then
    ok "$CONTRACT_ID v2 is already registered (versions: $(printf '%s' "$versions" | tr '\n' ' '))"
  else
    info "registering $CONTRACT_ID v2 from scripts/dcg/fixtures/compatible.json (adds optional field sourceSystem)"
    register_version v2 "$FIXTURES/compatible.json"
    [ "$HTTP_STATUS" = 201 ] ||
      die "$E_CHECK" "registering v2 returned HTTP $HTTP_STATUS: $(json_str message "$HTTP_BODY")"
    ok "registered v2 (HTTP 201)"
  fi

  info "POST /checks $CONTRACT_ID v1 -> v2 (BACKWARD)"
  start_check v1 v2 "$trigger"
  info "run $RUN_ID queued; polling GET /checks/$RUN_ID"
  wait_check
  local breaking
  breaking=$(json_str_array breakingChanges "$HTTP_BODY" | wc -l | tr -d ' ')
  if [ "$CHECK_STATUS" = PASS ]; then
    printf '%sPASS%s  %s v1 -> v2  run %s  (breaking changes: %s, execution: %s)\n' \
      "$C_GRN$C_BLD" "$C_OFF" "$CONTRACT_ID" "$RUN_ID" "$breaking" "$(json_str executionState "$HTTP_BODY")"
  else
    die "$E_CHECK" "expected PASS for v1 -> v2, got $CHECK_STATUS (run $RUN_ID)"
  fi
}

# Step 2: try the breaking schema as the next version and show DCG's FAIL.
breaking_check() {
  local versions latest next
  versions=$(list_versions)
  latest=$(latest_version "$versions")
  [ -n "$latest" ] || die "$E_CHECK" "no v<n> versions found for $CONTRACT_ID"
  next="v$(( latest + 1 ))"
  info "registering scripts/dcg/fixtures/breaking.json as $CONTRACT_ID $next (studentId integer -> string, drops sourceSystem)"
  register_version "$next" "$FIXTURES/breaking.json"
  case $HTTP_STATUS in
    422)
      printf '%sFAIL%s  DCG rejected registration of %s %s: HTTP 422 %s\n' \
        "$C_RED$C_BLD" "$C_OFF" "$CONTRACT_ID" "$next" "$(json_str code "$HTTP_BODY")"
      local msg msg_head
      msg=$(json_str message "$HTTP_BODY")
      msg_head=${msg%%Breaking changes:*}
      say "      ${msg_head% }"
      case $msg in
        *"Breaking changes:"*)
          say "      Breaking changes:"
          printf '%s\n' "${msg#*Breaking changes: }" | tr ';' '\n' | sed 's/^ *//; s/^/        - /'
          ;;
      esac
      say "      The contract is in strict BACKWARD mode, so DCG refuses to store a breaking version:"
      say "      this rejection IS the authoritative FAIL. Nothing was registered (safe to re-run)."
      ;;
    201)
      warn "DCG accepted $next (contract not in strict mode); checking v$latest -> $next instead"
      start_check "v$latest" "$next" "demo.sh breaking"
      wait_check
      if [ "$CHECK_STATUS" = FAIL ]; then
        printf '%sFAIL%s  %s v%s -> %s  run %s\n' "$C_RED$C_BLD" "$C_OFF" "$CONTRACT_ID" "$latest" "$next" "$RUN_ID"
        json_str_array breakingChanges "$HTTP_BODY" | sed 's/^/        - /'
      else
        die "$E_CHECK" "expected FAIL for the breaking change, got $CHECK_STATUS (run $RUN_ID)"
      fi
      ;;
    *)
      die "$E_CHECK" "registering the breaking version returned HTTP $HTTP_STATUS: $(json_str message "$HTTP_BODY")"
      ;;
  esac
}

# Step 3: the shadow prediction for RUN_ID vs DCG's decision.
shadow_table() {
  local run=$1 line
  info "waiting for event=shadow_inference_prediction run_id=$run in the dcg logs"
  line=$(wait_log "$run" 'shadow_inference_prediction|shadow_inference_call_failed')
  if [ -z "$line" ]; then
    die "$E_CHECK" "no shadow_inference line for run $run after ${LOG_WAIT}s (is SHADOW_INFERENCE_ENABLED off?)"
  fi
  case $line in
    *event=shadow_inference_call_failed*)
      err "the model did not answer for run $run:"
      shadow_summary "$line" >&2
      die "$E_CHECK" "dcgaimodel is not answering (./demo.sh status, ./demo.sh logs dcgaimodel)"
      ;;
  esac

  local auth_label auth_status agreement basis
  auth_label=$(field authoritative_label "$line")
  auth_status=$(field authoritative_status "$line")
  agreement=$(field agreement "$line")
  basis=$(field agreement_basis "$line")

  say ""
  printf '  %-26s %-10s %-11s %s\n' "SOURCE" "LABEL" "P(label)" "AGREES WITH DCG"
  printf '  %-26s %-10s %-11s %s\n' "DCG (authoritative)" "$auth_label" "-" "status $auth_status"
  local seed label ps pw pb p n=0 agree
  while read -r seed label ps pw pb; do
    [ -n "$seed" ] || continue
    case $label in
      SAFE) p=$ps ;;
      WARNING) p=$pw ;;
      *) p=$pb ;;
    esac
    agree=no
    [ "$label" = "$auth_label" ] && agree=yes
    printf '  %-26s %-10s %-11.6f %s\n' "seed $seed (advisory)" "$label" "$p" "$agree"
    n=$(( n + 1 ))
  done <<EOF
$(seed_labels "$line")
EOF
  say ""
  say "  agreement=$agreement (basis $basis, $n seeds). The model is advisory: DCG's $auth_status stands either way."
  [ "$n" -eq 3 ] || die "$E_CHECK" "expected 3 seed predictions, found $n"
}

restore_model() {
  info "starting dcgaimodel again"
  if dc up -d --wait --wait-timeout 90 dcgaimodel; then
    ok "dcgaimodel is healthy again"
  else
    err "dcgaimodel did not come back healthy: ./demo.sh logs dcgaimodel, then ./demo.sh up"
    return 1
  fi
}

# EXIT trap while the model is stopped: bring it back, keep the original exit code.
restore_model_on_exit() {
  local rc=$?
  restore_model || true
  exit "$rc"
}

cmd_check() {
  local model_off=0 a
  for a in "$@"; do
    case $a in
      --model-off) model_off=1 ;;
      *) die "$E_USAGE" "unknown option for check: $a (only --model-off)" ;;
    esac
  done
  require_running
  load_dcg_creds

  if [ "$model_off" -eq 1 ]; then
    section "Model off: stop dcgaimodel"
    dc stop dcgaimodel
    trap restore_model_on_exit EXIT

    section "1. Compatible change, model stopped"
    compatible_check "demo.sh --model-off"

    section "Fail-open"
    local line
    info "waiting for event=shadow_inference_call_failed run_id=$RUN_ID in the dcg logs"
    line=$(wait_log "$RUN_ID" 'shadow_inference_call_failed|shadow_inference_prediction')
    case $line in
      *event=shadow_inference_call_failed*)
        shadow_summary "$line"
        say "  error_message=$(field error_message "$line")"
        ok "DCG still decided PASS: the model call failed, and DCG logged it and moved on (fail-open)"
        ;;
      '') die "$E_CHECK" "no shadow_inference_call_failed line for run $RUN_ID after ${LOG_WAIT}s" ;;
      *) die "$E_CHECK" "the model answered although it was stopped (run $RUN_ID)" ;;
    esac

    section "Model back on"
    trap - EXIT
    restore_model || exit "$E_CHECK"
    return 0
  fi

  if [ "$(service_health dcgaimodel)" != healthy ]; then
    warn "dcgaimodel is not healthy; step 3 will show the fail-open line instead of predictions"
  fi

  section "1. Compatible change: $CONTRACT_ID v1 -> v2"
  compatible_check "demo.sh"
  local pass_run=$RUN_ID

  section "2. Breaking change"
  breaking_check

  section "3. AI model (advisory) vs DCG (authoritative) for run $pass_run"
  shadow_table "$pass_run"
}

# ---------------------------------------------------------------------------------------------
# creds / down / reset

cmd_creds() {
  [ $# -eq 0 ] || die "$E_USAGE" "creds takes no arguments"
  [ -f "$ENV_FILE" ] || die "$E_NOTUP" "demo/.env not found: run ./demo.sh up first"
  warn "secrets follow: do not paste them into tickets, chats or logs"
  say "IEMS  $IEMS_URL"
  say "  username: demo-admin"
  say "  password: $(env_value IEMS_DEMO_ADMIN_PASSWORD)"
  say "DCG   $DCG_URL   (HTTP basic auth)"
  say "  username: $(env_value DCG_APP_USERNAME)"
  say "  password: $(env_value DCG_APP_PASSWORD)"
  say "(from $ENV_FILE; delete it and run ./demo.sh reset --yes && ./demo.sh up to rotate)"
}

cmd_down() {
  [ $# -eq 0 ] || die "$E_USAGE" "down takes no arguments"
  dc down --remove-orphans
  ok "stopped; data volumes kept (./demo.sh up to start again, ./demo.sh reset to delete data)"
}

cmd_reset() {
  local yes=0 a
  for a in "$@"; do
    case $a in
      --yes|-y) yes=1 ;;
      *) die "$E_USAGE" "unknown option for reset: $a (only --yes)" ;;
    esac
  done
  if [ "$yes" -ne 1 ]; then
    [ -t 0 ] || die "$E_USAGE" "reset deletes the demo volumes; pass --yes when not running interactively"
    printf 'Delete the demo containers AND volumes (IEMS data, DCG checks and registered versions)? [y/N] '
    local answer=''
    read -r answer || true
    case $answer in
      y|Y|yes|YES) ;;
      *) say "cancelled"; exit "$E_USAGE" ;;
    esac
  fi
  dc down -v --remove-orphans
  ok "removed containers, networks and volumes; demo/.env kept"
}

# ---------------------------------------------------------------------------------------------

main() {
  local cmd=${1:-help}
  [ $# -eq 0 ] || shift
  case $cmd in
    help|-h|--help) usage ;;
    up) cmd_up "$@" ;;
    status) cmd_status "$@" ;;
    logs) cmd_logs "$@" ;;
    check) cmd_check "$@" ;;
    creds) cmd_creds "$@" ;;
    down) cmd_down "$@" ;;
    reset) cmd_reset "$@" ;;
    *) usage >&2; say "" >&2; die "$E_USAGE" "unknown command: $cmd" ;;
  esac
}

main "$@"
