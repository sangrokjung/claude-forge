#!/usr/bin/env bash
# DB Guard 회귀 테스트. 사용: bash scripts/tests/test_db_guard.sh [훅경로]
# 입력: stdin JSON의 tool_input.query, 없으면 sql, 없으면 statements.
# 활성화 환경 변수 없음. 빈 쿼리/잘못된 JSON/누락된 필드는 조용히 허용한다.
# 허용: rc=0, stdout/stderr 없음. 차단: rc=2, stdout 없음,
# stderr에 BLOCKED 사유와 Query: 뒤 원문 앞 200자를 출력한다. 로그 없음.
# SQL은 JSON 문자열로만 전달하며 실제 DB 명령은 실행하지 않는다.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="${1:-$REPO_ROOT/hooks/db-guard.sh}"
WORK=$(mktemp -d) || exit 1
trap 'rm -rf -- "$WORK"' EXIT
export HOME="$WORK/home"
mkdir -p "$HOME" || exit 1
unset OPENCLAW_SESSION_ID
bash -n "$HOOK" || { echo "FAIL: 훅 문법 오류"; exit 1; }

PASS=0
FAIL=0

# run_case <이름> <PASS|BLOCK> <stdin JSON> [기대 stderr]
run_case() {
  local name="$1" want="$2" input="$3" expected_error="${4:-}"
  local rc expected_rc=0 out err
  [ "$want" = BLOCK ] && expected_rc=2
  printf '%s' "$input" >"$WORK/input"
  bash "$HOOK" <"$WORK/input" >"$WORK/out" 2>"$WORK/err"
  rc=$?
  out=$(cat "$WORK/out")
  err=$(cat "$WORK/err")
  if [ "$rc" -eq "$expected_rc" ] && [ ! -s "$WORK/out" ] &&
     [ "$err" = "$expected_error" ]; then
    printf '  ok   %-44s %s\n' "$name" "$want"
    PASS=$((PASS + 1))
  else
    printf '  FAIL %-44s want=%s(rc=%s) got=rc=%s\n' "$name" "$want" "$expected_rc" "$rc"
    printf '       stdout=%q stderr=%q\n' "$out" "$err"
    FAIL=$((FAIL + 1))
  fi
}

sql_input() {
  python3 -c 'import json,sys; print(json.dumps({"tool_input": {sys.argv[1]: sys.argv[2]}}))' "$1" "$2"
}

# run_sql <이름> <PASS|BLOCK> <SQL> [필드] [차단 사유]
run_sql() {
  local name="$1" want="$2" sql="$3" field="${4:-query}" reason="${5:-}"
  local expected_error=""
  if [ "$want" = BLOCK ]; then
    expected_error="BLOCKED: $reason"$'\n'"Query: ${sql:0:200}"
  fi
  run_case "$name" "$want" "$(sql_input "$field" "$sql")" "$expected_error"
}

echo "── 파괴적인 SQL 차단 ──"
for object in TABLE DATABASE SCHEMA; do
  run_sql "DROP $object" BLOCK "DROP $object example;" query "DROP statement detected"
done
run_sql "대소문자와 여러 공백" BLOCK $'dRoP\tTaBlE example;' query "DROP statement detected"
run_sql "여러 문장 중 DROP" BLOCK 'SELECT 1; DROP TABLE example;' query "DROP statement detected"
for sql in 'TRUNCATE TABLE example;' 'TRUNCATE example;' 'TRUNCATE example' \
           'TRUNCATE ONLY example;' 'TRUNCATE example, other;'; do
  run_sql "$sql" BLOCK "$sql" query "TRUNCATE statement detected"
done
run_sql "WHERE 없는 DELETE" BLOCK 'DELETE FROM example;' query "DELETE without WHERE clause"
run_sql "소문자 DELETE" BLOCK 'delete from example;' query "DELETE without WHERE clause"
run_sql "ALTER DROP COLUMN" BLOCK 'ALTER TABLE example DROP COLUMN old_value;' query "ALTER TABLE DROP COLUMN detected"
run_sql "sql 필드의 migration" BLOCK 'DROP TABLE example;' sql "DROP statement detected"
run_sql "statements 문자열 필드" BLOCK 'DROP TABLE example;' statements "DROP statement detected"
run_case "statements 배열 필드" BLOCK \
  '{"tool_input":{"statements":["DROP TABLE example;"]}}' \
  $'BLOCKED: DROP statement detected\nQuery: [\x27DROP TABLE example;\x27]'
LONG_SQL="DROP TABLE example;$(printf 'x%.0s' {1..220})"
run_sql "차단 원문 미리보기 200자" BLOCK "$LONG_SQL" query "DROP statement detected"

echo "── 비슷한 정상 SQL 허용 ──"
run_sql "SELECT" PASS 'SELECT * FROM example;'
run_sql "INSERT" PASS 'INSERT INTO example (id) VALUES (1);'
run_sql "UPDATE WHERE" PASS 'UPDATE example SET value = 1 WHERE id = 2;'
run_sql "DELETE WHERE" PASS 'DELETE FROM example WHERE id = 1;'
run_sql "DELETE 여러 줄 WHERE" PASS $'DELETE FROM example\nWHERE id = 1;'
run_sql "ALTER ADD COLUMN" PASS 'ALTER TABLE example ADD COLUMN value int;'
run_sql "ALTER DROP CONSTRAINT" PASS 'ALTER TABLE example DROP CONSTRAINT old_constraint;'
run_sql "DROP INDEX" PASS 'DROP INDEX example_idx;'
run_sql "REVOKE의 TRUNCATE 권한" PASS 'REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON example FROM reader;'
run_sql "GRANT의 TRUNCATE 권한" PASS 'GRANT TRUNCATE ON example TO reader;'
run_sql "단어 경계 DROP_TABLE" PASS 'SELECT drop_table FROM example;'
run_sql "sql 필드의 정상 쿼리" PASS 'SELECT 1;' sql
run_sql "statements 필드의 정상 쿼리" PASS 'SELECT 1;' statements
run_case "query가 sql보다 우선" PASS '{"tool_input":{"query":"SELECT 1;","sql":"DROP TABLE example;"}}'
run_case "sql이 statements보다 우선" PASS '{"tool_input":{"sql":"SELECT 1;","statements":"DROP TABLE example;"}}'
run_case "빈 query도 sql보다 우선" PASS '{"tool_input":{"query":"","sql":"DROP TABLE example;"}}'

echo "── 입력 경계 ──"
run_case "빈 stdin" PASS ''
run_case "공백 stdin" PASS $' \n\t'
run_case "JSON이 아닌 입력" PASS 'not-json'
run_case "잘린 JSON" PASS '{"tool_input":'
run_case "tool_input 누락" PASS '{}'
run_case "쿼리 필드 누락" PASS '{"tool_input":{}}'
run_case "다른 필드의 SQL" PASS '{"query":"DROP TABLE example;","tool_input":{"command":"DROP TABLE example;"}}'
run_sql "빈 쿼리" PASS ''

echo
echo "결과: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
