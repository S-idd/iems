#!/usr/bin/env bash
# Install the DCG Spring Boot starter that IEMS depends on into the local Maven
# repository, built from the DCG commit pinned in .dcg-ref.
#
# Source of DCG, in order:
#   1. ../../dcg/data-contract-governance (an existing checkout next to IEMS).
#      Its branch is never changed: the pinned commit is checked out in a
#      detached worktree at .dcg/dcg-worktree instead.
#   2. Otherwise a clone of S-idd/data-contract-governance at .dcg/src.
#
# Idempotent: if the starter jar is installed and the marker file records the
# pinned SHA, nothing is rebuilt. Pass --force to rebuild anyway.
#
# Works with bash 3.2 (macOS) and Linux/WSL2. Needs git and JDK 21.
#
# Environment overrides:
#   DCG_REPO_URL     clone URL (default https://github.com/S-idd/data-contract-governance.git)
#   DCG_SOURCE_DIR   use this DCG checkout instead of ../../dcg/data-contract-governance
#   M2_REPO          local Maven repository (default $HOME/.m2/repository)
set -euo pipefail

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_ROOT"

if [ ! -f .dcg-ref ]; then
  echo "error: .dcg-ref not found in $REPO_ROOT" >&2
  exit 1
fi
DCG_REF="$(tr -d '[:space:]' < .dcg-ref)"
case "$DCG_REF" in
  *[!0-9a-f]*|"") echo "error: .dcg-ref must hold a full lowercase commit SHA, got '$DCG_REF'" >&2; exit 1 ;;
esac
if [ "${#DCG_REF}" -ne 40 ]; then
  echo "error: .dcg-ref must hold a 40-character SHA, got '$DCG_REF'" >&2
  exit 1
fi

DCG_REPO_URL="${DCG_REPO_URL:-https://github.com/S-idd/data-contract-governance.git}"
M2_REPO="${M2_REPO:-$HOME/.m2/repository}"
STARTER_VERSION="$(grep -A2 '<artifactId>contract-validation-spring-boot-starter</artifactId>' pom.xml \
  | sed -n 's:.*<version>\(.*\)</version>.*:\1:p' | head -n 1)"
if [ -z "$STARTER_VERSION" ]; then
  echo "error: could not read the starter version from pom.xml" >&2
  exit 1
fi
STARTER_DIR="$M2_REPO/com/ideas/contracts/contract-validation-spring-boot-starter/$STARTER_VERSION"
STARTER_JAR="$STARTER_DIR/contract-validation-spring-boot-starter-$STARTER_VERSION.jar"
MARKER="$STARTER_DIR/.iems-dcg-ref"
# contract-maven-plugin too: mvn package -Pdcg runs it.
PLUGIN_JAR="$M2_REPO/com/ideas/contracts/contract-maven-plugin/$STARTER_VERSION/contract-maven-plugin-$STARTER_VERSION.jar"

if [ "$FORCE" -eq 0 ] && [ -f "$STARTER_JAR" ] && [ -f "$PLUGIN_JAR" ] && [ -f "$MARKER" ] \
   && [ "$(tr -d '[:space:]' < "$MARKER")" = "$DCG_REF" ]; then
  echo "DCG starter $STARTER_VERSION already installed from $DCG_REF; nothing to do."
  exit 0
fi

# JDK 21: on macOS pick it via java_home when JAVA_HOME is not set to a 21.
java_major() {
  "$1/bin/java" -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | head -n 1
}
if [ -z "${JAVA_HOME:-}" ] || [ "$(java_major "$JAVA_HOME")" != "21" ]; then
  if [ -x /usr/libexec/java_home ] && /usr/libexec/java_home -v 21 >/dev/null 2>&1; then
    JAVA_HOME="$(/usr/libexec/java_home -v 21)"
    export JAVA_HOME
  fi
fi
if [ -z "${JAVA_HOME:-}" ] || [ "$(java_major "$JAVA_HOME")" != "21" ]; then
  echo "error: JDK 21 is required; set JAVA_HOME to a JDK 21 install" >&2
  exit 1
fi

mkdir -p .dcg
EXISTING="${DCG_SOURCE_DIR:-$REPO_ROOT/../../dcg/data-contract-governance}"

if [ -d "$EXISTING/.git" ] || [ -f "$EXISTING/.git" ]; then
  EXISTING="$(cd "$EXISTING" && pwd)"
  BUILD_DIR="$REPO_ROOT/.dcg/dcg-worktree"
  echo "Using existing DCG checkout $EXISTING (its branch is not touched)."
  if ! git -C "$EXISTING" cat-file -e "$DCG_REF^{commit}" 2>/dev/null; then
    echo "Fetching origin in $EXISTING to find $DCG_REF ..."
    git -C "$EXISTING" fetch --quiet origin
  fi
  if [ -e "$BUILD_DIR/.git" ]; then
    git -C "$BUILD_DIR" checkout --quiet --detach "$DCG_REF"
  else
    git -C "$EXISTING" worktree prune
    git -C "$EXISTING" worktree add --detach "$BUILD_DIR" "$DCG_REF"
  fi
else
  BUILD_DIR="$REPO_ROOT/.dcg/src"
  if [ ! -d "$BUILD_DIR/.git" ]; then
    echo "Cloning $DCG_REPO_URL into $BUILD_DIR ..."
    git clone --quiet "$DCG_REPO_URL" "$BUILD_DIR"
  fi
  if ! git -C "$BUILD_DIR" cat-file -e "$DCG_REF^{commit}" 2>/dev/null; then
    git -C "$BUILD_DIR" fetch --quiet origin
  fi
  git -C "$BUILD_DIR" checkout --quiet --detach "$DCG_REF"
fi

echo "Building DCG starter at $DCG_REF in $BUILD_DIR ..."
MVN_ARGS="-B -ntp -DskipTests install -pl contract-validation-spring-boot-starter,contract-maven-plugin -am"
if [ "$M2_REPO" != "$HOME/.m2/repository" ]; then
  MVN_ARGS="$MVN_ARGS -Dmaven.repo.local=$M2_REPO"
fi
# shellcheck disable=SC2086
(cd "$BUILD_DIR" && ./mvnw $MVN_ARGS)

if [ ! -f "$STARTER_JAR" ]; then
  echo "error: build finished but $STARTER_JAR is missing" >&2
  exit 1
fi
echo "$DCG_REF" > "$MARKER"
echo "Installed DCG starter $STARTER_VERSION from $DCG_REF into $M2_REPO."
