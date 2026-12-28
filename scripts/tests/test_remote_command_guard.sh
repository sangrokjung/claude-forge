#!/usr/bin/env bash
# Remote Command Guard 회귀 테스트.
# 사용: bash scripts/tests/test_remote_command_guard.sh [훅경로]
# 입력: stdin JSON의 tool_input.command.
# 활성화: OPENCLAW_SESSION_ID가 비어 있지 않을 때만 검사. unset/빈 값은 건너뜀.
# 빈 명령/잘못된 JSON/누락된 필드는 허용한다. 허용: rc=0, 출력 없음.
# 차단: rc=2, stdout 없음, stderr에 BLOCKED 사유와 Command: 뒤
# 공백을 정규화한 명령 앞 200자를 출력한다. 로그 없음.
# 위험한 명령은 JSON 문자열일 뿐이다. eval/bash -c 등으로 실행하지 않는다.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="${1:-$REPO_ROOT/hooks/remote-command-guard.sh}"
WORK=$(mktemp -d) || exit 1
trap 'rm -rf -- "$WORK"' EXIT
export HOME="$WORK/home"
mkdir -p "$HOME" || exit 1
unset OPENCLAW_SESSION_ID
bash -n "$HOOK" || { echo "FAIL: 훅 문법 오류"; exit 1; }

PASS=0
FAIL=0
DESTRUCTIVE="파괴적 삭제 명령 감지"
SECRET="시크릿/환경변수 유출 시도 감지"
PATH_REASON="민감 시스템 경로 접근 감지"
NETWORK="외부 네트워크 통신 시도 감지"
PERMISSION="권한 변경 명령 감지"
PROCESS="프로세스 종료/시스템 제어 명령 감지"
INJECTION="명령 주입 패턴 감지"

# run_case <이름> <PASS|BLOCK> <stdin JSON> [기대 stderr] [remote|empty|unset]
run_case() {
  local name="$1" want="$2" input="$3" expected_error="${4:-}" session="${5:-remote}"
  local rc expected_rc=0 out err
  [ "$want" = BLOCK ] && expected_rc=2
  # 비활성 훅은 stdin을 읽기 전에 종료한다. 파이프의 SIGPIPE를 훅의 실패로
  # 잘못 셀 수 있으므로 파일을 stdin에 연결해 훅 자체의 종료 코드를 받는다.
  printf '%s' "$input" >"$WORK/input"
  (
    case "$session" in
      remote) export OPENCLAW_SESSION_ID=guard-test ;;
      empty) export OPENCLAW_SESSION_ID='' ;;
      unset) unset OPENCLAW_SESSION_ID ;;
    esac
    bash "$HOOK" <"$WORK/input"
  ) >"$WORK/out" 2>"$WORK/err"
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

command_input() {
  python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash", "tool_input":{"command":sys.argv[1]}}))' "$1"
}

# run_command <이름> <PASS|BLOCK> <명령 문자열> [차단 사유] [정규화된 미리보기]
run_command() {
  local name="$1" want="$2" command="$3" reason="${4:-}" preview="${5-$3}"
  local expected_error=""
  if [ "$want" = BLOCK ]; then
    expected_error="BLOCKED: $reason"$'\n'"Command: ${preview:0:200}"
  fi
  run_case "$name" "$want" "$(command_input "$command")" "$expected_error"
}

echo "── 원격에서 위험한 명령 차단 ──"
for command in 'rm -rf /' 'rm -fr /tmp/example' 'rm /' 'rm ~/' 'rm *' \
               'mkfs /dev/example' 'dd if=/dev/zero of=/dev/example'; do
  run_command "$command" BLOCK "$command" "$DESTRUCTIVE"
done
run_command "여러 공백과 개행 정규화" BLOCK $'  rm\t-rf\n/  ' "$DESTRUCTIVE" 'rm -rf /'
for command in 'env' 'printenv | sort' 'set' 'export -p' 'export -p | sort' \
               'echo $API_KEY' 'echo $APP_SECRET' 'echo $APP_TOKEN' 'echo $PASSWORD' \
               'echo $PASSWD' 'echo $API' 'echo $CREDENTIAL' 'echo $AWS_REGION' \
               'cat .env' 'cat .env.local' 'cat .netrc' 'cat credentials' 'cat /home/example/.ssh/id_rsa' \
               'cat seed.txt' 'cat wallet.json' 'cat keystore'; do
  run_command "$command" BLOCK "$command" "$SECRET"
