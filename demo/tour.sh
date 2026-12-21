# shellcheck shell=bash
# Sourced by demo.sh (after story.sh and challenge.sh): ./demo.sh cheat, ./demo.sh ai, ./demo.sh tour.
#
#   cheat  docs/manual-demo.md step 7, scripted: on a throwaway branch, rename StudentDto
#          major -> fieldOfStudy AND edit its approved schema to match; the local -Pdcg build
#          passes, the same build against the approved schemas of origin/main fails.
#   ai     docs/manual-demo.md step 8, scripted: a review-mode DCG (strict mode off) with the AI
#          model; one PASS and one FAIL check, each with the AI's advice, in one table.
#          --strict: DCG back in strict mode refuses a breaking version (HTTP 422).
#   tour   every chapter in order with a title card: status, story, challenge, cheat, ai, run.

# ---------------------------------------------------------------------------------------------
# cheat

CHEAT_BRANCH=cheat-demo
CHEAT_PATCH_JAVA=cheat-rename-major-java.patch
CHEAT_PATCH_CONTRACT=cheat-rename-major-contract.patch
CHEAT_FILES='src/main/java/com/iems/model/dto/StudentDto.java src/main/java/com/iems/service/StudentService.java api-contracts/iems.dto.StudentDto/v1.json'
# The read-only checkout of origin/main. Inside demo/run/ (git-ignored), so the Maven container
# sees it under /src without another mount and `git status` does not change.
CHEAT_BASELINE="$STORY_RUN_DIR/cheat-baseline"
CHEAT_PR_URL=https://github.com/S-idd/iems/pull/24
CHEAT_ORIG_REF=''      # branch name, or "detached <sha>"
CHEAT_GUARDED=0

# shellcheck disable=SC2086  # CHEAT_FILES is a word list
cheat_files_clean() { story_git diff --quiet HEAD -- $CHEAT_FILES; }

cheat_cleanup() {
  [ "$CHEAT_GUARDED" -eq 1 ] || return 0
  CHEAT_GUARDED=0
  docker rm -f "$CHALLENGE_CONTAINER" >/dev/null 2>&1 || true
  # shellcheck disable=SC2086
  story_git checkout -- $CHEAT_FILES 2>/dev/null || true
  case $CHEAT_ORIG_REF in
    'detached '*) story_git switch -q --detach "${CHEAT_ORIG_REF#detached }" 2>/dev/null || true ;;
    ?*) story_git switch -q "$CHEAT_ORIG_REF" 2>/dev/null || true ;;
  esac
  if [ "$(story_git branch --show-current 2>/dev/null)" != "$CHEAT_BRANCH" ]; then
    story_git branch -q -D "$CHEAT_BRANCH" 2>/dev/null || true
  fi
  if [ -e "$CHEAT_BASELINE" ]; then
    story_git worktree remove --force "$CHEAT_BASELINE" 2>/dev/null || rm -rf "$CHEAT_BASELINE"
  fi
  story_git worktree prune 2>/dev/null || true
  printf '%s-->%s cheat: edits reverted, branch %s and the baseline worktree removed\n' "$C_BLU" "$C_OFF" "$CHEAT_BRANCH" >&2
}
cheat_interrupted() { printf '\n' >&2; cheat_cleanup; exit 130; }

