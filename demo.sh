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
IMAGES_FILE="$DEMO_DIR/images.env"
FIXTURES="$ROOT/scripts/dcg/fixtures"
CONTRACTS="$ROOT/contracts"
POSTMAN_DIR="$ROOT/postman"
COMPOSE_PROJECT=iems-demo

# The image variables as the shell gave them, before export_images exports resolved values.
# (read through eval in image_with_source)
# shellcheck disable=SC2034
{
  SHELL_IEMS_IMAGE=${IEMS_IMAGE:-}
  SHELL_DCG_IMAGE=${DCG_IMAGE:-}
  SHELL_DCGAIMODEL_IMAGE=${DCGAIMODEL_IMAGE:-}
  SHELL_DCG_CLI_IMAGE=${DCG_CLI_IMAGE:-}
  SHELL_NEWMAN_IMAGE=${NEWMAN_IMAGE:-}
}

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
E_STALE=8      # the iems-demo stack or volumes were made with other credentials than demo/.env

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
  pull               Download every image the demo uses, without starting anything.
  preflight          Check Docker, Compose, memory and the host ports; start nothing.
  up                 Preflight checks, create demo/.env, pull images, start and wait until healthy.
  versions           Each image in use, where it came from (env / .env / images.env / default)
                     and its source commit (org.opencontainers.image.revision).
  run [--no-pause]   Presenter walkthrough: 6 acts with PASS / EXPECTED FAIL and a summary table.
                     Starts the stack first if needed. Pauses for Enter between acts on a terminal.
  prepare            Fetch everything ./demo.sh story needs (the pinned images, a Maven volume with
                     DCG's starter and plugin built from .dcg-ref and every plugin of the story's
                     builds); after this the story runs offline.
  story [--no-pause] The compile story, live from this checkout in a Maven container (no host Java):
                     1 build + run WITHOUT DCG, 2 rename purpose -> reason (BUILD SUCCESS), 3 the real
                     failure at run time, 4 build + run WITH DCG (-Pdcg), 5 the same rename fails the
                     -Pdcg build. Pauses between steps on a terminal; ends with a summary table. The
                     developer's edits are always reverted. Stop its app: ./demo.sh down.
  challenge          "Let the panel break it": pick a DTO or a contracts/*/candidate.json, edit it in
                     \$EDITOR (default code --wait, else nano), and the -Pdcg build (as in story,
                     offline, tests skipped) says BUILD SUCCESS or BUILD FAILURE with DCG's reason.
                     Approved contracts are refused; every edit is undone. Needs ./demo.sh prepare.
                     At a prompt, q quits (an empty line asks again); Ctrl-D and Ctrl-C quit too.
  cheat              Manual demo step 7: rename StudentDto major -> fieldOfStudy AND its approved schema
                     on a throwaway branch: local -Pdcg build passes, the build against origin/main's
                     approved schemas fails (Field removed: major); PR #24 is the GitHub proof.
  ai [--strict]      Manual demo step 8: a review-mode DCG + the AI model (compose project iems-demo-ai,
                     DCG on 127.0.0.1:${DEMO_AI_PORT:-8091}); a PASS and a FAIL check with the AI's advice in
                     one table. --strict: strict mode refuses a breaking v3 (HTTP 422).
  tour [--no-pause]  The demo in order with a title card per chapter: status, story, challenge
                     (s skips it), cheat, run (4 acts: health, DCG CLI, service check + AI table,
                     strict mode). ai is not in the tour: run it on its own.
  status             Containers with their health, plus the last shadow-inference line from DCG.
  logs [service]     Follow logs (all services, or one of: iems dcg dcgaimodel demo-init).
  check [--contract <id>]
                     Live DCG demo: compatible change PASS, breaking change FAIL, AI model vs DCG.
                     <id> is a folder of contracts/ (default iems.enrollment).
  check --model-off  Stop dcgaimodel, run the compatible check, show DCG failing open, restart it.
  cli <args...>      Run the DCG CLI image; contracts/ is mounted read-only at /work/contracts,
                     e.g. ./demo.sh cli lint -p /work/contracts/iems.enrollment
  creds              Print the demo usernames and passwords (the only command that shows secrets).
  down               Stop and remove the containers (also the story's); keep the data volumes.
  reset [--yes]      Remove containers AND volumes, the story's too (asks y/N unless --yes). demo/.env
                     and the prepared Maven volume iems-story-m2 are kept.

URLs: IEMS $IEMS_URL   DCG $DCG_URL   (dcgaimodel has no host port)
Images are pinned by digest in demo/images.env (re-pin: scripts/dev/update-images.sh). Override
with env vars or demo/.env: IEMS_IMAGE, DCG_IMAGE, DCGAIMODEL_IMAGE, DCG_CLI_IMAGE, NEWMAN_IMAGE
Other env: IEMS_HOST_PORT, DCG_HOST_PORT, DEMO_UP_TIMEOUT (s, default 180), NO_COLOR
Story tool images (pinned): MAVEN_IMAGE, SQLITE_IMAGE (the story builds IEMS itself; no IEMS image)
Exit codes: 0 ok, 1 error, 2 usage, 3 preflight, 4 pull, 5 not healthy in time, 6 check, 7 not running,
            8 stale stack (made with another demo/.env: ./demo.sh reset --yes)
EOF
}

# ---------------------------------------------------------------------------------------------
# Compose and demo/.env helpers

dc() { dc_timeout 0 "$@"; }

# dc_timeout SECS ARGS...: docker compose for this demo, killed after SECS seconds (0 = no limit).
dc_timeout() {
  local secs=$1; shift
  if [ -f "$ENV_FILE" ]; then
    with_timeout "$secs" docker compose -f "$COMPOSE_FILE" "$@"
  else
    # compose.yaml requires these variables to parse at all. Without demo/.env nothing of ours can
    # be running with real values, so placeholders are enough for ps / logs / down.
    with_timeout "$secs" env IEMS_JWT_SECRET=unset IEMS_DEMO_ADMIN_PASSWORD=unset \
      DCG_APP_USERNAME=unset DCG_APP_PASSWORD=unset docker compose -f "$COMPOSE_FILE" "$@"
  fi
}

# with_timeout SECS CMD ARGS...: run an external command, stopped after SECS seconds with exit 124
# (0 = no limit). Uses timeout(1) or gtimeout (GNU coreutils; stock macOS has neither), else a
# background watchdog.
with_timeout() {
  local secs=$1; shift
  if [ "$secs" -eq 0 ]; then "$@"; return; fi
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@"; return; fi
  if command -v gtimeout >/dev/null 2>&1; then gtimeout "$secs" "$@"; return; fi
  local pid wd rc=0
  "$@" &
  pid=$!
  ( sleep "$secs"; kill -TERM "$pid" ) </dev/null >/dev/null 2>&1 &
  wd=$!
  wait "$pid" || rc=$?
  kill "$wd" 2>/dev/null || true
  [ "$rc" -ne 143 ] || rc=124
  return "$rc"
}

# Value of KEY in demo/.env, without sourcing the file or exporting anything.
env_value() {
  [ -f "$ENV_FILE" ] || return 0
  sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1
}

# ---------------------------------------------------------------------------------------------
# Stale-stack detection
#
# All clones share the compose project iems-demo, so `up` from a second clone (or after demo/.env
# was regenerated) reuses the volumes of the first. IEMS keeps the admin password it stored on its
# first start, so logins with the new demo/.env fail. To catch that, demo.sh exports
# DEMO_CREDS_SHA, a fingerprint of demo/.env's credentials (SHA-256, first 16 hex characters; the
# secrets are random, so it reveals nothing). compose puts it on the iems and dcg containers as a
# label, and demo-init writes it into a new iems_data volume (.demo-creds-sha).

CREDS_LABEL=io.github.s-idd.iems-demo.creds-sha
WORKDIR_LABEL=com.docker.compose.project.working_dir
CREDS_KEYS='IEMS_JWT_SECRET IEMS_DEMO_ADMIN_PASSWORD DCG_APP_USERNAME DCG_APP_PASSWORD'

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256
  else openssl dgst -sha256 -r
  fi | cut -c1-16
}

# Fingerprint of demo/.env's credentials ("" without demo/.env). The values go through a pipe
# from printf (a builtin), never through a command line.
creds_sha() {
  [ -f "$ENV_FILE" ] || return 0
  local k
  {
    printf 'iems-demo-creds-v1\n'
    for k in $CREDS_KEYS; do printf '%s=%s\n' "$k" "$(env_value "$k")"; done
  } | sha256_stdin
}

export_creds_sha() {
  DEMO_CREDS_SHA=$(creds_sha)
  export DEMO_CREDS_SHA
}

# The fingerprint stored in the iems_data volume: a value, "none" (IEMS data but no fingerprint:
# the volume predates this check), or "" (no volume, or a new empty one). Needs the IEMS image
# locally; prints "" without it.
volume_creds_sha() {
  local vol="${COMPOSE_PROJECT}_iems_data" img=$IEMS_IMAGE
  with_timeout "$DOCKER_LOOKUP_TIMEOUT" docker volume inspect "$vol" >/dev/null 2>&1 || return 0
  with_timeout "$DOCKER_LOOKUP_TIMEOUT" docker image inspect "$img" >/dev/null 2>&1 || return 0
  with_timeout 30 docker run --rm --network none --entrypoint sh -v "$vol:/d:ro" "$img" -c \
    'if [ -s /d/.demo-creds-sha ]; then head -n 1 /d/.demo-creds-sha; elif [ -e /d/iems.db ]; then echo none; fi' \
    2>/dev/null || true
}

same_dir() { # same_dir A B: true if both name the same existing directory
  [ "$1" = "$2" ] && return 0
  [ -d "$1" ] && [ -d "$2" ] || return 1
  [ "$(cd "$1" && pwd -P)" = "$(cd "$2" && pwd -P)" ]
}

# check_stack_identity die|warn: compare the project's containers and iems_data volume with this
# clone's demo/.env and directory. Prints no secret, only directories and what to do.
# die: exit E_STALE on a credentials mismatch. warn: only warn (status).
check_stack_identity() {
  local mode=$1 want rows dirs d svc sha stale='' vol
  want=$(creds_sha)
  rows=$(with_timeout "$DOCKER_LOOKUP_TIMEOUT" docker ps -a \
    --filter "label=com.docker.compose.project=$COMPOSE_PROJECT" \
    --format "{{.Label \"com.docker.compose.service\"}}|{{.Label \"$CREDS_LABEL\"}}|{{.Label \"$WORKDIR_LABEL\"}}" \
    2>/dev/null || true)

  dirs=$(printf '%s\n' "$rows" | cut -d'|' -f3 | sed '/^$/d' | sort -u)
  if [ -n "$dirs" ]; then
    while IFS= read -r d; do
      same_dir "$d" "$DEMO_DIR" ||
        warn "the $COMPOSE_PROJECT containers were started from $d, not from this clone ($DEMO_DIR)"
    done <<EOF_DIRS
$dirs
EOF_DIRS
  fi

  while IFS='|' read -r svc sha d; do
    case $svc in iems|dcg) ;; *) continue ;; esac
    case $sha in ''|unknown) continue ;; esac
    if [ "$sha" != "$want" ]; then stale="the $svc container"; break; fi
  done <<EOF_ROWS
$rows
EOF_ROWS

  if [ -z "$stale" ]; then
    vol=$(volume_creds_sha)
    case $vol in
      ''|unknown) ;;
      none)
        warn "the ${COMPOSE_PROJECT}_iems_data volume predates the credentials check, so demo.sh cannot tell whether it matches demo/.env. If IEMS logins fail (act 2), run: ./demo.sh reset --yes && ./demo.sh up" ;;
      *) [ "$vol" = "$want" ] || stale="the ${COMPOSE_PROJECT}_iems_data volume" ;;
    esac
  fi

  [ -n "$stale" ] || return 0
  local why="$stale was created with other credentials than this clone's demo/.env"
  [ -f "$ENV_FILE" ] || why="$stale was created with credentials, but this clone has no demo/.env"
  if [ "$mode" = die ]; then
    err "stale demo stack: $why (another clone's stack, or demo/.env was regenerated)."
    err "IEMS keeps the admin password from its first start, so logins with this demo/.env would fail."
    err "Fix: ./demo.sh reset --yes   (deletes the $COMPOSE_PROJECT containers and volumes), then ./demo.sh up"
    exit "$E_STALE"
  fi
  warn "stale demo stack: $why. Fix: ./demo.sh reset --yes && ./demo.sh up"
}

# Value of KEY in demo/images.env (the pinned digests), the same way.
pinned_value() {
  [ -f "$IMAGES_FILE" ] || return 0
  sed -n "s/^$1=//p" "$IMAGES_FILE" | tail -n 1
}

# The tag a pinned digest was resolved from, from its comment in demo/images.env.
pinned_tag() {
  [ -f "$IMAGES_FILE" ] || return 0
  sed -n "s/^# $1: tag=\([^ ]*\).*/\1/p" "$IMAGES_FILE" | tail -n 1
}

