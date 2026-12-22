# shellcheck shell=bash
# Sourced by demo.sh (after demo/story.sh): ./demo.sh challenge.
# "Let the panel break it": someone picks a DTO or a candidate event contract, edits it in their
# editor, and the -Pdcg build (the same pinned Maven container and iems-story-m2 volume as the
# story, offline) says whether DCG lets the change through.
#
# Editable: src/main/java/com/iems/model/dto/*.java and contracts/*/candidate.json.
# Approved (refused here, they change only through an owner-reviewed PR): contracts/*/v*.json,
# api-contracts/**, runtime-contracts/**.
#
# The edits are always reverted: on "Undo? Y", and for every file touched when the challenge ends,
# on Ctrl-C and on exit. A file with local changes from before is refused, and at the end
# `git status` must be what it was before.
#
# Non-interactive mode (tests, CI): DEMO_CHALLENGE_FILE=<part of a file name> runs one round with
# no prompts (the change is undone). DEMO_CHALLENGE_EXPECT=success|dcg|compile makes a different
# verdict exit 6. DEMO_CHALLENGE_FZF=0 never uses fzf. EDITOR is any command that takes the file
# as its last argument, e.g. a sed script.

CHALLENGE_CONTAINER=iems-challenge-mvn
CHALLENGE_LOG="$STORY_RUN_DIR/challenge-mvn.log"
CHALLENGE_TOUCHED=''   # files this challenge may have changed, one per line
CHALLENGE_GUARDED=0
CHALLENGE_VERDICT=''   # success | dcg | compile | other | nochange
CHALLENGE_BATCH=0      # 1 = DEMO_CHALLENGE_FILE given: no prompts

# Not offered: the DTOs the pom's schema generator excludes (DCG does not check them).
CHALLENGE_UNCHECKED='src/main/java/com/iems/model/dto/ApiResponse.java
src/main/java/com/iems/model/dto/PageResponse.java
src/main/java/com/iems/model/dto/SchoolRequestDTO.java'
challenge_editable() {
  story_git ls-files -- 'src/main/java/com/iems/model/dto/*.java' 'contracts/*/candidate.json' |
    grep -vxF -- "$CHALLENGE_UNCHECKED" || true
}
challenge_approved() {
  story_git ls-files -- 'contracts/*/v*.json' 'api-contracts/' 'runtime-contracts/'
}

# Case-insensitive substring match of $1 against the list on stdin (no regex, no glob).
challenge_match() {
  awk -v q="$1" 'BEGIN { q = tolower(q) } index(tolower($0), q) { print }'
}

challenge_fzf_ok() {
  [ "${DEMO_CHALLENGE_FZF:-1}" != 0 ] && command -v fzf >/dev/null 2>&1
}

challenge_governance() {
  printf '%sREFUSED%s %s is an approved contract: it changes only through a PR reviewed by its owner (CODEOWNERS), not in a challenge.\n' \
    "$C_YEL$C_BLD" "$C_OFF" "$1"
}

# challenge_classify QUERY: sets PICK_MATCHES (editable matches) and PICK_APPROVED (approved
# matches, only looked at when no editable file matches). fzf --filter when fzf is installed.
PICK_MATCHES=''
PICK_APPROVED=''
challenge_classify() {
  if challenge_fzf_ok; then
    PICK_MATCHES=$(challenge_editable | fzf --filter="$1" --exact -i || true)
    PICK_APPROVED=$(challenge_approved | fzf --filter="$1" --exact -i || true)
  else
    PICK_MATCHES=$(challenge_editable | challenge_match "$1")
    PICK_APPROVED=$(challenge_approved | challenge_match "$1")
  fi
}

count_lines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }

# Keys typed while the editor or the build ran sit in the terminal's input queue and would answer
# the next prompt (an Enter during the build used to answer "Undo?" and then "Another?").
# Drop them before each prompt: TTY only, and without bash 4's read -t 0 (macOS has bash 3.2).
challenge_flush_input() {
  [ -t 0 ] || return 0
  local saved
  saved=$(stty -g 2>/dev/null) || return 0
  stty -icanon min 0 time 0 2>/dev/null || return 0
  cat >/dev/null 2>&1 || true
  stty "$saved" 2>/dev/null || true
}

# challenge_prompt TEXT: flush, print TEXT (no newline), read one line into LINE with spaces and
# tabs trimmed at both ends (default IFS). False on Ctrl-D (end of input). The flush comes before
# the prompt, so an answer typed after the prompt appears is never dropped.
LINE=''
challenge_prompt() {
  challenge_flush_input
  printf '%s' "$1"
  LINE=''
  read -r LINE || return 1
}

