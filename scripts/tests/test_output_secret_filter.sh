#!/usr/bin/env bash
# Output Secret Filter 회귀 테스트.
# 사용: bash scripts/tests/test_output_secret_filter.sh [훅경로]
# 입력: stdin JSON의 tool_result. dict는 JSON 문자열, 그 밖의 비문자열은 str로 변환.
# 활성화: OPENCLAW_SESSION_ID가 비어 있지 않을 때만 검사. unset/빈 값은 건너뜀.
# 빈 입력/잘못된 JSON/필드 누락/매치 없음: rc=0, stdout/stderr 없음.
# 감지: rc=0, stderr 없음, stdout에 마스킹한 텍스트와 개행만 출력한다.
# 긴 매치는 앞 8자 + ***MASKED*** + 뒤 4자, 16자 이하는 앞 4자 + 표식.
# 직접 매치 외 base64/URL 디코딩도 검사한다. 반복 글자 제외 규칙은 없다.
# $HOME/.claude/security.log에 시각/도구/개수/종류/세션만 기록한다.
# 디렉터리는 훅이 만들지 않으며 로그를 쓸 수 없어도 마스킹은 계속한다.
# 완성된 키 모양 리터럴을 저장하지 않고 반복 글자와 접두부를 실행 중 조립한다.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="${1:-$REPO_ROOT/hooks/output-secret-filter.sh}"
WORK=$(mktemp -d) || exit 1
trap 'rm -rf -- "$WORK"' EXIT
export HOME="$WORK/home"
mkdir -p "$HOME" || exit 1
unset OPENCLAW_SESSION_ID
bash -n "$HOOK" || { echo "FAIL: 훅 문법 오류"; exit 1; }

PASS=0
FAIL=0

# run_case <이름> <SILENT|MASK> <stdin JSON> [기대 stdout 본문]
#          [개수|종류 또는 none] [remote|empty|unset] [present|missing 로그 디렉터리]
run_case() {
  local name="$1" want="$2" input="$3" expected="${4:-}"
  local expected_log="${5:-none}" session="${6:-remote}" log_dir="${7:-present}"
  local d rc log_ok=0
  d=$(mktemp -d "$WORK/case.XXXXXX") || exit 1
  mkdir -p "$d/home" || exit 1
  [ "$log_dir" = present ] && mkdir -p "$d/home/.claude"
  printf '%s' "$input" >"$d/input"
  : >"$d/expected"
  [ "$want" = MASK ] && printf '%s\n' "$expected" >"$d/expected"
  (
    export HOME="$d/home"
    case "$session" in
      remote) export OPENCLAW_SESSION_ID=filter-test ;;
      empty) export OPENCLAW_SESSION_ID='' ;;
      unset) unset OPENCLAW_SESSION_ID ;;
    esac
    bash "$HOOK" <"$d/input"
  ) >"$d/out" 2>"$d/err"
  rc=$?
  # 로그 전체 형식을 검사해 원래 값과 마스킹한 값이 기록되지 않았는지도 확인한다.
  # 실패 진단에서도 키 본문은 표시하지 않는다.
  if python3 - "$d" "$expected_log" <<'PY'
import json
import pathlib
import re
import sys

directory = pathlib.Path(sys.argv[1])
expected = sys.argv[2]
log = directory / "home/.claude/security.log"
if expected == "none":
    sys.exit(0 if not log.exists() else 1)
if not log.is_file():
    sys.exit(1)
count, types = expected.split("|", 1)
tool = json.loads((directory / "input").read_text()).get("tool_name", "unknown")
metadata = f" | SECRET_MASKED | tool={tool} | count={count} | types={types} | session=filter-test\n"
pattern = r"\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}" + re.escape(metadata)
sys.exit(0 if re.fullmatch(pattern, log.read_text()) else 1)
PY
  then
    log_ok=1
  fi
  if [ "$rc" -eq 0 ] && [ ! -s "$d/err" ] &&
     cmp -s "$d/out" "$d/expected" && [ "$log_ok" -eq 1 ]; then
    printf '  ok   %-44s %s\n' "$name" "$want"
    PASS=$((PASS + 1))
  else
    printf '  FAIL %-44s want=%s got=rc=%s log_ok=%s\n' "$name" "$want" "$rc" "$log_ok"
    printf '       stdout 비교 또는 stderr/로그 검사 실패 (값은 표시하지 않음)\n'
    FAIL=$((FAIL + 1))
  fi
}