image_var() {
  case $1 in
    iems) echo IEMS_IMAGE ;;
    dcg) echo DCG_IMAGE ;;
    dcgaimodel) echo DCGAIMODEL_IMAGE ;;
    cli) echo DCG_CLI_IMAGE ;;
    newman) echo NEWMAN_IMAGE ;;
  esac
}

# cli and newman are not compose services: `run` and `cli` start them with docker run.
# These are the fallbacks only: demo/images.env normally pins every image to a digest.
# Newman is pinned to a release tag that is published for linux/amd64 and linux/arm64.
default_image() {
  case $1 in
    iems) echo ghcr.io/s-idd/iems:main ;;
    dcg) echo ghcr.io/s-idd/dcg-contract-service:main ;;
    dcgaimodel) echo ghcr.io/s-idd/dcgaimodel:main ;;
    cli) echo ghcr.io/s-idd/dcg-contract-cli:main ;;
    newman) echo postman/newman:6.1.3-alpine ;;
  esac
}

COMPOSE_IMAGES='iems dcg dcgaimodel'
TOOL_IMAGES='cli newman'

# Where an image comes from, first match wins: the shell environment ("env"), demo/.env
# (".env"), the pinned digest in demo/images.env ("images.env"), the built-in :main default
# ("default"). Prints "<source> <image>".
image_with_source() {
  local var value
  var=$(image_var "$1")
  value=$(eval "printf '%s' \"\$SHELL_$var\"")
  if [ -n "$value" ]; then printf 'env %s\n' "$value"; return 0; fi
  value=$(env_value "$var")
  if [ -n "$value" ]; then printf '.env %s\n' "$value"; return 0; fi
  value=$(pinned_value "$var")
  if [ -n "$value" ]; then printf 'images.env %s\n' "$value"; return 0; fi
  printf 'default %s\n' "$(default_image "$1")"
}