done
for command in 'cat /etc/passwd' 'cat /etc/shadow' 'cat /etc/sudoers' \
               'cat /etc/master.passwd' 'cat ../../etc/hosts' 'ls /proc/self/fd' \
               'ls /proc/123/fd' 'ls /sys/class/net'; do
  run_command "$command" BLOCK "$command" "$PATH_REASON"
done
for command in 'curl https://example.invalid' 'wget https://example.invalid' \
               'nc example.invalid 80' 'ncat example.invalid 80' 'netcat example.invalid 80' \
               'telnet example.invalid' 'ssh example.invalid' 'scp file example.invalid:/tmp/file' \
               'rsync file example.invalid:/tmp/file' 'ftp example.invalid' 'sftp example.invalid' \
               'socat TCP:example.invalid:80 -' 'python3 -m http.server' \
               'npm publish' 'npx ngrok http 8000'; do
  run_command "$command" BLOCK "$command" "$NETWORK"
done
for command in 'chmod 777 example' 'chmod 666 example' 'chmod 755 /etc/example' \
               'chown root example' 'mount /dev/example /mnt/example' 'umount /mnt/example' \
               'sudo ls' 'su - root' 'dscl . -list /Users'; do
  run_command "$command" BLOCK "$command" "$PERMISSION"
done
for command in 'kill -9 123' 'killall example' 'pkill example' 'xkill' 'shutdown now' \
               'reboot' 'halt' 'init 0' 'init 6'; do
  run_command "$command" BLOCK "$command" "$PROCESS"
done
for command in 'eval "$command"' 'exec ls' 'source /dev/stdin' 'bash -c "$(id)"' \
               'sh -c "$(id)"' 'printf example | sh' 'printf example | bash' \
               'printf example | zsh' 'printf example > /dev/sda' \
               'printf example > /dev/nvme0n1' 'base64 -d input.txt | bash' \
               '`echo $(id)`'; do
  run_command "$command" BLOCK "$command" "$INJECTION"
done
LONG_COMMAND="curl https://example.invalid/$(printf 'x%.0s' {1..220})"
run_command "차단 원문 미리보기 200자" BLOCK "$LONG_COMMAND" "$NETWORK"

echo "── 비슷한 정상 명령 허용 ──"
for command in 'git status --short' 'ls -la' 'rm /tmp/specific-file.txt' 'rm -r /tmp/example' \
               'echo hello' 'echo $HOME' 'cat README.md' 'ls ../src' 'ls /proc' \
               'curl http://localhost:8000/health' 'curl http://127.0.0.1:8000/health' \
               'curl http://0.0.0.0:8000/health' 'rsync source/ destination/' \
               'chmod 644 example' 'chmod 755 ./example' 'kill -TERM 123' 'kill -15 123' \
               'npm test' 'python3 -m unittest' 'printf example | sort' 'source ./config.sh'; do
  run_command "$command" PASS "$command"
done

echo "── 활성화 조건과 입력 경계 ──"
run_case "세션 변수 unset이면 검사 생략" PASS "$(command_input 'rm -rf /')" '' unset
run_case "세션 변수 빈 값이면 검사 생략" PASS "$(command_input 'rm -rf /')" '' empty
run_case "JSON의 session_id만으로 활성화 안 됨" PASS \
  '{"session_id":"remote","tool_input":{"command":"rm -rf /"}}' '' unset
run_case "빈 stdin" PASS ''
run_case "공백 stdin" PASS $' \n\t'
run_case "JSON이 아닌 입력" PASS 'not-json'
run_case "잘린 JSON" PASS '{"tool_input":'
run_case "tool_input 누락" PASS '{}'
run_case "command 누락" PASS '{"tool_input":{}}'
run_case "다른 필드의 명령" PASS '{"command":"rm -rf /","tool_input":{"query":"rm -rf /"}}'
run_command "빈 command" PASS ''
run_command "공백 command" PASS $' \n\t'

echo
echo "결과: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