text_input() {
  python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash", "tool_result":sys.argv[1]}))' "$1"
}

# run_text <이름> <SILENT|MASK> <출력 텍스트> [기대 본문] [개수|종류]
run_text() {
  run_case "$1" "$2" "$(text_input "$3")" "${4:-}" "${5:-none}"
}

# 이 도우미의 값은 모두 16자를 넘는다. 짧은 매치는 아래에서 별도로 고정한다.
run_secret() {
  local name="$1" value="$2" kind="$3"
  run_text "$name" MASK "before $value after" \
    "before ${value:0:8}***MASKED***${value: -4} after" "1|$kind"
}

BODY40=$(printf 'A%.0s' {1..40})
BODY20="${BODY40:0:20}"
PREFIXES=('sk-' 'sk-proj-' 'AKIA' 'xoxb-' 'xoxp-' 'ghp_' 'ghs_' 'gho_' 'ghu_' 'glpat-' 'npm_')
LENGTHS=(20 15 16 20 20 36 36 36 36 20 36)
# sk-proj-는 일반 sk- 패턴이 먼저 처리한다. proj-도 길이에 포함되므로
# 본문 15자부터 일반 키로 감지된다. 해당 경계와 실제 로그 종류를 검사한다.
KINDS=('OpenAI API Key' 'OpenAI API Key' 'AWS Access Key' 'Slack Bot Token' 'Slack User Token'
       'GitHub PAT' 'GitHub App Token' 'GitHub OAuth Token' 'GitHub User Token' 'GitLab PAT' 'NPM Token')

echo "── 접두부와 최소 길이 경계 ──"
for i in "${!PREFIXES[@]}"; do
  prefix="${PREFIXES[$i]}"
  length="${LENGTHS[$i]}"
  value="$prefix${BODY40:0:length}"
  run_secret "$prefix 최소 길이" "$value" "${KINDS[$i]}"
  run_text "$prefix 임계보다 한 글자 짧음" SILENT "value=$prefix${BODY40:0: length-1}"
done

echo "── 인증 값과 환경 변수, 개인키 헤더 ──"
for label in Bearer bearer; do
  run_secret "$label 토큰" "$label $BODY20" 'Bearer Token'
done
run_text "Bearer 임계 미만" SILENT "Bearer ${BODY20:0:19}"
for label in token auth api_key api-key apikey; do
  case "$label" in
    token) kind='Token Parameter' ;;
    auth) kind='Auth Parameter' ;;
    *) kind='API Key Parameter' ;;
  esac
  run_secret "$label 파라미터" "$label=$BODY20" "$kind"
  run_text "$label 임계 미만" SILENT "$label=${BODY20:0:19}"
done
run_secret "대문자 TOKEN 파라미터" "TOKEN=$BODY20" 'Token Parameter'
run_secret "secret 파라미터" "secret=$BODY20" 'Secret Parameter'
for label in password passwd; do
  short="$label=${BODY40:0:8}"
  if [ "$label" = password ]; then
    expected='password***MASKED***AAAA'
  else
    expected='pass***MASKED***'
  fi
  run_text "$label 최소 길이 마스킹" MASK "$short" "$expected" '1|Password Parameter'
  run_text "$label 임계 미만" SILENT "$label=${BODY40:0:7}"
  run_secret "$label 긴 매치 마스킹" "$label=$BODY20" 'Password Parameter'
done
passwd_label='passwd='
run_text "16자 매치는 앞 4자 보존" MASK "$passwd_label${BODY40:0:9}" \
  'pass***MASKED***' '1|Password Parameter'
run_text "17자 매치는 앞 8자와 뒤 4자 보존" MASK "$passwd_label${BODY40:0:10}" \
  "${passwd_label}A***MASKED***AAAA" '1|Password Parameter'
ENV_NAMES=(AWS_SECRET_ACCESS_KEY OPENAI_API_KEY ANTHROPIC_API_KEY TELEGRAM_BOT_TOKEN
           GITHUB_TOKEN SUPABASE_SERVICE_ROLE_KEY DATABASE_URL)
ENV_KINDS=('AWS Secret Key' 'OpenAI Key Value' 'Anthropic Key Value' 'Telegram Token Value'
           'GitHub Token Value' 'Supabase Key Value' 'Database URL Value')
for i in "${!ENV_NAMES[@]}"; do
  run_secret "${ENV_NAMES[$i]} 값" "${ENV_NAMES[$i]}=$BODY20" "${ENV_KINDS[$i]}"