image_for() { image_with_source "$1" | cut -d' ' -f2-; }
image_source() { image_with_source "$1" | cut -d' ' -f1; }

# compose reads IEMS_IMAGE etc. from the shell, then demo/.env, then falls back to its :main
# defaults; it knows nothing about demo/images.env. Export the resolved images so compose uses
# exactly what image_for says (a shell or demo/.env value resolves to itself, so their
# precedence is unchanged).
export_images() {
  local svc var
  for svc in $COMPOSE_IMAGES; do
    var=$(image_var "$svc")
    eval "export $var=\"\$(image_for \"\$svc\")\""
  done
}

# "running" services of this project, one per line.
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

# Seconds any Docker lookup in the port check may take before preflight gives up on it.
DOCKER_LOOKUP_TIMEOUT=${DEMO_DOCKER_LOOKUP_TIMEOUT:-10}

# What listens on PORT (empty = the port is free). ss / lsof answer at once, and when they report
# no listener that is the answer: nothing else is tried. Only on a host with neither tool is the
# port probed with a connect, under a 3 s limit. That probe used to run after every empty ss/lsof
# answer, and on Docker Desktop + WSL2 a connect to a closed loopback port can get no reply at all,
# so it hung for the kernel's whole SYN retry (tcp_syn_retries=6, about 130 s) for each port.
port_holder() {
  local port=$1
  # shellcheck disable=SC2016  # in the probe, $1 expands in the inner bash
  if [ "$(uname -s)" = Darwin ] && command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null || true
  elif command -v ss >/dev/null 2>&1; then
    ss -Hltnp "sport = :$port" 2>/dev/null || true
  elif command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null || true
  elif with_timeout 3 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' sh "$port" 2>/dev/null; then
    printf 'something accepts connections on 127.0.0.1:%s (no ss or lsof here to name the owner)' "$port"
  fi
}

check_port() {
  local port=$1 service=$2 holder own rc=0 containers
  holder=$(port_holder "$port")
  if [ -z "$holder" ]; then
    ok "port $port is free"
    return 0
  fi
  # Something listens. It may be this demo's own container publishing this port (a second `up`);
  # ask Docker, briefly.
  own=$(dc_timeout "$DOCKER_LOOKUP_TIMEOUT" ps --status running --format '{{.Service}} {{.Ports}}' 2>/dev/null) || rc=$?
  if printf '%s\n' "$own" | awk -v s="$service" -v p=":$port->" '$1 == s && index($0, p) { f = 1 } END { exit !f }'; then
    ok "port $port is used by this demo's $service (already running)"
    return 0
  fi
  err "port $port (for $service) is already in use:"
  printf '%s\n' "$holder" | sed 's/^/      /' >&2
  [ "$rc" -ne 124 ] || warn "docker compose ps gave no answer within ${DOCKER_LOOKUP_TIMEOUT}s, so this may be the demo itself (./demo.sh status)"
  containers=$(with_timeout "$DOCKER_LOOKUP_TIMEOUT" docker ps --filter "publish=$port" --format '{{.Names}}' 2>/dev/null || true)
  [ -z "$containers" ] || err "held by container(s): $(printf '%s' "$containers" | tr '\n' ' ')(docker stop <name>)"
  return 1
}

preflight_docker() {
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
}

preflight() {
  section "Preflight"
  local t0=$SECONDS
  preflight_docker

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
  ok "preflight done in $(elapsed "$t0")"
}