# cheat_mvn LOG-NAME MAVEN-ARGS...: offline -Pdcg build in the story's container; prints the
# StudentDto check, BUILD SUCCESS/FAILURE and DCG's message. Sets MVN_RC and MVN_LOG.
cheat_mvn() {
  local name=$1
  shift
  MVN_LOG="$STORY_RUN_DIR/$name.log"
  show_cmd "mvn $*"
  MVN_RC=0
  docker rm -f "$CHALLENGE_CONTAINER" >/dev/null 2>&1 || true
  # shellcheck disable=SC2016  # expands in the container
  docker run --rm --name "$CHALLENGE_CONTAINER" --network none -v "$ROOT:/src" -v "$STORY_M2_VOLUME:/root/.m2" -w /src \
    -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" --entrypoint sh "$MAVEN_IMAGE" -c \
    'mvn "$@"; rc=$?; if [ -d target ]; then chown -R "$HOST_UID:$HOST_GID" target; fi; exit $rc' \
    sh "$@" >"$MVN_LOG" 2>&1 || MVN_RC=$?
  awk '
    /--- contract:.*:check-compat \(/ { id = $0; sub(/.*check-compat \(/, "", id); sub(/\).*/, "", id) }
    /DCG local compatibility: / && id == "dcg-api-StudentDto" { r = $0; sub(/.*DCG local compatibility: /, "", r); printf "  DCG check %-38s %s\n", id, r }
    /BUILD (SUCCESS|FAILURE)/ { sub(/^\[INFO\] /, ""); print "  " $0 }
  ' "$MVN_LOG"
  grep -o 'check-compat ([^)]*).*DCG compatibility failed: .*\]' "$MVN_LOG" |
    sed 's/ on project [^:]*:/:/; s/ -> \[Help 1\]$//; s/^/  [ERROR] /' || true
  grep -m 1 '^\[ERROR\] /src/' "$MVN_LOG" | sed 's#^\[ERROR\] /src/#  [ERROR] #' || true
  say "  exit $MVN_RC  (log: demo/run/$name.log)"
}

# shellcheck disable=SC2120  # the tour calls it with no arguments
cmd_cheat() {
  [ $# -eq 0 ] || die "$E_USAGE" "usage: ./demo.sh cheat"
  command -v git >/dev/null 2>&1 || die "$E_PREFLIGHT" "git is required for cheat"
  story_git rev-parse --git-dir >/dev/null 2>&1 || die "$E_PREFLIGHT" "cheat needs a git checkout of IEMS"
  docker image inspect "$MAVEN_IMAGE" >/dev/null 2>&1 || die "$E_NOTUP" "the image $MAVEN_IMAGE is not here: run ./demo.sh prepare first"
  story_m2_ready || die "$E_NOTUP" "the Maven volume $STORY_M2_VOLUME is not prepared for this checkout: run ./demo.sh prepare"
  cheat_files_clean || die "$E_PREFLIGHT" "these files have local changes; commit or stash them first: $CHEAT_FILES"
  if story_git rev-parse -q --verify "refs/heads/$CHEAT_BRANCH" >/dev/null; then
    die "$E_PREFLIGHT" "a branch $CHEAT_BRANCH already exists; delete it first: git branch -D $CHEAT_BRANCH"
  fi
  [ ! -e "$CHEAT_BASELINE" ] || story_git worktree remove --force "$CHEAT_BASELINE" 2>/dev/null || rm -rf "$CHEAT_BASELINE"
  story_git worktree prune

  local status_before bad=0 branch
  status_before=$(story_git status --porcelain)
  branch=$(story_git branch --show-current)
  if [ -n "$branch" ]; then CHEAT_ORIG_REF=$branch; else CHEAT_ORIG_REF="detached $(story_git rev-parse HEAD)"; fi
  CHEAT_GUARDED=1
  trap cheat_cleanup EXIT
  trap cheat_interrupted INT TERM
  mkdir -p "$STORY_RUN_DIR"

  section "Cheat: edit the DTO AND its approved schema (manual demo step 7)"
  say "  What if a developer also edits the approved schema, so the local build passes?"

  step "1. A throwaway branch"
  show_cmd "git switch -c $CHEAT_BRANCH"
  story_git switch -q -c "$CHEAT_BRANCH"

  step "2. Rename StudentDto major -> fieldOfStudy, and the approved schema to match"
  local p
  for p in "$CHEAT_PATCH_JAVA" "$CHEAT_PATCH_CONTRACT"; do
    show_cmd "git apply demo/compile-story/$p"
    story_git apply "$STORY_PATCH_DIR/$p" || die "$E_FAIL" "could not apply $p"
  done
  show_cmd "git diff --stat"
  # shellcheck disable=SC2086
  story_git diff --stat -- $CHEAT_FILES | sed 's/^/  /'
  # shellcheck disable=SC2086
  story_git diff -U0 -- $CHEAT_FILES | grep -E '^[-+] ' | sed 's/^/    /' || true

  step "3. Build with DCG; the base is this branch's own (edited) copy of the schema"
  cheat_mvn cheat-local -o -B -ntp -DskipTests clean package -Pdcg
  if [ "$MVN_RC" -eq 0 ]; then
    ok "BUILD SUCCESS locally: the edited schema agrees with the edited DTO"
  else
    err "expected BUILD SUCCESS"; bad=1
  fi

  step "4. The same build against the approved schemas of origin/main (as CI does)"
  show_cmd "git fetch origin main"
  story_git fetch -q origin main 2>/dev/null || warn "git fetch failed (offline?); using the local origin/main"
  story_git rev-parse -q --verify origin/main >/dev/null ||
    die "$E_PREFLIGHT" "no origin/main here (git fetch origin main)"
  show_cmd "git worktree add --detach demo/run/cheat-baseline origin/main   ($(story_git rev-parse --short origin/main))"
  story_git worktree add -q --detach "$CHEAT_BASELINE" origin/main
  cheat_mvn cheat-baseline -o -B -ntp -DskipTests clean package -Pdcg -Ddcg.baseline.dir=/src/demo/run/cheat-baseline
  if [ "$MVN_RC" -ne 0 ] && grep -q 'check-compat (dcg-api-StudentDto).*DCG compatibility failed: \[Field removed: major\]' "$MVN_LOG"; then
    printf '%sBUILD FAILURE%s against main: dcg-api-StudentDto, Field removed: major\n' "$C_RED$C_BLD" "$C_OFF"
  else
    err "expected BUILD FAILURE with Field removed: major (dcg-api-StudentDto)"; bad=1
  fi

  step "5. On GitHub"
  say "  The same change, pushed as a PR (closed, never merged): $CHEAT_PR_URL"
  say "  - Approved schemas are immutable: fail (M api-contracts/iems.dto.StudentDto/v1.json)"
  say "  - Build and Test (with-dcg): fail, Field removed: major (the base schemas come from origin/main)"
  say "  - and api-contracts/ is owned by CODEOWNERS: no merge without the owner's review"

  step "6. Clean up"
  cheat_cleanup
  trap - EXIT INT TERM
  if [ "$(story_git status --porcelain)" = "$status_before" ] && [ "$(story_git branch --show-current)" = "$branch" ]; then
    ok "git status unchanged, back on ${branch:-the detached HEAD}, branch $CHEAT_BRANCH deleted"
  else
    err "git status or the branch changed during cheat:"; story_git status --short >&2; bad=1
  fi
  [ "$bad" -eq 0 ] || exit "$E_CHECK"
}

# ---------------------------------------------------------------------------------------------
# ai

# Its own compose project and host port: the review-mode DCG stores a breaking enrollment v2,
# which must not meet `./demo.sh run`/`check` (they register a compatible enrollment v2 in the
# iems-demo DCG). Same compose files, same images, same demo/.env.
AI_PROJECT=iems-demo-ai
AI_PORT=${DEMO_AI_PORT:-8091}
AI_REVIEW_FILE="$DEMO_DIR/compose.review-mode.yaml"

# ai_dc review|strict ARGS...: docker compose for the ai project (compose reads demo/.env itself).
ai_dc() {
  local mode=$1; shift
  if [ "$mode" = review ]; then
    DCG_HOST_PORT=$AI_PORT docker compose -p "$AI_PROJECT" -f "$COMPOSE_FILE" -f "$AI_REVIEW_FILE" "$@"
  else
    DCG_HOST_PORT=$AI_PORT docker compose -p "$AI_PROJECT" -f "$COMPOSE_FILE" "$@"
  fi
}

ai_down() { # ai_down [-v]
  if [ -f "$ENV_FILE" ]; then
    ai_dc strict down --remove-orphans "$@" >/dev/null 2>&1 || true
  else
    IEMS_JWT_SECRET=unset IEMS_DEMO_ADMIN_PASSWORD=unset DCG_APP_USERNAME=unset DCG_APP_PASSWORD=unset \
      ai_dc strict down --remove-orphans "$@" >/dev/null 2>&1 || true
  fi
}

# ai_publish CONTRACT VERSION WHAT: register SCHEMA; 201 = new, 400 "must be greater" = there.
ai_publish() {
  register_version "$2" "$SCHEMA"
  case $HTTP_STATUS in
    201) ok "$1 $2 stored ($3): HTTP 201" ;;
    400)
      case $(json_str message "$HTTP_BODY") in
        *'must be greater'*) ok "$1 $2 is already there from an earlier run (HTTP 400 \"must be greater\"): fine" ;;
        *) die "$E_CHECK" "registering $1 $2 returned HTTP 400: $(json_str message "$HTTP_BODY")" ;;
      esac ;;
    422) die "$E_CHECK" "DCG refused $1 $2 (HTTP 422): it runs in strict mode, not review mode" ;;
    *) die "$E_CHECK" "registering $1 $2 returned HTTP $HTTP_STATUS: $(json_str message "$HTTP_BODY")" ;;
  esac
}

