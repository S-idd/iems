#!/usr/bin/env bash
# Smoke-test a locally available IEMS image. Used by .github/workflows/publish-image.yml and
# runnable on a developer machine (macOS ARM64, WSL2 amd64).
#
# Usage:
#   scripts/ci/smoke-image.sh <image-ref>
#
# The image must already be present locally (docker build --load or docker pull).
#
# The container starts with the Spring profiles db-demo,db-sqlite: an embedded SQLite file
# (Flyway chain db/portable/sqlite), no Postgres, Kafka, RabbitMQ, Redis or mail. JWT secret
# and demo admin password are random per run and never printed. No host port is published:
# /actuator/health is checked from inside the container, so this never collides with a
# running stack. It must report UP within SMOKE_TIMEOUT_SECONDS (default 90); on failure the
# container logs are printed.
set -euo pipefail

usage() {
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") usage >&2; exit 2 ;;
esac
if [ "$#" -ne 1 ]; then
  usage >&2
  exit 2
fi

IMAGE="$1"
SMOKE_TIMEOUT_SECONDS="${SMOKE_TIMEOUT_SECONDS:-90}"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "Image not found locally: $IMAGE" >&2
  exit 2
fi

random_hex() {
  # $1 = number of random bytes
  od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'
}

CONTAINER="iems-smoke-$$-$RANDOM"
cleanup() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

print_logs() {
  echo "---- IEMS container logs ($CONTAINER) ----" >&2
  docker logs "$CONTAINER" >&2 2>&1 || true
  echo "---- end of IEMS container logs ----" >&2
}

echo "== IEMS: $IMAGE ($(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$IMAGE"))"

# Secrets go through the environment of this process only (-e NAME without a value), so they
# do not appear in the docker command line.
IEMS_JWT_SECRET="$(random_hex 40)"
IEMS_DEMO_ADMIN_PASSWORD="$(random_hex 20)"
export IEMS_JWT_SECRET IEMS_DEMO_ADMIN_PASSWORD

docker run -d \
  --name "$CONTAINER" \
  --init \
  --security-opt no-new-privileges:true \
  --cap-drop ALL \
  -e SPRING_PROFILES_ACTIVE=db-demo,db-sqlite \
  -e SERVER_ADDRESS=0.0.0.0 \
  -e IEMS_PORT=8080 \
  -e IEMS_JDBC_URL=jdbc:sqlite:/tmp/iems-smoke.db \
  -e IEMS_JWT_SECRET \
  -e IEMS_DEMO_ADMIN_PASSWORD \
  "$IMAGE" >/dev/null

start=$SECONDS
deadline=$((SECONDS + SMOKE_TIMEOUT_SECONDS))
health=""
status=""
while [ "$SECONDS" -lt "$deadline" ]; do
  status="$(docker inspect --format '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo missing)"
  if [ "$status" != "running" ]; then
    break
  fi
  health="$(docker exec "$CONTAINER" curl -fsS http://127.0.0.1:8080/actuator/health 2>/dev/null || true)"
  if printf '%s' "$health" | grep -q '"status":"UP"'; then
    break
  fi
  sleep 2
done

if printf '%s' "$health" | grep -q '"status":"UP"'; then
  echo "PASS: /actuator/health is UP after $((SECONDS - start))s: $health"
  echo "All smoke tests passed."
  exit 0
fi

print_logs
echo "FAIL: /actuator/health not UP within ${SMOKE_TIMEOUT_SECONDS}s (container status: $status, last health: ${health:-none})" >&2
exit 1