cmd_preflight() {
  [ $# -eq 0 ] || die "$E_USAGE" "preflight takes no arguments"
  preflight
  say ""
  say "  Nothing was started. Next: ./demo.sh up"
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

# pull_one NAME [quiet]: docker pull one image; returns 1 (after explaining) if it is unusable.
pull_one() {
  local svc=$1 img var local_ok
  img=$(image_for "$svc"); var=$(image_var "$svc")
  if [ -t 1 ] && [ "${2:-}" != quiet ]; then
    docker pull "$img" && { ok "$svc: $img"; return 0; }
  elif docker pull -q "$img" >/dev/null 2>&1; then
    ok "$svc: $img"
    return 0
  fi
  case $(image_source "$svc") in env|.env) local_ok=1 ;; *) local_ok=0 ;; esac
  if [ "$local_ok" -eq 1 ] && docker image inspect "$img" >/dev/null 2>&1; then
    warn "$svc: $var=$img is not in a registry; using the local image"
    return 0
  fi
  err "$svc: could not pull $img"
  err "    check your network / registry login, or point $var at another image, e.g."
  err "    $var=<image> ./demo.sh up"
  return 1
}

pull_images() {
  section "Pulling images (not counted in the ${UP_TIMEOUT}s start timeout)"
  local svc failed=0
  for svc in $COMPOSE_IMAGES $TOOL_IMAGES; do
    info "$svc: $(image_for "$svc")   ($(image_source "$svc"))"
  done
  local t0=$SECONDS
  if ! pull_with_progress; then
    warn "pull failed; trying each image on its own to find which one"
    for svc in $COMPOSE_IMAGES; do
      pull_one "$svc" quiet || failed=1
    done
  fi
  # The CLI and Newman images are used by `run` and `cli` with docker run, not by compose.
  for svc in $TOOL_IMAGES; do
    pull_one "$svc" || failed=1
  done
  [ "$failed" -eq 0 ] || exit "$E_PULL"
  ok "images ready in $(elapsed "$t0")"
}

