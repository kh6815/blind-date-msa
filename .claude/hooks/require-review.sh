#!/bin/bash
# 세션별 자체 점검 훅
# require-review.sh track → PostToolUse(Edit|Write|MultiEdit): 이 세션이 수정한 코드 파일을 기록
# require-review.sh       → Stop: 이 세션의 코드가 마지막 점검 이후 바뀌었으면 종료를 막고 자체 점검을 지시

cd "$(dirname "$0")/../.." || exit 0
ROOT=$(pwd)
MAX_ATTEMPTS=3

INPUT=$(cat)
json_field() {
  printf '%s' "$INPUT" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)" 2>/dev/null
}

SESSION_ID=$(json_field 'd.get("session_id","")' | tr -cd 'A-Za-z0-9-')
[ -n "$SESSION_ID" ] || exit 0

SESSION_DIR=".claude/.review-state/$SESSION_ID"
FILES_LIST="$SESSION_DIR/files"
REVIEWED_FILE="$SESSION_DIR/reviewed-hash"
ATTEMPTS_FILE="$SESSION_DIR/attempts"

is_code_file() {
  case "$1" in
    *.java|*.ts|*.tsx|*.sql|*.yaml|*.yml|*.gradle) return 0 ;;
    *) return 1 ;;
  esac
}

track_edit() {
  local file
  file=$(json_field 'd.get("tool_input",{}).get("file_path","")')
  file="${file#"$ROOT"/}"
  file="${file#"$CLAUDE_PROJECT_DIR"/}"
  case "$file" in /*|'') return ;; esac
  is_code_file "$file" || return

  mkdir -p "$SESSION_DIR"
  grep -qxF "$file" "$FILES_LIST" 2>/dev/null || echo "$file" >> "$FILES_LIST"
}

session_changes() {
  local file change
  while IFS= read -r file; do
    if git ls-files --error-unmatch -- "$file" >/dev/null 2>&1; then
      change=$(git --literal-pathspecs diff HEAD -- "$file")
    elif [ -f "$file" ]; then
      change=$(cat "$file")
    else
      change=""
    fi
    [ -n "$change" ] && printf '== %s\n%s\n' "$file" "$change"
  done < "$FILES_LIST"
}

changed_files() {
  local file
  while IFS= read -r file; do
    if git ls-files --error-unmatch -- "$file" >/dev/null 2>&1; then
      git --literal-pathspecs diff --quiet HEAD -- "$file" || echo "  - $file"
    elif [ -f "$file" ]; then
      echo "  - $file"
    fi
  done < "$FILES_LIST"
}

if [ "$1" = "track" ]; then
  track_edit
  exit 0
fi

[ -f "$FILES_LIST" ] || exit 0

CHANGES=$(session_changes)
CURRENT_HASH=$(printf '%s' "$CHANGES" | shasum | cut -d' ' -f1)

if [ -z "$CHANGES" ] || [ "$CURRENT_HASH" = "$(cat "$REVIEWED_FILE" 2>/dev/null)" ]; then
  rm -f "$ATTEMPTS_FILE"
  exit 0
fi

echo "$CURRENT_HASH" > "$REVIEWED_FILE"
ATTEMPTS=$(cat "$ATTEMPTS_FILE" 2>/dev/null || echo 0)

if [ "$ATTEMPTS" -ge "$MAX_ATTEMPTS" ]; then
  rm -f "$ATTEMPTS_FILE"
  echo "{\"systemMessage\": \"자체 점검 중 수정이 ${MAX_ATTEMPTS}회 반복되어 자동 점검을 멈췄습니다. 변경 내용을 직접 확인해 주세요.\"}"
  exit 0
fi

echo $((ATTEMPTS + 1)) > "$ATTEMPTS_FILE"

cat >&2 <<EOF
[자체 점검 $((ATTEMPTS + 1))/${MAX_ATTEMPTS}] 이 세션에서 수정한 코드가 마지막 점검 이후 바뀌었습니다.
점검 대상 파일:
$(changed_files)
위 파일만 점검하세요. 다른 파일은 다른 세션의 작업일 수 있으니 점검하거나 수정하지 마세요.
점검 기준은 .claude/CLAUDE.md입니다. 이미 컨텍스트에 있으니 다시 읽지 말고, 작업 원칙, 작업 완료 체크리스트, 프로젝트 가이드에 맞는지 점검하세요.

위반이 있으면 그 부분만 수정하세요. 없으면 점검 결과를 한두 줄로 보고하고 종료하세요. 환경 문제(Docker, DB 연결 등)로 테스트를 실행하지 못했다면 그 사실을 보고하세요.
EOF
exit 2
