#!/usr/bin/env bash
# Re-pin the demo images: resolve each source tag below to its multi-arch INDEX digest and
# rewrite demo/images.env, which ./demo.sh uses unless IEMS_IMAGE etc. are set in the shell
# or in demo/.env.
#
#   scripts/dev/update-images.sh     # resolve, check, rewrite demo/images.env, print a table
#
# For every image it:
#   - runs `docker buildx imagetools inspect <tag>` (a registry read; nothing is pulled),
#   - requires an image index (manifest list) that lists BOTH linux/amd64 and linux/arm64,
#     and fails without touching demo/images.env if any image does not,
#   - reads the org.opencontainers.image.revision label (the source commit) from the
#     linux/amd64 and linux/arm64 configs ("-" when the image has no such label).
#
# It never commits. Afterwards: ./demo.sh reset --yes && ./demo.sh run --no-pause, then commit
# demo/images.env.
#
# To move to another tag (e.g. a newer Newman release), change it in SOURCES below.
# Works with bash 3.2 (macOS) and Linux/WSL2. Needs docker with buildx.
set -euo pipefail

case ${1:-} in
  '') ;;
  -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
  *) echo "unknown argument: $1 (no arguments; --help)" >&2; exit 2 ;;
esac

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
IMAGES_FILE="$ROOT/demo/images.env"

# VARIABLE source-tag, one per line, in the order they are written.
SOURCES='IEMS_IMAGE ghcr.io/s-idd/iems:main
DCG_IMAGE ghcr.io/s-idd/dcg-contract-service:main
DCGAIMODEL_IMAGE ghcr.io/s-idd/dcgaimodel:main
DCG_CLI_IMAGE ghcr.io/s-idd/dcg-contract-cli:main
NEWMAN_IMAGE postman/newman:6.1.3-alpine'

REVISION_LABEL=org.opencontainers.image.revision

die() { echo "ERROR $*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "docker not found"
docker buildx version >/dev/null 2>&1 || die "docker buildx is missing (it ships with Docker Desktop and docker-buildx-plugin)"

# repo of a tag reference: everything before the last ':' that comes after the last '/'.
repo_of() {
  local ref=$1 last=${1##*/}
  case $last in *:*) printf '%s\n' "${ref%:*}" ;; *) printf '%s\n' "$ref" ;; esac
}

short() { # sha256:<64 hex> -> sha256:<12 hex>
  case $1 in sha256:*) printf '%s\n' "${1:0:19}" ;; '') printf -- '-\n' ;; *) printf '%s\n' "$1" ;; esac
}

old_ref() {
  [ -f "$IMAGES_FILE" ] || return 0
  sed -n "s/^$1=//p" "$IMAGES_FILE" | tail -n 1
}
old_revision() {
  [ -f "$IMAGES_FILE" ] || return 0
  sed -n "s/^# $1: .* revision=\([^ ]*\).*/\1/p" "$IMAGES_FILE" | tail -n 1
}

tmp=$(mktemp "${TMPDIR:-/tmp}/images.env.XXXXXX")
trap 'rm -f "$tmp"' EXIT

{
  echo "# Pinned demo images: multi-arch index digests (linux/amd64 + linux/arm64)."
  echo "# Written by scripts/dev/update-images.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ); re-run it to update, do not edit by hand."
  echo "# ./demo.sh precedence: shell env > demo/.env > this file > the compose default (:main)."
  echo "# Each comment names the tag the digest was resolved from and its source commit"
  echo "# (label $REVISION_LABEL; '-' = the image has no such label)."
} > "$tmp"