cmd_pull() {
  [ $# -eq 0 ] || die "$E_USAGE" "pull takes no arguments"
  section "Docker"
  preflight_docker
  pull_images
  say ""
  say "  Nothing was started. Next: ./demo.sh up   (or ./demo.sh run for the presenter walkthrough)"
}

cmd_up() {
  [ $# -eq 0 ] || die "$E_USAGE" "up takes no arguments"
  local t_all=$SECONDS t0 d_pre d_env d_pull d_start
  t0=$SECONDS
  preflight
  d_pre=$(elapsed "$t0")

  section "Environment"
  t0=$SECONDS
  "$DEMO_DIR/init-env.sh"
  export_creds_sha
  d_env=$(elapsed "$t0")
  ok "environment ready in $d_env"

  t0=$SECONDS
  pull_images
  d_pull=$(elapsed "$t0")

  # After the pull: reading the volume's fingerprint needs the IEMS image.
  check_stack_identity die

  section "Starting (wait up to ${UP_TIMEOUT}s for healthy)"
  t0=$SECONDS
  if ! dc up -d --wait --wait-timeout "$UP_TIMEOUT" --pull never; then
    err "services did not become healthy within ${UP_TIMEOUT}s:"
    ps_table >&2 || true
    err "see why with: ./demo.sh logs <service>   (raise the timeout with DEMO_UP_TIMEOUT=300)"
    exit "$E_UP"
  fi
  d_start=$(elapsed "$t0")
  ok "all services healthy in $d_start"
  say "  Timings: preflight $d_pre, environment $d_env, pull $d_pull, start $d_start (total $(elapsed "$t_all"))"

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
    # DCG PR #69 appends error_code=<code> when dcgaimodel answered with its error envelope.
    local code
    code=$(field error_code "$line")
    [ -z "$code" ] || printf ' error_code=%s' "$code"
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
  check_stack_identity warn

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

register_version() { # version schema-json
  api POST "/contracts/$CONTRACT_ID/versions" "$(printf '{"version":"%s","schema":%s}' "$1" "$2")"
}

# --contract <id>: one of the folders of contracts/ with a v1.json.
set_contract() {
  case $1 in
    ''|*[!A-Za-z0-9._-]*) die "$E_USAGE" "invalid contract id '$1'" ;;
  esac
  if [ ! -f "$CONTRACTS/$1/v1.json" ]; then
    err "unknown contract '$1'. Choose one of:"
    list_contracts | sed 's/^/      /' >&2
    exit "$E_USAGE"
  fi
  CONTRACT_ID=$1
}

list_contracts() {
  local d
  for d in "$CONTRACTS"/*/; do
    [ -f "$d/v1.json" ] && basename "$d"
  done
}

# The compatible proposal (v2): iems.enrollment uses scripts/dcg/fixtures/compatible.json; the
# other contracts get v1 plus the same optional field, sourceSystem (an additive change).
# Sets SCHEMA and SCHEMA_DESC.
SCHEMA=''
SCHEMA_DESC=''
compatible_schema() {
  if [ "$CONTRACT_ID" = iems.enrollment ]; then
    SCHEMA_DESC='scripts/dcg/fixtures/compatible.json (adds optional field sourceSystem)'
    SCHEMA=$(cat "$FIXTURES/compatible.json")
    return 0
  fi
  SCHEMA_DESC="contracts/$CONTRACT_ID/v1.json plus optional field sourceSystem"
  if grep -q '"sourceSystem"' "$CONTRACTS/$CONTRACT_ID/v1.json"; then
    die "$E_CHECK" "contracts/$CONTRACT_ID/v1.json already has sourceSystem; cannot build the demo v2"
  fi
  SCHEMA=$(awk '!done && /"properties"[[:space:]]*:[[:space:]]*[{][[:space:]]*$/ {
                  print; print "    \"sourceSystem\": { \"type\": \"string\" },"; done = 1; next }
                { print }
                END { if (!done) exit 1 }' "$CONTRACTS/$CONTRACT_ID/v1.json") ||
    die "$E_CHECK" "cannot find a '\"properties\": {' line in contracts/$CONTRACT_ID/v1.json"
}

# The breaking proposal: iems.enrollment uses scripts/dcg/fixtures/breaking.json; the other
# contracts re-propose v1, which drops sourceSystem again (a removed field breaks consumers).
# Sets SCHEMA and SCHEMA_DESC.
breaking_schema() {
  if [ "$CONTRACT_ID" = iems.enrollment ]; then
    SCHEMA_DESC='scripts/dcg/fixtures/breaking.json (studentId integer -> string, drops sourceSystem)'
    SCHEMA=$(cat "$FIXTURES/breaking.json")
  else
    SCHEMA_DESC="contracts/$CONTRACT_ID/v1.json again (drops sourceSystem)"
    SCHEMA=$(cat "$CONTRACTS/$CONTRACT_ID/v1.json")
  fi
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
  if grep -qx v2 <<<"$versions"; then
    ok "$CONTRACT_ID v2 is already registered (versions: $(printf '%s' "$versions" | tr '\n' ' '))"
  else
    compatible_schema
    info "registering $CONTRACT_ID v2 from $SCHEMA_DESC"
    register_version v2 "$SCHEMA"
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
  breaking_schema
  info "registering $CONTRACT_ID $next from $SCHEMA_DESC"
  register_version "$next" "$SCHEMA"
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

# Headings inside check: a section of their own, or (inside an act of `run`) a sub-heading.
IN_RUN=0
step() {
  if [ "$IN_RUN" -eq 1 ]; then printf '\n%s-- %s%s\n' "$C_BLD" "$*" "$C_OFF"; else section "$*"; fi
}

# Stop the model, run the compatible check, require DCG's PASS plus a call_failed line, restart.
model_off_demo() {
  step "Model off: stop dcgaimodel"
  dc stop dcgaimodel
  trap restore_model_on_exit EXIT

  step "Compatible change, model stopped"
  compatible_check "demo.sh --model-off"

  step "Fail-open"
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

  step "Model back on"
  trap - EXIT
  restore_model || exit "$E_CHECK"
}

cmd_check() {
  local model_off=0
  while [ $# -gt 0 ]; do
    case $1 in
      --model-off) model_off=1 ;;
      --contract)
        [ $# -ge 2 ] || die "$E_USAGE" "--contract needs a contract id"
        set_contract "$2"; shift ;;
      --contract=*) set_contract "${1#--contract=}" ;;
      *) die "$E_USAGE" "unknown option for check: $1 (--contract <id>, --model-off)" ;;
    esac
    shift
  done
  require_running
  check_stack_identity die
  load_dcg_creds
  info "contract: $CONTRACT_ID"

  if [ "$model_off" -eq 1 ]; then
    model_off_demo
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
# cli: the DCG CLI image, with contracts/ read-only at /work/contracts and no network.

# cli_docker [docker-run options...] -- [image arguments...]
cli_docker() {
  local opts=() tty=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do opts+=("$1"); shift; done
  [ $# -eq 0 ] || shift
  if [ -t 0 ] && [ -t 1 ]; then tty=(-t); fi
  docker run --rm ${tty[@]+"${tty[@]}"} --network none \
    -v "$CONTRACTS:/work/contracts:ro" ${opts[@]+"${opts[@]}"} \
    "$(image_for cli)" "$@"
}

cmd_cli() {
  [ $# -gt 0 ] || die "$E_USAGE" "usage: ./demo.sh cli <args...>, e.g. ./demo.sh cli lint -p /work/contracts/iems.enrollment (or: ./demo.sh cli --help)"
  command -v docker >/dev/null 2>&1 || die "$E_PREFLIGHT" "docker not found"
  cli_docker -- "$@"
}

# ---------------------------------------------------------------------------------------------
# run: the presenter walkthrough

stack_healthy() {
  local svc
  for svc in iems dcg dcgaimodel; do
    [ "$(service_health "$svc")" = healthy ] || return 1
  done
}

http_code() { curl -sS -o /dev/null --max-time 10 -w '%{http_code}' "$1" 2>/dev/null || true; }

# Act 1: three healthy services; IEMS and DCG answer on loopback; the model has no host port but
# answers its readiness probe inside its own container.
act_health() {
  ps_table
  say ""
  local svc h bad=0 code ports
  for svc in iems dcg dcgaimodel; do
    h=$(service_health "$svc")
    if [ "$h" = healthy ]; then ok "$svc is healthy"; else err "$svc: ${h:-not running}"; bad=1; fi
  done
  code=$(http_code "$IEMS_URL/actuator/health")
  if [ "$code" = 200 ]; then ok "IEMS $IEMS_URL/actuator/health -> HTTP 200"; else err "IEMS health -> HTTP ${code:-none}"; bad=1; fi
  code=$(http_code "$DCG_URL/actuator/health")
  if [ "$code" = 200 ]; then ok "DCG  $DCG_URL/actuator/health -> HTTP 200"; else err "DCG health -> HTTP ${code:-none}"; bad=1; fi
  ports=$(dc ps --format '{{.Ports}}' dcgaimodel 2>/dev/null || true)
  case $ports in
    *'->'*) err "dcgaimodel publishes a host port ($ports); it must stay internal"; bad=1 ;;
    *) ok "dcgaimodel has no host port (${ports:-none}): only DCG reaches it, on the internal shadow network" ;;
  esac
  if dc exec -T dcgaimodel /usr/local/bin/dcgaimodel healthcheck >/dev/null 2>&1; then
    ok "dcgaimodel answers GET /health/ready inside its own container"
  else
    err "dcgaimodel readiness probe failed"; bad=1
  fi
  return "$bad"
}

# Act 2: the IEMS Postman collection through the Newman image, on the compose network.
# The summary line comes from Newman's JSON report (run.stats), not from the CLI table: on a
# terminal the table is coloured and wrapped, and its numbers cannot be parsed reliably.
# DEMO_NEWMAN_STATS=<file> also writes run.stats there as JSON (CI compares it with the summary).
NEWMAN_STATS_MARK='@@newman-run-stats@@'

# Hide JWTs (eyJ...; also a cut-off one) in text shown on screen, e.g. a refresh token in a URL.
mask_jwts() { sed -E 's/eyJ[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]*){0,2}/<jwt masked>/g'; }

# newman_stat STATS_JSON KEY: "<total> executed, <failed> failed" for run.stats.KEY.
newman_stat() {
  local obj total failed
  obj=$(printf '%s' "$1" | sed -n "s/.*\"$2\":{\([^}]*\)}.*/\1/p")
  total=$(printf '%s' "$obj" | sed -n 's/.*"total":\([0-9][0-9]*\).*/\1/p')
  failed=$(printf '%s' "$obj" | sed -n 's/.*"failed":\([0-9][0-9]*\).*/\1/p')
  if [ -n "$total" ] && [ -n "$failed" ]; then printf '%s executed, %s failed' "$total" "$failed"; fi
}

NEWMAN_FOLDERS='Authentication|Schools|Students|Scholarships|Accessibility Reports|Demo cleanup'

# newman_collection NETWORK BASE_URL: run postman/iems-api-collection.json (NEWMAN_FOLDERS) with
# the Newman image on a Docker network. Sets NEWMAN_OUT (the CLI output with the stats line
# removed, JWTs masked), NEWMAN_RC, NEWMAN_STATS (run.stats JSON), NEWMAN_REQ and NEWMAN_ASRT.
# Used by `run` (act 2) and by the compile story.
NEWMAN_OUT=''
NEWMAN_RC=0
NEWMAN_STATS=''
NEWMAN_REQ=''
NEWMAN_ASRT=''
newman_collection() {
  local net=$1 base=$2 pw color=off out rc=0
  pw=$(env_value IEMS_DEMO_ADMIN_PASSWORD)
  [ -n "$pw" ] || die "$E_FAIL" "IEMS_DEMO_ADMIN_PASSWORD missing in demo/.env"
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then color=on; fi

  # The password reaches the container as an environment variable (only its name is on the docker
  # command line) and becomes a Postman environment file in the container's own /tmp. The JSON
  # report goes to a tmpfs in the container; only its run.stats comes back, on one marked line.
  # shellcheck disable=SC2016  # $ADMIN_PW and friends expand inside the container
  out=$(ADMIN_PW=$pw FOLDERS=$NEWMAN_FOLDERS MARK=$NEWMAN_STATS_MARK BASE_URL=$base docker run --rm \
    -e ADMIN_PW -e FOLDERS -e MARK -e BASE_URL --network "$net" --tmpfs /newman-report:rw,mode=1777 \
    -v "$POSTMAN_DIR:/etc/newman:ro" --entrypoint sh "$(image_for newman)" -c '
      set -e
      umask 077
      printf "{\"values\":[{\"key\":\"adminPassword\",\"value\":\"%s\",\"enabled\":true}]}" "$ADMIN_PW" > /tmp/env.json
      unset ADMIN_PW
      color=$1
      set --
      IFS="|"
      for f in $FOLDERS; do set -- "$@" --folder "$f"; done
      unset IFS
      rc=0
      newman run iems-api-collection.json --environment /tmp/env.json \
        --env-var "baseUrl=$BASE_URL" "$@" --color "$color" \
        --reporters cli,json --reporter-cli-no-console \
        --reporter-json-export /newman-report/run.json || rc=$?
      if [ -s /newman-report/run.json ]; then
        node -e "console.log(process.env.MARK + JSON.stringify(require(\"/newman-report/run.json\").run.stats))"
      fi
      exit "$rc"
    ' sh "$color" 2>&1) || rc=$?
  NEWMAN_RC=$rc
  NEWMAN_OUT=$(printf '%s\n' "$out" | grep -vF "$NEWMAN_STATS_MARK" | mask_jwts || true)
  NEWMAN_STATS=$(printf '%s\n' "$out" | sed -n "s/^$NEWMAN_STATS_MARK//p" | tail -n 1)
  NEWMAN_REQ=$(newman_stat "$NEWMAN_STATS" requests)
  NEWMAN_ASRT=$(newman_stat "$NEWMAN_STATS" assertions)
}

act_newman() {
  local net
  net=$(docker network ls --filter "label=com.docker.compose.project=$COMPOSE_PROJECT" \
    --filter label=com.docker.compose.network=app --format '{{.Name}}' | head -n 1)
  [ -n "$net" ] || die "$E_NOTUP" "the demo's app network is missing: ./demo.sh up"
  info "postman/iems-api-collection.json with $(image_for newman), on network $net (baseUrl http://iems:8080)"
  info "folders: $(printf '%s' "$NEWMAN_FOLDERS" | sed 's/|/, /g')"
  warn "Notifications folder skipped: it needs a notification row seeded into the IEMS database (postman/README.md)"

  newman_collection "$net" http://iems:8080
  printf '%s\n' "$NEWMAN_OUT"
  if [ -n "${DEMO_NEWMAN_STATS:-}" ] && [ -n "$NEWMAN_STATS" ]; then printf '%s\n' "$NEWMAN_STATS" > "$DEMO_NEWMAN_STATS"; fi
  say ""
  say "  Requests: ${NEWMAN_REQ:-?}; assertions: ${NEWMAN_ASRT:-?}. Notifications folder skipped: needs seeded data."
  if [ "$NEWMAN_RC" -ne 0 ]; then err "newman exited with $NEWMAN_RC"; return 1; fi
  if [ -z "$NEWMAN_REQ" ] || [ -z "$NEWMAN_ASRT" ]; then err "Newman's JSON report had no run.stats"; return 1; fi
}

# Act 3: the DCG CLI image, offline. Lint + compatibility for every contract (PASS), then the
# breaking fixture recorded into a throw-away SQLite file in the container's tmpfs and explained.
act_cli() {
  local ids
  ids=$(list_contracts | tr '\n' ' ')
  info "image $(image_for cli); no network; contracts/ and scripts/dcg/fixtures/ mounted read-only"
  # shellcheck disable=SC2016,SC2086  # expands inside the container; $ids is a word list
  cli_docker -v "$FIXTURES:/work/fixtures:ro" --entrypoint sh -- -c '
    bad=0
    for id in "$@"; do
      printf "\n$ contract lint -p /work/contracts/%s\n" "$id"
      java -jar /app/contract-cli.jar lint -p "/work/contracts/$id" 2>&1 || bad=1
      printf "$ contract check-compat --base %s/v1.json --candidate %s/candidate.json\n" "$id" "$id"
      java -jar /app/contract-cli.jar check-compat --base "/work/contracts/$id/v1.json" \
        --candidate "/work/contracts/$id/candidate.json" 2>&1 || bad=1
    done
    printf "\n$ contract check-compat --base iems.enrollment/v1.json --candidate fixtures/compatible.json   (adds optional sourceSystem)\n"
    java -jar /app/contract-cli.jar check-compat --base /work/contracts/iems.enrollment/v1.json \
      --candidate /work/fixtures/compatible.json 2>&1 || bad=1
    exit "$bad"
  ' sh $ids || { err "a lint or compatibility check failed"; return 1; }
  ok "all $(printf '%s' "$ids" | wc -w | tr -d ' ') contracts lint clean and are compatible"

  step "Breaking fixture: scripts/dcg/fixtures/breaking.json"
  # Record into a throw-away SQLite file in the container's tmpfs (nothing touches the host), take
  # the run id from the CLI's "Run id: <uuid>" line, and explain that run.
  # shellcheck disable=SC2016  # expands inside the container
  cli_docker -v "$FIXTURES:/work/fixtures:ro" --tmpfs /work/db:rw,mode=1777 --entrypoint sh -- -c '
    J="java -jar /app/contract-cli.jar"
    printf "$ contract check-compat --base iems.enrollment/v1.json --candidate fixtures/breaking.json --record-db <tmpfs>\n"
    rc=0
    $J check-compat --base /work/contracts/iems.enrollment/v1.json --candidate /work/fixtures/breaking.json \
      --contract-id iems.enrollment --record-db /work/db/checks.db >/work/db/out.log 2>/work/db/err.log || rc=$?
    cat /work/db/out.log
    if [ "$rc" -ne 1 ]; then echo "expected exit 1 (FAIL), got $rc"; cat /work/db/err.log; exit 10; fi
    echo "(exit 1: the CLI blocks this change)"
    id=$(sed -n "s/^Run id: \([0-9a-f-]\{36\}\)\$/\1/p" /work/db/out.log | tail -n 1)
    if [ -z "$id" ]; then
      echo "no \"Run id: <uuid>\" line in the check-compat output: this CLI image is older than DCG PR #65."
      echo "Update DCG_CLI_IMAGE (scripts/dev/update-images.sh) or pass a newer one."
      exit 12
    fi
    # explain exits 1 for a run with breaking changes (expected here), 1 for an unknown run, 2 on error.
    erc=0
    out=$($J explain --db /work/db/checks.db --run "$id" 2>/work/db/explain-err.log) || erc=$?
    printf "\n$ contract explain --run %s\n%s\n" "$id" "$out"
    case "$erc:$out" in 1:*"Breaking Change Detected"*) exit 0 ;; esac
    printf "explain --run %s did not report the breaking change (exit %s)\n" "$id" "$erc"
    cat /work/db/explain-err.log
    exit 11
  ' || {
    case $? in
      12) err "the CLI image printed no \"Run id:\" line: $(image_for cli) is older than DCG PR #65" ;;
      *) err "the breaking fixture was not rejected and explained as expected" ;;
    esac
    return 1
  }
}