# A flat JSON number member.
json_num() { printf '%s' "$2" | sed -n "s/.*\"$1\":\([-0-9.Ee+]*\).*/\1/p" | head -n 1; }

pct() { # probability -> percentage text
  awk -v p="$1" 'BEGIN { if (p == "") { print "-"; exit } q = p * 100
    if (q > 0 && q < 0.01) print "<0.01%"; else if (q < 100 && q > 99.99) print ">99.99%"; else printf "%.2f%%\n", q }'
}

# ai_advisory RUN: polls GET /checks/RUN/advisory until HTTP 200 (204 = not ready). Sets HTTP_BODY.
ai_advisory() {
  local t0=$SECONDS
  while :; do
    api GET "/checks/$1/advisory"
    [ "$HTTP_STATUS" = 200 ] && return 0
    case $HTTP_STATUS in 204|404) ;; *) warn "advisory for $1: HTTP $HTTP_STATUS"; return 1 ;; esac
    [ $(( SECONDS - t0 )) -lt "$CHECK_TIMEOUT" ] || { warn "no advisory for $1 after ${CHECK_TIMEOUT}s"; return 1; }
    sleep 1
  done
}

AI_ROWS=''
# ai_check CONTRACT EXPECT: check v1 -> v2, then its advisory; appends one row to AI_ROWS.
ai_check() {
  CONTRACT_ID=$1
  local want=$2 run status breaking adv label agree ps pw pb seeds
  info "POST /checks $CONTRACT_ID v1 -> v2 (BACKWARD), then poll until it is done"
  start_check v1 v2 "demo.sh ai"
  run=$RUN_ID
  wait_check
  status=$CHECK_STATUS
  breaking=$(json_str_array breakingChanges "$HTTP_BODY" | awk '{ printf "%s%s", (NR > 1 ? "; " : ""), $0 }')
  info "run $run: $status; polling GET /checks/$run/advisory until HTTP 200"
  if ai_advisory "$run"; then
    adv=$HTTP_BODY
    label=$(json_str predictionLabel "$adv")
    agree=$(json_str agreement "$adv")
    ps=$(json_num SAFE "$adv"); pw=$(json_num WARNING "$adv"); pb=$(json_num BREAKING "$adv")
    seeds=$(printf '%s' "$adv" | grep -o '"seed":"[0-9]*","label":"[A-Z]*"' | sed 's/.*"label":"\([A-Z]*\)"/\1/' |
      awk '{ printf "%s%s", (NR > 1 ? "/" : ""), $0 }')
  else
    label=PENDING; agree=-; ps=''; pw=''; pb=''; seeds=-
  fi
  AI_ROWS="$AI_ROWS$CONTRACT_ID|$status|$label|$(pct "$ps")|$(pct "$pw")|$(pct "$pb")|${seeds:--}|${agree:--}|${breaking:--}|$run|$want
"
}