# challenge_pick: sets PICKED (a path relative to the checkout), or returns 1 (q / Ctrl-D).
# An empty line never quits: it asks again.
PICKED=''
challenge_pick() {
  PICKED=''
  local q n
  if [ "$CHALLENGE_BATCH" -eq 1 ]; then
    q=$DEMO_CHALLENGE_FILE
    say "Type part of a file name: $q"
    challenge_classify "$q"
    n=$(count_lines "$PICK_MATCHES")
    if [ "$n" -eq 1 ]; then PICKED=$PICK_MATCHES; return 0; fi
    if [ "$n" -eq 0 ] && [ -n "$PICK_APPROVED" ]; then
      challenge_governance "$(printf '%s\n' "$PICK_APPROVED" | head -n 1)"
      CHALLENGE_VERDICT=refused
      return 1
    fi
    if [ "$n" -eq 0 ]; then err "no editable file matches '$q'"; else
      err "'$q' matches $n files; DEMO_CHALLENGE_FILE must match exactly one:"
      printf '%s\n' "$PICK_MATCHES" | sed 's/^/      /' >&2
    fi
    exit "$E_USAGE"
  fi

  if [ -t 0 ] && [ -t 1 ] && challenge_fzf_ok; then
    while :; do
      challenge_flush_input
      PICKED=$({ challenge_editable; challenge_approved; } |
        fzf --prompt='Type part of a file name> ' --exact -i --height=50% --reverse \
          --header='DTOs and candidate contracts are editable; approved versions are not. Esc quits.') || return 1
      [ -n "$PICKED" ] || return 1
      if challenge_approved | grep -qxF -- "$PICKED"; then challenge_governance "$PICKED"; continue; fi
      return 0
    done
  fi

  local i line more=''
  while :; do
    if [ -n "$more" ]; then
      q=$more   # typed at the number prompt: narrow the list
      more=''
    else
      challenge_prompt "${C_BLD}Type part of a file name${C_OFF} (e.g. ScholarshipDto, enrollment; q = quit): " ||
        { say ""; return 1; }
      q=$LINE
    fi
    case $q in
      '') continue ;;
      q|Q) return 1 ;;
    esac
    challenge_classify "$q"
    n=$(count_lines "$PICK_MATCHES")
    if [ "$n" -eq 0 ]; then
      if [ -n "$PICK_APPROVED" ]; then
        challenge_governance "$(printf '%s\n' "$PICK_APPROVED" | head -n 1)"
      else
        say "  no editable file matches '$q'; editable: DTOs in src/main/java/com/iems/model/dto/, contracts/*/candidate.json"
      fi
      continue
    fi
    if [ "$n" -eq 1 ]; then PICKED=$PICK_MATCHES; say "  -> $PICKED"; return 0; fi
    say "  $n files match, pick a number:"
    i=0
    while IFS= read -r line; do i=$(( i + 1 )); printf '  %2d) %s\n' "$i" "$line"; done <<EOF_M
$PICK_MATCHES
EOF_M
    while :; do
      challenge_prompt 'Number (or type more of the name; q = quit): ' || { say ""; return 1; }
      q=$LINE
      case $q in
        '') continue ;;
        q|Q) return 1 ;;
        *[!0-9]*) more=$q; break ;;
        *) if [ "$q" -ge 1 ] && [ "$q" -le "$n" ]; then
             PICKED=$(printf '%s\n' "$PICK_MATCHES" | sed -n "${q}p"); say "  -> $PICKED"; return 0
           fi
           say "  pick 1-$n" ;;
      esac
    done
  done
}

# The editor command: $EDITOR (run by sh like git does, so it may have arguments), else
# `code --wait`, else nano. A bare `code` gets --wait, or it would return at once.
challenge_editor() {
  if [ -n "${EDITOR:-}" ]; then
    case $EDITOR in code|code-insiders) printf '%s --wait' "$EDITOR" ;; *) printf '%s' "$EDITOR" ;; esac
  elif command -v code >/dev/null 2>&1; then printf 'code --wait'
  else printf 'nano'
  fi
}

challenge_touch() {
  printf '%s\n' "$CHALLENGE_TOUCHED" | grep -qxF -- "$1" && return 0
  CHALLENGE_TOUCHED="$CHALLENGE_TOUCHED$1
"
}

challenge_restore() { # challenge_restore FILE
  story_git checkout -- "$1" 2>/dev/null || true
}