rows=''
failed=0
while read -r var tag; do
  [ -n "$var" ] || continue
  printf 'resolving %-17s %s ... ' "$var" "$tag" >&2
  # Media type, index digest, then the platforms of the index (attestations show as unknown/unknown).
  if ! info=$(docker buildx imagetools inspect "$tag" --format \
      '{{.Manifest.MediaType}} {{.Manifest.Digest}}{{range .Manifest.Manifests}}{{if .Platform}} {{.Platform.OS}}/{{.Platform.Architecture}}{{end}}{{end}}' 2>&1); then
    echo "FAILED" >&2
    printf '%s\n' "$info" | sed 's/^/    /' >&2
    failed=1
    continue
  fi
  # shellcheck disable=SC2086  # word list
  set -- $info
  media=$1 digest=$2
  shift 2
  platforms=" $* "
  case $media in
    application/vnd.oci.image.index.v1+json|application/vnd.docker.distribution.manifest.list.v2+json) ;;
    *) echo "FAILED" >&2; echo "    $tag is a single-platform manifest ($media), not a multi-arch index" >&2; failed=1; continue ;;
  esac
  case $digest in
    sha256:*) [ ${#digest} -eq 71 ] || { echo "FAILED" >&2; echo "    bad digest '$digest'" >&2; failed=1; continue; } ;;
    *) echo "FAILED" >&2; echo "    bad digest '$digest'" >&2; failed=1; continue ;;
  esac
  missing=''
  for p in linux/amd64 linux/arm64; do
    case $platforms in *" $p "*) ;; *) missing="$missing $p" ;; esac
  done
  if [ -n "$missing" ]; then
    echo "FAILED" >&2
    echo "    index $digest does not list:$missing (it lists:$(printf '%s' "$platforms" | sed 's/ unknown\/unknown//g'))" >&2
    failed=1
    continue
  fi

  revs=$(docker buildx imagetools inspect "$tag" --format \
    "{{with index .Image \"linux/amd64\"}}{{index .Config.Labels \"$REVISION_LABEL\"}}{{end}} {{with index .Image \"linux/arm64\"}}{{index .Config.Labels \"$REVISION_LABEL\"}}{{end}}" 2>/dev/null || true)
  rev_amd=${revs%% *}; rev_arm=${revs#* }
  rev=${rev_amd:--}
  if [ "$rev_amd" != "$rev_arm" ]; then
    echo "WARNING: $tag: amd64 revision '${rev_amd:--}' differs from arm64 revision '${rev_arm:--}'" >&2
    rev="${rev_amd:--}/amd64,${rev_arm:--}/arm64"
  fi
  echo "ok ($(short "$digest"), amd64+arm64)" >&2

  new="$(repo_of "$tag")@$digest"
  {
    echo ""
    echo "# $var: tag=$tag revision=$rev"
    echo "$var=$new"
  } >> "$tmp"

  old=$(old_ref "$var")
  orev=$(old_revision "$var")
  if [ "$old" = "$new" ]; then change=unchanged; else change=CHANGED; fi
  rows="$rows$var|$(short "${old##*@}")|$(short "$digest")|${orev:--}|$rev|$change
"
done <<EOF
$SOURCES
EOF

[ "$failed" -eq 0 ] || die "at least one image could not be pinned; demo/images.env was not changed"

# Only the "Written ... on <date>" line differs when nothing moved: keep the file as it is then.
if [ -f "$IMAGES_FILE" ] && [ "$(sed 2d "$IMAGES_FILE")" = "$(sed 2d "$tmp")" ]; then
  wrote="demo/images.env is already up to date (left as it is)"
else
  chmod 644 "$tmp"
  mv "$tmp" "$IMAGES_FILE"
  trap - EXIT
  wrote="Wrote demo/images.env (not committed)"
fi

echo ""
printf '%-17s %-19s    %-19s %-14s    %-14s %s\n' IMAGE 'OLD DIGEST' 'NEW DIGEST' 'OLD REVISION' 'NEW REVISION' ''
printf '%s' "$rows" | while IFS='|' read -r var od nd orev nrev change; do
  [ -n "$var" ] || continue
  printf '%-17s %-19s -> %-19s %-14s -> %-14s %s\n' "$var" "$od" "$nd" "${orev:0:12}" "${nrev:0:12}" "$change"
done
echo ""
echo "$wrote. Next:"
echo "  git diff demo/images.env"
echo "  ./demo.sh reset --yes && ./demo.sh run --no-pause"
echo "  git commit demo/images.env"