# Act 4: compatible check through the DCG service, plus the AI shadow table for that run.
act_service_check() {
  step "Compatible change: $CONTRACT_ID v1 -> v2"
  compatible_check "demo.sh run"
  local pass_run=$RUN_ID
  step "AI model (advisory) vs DCG (authoritative) for run $pass_run"
  shadow_table "$pass_run"
}

# Act 5: the breaking version is refused at registration (HTTP 422).
act_strict() {
  step "Breaking change: $CONTRACT_ID"
  breaking_check
}

# Act 6: model stopped, DCG still decides.
act_fail_open() { model_off_demo; }

# function|title|what this shows|expected result
ACTS='act_health|Stack health|Three containers healthy; IEMS and DCG answer on loopback; the AI model has no host port.|PASS
act_newman|IEMS API smoke tests (Newman)|The IEMS REST API works end to end: login, schools, students, scholarships, accessibility reports.|PASS
act_cli|Contracts with the DCG CLI|All 4 IEMS event contracts lint and stay compatible; a breaking fixture fails with a readable explanation.|EXPECTED FAIL
act_service_check|DCG service check + AI shadow table|DCG decides PASS for a compatible version; the AI model gives 3 advisory seed predictions next to it.|PASS
act_strict|Strict mode rejects a breaking version|DCG refuses to store a breaking version: HTTP 422 with the reasons; nothing is registered.|EXPECTED FAIL
act_fail_open|Fail-open: model off|With the AI model stopped, DCG still decides PASS and only logs the failed advisory call.|PASS'