challenge_restore_all() {
  local f
  while IFS= read -r f; do
    if [ -n "$f" ]; then challenge_restore "$f"; fi
  done <<EOF_T
$CHALLENGE_TOUCHED
EOF_T
}

challenge_on_exit() {
  [ "$CHALLENGE_GUARDED" -eq 1 ] || return 0
  CHALLENGE_GUARDED=0
  docker rm -f "$CHALLENGE_CONTAINER" >/dev/null 2>&1 || true
  challenge_restore_all
  if [ -n "$CHALLENGE_TOUCHED" ]; then
    printf '%s-->%s the challenge edits are reverted (as in git HEAD)\n' "$C_BLU" "$C_OFF" >&2
  fi
  return 0
}
challenge_interrupted() {
  printf '\n' >&2
  challenge_on_exit
  exit 130
}

# challenge_build: mvn clean package -Pdcg in the story's container, offline; sets
# CHALLENGE_VERDICT and prints the short verdict.
challenge_build() {
  show_cmd "mvn -o -B -ntp clean package -Pdcg -DskipTests"
  info "in $MAVEN_IMAGE, --network none, ~/.m2 = volume $STORY_M2_VOLUME (tests skipped here to keep it fast; CI runs them)"
  mkdir -p "$STORY_RUN_DIR"
  local rc=0 t0=$SECONDS
  docker rm -f "$CHALLENGE_CONTAINER" >/dev/null 2>&1 || true
  # shellcheck disable=SC2016  # expands in the container
  docker run --rm --name "$CHALLENGE_CONTAINER" --network none -v "$ROOT:/src" -v "$STORY_M2_VOLUME:/root/.m2" -w /src \
    -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" --entrypoint sh "$MAVEN_IMAGE" -c \
    'mvn "$@"; rc=$?; if [ -d target ]; then chown -R "$HOST_UID:$HOST_GID" target; fi; exit $rc' \
    sh -o -B -ntp clean package -Pdcg -DskipTests >"$CHALLENGE_LOG" 2>&1 || rc=$?
  local passed id msg
  passed=$(grep -c 'DCG local compatibility: PASS' "$CHALLENGE_LOG" || true)
  if [ "$rc" -eq 0 ] && grep -q 'BUILD SUCCESS' "$CHALLENGE_LOG"; then
    CHALLENGE_VERDICT=success
    printf '%s✓ BUILD SUCCESS%s  not a breaking change: %s DCG checks passed\n' "$C_GRN$C_BLD" "$C_OFF" "$passed"
  elif grep -q 'DCG compatibility failed: ' "$CHALLENGE_LOG"; then
    CHALLENGE_VERDICT=dcg
    id=$(grep -m 1 'DCG compatibility failed: ' "$CHALLENGE_LOG" | sed -n 's/.*check-compat (\([^)]*\)).*/\1/p')
    msg=$(grep -m 1 -o 'DCG compatibility failed: .*' "$CHALLENGE_LOG" | sed 's/ -> \[Help 1\]$//')
    printf '%s✗ BUILD FAILURE%s  DCG check %s\n' "$C_RED$C_BLD" "$C_OFF" "${id:-?}"
    say "  $msg"
    say "  No jar was built: this change would break a consumer of an approved contract."
  elif grep -q 'COMPILATION ERROR' "$CHALLENGE_LOG"; then
    CHALLENGE_VERDICT=compile
    printf '%s✗ compile error (not DCG)%s: fix the callers or use IDE rename\n' "$C_YEL$C_BLD" "$C_OFF"
    say "  $(grep -m 1 '^\[ERROR\] /src/' "$CHALLENGE_LOG" | sed 's#^\[ERROR\] /src/#[ERROR] #')"
  else
    CHALLENGE_VERDICT=other
    printf '%s✗ BUILD FAILURE%s (not a DCG check)\n' "$C_RED$C_BLD" "$C_OFF"
    say "  $(grep -m 1 '^\[ERROR\]' "$CHALLENGE_LOG" || echo '(no [ERROR] line)')"
  fi
  say "  exit $rc, $(elapsed "$t0")  (log: demo/run/challenge-mvn.log)"
}

