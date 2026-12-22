#!/usr/bin/env bash
# Tests for ./demo.sh challenge, non-interactive (DEMO_CHALLENGE_FILE) and through the plain
# picker loop (answers on stdin). EDITOR is a sed script, so nothing waits for a person.
# Needs ./demo.sh prepare first. Runs the fzf cases too when fzf is installed, and the TTY cases
# (a real pseudo-terminal) when expect is installed; CI installs both. TTY_BASH=/bin/bash runs
# the TTY cases with macOS's bash 3.2.
#
#   scripts/dev/test-challenge.sh            every case
#   scripts/dev/test-challenge.sh quick      no builds: picker, refusals, Ctrl-C, local changes
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT" || exit 1
export NO_COLOR=1
OUT=$(mktemp -d "${TMPDIR:-/tmp}/challenge-test.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
MODE=${1:-all}
PASS=0
FAIL=0
STATUS_BEFORE=$(git status --porcelain)

DTO=src/main/java/com/iems/model/dto
SCHOOL=$DTO/SchoolDto.java
STUDENT=$DTO/StudentDto.java
ENROLL=contracts/iems.enrollment/candidate.json

# The editor: apply $SED_EXPR to the file (portable: no sed -i, which differs on macOS and Linux).
# shellcheck disable=SC2016  # expands when the challenge runs the editor
SED_EDITOR='f() { sed -e "$SED_EXPR" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }; f'

result() { # result OK|FAIL NAME [detail]
  if [ "$1" = OK ]; then PASS=$((PASS + 1)); printf 'ok    %s\n' "$2"
  else FAIL=$((FAIL + 1)); printf 'FAIL  %s %s\n' "$2" "${3:-}"; fi
}

clean_after() { # the checkout must be as before every case
  if [ "$(git status --porcelain)" != "$STATUS_BEFORE" ]; then
    git status --short
    git checkout -- "$SCHOOL" "$STUDENT" "$ENROLL" 2>/dev/null
    return 1
  fi
}

# case NAME QUERY EXPECTED-VERDICT EXPECTED-RC GREP SED-EXPR [extra env...]
run_case() {
  local name=$1 query=$2 want=$3 want_rc=$4 pattern=$5 expr=$6 rc=0
  shift 6
  SED_EXPR=$expr EDITOR=$SED_EDITOR DEMO_CHALLENGE_FILE=$query DEMO_CHALLENGE_EXPECT=$want \
    env "$@" ./demo.sh challenge > "$OUT/$name.txt" 2>&1 || rc=$?
  if [ "$rc" -ne "$want_rc" ]; then result FAIL "$name" "(exit $rc, expected $want_rc)"; tail -n 15 "$OUT/$name.txt"; clean_after; return; fi
  if [ -n "$pattern" ] && ! grep -qE -- "$pattern" "$OUT/$name.txt"; then
    result FAIL "$name" "(no line matching: $pattern)"; tail -n 15 "$OUT/$name.txt"; clean_after; return
  fi
  if ! clean_after; then result FAIL "$name" "(git status changed)"; return; fi
  result OK "$name"
  [ "${SHOW:-1}" = 0 ] || grep -E '^(✓|✗|  DCG|  \[ERROR\]|REFUSED|ERROR)' "$OUT/$name.txt" | sed 's/^/        /'
}

# Fully qualified annotations, so no import lines are needed.
JP=com.fasterxml.jackson.annotation
NN=jakarta.validation.constraints.NotNull

builds() {
  # SchoolDto: edits a developer makes by hand, without fixing the callers.
  run_case school-rename schooldto compile 0 'compile error \(not DCG\)' \
    's/^    private String website;/    private String homepage;/' DEMO_CHALLENGE_FZF=0
  run_case school-delete schooldto compile 0 'compile error \(not DCG\)' \
    '/^    private String website;/d' DEMO_CHALLENGE_FZF=0
  run_case school-type schooldto compile 0 'compile error \(not DCG\)' \
    's/^    private Integer establishedYear;/    private String establishedYear;/' DEMO_CHALLENGE_FZF=0
  run_case school-notnull schooldto dcg 0 'DCG check dcg-api-SchoolDto' \
    "s/^    private String city;/    @$NN private String city;/" DEMO_CHALLENGE_FZF=0
  run_case school-new-optional schooldto success 0 'BUILD SUCCESS  not a breaking change: [0-9]+ DCG checks passed' \
    's/^    private String website;/    private String website;\
    private String motto;\
    public String getMotto() { return motto; }\
    public void setMotto(String motto) { this.motto = motto; }/' DEMO_CHALLENGE_FZF=0

  # StudentDto: the same kinds of change on the wire, where Java still compiles.
  run_case student-rename studentdto dcg 0 'DCG check dcg-api-StudentDto' \
    "s/^    private Integer currentYear;/    @$JP.JsonProperty(\"yearOfStudy\") private Integer currentYear;/" DEMO_CHALLENGE_FZF=0
  run_case student-delete studentdto dcg 0 'DCG check dcg-api-StudentDto' \
    "s/^    private String gender;/    @$JP.JsonIgnore private String gender;/" DEMO_CHALLENGE_FZF=0
  # Double -> String for gpa with its getter and setter: the callers (StudentService) break first.
  # (A Jackson-only type change such as @JsonFormat(shape = STRING) is not seen by the schema
  # generator: BUILD SUCCESS. The candidate-breaking case below is the type change DCG catches.)
  run_case student-type studentdto compile 0 'compile error \(not DCG\)' \
    's/Double gpa/String gpa/; s/public Double getGpa/public String getGpa/' DEMO_CHALLENGE_FZF=0
  run_case student-notnull studentdto dcg 0 'DCG check dcg-api-StudentDto' \
    "s/^    private String major;/    @$NN private String major;/" DEMO_CHALLENGE_FZF=0
  run_case student-new-optional studentdto success 0 'BUILD SUCCESS' \
    's/^    private String major;/    private String major;\
    private String nickname;\
    public String getNickname() { return nickname; }\
    public void setNickname(String nickname) { this.nickname = nickname; }/' DEMO_CHALLENGE_FZF=0

  # contracts/*/candidate.json
  run_case candidate-breaking enrollment/cand dcg 0 'DCG check dcg-iems-enrollment' \
    '/"studentId"/,/}/s/"integer"/"string"/' DEMO_CHALLENGE_FZF=0
  run_case candidate-compatible enrollment/cand success 0 'BUILD SUCCESS' \
    's/^  "properties": {/  "properties": {\
    "sourceSystem": { "type": "string" },/' DEMO_CHALLENGE_FZF=0

  if command -v fzf >/dev/null 2>&1; then
    # fzf --exact: space-separated terms all have to match ("enrollment cand").
    run_case fzf-candidate-breaking 'enrollment cand' dcg 0 'DCG check dcg-iems-enrollment' \
      '/"studentId"/,/}/s/"integer"/"string"/'
    run_case fzf-student-notnull StudentDto dcg 0 'DCG check dcg-api-StudentDto' \
      "s/^    private String major;/    @$NN private String major;/"
  else
    echo "skip  fzf build case (fzf not installed)"
  fi
}

# --- TTY cases: the plain picker on a real pseudo-terminal, driven by expect. TTY_BASH picks the
# bash (macOS: /bin/bash 3.2). Each body is Tcl between a common start and end; `want TEXT` waits
# for TEXT (exit 90 on timeout, 91 on end of output), `none TEXT SECS` fails if TEXT shows up.
# tty_case NAME GREP EDITOR BODY
tty_case() {
  local name=$1 pattern=$2 editor=$3 body=$4 rc=0
  cat > "$OUT/$name.exp" <<'EOF_EXP'
set timeout 300
proc want {pat} {
  expect {
    -exact $pat {}
    timeout { puts "\n<<TIMEOUT waiting for: $pat>>"; exit 90 }
    eof { puts "\n<<END OF OUTPUT waiting for: $pat>>"; exit 91 }
  }
}
proc none {pat secs} {
  set timeout $secs
  expect {
    -exact $pat { puts "\n<<UNEXPECTED: $pat>>"; exit 92 }
    timeout {}
  }
  set timeout 300
}
set NAME "file name (e.g. ScholarshipDto, enrollment; q = quit): "
set NUM "Number (or type more of the name; q = quit): "
spawn env NO_COLOR=1 DEMO_CHALLENGE_FZF=0 EDITOR=$env(TTY_EDITOR) $env(TTY_BASH) ./demo.sh challenge
EOF_EXP
  printf '%s\n' "$body" >> "$OUT/$name.exp"
  cat >> "$OUT/$name.exp" <<'EOF_EXP'
expect eof
lassign [wait] pid sid oserr value
exit $value
EOF_EXP
  TTY_EDITOR=$editor TTY_BASH=${TTY_BASH:-bash} expect -f "$OUT/$name.exp" > "$OUT/$name.txt" 2>&1 || rc=$?
  tr -d '\r' < "$OUT/$name.txt" > "$OUT/$name.clean"
  if [ "$rc" -ne 0 ]; then result FAIL "$name" "(exit $rc)"; tail -n 20 "$OUT/$name.clean"; clean_after; return; fi
  if ! grep -qE -- "$pattern" "$OUT/$name.clean"; then
    result FAIL "$name" "(no line matching: $pattern)"; tail -n 20 "$OUT/$name.clean"; clean_after; return
  fi
  if ! clean_after; then result FAIL "$name" "(git status changed)"; return; fi
  result OK "$name"
}

# shellcheck disable=SC2016  # the bodies are Tcl: $NAME / $NUM are expect variables
tty_quick() {
  if ! command -v expect >/dev/null 2>&1; then echo "skip  TTY cases (expect not installed)"; return; fi
  # School (with spaces and a Tab around it) -> "2 files match" + list -> 1 -> editor -> done.
  tty_case tty-school-list 'Another challenge' true '
want $NAME
send "  School\t \r"
want "2 files match, pick a number:"
want "1) src/main/java/com/iems/model/dto/SchoolDto.java"
want "2) src/main/java/com/iems/model/dto/SchoolResponseDTO.java"
want $NUM
send "1\r"
want "-> src/main/java/com/iems/model/dto/SchoolDto.java"
want "(no change)"
want "Another challenge? \[y/N\]"
send "\r"
want "git status: unchanged by the challenge"'
  # ApiResponse, PageResponse, SchoolRequestDTO are not offered.
  if grep -qE 'SchoolRequestDTO|ApiResponse|PageResponse' "$OUT/tty-school-list.clean"; then
    result FAIL tty-unchecked-dtos-hidden "(an unchecked DTO was offered)"
  else result OK tty-unchecked-dtos-hidden; fi

  # An empty line asks again (at the name and at the number prompt); q quits at the name prompt.
  tty_case tty-empty-reprompts 'git status: unchanged' true '
want $NAME
send "\r"
want $NAME
send "School\r"
want $NUM
send "\r"
want $NUM
send "\r"
want $NUM
send "q\r"
want "git status: unchanged by the challenge"'

  tty_case tty-q-quits 'git status: unchanged' true '
want $NAME
send "q\r"
want "git status: unchanged by the challenge"'
  if grep -q 'Another challenge' "$OUT/tty-q-quits.clean"; then result FAIL tty-q-no-round "(a round ran)"; else result OK tty-q-no-round; fi
}

# A second round after a real build; two Enters pressed during the build must not answer
# "Undo?" or "Another?" (they used to, and the challenge ended).
# shellcheck disable=SC2016  # the body is Tcl: $NAME / $NUM are expect variables
tty_builds() {
  if ! command -v expect >/dev/null 2>&1; then echo "skip  TTY build case (expect not installed)"; return; fi
  local ed="$OUT/add-motto.sh"
  cat > "$ed" <<'EOF_ED'
#!/bin/sh
sed -e 's/^    private String website;/    private String website;\
    private String motto;/' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
EOF_ED
  chmod +x "$ed"
  tty_case tty-second-round '2 files match, pick a number:' "$ed" '
want $NAME
send "SchoolDto.java\r"
want "mvn -o -B -ntp clean package"
sleep 1
send "\r\r"
want "Undo the change? \[Y/n\]"
none "undone:" 3
send "y\r"
want "undone: src/main/java/com/iems/model/dto/SchoolDto.java"
want "Another challenge? \[y/N\]"
send "y\r"
want $NAME
send "School\r"
want "2 files match, pick a number:"
want $NUM
send "1\r"
want "-> src/main/java/com/iems/model/dto/SchoolDto.java"
want "BUILD SUCCESS"
want "Undo the change? \[Y/n\]"
send "\r"
want "undone: src/main/java/com/iems/model/dto/SchoolDto.java"
want "Another challenge? \[y/N\]"
send "n\r"
want "git status: unchanged by the challenge"'
}

quick() {
  # Picker without a build: an approved file is refused, ambiguous / unknown names are errors,
  # a file with local changes is refused, an editor that changes nothing builds nothing.
  local fz
  for fz in 0 1; do
    if [ "$fz" = 1 ] && ! command -v fzf >/dev/null 2>&1; then echo "skip  fzf picker cases (fzf not installed)"; continue; fi
    run_case "refuse-v1-fzf$fz" iems.enrollment/v1 refused 0 '^REFUSED contracts/iems.enrollment/v1.json is an approved contract' '' DEMO_CHALLENGE_FZF=$fz
    run_case "refuse-api-fzf$fz" scholarship.request/v1 refused 0 '^REFUSED api-contracts/' '' DEMO_CHALLENGE_FZF=$fz
    run_case "refuse-runtime-fzf$fz" runtime-contracts refused 0 '^REFUSED runtime-contracts/' '' DEMO_CHALLENGE_FZF=$fz
    run_case "ambiguous-fzf$fz" dto '' 2 "matches [0-9]+ files" '' DEMO_CHALLENGE_FZF=$fz
    run_case "unknown-fzf$fz" no-such-file '' 2 'no editable file matches' '' DEMO_CHALLENGE_FZF=$fz
    run_case "nochange-fzf$fz" SCHOOLDTO nochange 0 '\(no change\)' 's/x/x/' DEMO_CHALLENGE_FZF=$fz
  done

  # A file with local changes from before is refused and left exactly as it was.
  printf '\n' >> "$STUDENT"
  local sum rc=0
  sum=$(cksum < "$STUDENT")
  SED_EXPR='s/a/b/' EDITOR=$SED_EDITOR DEMO_CHALLENGE_FILE=studentdto ./demo.sh challenge > "$OUT/dirty.txt" 2>&1 || rc=$?
  if [ "$rc" -eq 3 ] && grep -q 'has local changes from before the challenge' "$OUT/dirty.txt" && [ "$(cksum < "$STUDENT")" = "$sum" ]; then
    result OK refuse-local-changes
  else
    result FAIL refuse-local-changes "(exit $rc)"; cat "$OUT/dirty.txt"
  fi
  git checkout -- "$STUDENT"

  # The plain picker loop, driven on stdin: unknown name -> re-prompt, approved -> refused,
  # several matches -> numbered list -> narrowed, editor, "Undo? [Y/n]" Enter, "Another? [y/N]" Enter.
  rc=0
  printf 'zzz\nv1.json\ndto\nschooldto\n\n\n' |
    SED_EXPR='s/x/x/' EDITOR=$SED_EDITOR DEMO_CHALLENGE_FZF=0 ./demo.sh challenge > "$OUT/loop.txt" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] && grep -q "no editable file matches 'zzz'" "$OUT/loop.txt" &&
     grep -q 'REFUSED .*/v1.json is an approved contract' "$OUT/loop.txt" && grep -qE '^ +[0-9]+\) src/main/java/com/iems/model/dto/' "$OUT/loop.txt" &&
     grep -q -- '-> src/main/java/com/iems/model/dto/SchoolDto.java' "$OUT/loop.txt" && clean_after; then
    result OK plain-picker-loop
  else
    result FAIL plain-picker-loop "(exit $rc)"; cat "$OUT/loop.txt"
  fi

  # Ctrl-C while the editor is open: the edit is reverted, exit 130.
  local mark="$OUT/editing" pid
  rm -f "$mark"
  set -m
  # shellcheck disable=SC2016  # expands when the challenge runs the editor
  SED_EXPR='s/private Long id;/private Long identifier;/' MARK=$mark \
    EDITOR='f() { sed -e "$SED_EXPR" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; touch "$MARK"; sleep 60; }; f' \
    DEMO_CHALLENGE_FILE=schooldto ./demo.sh challenge > "$OUT/ctrlc.txt" 2>&1 &
  pid=$!
  set +m
  local i=0
  while [ ! -f "$mark" ] && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
  git diff --quiet -- "$SCHOOL" && echo "      (the edit was not made before Ctrl-C?)"
  kill -INT -- "-$pid" 2>/dev/null
  rc=0; wait "$pid" || rc=$?
  if [ "$rc" -eq 130 ] && git diff --quiet -- "$SCHOOL" && grep -q 'challenge edits are reverted' "$OUT/ctrlc.txt" && clean_after; then
    result OK ctrl-c-mid-edit
  else
    result FAIL ctrl-c-mid-edit "(exit $rc)"; cat "$OUT/ctrlc.txt"; git checkout -- "$SCHOOL"
  fi
}

quick
tty_quick
[ "$MODE" = quick ] || { builds; tty_builds; }

[ "$(git status --porcelain)" = "$STATUS_BEFORE" ] || { echo "FAIL  git status changed:"; git status --short; FAIL=$((FAIL + 1)); }
echo "challenge tests: $PASS passed, $FAIL failed (fzf: $(command -v fzf >/dev/null 2>&1 && echo installed || echo not installed), expect: $(command -v expect >/dev/null 2>&1 && echo installed || echo not installed))"
[ "$FAIL" -eq 0 ]