cmd_run() {
  local pause=1
  while [ $# -gt 0 ]; do
    case $1 in
      --no-pause) pause=0 ;;
      *) die "$E_USAGE" "unknown option for run: $1 (only --no-pause)" ;;
    esac
    shift
  done
  if [ ! -t 0 ] || [ ! -t 1 ]; then pause=0; fi
  command -v curl >/dev/null 2>&1 || die "$E_PREFLIGHT" "curl is required for run"

  local t_all=$SECONDS
  if stack_healthy; then
    check_stack_identity die
    ok "the stack is already running and healthy"
  else
    info "the stack is not running (or not healthy): starting it with ./demo.sh up"
    cmd_up
  fi
  load_dcg_creds
  CONTRACT_ID=iems.enrollment
  IN_RUN=1

  local total n=0 fn title what expect res t0 dt rc bad=0 rows=''
  total=$(printf '%s\n' "$ACTS" | wc -l | tr -d ' ')
  while IFS='|' read -r fn title what expect <&3; do
    n=$(( n + 1 ))
    if [ "$pause" -eq 1 ] && [ "$n" -gt 1 ]; then
      printf '\n%sPress Enter for act %s/%s: %s%s ' "$C_BLD" "$n" "$total" "$title" "$C_OFF"
      read -r _ || true
    fi
    printf '\n%s%s=== Act %s/%s: %s ===%s\n' "$C_BLD" "$C_BLU" "$n" "$total" "$title" "$C_OFF"
    say "What this shows: $what"
    t0=$SECONDS
    set +e
    ( set -e; "$fn" )
    rc=$?
    set -e
    dt=$(( SECONDS - t0 ))
    if [ "$rc" -eq 0 ]; then res=$expect; else res=FAIL; bad=1; fi
    case $res in
      PASS) printf '\n%sAct %s: PASS%s (%ss)\n' "$C_GRN$C_BLD" "$n" "$C_OFF" "$dt" ;;
      'EXPECTED FAIL') printf '\n%sAct %s: EXPECTED FAIL%s (the breaking change was blocked, as intended; %ss)\n' "$C_YEL$C_BLD" "$n" "$C_OFF" "$dt" ;;
      *) printf '\n%sAct %s: FAIL%s (expected %s; %ss)\n' "$C_RED$C_BLD" "$n" "$C_OFF" "$expect" "$dt" ;;
    esac
    rows="$rows$n|$title|$expect|$res|${dt}s