# ask PROMPT DEFAULT(y|n): true for yes. Batch mode and end of input take the default.
challenge_ask() {
  local a
  if [ "$CHALLENGE_BATCH" -eq 1 ]; then [ "$2" = y ]; return; fi
  challenge_prompt "$C_BLD$1$C_OFF " || { say ""; LINE=''; }
  a=$LINE
  case ${a:-$2} in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# One round. Returns 1 when the person quits at the picker.
challenge_round() {
  local file editor
  while :; do
    challenge_pick || return 1
    file=$PICKED
    # A file this challenge already changed (kept after "Undo? n") may be picked again.
    if ! printf '%s\n' "$CHALLENGE_TOUCHED" | grep -qxF -- "$file" &&
       ! story_git diff --quiet HEAD -- "$file"; then
      err "$file has local changes from before the challenge; commit or stash them first"
      [ "$CHALLENGE_BATCH" -eq 0 ] || exit "$E_PREFLIGHT"
      continue
    fi
    break
  done
  challenge_touch "$file"

  editor=$(challenge_editor)
  show_cmd "$editor $file"
  info "edit, save and close the file to continue"
  sh -c "$editor \"\$1\"" editor "$ROOT/$file" || warn "the editor exited with an error; checking the file anyway"

  show_cmd "git diff $file"
  if story_git diff --quiet HEAD -- "$file"; then
    say "  (no change)"
    CHALLENGE_VERDICT=nochange
    return 0
  fi
  if [ -n "$C_OFF" ]; then story_git --no-pager diff --color=always HEAD -- "$file"
  else story_git --no-pager diff --color=never HEAD -- "$file"; fi

  challenge_build

  if challenge_ask "Undo the change? [Y/n]" y; then
    challenge_restore "$file"
    story_git diff --quiet HEAD -- "$file" && ok "undone: $file is as in git HEAD"
  else
    info "kept for now; every challenge edit is undone when the challenge ends"
  fi
  return 0
}

cmd_challenge() {
  [ $# -eq 0 ] || die "$E_USAGE" "usage: ./demo.sh challenge   (non-interactive: DEMO_CHALLENGE_FILE=<name> ./demo.sh challenge)"
  [ -z "${DEMO_CHALLENGE_FILE:-}" ] || CHALLENGE_BATCH=1
  command -v git >/dev/null 2>&1 || die "$E_PREFLIGHT" "git is required for challenge"
  story_git rev-parse --git-dir >/dev/null 2>&1 || die "$E_PREFLIGHT" "the challenge needs a git checkout of IEMS"
  docker image inspect "$MAVEN_IMAGE" >/dev/null 2>&1 || die "$E_NOTUP" "the image $MAVEN_IMAGE is not here: run ./demo.sh prepare first"
  story_m2_ready || die "$E_NOTUP" "the Maven volume $STORY_M2_VOLUME is not prepared for this checkout: run ./demo.sh prepare"

  local status_before
  status_before=$(story_git status --porcelain)
  CHALLENGE_GUARDED=1
  trap challenge_on_exit EXIT
  trap challenge_interrupted INT TERM

  section "Challenge: let the panel break it"
  say "  Edit a DTO (src/main/java/com/iems/model/dto/) or a candidate event contract"
  say "  (contracts/*/candidate.json); the build with DCG (-Pdcg) decides. Approved versions"
  say "  (contracts/*/v*.json, api-contracts/, runtime-contracts/) are refused. Every edit is undone."
  say ""
  say "  Suggested changes that reach DCG:"
  say "    1. contracts/iems.enrollment/candidate.json: change a \"type\" (studentId \"integer\" -> \"string\")"
  say "    2. a DTO: @NotNull on an existing field (StudentDto: @NotNull private String major;)"
  say "    3. a DTO: @JsonProperty(\"yearOfStudy\") on a field: a rename on the wire (StudentDto currentYear)"
  say "  Plain renames/deletes/type changes in Java usually stop at the compiler first."
  if [ "$CHALLENGE_BATCH" -eq 0 ] && [ -t 0 ] && [ -t 1 ] && challenge_fzf_ok; then
    info "fzf found: type to filter, Enter to pick, Esc to quit"
  fi

  while :; do
    say ""
    challenge_round || break
    [ "$CHALLENGE_BATCH" -eq 0 ] || break
    challenge_ask "Another challenge? [y/N]" n || break
  done

  challenge_on_exit
  trap - EXIT INT TERM
  if [ "$(story_git status --porcelain)" = "$status_before" ]; then
    ok "git status: unchanged by the challenge"
  else
    err "git status changed during the challenge:"
    story_git status --short >&2
    exit "$E_CHECK"
  fi
  if [ -n "${DEMO_CHALLENGE_EXPECT:-}" ] && [ "$CHALLENGE_VERDICT" != "$DEMO_CHALLENGE_EXPECT" ]; then
    die "$E_CHECK" "verdict ${CHALLENGE_VERDICT:-none}, expected $DEMO_CHALLENGE_EXPECT"
  fi
}