ai_strict() {
  section "Strict mode (the default): a breaking version never gets in"
  info "restart dcg WITHOUT compose.review-mode.yaml (contracts.validation.strict-mode=true); data kept"
  ai_dc strict up -d --wait --wait-timeout "$UP_TIMEOUT" dcg ||
    die "$E_UP" "dcg did not become healthy in strict mode (./demo.sh logs is for iems-demo; docker compose -p $AI_PROJECT logs dcg)"
  CONTRACT_ID=iems.enrollment
  SCHEMA=$(awk '/"courseName"[[:space:]]*:/ { skip = 1; next } skip && /}/ { skip = 0; next } !skip { print }' \
    "$FIXTURES/breaking.json")
  info "propose iems.enrollment v3 = v2 without courseName (strict mode compares with the latest version, v2)"
  register_version v3 "$SCHEMA"
  local st=$HTTP_STATUS code msg versions
  code=$(json_str code "$HTTP_BODY")
  msg=$(json_str message "$HTTP_BODY")
  versions=$(list_versions | tr '\n' ' ')
  if [ "$st" = 422 ] && ! printf '%s' "$versions" | grep -qw v3; then
    printf '%sREJECTED%s  HTTP 422 %s: %s\n' "$C_RED$C_BLD" "$C_OFF" "$code" "$msg"
    ok "v3 was not stored: versions are ${versions% }"
  else
    die "$E_CHECK" "expected HTTP 422 and no v3; got HTTP $st, versions $versions"
  fi
  say "  DCG stays in strict mode now. The next ./demo.sh ai switches it back to review mode."
}