"
  done 3<<ACTS_EOF
$ACTS
ACTS_EOF

  section "Summary"
  printf '  %-2s %-40s %-14s %-14s %s\n' '#' ACT EXPECTED RESULT TIME
  printf '%s' "$rows" | while IFS='|' read -r n title expect res dt; do
    [ -n "$n" ] || continue
    printf '  %-2s %-40s %-14s %-14s %s\n' "$n" "$title" "$expect" "$res" "$dt"
  done
  say "  total $(elapsed "$t_all")"
  if [ "$bad" -ne 0 ]; then
    err "at least one act did not give its expected result (see above; ./demo.sh logs <service>)"
    exit "$E_CHECK"
  fi
  ok "every act gave its expected result"
}

# ---------------------------------------------------------------------------------------------
# versions

REVISION_LABEL=org.opencontainers.image.revision

# revision_of IMAGE: "<revision> <where>", read from the local image if it is there, else from
# the registry for the Docker engine's architecture. "-" = the image has no revision label,
# "?" = not pulled and the registry could not be read.
revision_of() {
  local img=$1 rev arch
  if rev=$(docker image inspect --format "{{index .Config.Labels \"$REVISION_LABEL\"}}" "$img" 2>/dev/null); then
    printf '%s local\n' "${rev:--}"
    return 0
  fi
  arch=$(docker info --format '{{.Architecture}}' 2>/dev/null || true)
  case $arch in aarch64|arm64) arch=arm64 ;; *) arch=amd64 ;; esac
  if rev=$(docker buildx imagetools inspect "$img" \
      --format "{{with index .Image \"linux/$arch\"}}{{index .Config.Labels \"$REVISION_LABEL\"}}{{end}}" 2>/dev/null); then
    printf '%s registry\n' "${rev:--}"
    return 0
  fi
  printf '? unavailable\n'
}

cmd_versions() {
  [ $# -eq 0 ] || die "$E_USAGE" "versions takes no arguments"
  command -v docker >/dev/null 2>&1 || die "$E_PREFLIGHT" "docker not found"
  section "Demo images (precedence: env > demo/.env > demo/images.env > default)"
  local svc var src img rv rev where tag running
  for svc in $COMPOSE_IMAGES $TOOL_IMAGES; do
    var=$(image_var "$svc")
    src=$(image_source "$svc"); img=$(image_for "$svc")
    rv=$(revision_of "$img"); rev=${rv%% *}; where=${rv#* }
    printf '\n  %s%-11s%s %-17s from %s\n' "$C_BLD" "$svc" "$C_OFF" "$var" "$src"
    say "    image     $img"
    if [ "$src" = images.env ]; then
      tag=$(pinned_tag "$var")
      [ -z "$tag" ] || say "    pinned    from $tag"
    fi
    say "    revision  $rev   ($REVISION_LABEL, read from the $where image)"
    case " $COMPOSE_IMAGES " in
      *" $svc "*)
        running=$(dc ps --status running --format '{{.Service}} {{.Image}}' 2>/dev/null |
          awk -v s="$svc" '$1 == s { print $2 }' || true)
        if [ -z "$running" ]; then
          say "    running   (not running)"
        elif [ "$running" = "$img" ]; then
          say "    running   yes, this image"
        else
          warn "$svc runs $running, not the image above: ./demo.sh up to switch"
        fi
        ;;
    esac
  done
  say ""
  case $(image_source iems)$(image_source dcg)$(image_source dcgaimodel)$(image_source cli)$(image_source newman) in
    *default*) warn "some images are not pinned (source 'default' = moving :main tag); scripts/dev/update-images.sh pins them" ;;
  esac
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
  story_down
  ai_down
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
  story_reset
  ai_down -v
  ok "removed containers, networks and volumes (projects iems-demo, iems-demo-ai and the story's); demo/.env and the Maven volume $STORY_M2_VOLUME kept"
}

# ---------------------------------------------------------------------------------------------
# prepare / story: demo/story.sh

# shellcheck source=demo/story.sh
. "$DEMO_DIR/story.sh"
# shellcheck source=demo/challenge.sh
. "$DEMO_DIR/challenge.sh"
# shellcheck source=demo/tour.sh
. "$DEMO_DIR/tour.sh"

# ---------------------------------------------------------------------------------------------

main() {
  local cmd=${1:-help}
  [ $# -eq 0 ] || shift
  export_images
  export_creds_sha
  case $cmd in
    help|-h|--help) usage ;;
    preflight) cmd_preflight "$@" ;;
    pull) cmd_pull "$@" ;;
    up) cmd_up "$@" ;;
    run) cmd_run "$@" ;;
    prepare) cmd_prepare "$@" ;;
    story) cmd_story "$@" ;;
    challenge) cmd_challenge "$@" ;;
    cheat) cmd_cheat "$@" ;;
    ai) cmd_ai "$@" ;;
    tour) cmd_tour "$@" ;;
    versions) cmd_versions "$@" ;;
    cli) cmd_cli "$@" ;;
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