done
for algorithm in '' 'RSA ' 'EC ' 'DSA ' 'OPENSSH '; do
  pem='-----BEGIN'
  pem="$pem ${algorithm}PRIVATE KEY-----"
  run_secret "${algorithm}개인키 헤더" "$pem" 'Private Key'
done
run_secret "컨텍스트가 있는 긴 문자열" "credential: $BODY40" 'Potential Base64 Secret'
run_text "컨텍스트 없는 긴 문자열" SILENT "$BODY40"
run_text "컨텍스트 값이 39자" SILENT "credential: ${BODY40:0:39}"
run_text "평범한 소스 코드" SILENT 'const greeting = "hello";'
run_text "한국어 정상 출력" SILENT '작업을 마쳤습니다.'
run_text "짧은 토큰 단어" SILENT 'token=example auth=example api_key=example secret=example'

echo "── 여러 매치와 인코딩, JSON 출력 종류 ──"
key_prefix='sk-'
key="$key_prefix$BODY20"
masked="sk-AAAAA***MASKED***AAAA"
run_text "정확한 마스킹과 주변 텍스트 보존" MASK "앞 $key 뒤" "앞 $masked 뒤" '1|OpenAI API Key'
run_text "같은 종류 두 매치와 개행 보존" MASK "$key"$'\n'"$key" \
  "$masked"$'\n'"$masked" '2|OpenAI API Key'
aws_prefix='AKIA'
aws="$aws_prefix${BODY40:0:16}"
run_text "두 종류의 매치" MASK "$key $aws" "$masked AKIAAAAA***MASKED***AAAA" \
  '2|OpenAI API Key,AWS Access Key'
encoded=$(python3 -c 'import base64,sys; print(base64.b64encode(sys.argv[1].encode()).decode())' "$key")
run_secret "base64 안의 키" "$encoded" 'OpenAI API Key'
encoded=$(python3 -c 'import sys; print("".join("%%%02X" % b for b in sys.argv[1].encode()))' "$key")
run_secret "전체 URL 인코딩 안의 키" "$encoded" 'OpenAI API Key'
normal_b64=$(python3 -c 'import base64; print(base64.b64encode(b"ordinary text without credentials").decode())')
run_text "정상 텍스트의 base64" SILENT "$normal_b64"
dict_input=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Read", "tool_result":{"message":sys.argv[1],"status":"정상"}}))' "$key")
run_case "dict 결과 JSON 문자열화" MASK "$dict_input" \
  "{\"message\": \"$masked\", \"status\": \"정상\"}" '1|OpenAI API Key'
list_input=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Read", "tool_result":[sys.argv[1]]}))' "$key")
run_case "list 결과 문자열화" MASK "$list_input" "['$masked']" '1|OpenAI API Key'
missing_name=$(python3 -c 'import json,sys; print(json.dumps({"tool_result":sys.argv[1]}))' "$key")
run_case "tool_name 누락 시 unknown 로그" MASK "$missing_name" "$masked" '1|OpenAI API Key'
run_case "로그 디렉터리 없어도 마스킹" MASK "$(text_input "$key")" "$masked" none remote missing

echo "── 활성화 조건과 입력 경계 ──"
run_case "세션 변수 unset이면 검사 생략" SILENT "$(text_input "$key")" '' none unset
run_case "세션 변수 빈 값이면 검사 생략" SILENT "$(text_input "$key")" '' none empty
json_session=$(python3 -c 'import json,sys; print(json.dumps({"session_id":"remote","tool_result":sys.argv[1]}))' "$key")
run_case "JSON의 session_id만으로 활성화 안 됨" SILENT "$json_session" '' none unset
run_case "빈 stdin" SILENT ''
run_case "공백 stdin" SILENT $' \n\t'
run_case "JSON이 아닌 입력" SILENT 'not-json'
run_case "잘린 JSON" SILENT '{"tool_result":'
run_case "tool_result 누락" SILENT '{}'
wrong_field=$(python3 -c 'import json,sys; print(json.dumps({"tool_input":{"command":sys.argv[1]}}))' "$key")
run_case "다른 필드의 키는 검사하지 않음" SILENT "$wrong_field"
run_text "빈 tool_result" SILENT ''
run_case "빈 dict 결과" SILENT '{"tool_result":{}}'
run_case "숫자 결과" SILENT '{"tool_result":42}'
run_case "null 결과" SILENT '{"tool_result":null}'
run_case "boolean 결과" SILENT '{"tool_result":false}'

echo
echo "결과: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