# shellcheck disable=SC2120  # the tour calls it with no arguments
cmd_ai() {
  local strict=0 a
  for a in "$@"; do
    case $a in
      --strict) strict=1 ;;
      *) die "$E_USAGE" "usage: ./demo.sh ai [--strict]" ;;
    esac
  done
  [ -f "$ENV_FILE" ] || die "$E_NOTUP" "demo/.env not found: run ./demo.sh up (or prepare) first"
  command -v curl >/dev/null 2>&1 || die "$E_PREFLIGHT" "curl is required for ai"
  preflight_docker >/dev/null
  DCG_URL="http://127.0.0.1:$AI_PORT"
  load_dcg_creds

  section "AI advisory next to DCG's decision (manual demo step 8, review mode)"
  say "  DCG (review mode: strict mode off, so a breaking version is stored as a proposal) and the AI"
  say "  model, in their own compose project $AI_PROJECT. DCG UI: $DCG_URL/ui (sign in: ./demo.sh creds)"
  if ! ai_dc review up -d --wait --wait-timeout "$UP_TIMEOUT" dcg dcgaimodel; then
    die "$E_UP" "dcg / dcgaimodel did not become healthy (docker compose -p $AI_PROJECT ps; port $AI_PORT free? DEMO_AI_PORT=...)"
  fi
  ok "dcg (review mode) and dcgaimodel are healthy; DCG on $DCG_URL"

  step "Publish: compatible scholarship v2, breaking enrollment v2"
  CONTRACT_ID=iems.scholarship
  compatible_schema
  ai_publish iems.scholarship v2 "v1 plus the optional field sourceSystem: compatible"
  CONTRACT_ID=iems.enrollment
  SCHEMA=$(cat "$FIXTURES/breaking.json")
  ai_publish iems.enrollment v2 "studentId integer -> string: breaking"

  step "Two checks, v1 -> v2"
  AI_ROWS=''
  ai_check iems.scholarship PASS
  ai_check iems.enrollment FAIL

  step "DCG decides; the AI model advises"
  local c st lb s w b sd ag bc run want bad=0 col
  printf '  %-17s %-5s %-9s %-8s %-8s %-8s %-27s %-10s %s\n' CONTRACT DCG AI 'P(SAFE)' 'P(WARN)' 'P(BREAK)' 'SEEDS (3)' 'AI vs DCG' 'BREAKING CHANGES (DCG)'
  while IFS='|' read -r c st lb s w b sd ag bc run want; do
    [ -n "$c" ] || continue
    case $ag in AGREES) col=$C_GRN ;; DISAGREES) col=$C_RED ;; *) col=$C_YEL ;; esac
    if [ "$st" = PASS ]; then st="$C_GRN${C_BLD}PASS$C_OFF "; else st="$C_RED${C_BLD}$st$C_OFF "; fi
    printf '  %-17s %s %-9s %-8s %-8s %-8s %-27s %s%-10s%s %s\n' "$c" "$st" "$lb" "$s" "$w" "$b" "$sd" "$col" "$ag" "$C_OFF" "$bc"
  done <<EOF_ROWS
$AI_ROWS
EOF_ROWS
  say ""
  while IFS='|' read -r c st lb s w b sd ag bc run want; do
    [ -n "$c" ] || continue
    say "  $c: $DCG_URL/ui/checks/$run"
    [ "$st" = "$want" ] || { err "$c: DCG decided $st, expected $want"; bad=1; }
  done <<EOF_ROWS
$AI_ROWS
EOF_ROWS
  say "  The model is advisory only: DCG's PASS / FAIL stands either way."
  [ "$bad" -eq 0 ] || exit "$E_CHECK"

  [ "$strict" -eq 0 ] || ai_strict
}

# ---------------------------------------------------------------------------------------------
# tour

# id|title|what this shows|[Spring]|[TOC]|[8051]   (each note was checked against the code it names)
TOUR_CHAPTERS='status|Where we start|Which demo containers run, and whether they are healthy, before anything else.|Compose health checks call Spring Boot Actuator: curl /actuator/health on IEMS and on DCG.|Each container is a small state machine: starting -> healthy or unhealthy, driven by the probe.|A power-on self test: read the status register before driving any peripheral.
story|The compile story|The same rename built without DCG (BUILD SUCCESS, data silently lost) and with it (BUILD FAILURE).|-Pdcg: check-compat runs at the validate phase, victools at process-classes; the starter loads via AutoConfiguration.imports.|The object schema is open, so {"purpose":...} is still in the language: accepted syntax, lost meaning.|Firmware moved a register; the old driver still writes the old address. The write succeeds and goes nowhere.
challenge|Challenge: let the panel break it|Anyone edits a DTO or a candidate contract; the -Pdcg build decides.|victools reads the compiled DTO classes at process-classes; Jakarta @NotNull becomes "required" in the schema.|BACKWARD ~ L(v1) ⊆ L(v2); @NotNull gives the witness {} in L(v1) \ L(v2). DCG is a decider: it always halts, PASS or FAIL.|A compile error is the assembler rejecting a symbol; DCG checks the pin-out against the datasheet.
cheat|Cheating: edit the approved schema too|Editing the DTO AND its approved schema passes locally, and fails against main and on GitHub.|-Ddcg.baseline.dir on the command line overrides the pom property of the same name (user properties win).|A decider for L(v1) ⊆ L(v2) is only as good as its v1: take v1 from main, never from the branch under test.|Patching your copy of the datasheet to match the bug; the vendor'"'"'s masked-ROM copy (main) still disagrees.
ai|AI advisory next to DCG|DCG decides PASS / FAIL; an AI model (3 seeds) independently says SAFE / WARNING / BREAKING, as advice only.|CONTRACTS_VALIDATION_STRICT_MODE=false binds to contracts.validation.strict-mode (relaxed binding) for review mode.|DCG = decider, AI = probabilistic classifier (3-seed ensemble); a check run is an FSM QUEUED -> RUNNING -> PASS or FAIL.|500 ms model timeout = watchdog; poll /advisory 204 -> 200 = status flag; 100-slot queue that rejects = FIFO overflow.
run|The presenter walkthrough|Health, Newman API tests, DCG CLI, service check with the AI table, strict mode, fail-open.|DCG uses Spring Security basic auth (writes need the WRITER role); IEMS uses JWT bearer tokens.|Strict mode keeps the invariant "each stored version is compatible with the latest": HTTP 422 rejects the rest.|Fail-open: the model is off, its call fails, the main loop (DCG'"'"'s PASS / FAIL) runs on; SHA-256 at model load = ROM checksum.'

tour_card() { # tour_card N TOTAL TITLE WHAT SPRING TOC I8051
  printf '\n%s%s+%s+%s\n' "$C_BLD" "$C_BLU" '----------------------------------------------------------------------------------------------' "$C_OFF"
  printf '%s%s| Chapter %s/%s: %s%s\n' "$C_BLD" "$C_BLU" "$1" "$2" "$3" "$C_OFF"
  printf '%s%s+%s+%s\n' "$C_BLD" "$C_BLU" '----------------------------------------------------------------------------------------------' "$C_OFF"
  say "  What this shows: $4"
  printf '  %s[Spring]%s %s\n' "$C_GRN" "$C_OFF" "$5"
  printf '  %s[TOC]%s    %s\n' "$C_YEL" "$C_OFF" "$6"
  printf '  %s[8051]%s   %s\n' "$C_RED" "$C_OFF" "$7"
}

cmd_tour() {
  local pause=1 a
  for a in "$@"; do
    case $a in
      --no-pause) pause=0 ;;
      *) die "$E_USAGE" "usage: ./demo.sh tour [--no-pause]" ;;
    esac
  done
  if [ ! -t 0 ] || [ ! -t 1 ]; then pause=0; fi
  local opt=''
  [ "$pause" -eq 1 ] || opt=--no-pause

  local t_all=$SECONDS total n=0 id title what sp toc i51 ans rc t0 res rows='' bad=0
  total=$(printf '%s\n' "$TOUR_CHAPTERS" | wc -l | tr -d ' ')
  section "Tour: IEMS + DCG + the AI model, start to finish"
  while IFS='|' read -r id title what sp toc i51 <&3; do
    n=$(( n + 1 ))
    tour_card "$n" "$total" "$title" "$what" "$sp" "$toc" "$i51"
    ans=''
    if [ "$id" = challenge ] && [ "$pause" -eq 0 ]; then
      ans=s
      say "  (interactive: skipped with --no-pause)"
    elif [ "$pause" -eq 1 ]; then
      if [ "$id" = challenge ]; then
        printf '%sPress Enter to start, s to skip:%s ' "$C_BLD" "$C_OFF"
      else
        printf '%sPress Enter to start:%s ' "$C_BLD" "$C_OFF"
      fi
      read -r ans || ans=''
    fi
    case $ans in
      s|S) rows="$rows$n|$title|SKIPPED|-
"; continue ;;
    esac
    t0=$SECONDS
    rc=0
    # shellcheck disable=SC2119  # no arguments on purpose
    case $id in
      status) ( cmd_status ) || rc=$? ;;
      story) ( cmd_story ${opt:+"$opt"} ) || rc=$? ;;
      challenge) ( cmd_challenge ) || rc=$? ;;
      cheat) ( cmd_cheat ) || rc=$? ;;
      ai) ( cmd_ai ) || rc=$? ;;
      run) ( cmd_run ${opt:+"$opt"} ) || rc=$? ;;
    esac
    if [ "$rc" -eq 0 ]; then res=OK
    elif [ "$id" = status ] && [ "$rc" -eq "$E_NOTUP" ]; then res='OK (not up yet; run starts it)'
    else res="FAIL (exit $rc)"; bad=1; fi
    rows="$rows$n|$title|$res|$(( SECONDS - t0 ))s
"
  done 3<<TOUR_EOF
$TOUR_CHAPTERS
TOUR_EOF

  section "Tour summary"
  printf '  %-2s %-40s %-32s %s\n' '#' CHAPTER RESULT TIME
  printf '%s' "$rows" | while IFS='|' read -r n title res dt; do
    [ -n "$n" ] || continue
    printf '  %-2s %-40s %-32s %s\n' "$n" "$title" "$res" "$dt"
  done
  say "  total $(elapsed "$t_all")"
  if [ "$bad" -ne 0 ]; then err "a chapter failed (see above)"; exit "$E_CHECK"; fi
  ok "every chapter ran"
}
