#!/bin/bash
# agy 에 PR 리뷰 요청 - PostToolUse Hook (Bash)
# gh pr create 가 성공해 PR 주소가 출력되면, agy pane 에 그 PR 의 리뷰를 요청하고
# Claude Code 에는 "리뷰를 기다렸다가 읽고 반영하라"는 지시를 additionalContext 로 넣는다.
#
# Hook trigger: PostToolUse (matcher: Bash)
# 사용법: agy-review-request.sh                    (훅: stdin 의 JSON 을 읽음)
#         agy-review-request.sh <PR 주소|PR 번호>  (손으로 다시 요청할 때)
# AGY_REVIEW_DRY_RUN=1 이면 agy 에 보내지 않고 보낼 문장만 stderr 에 찍는다.

set -u

HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
HC="${HC_BIN:-$(command -v herdr-core 2>/dev/null || echo "$HOME/.local/bin/herdr-core")}"
SELF="${HC_TERMINAL_ID:-}"
PR_URL_RE='https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[0-9]+'

command -v jq >/dev/null 2>&1 || exit 0

MANUAL=0
[ $# -ge 1 ] && MANUAL=1

# 손으로 실행했을 때는 실패 이유를 알리고 1 로 끝낸다. 훅일 때는 조용히 0 으로 끝낸다.
skip() {
    [ "$MANUAL" = 1 ] || exit 0
    printf '[agy-review] %s\n' "$1" >&2
    exit 1
}

emit() {
    jq -n --arg c "$1" '{
        hookSpecificOutput: { hookEventName: "PostToolUse", additionalContext: $c }
    }'
}

if [ "$MANUAL" = 1 ]; then
    case "$1" in
        # 브라우저에서 복사한 .../pull/1/files, .../pull/1#... 도 PR 주소 부분만 쓴다
        https://*) url=$(grep -Eo "^$PR_URL_RE" <<<"$1") ;;
        *[!0-9]* | "") url="" ;;
        *) url=$(gh pr view "$1" --json url -q .url 2>/dev/null) ;;
    esac
    grep -Eqx "$PR_URL_RE" <<<"${url:-}" || skip "PR 주소나 번호가 아니거나 PR 을 찾지 못했습니다: $1"
else
    input=$(cat)
    command=$(jq -r '.tool_input.command // ""' <<<"$input" 2>/dev/null)
    grep -Eq '(^|[^[:alnum:]_-])gh[[:space:]]+pr[[:space:]]+create' <<<"$command" || exit 0
    # gh 는 PR 을 만들면 주소를 stdout 마지막 줄에 찍는다. 마지막 줄이 주소 하나일 때만 요청한다.
    # (--help·--web, 명령 문자열에 글자만 들어 있는 경우, 출력 중간에 주소가 섞인 경우는 건너뜀)
    url=$(jq -r '.tool_response | if type == "object" then (.stdout // "") else tostring end' <<<"$input" 2>/dev/null \
        | sed -e 's/[[:space:]]*$//' -e '/^$/d' | tail -1 | grep -Ex "$PR_URL_RE")
fi
[ -n "${url:-}" ] || exit 0

[ -n "$SELF" ] || skip "herdr 터미널 안이 아닙니다 (HC_TERMINAL_ID 없음)."
[ -x "$HC" ] || skip "herdr-core 를 찾지 못했습니다: $HC"

reviewer=$("$HOOK_DIR/agy-review-pane.sh" --id </dev/null 2>/dev/null | tail -1)
if [ -z "$reviewer" ]; then
    emit "agy 리뷰 pane 을 찾거나 만들지 못해 $url 리뷰를 요청하지 못했다. 사용자에게 이 사실을 알린다."
    exit 0
fi

# 프로젝트에 자체 리뷰 지침이 있으면 그것을 쓴다
prompt_file="$HOOK_DIR/agy-review-prompt.md"
project_prompt="${CLAUDE_PROJECT_DIR:-$PWD}/.claude/agy-review-prompt.md"
[ -f "$project_prompt" ] && prompt_file="$project_prompt"

message="PR $url 을 리뷰해 주세요. 먼저 $prompt_file 을 읽고 그 절차와 댓글 작성 규칙을 그대로 따릅니다. 코드는 고치지 않습니다. 리뷰를 올린 뒤 반드시 이 명령을 실행합니다: $HC send $SELF \"PR $url 리뷰 완료\""

if [ "${AGY_REVIEW_DRY_RUN:-0}" = "1" ]; then
    printf '[agy-review] %s 에 보낼 문장: %s\n' "$reviewer" "$message" >&2
elif ! "$HC" send "$reviewer" "$message" >/dev/null 2>&1; then
    emit "agy($reviewer) 에 $url 리뷰 요청을 보내지 못했다. $HC read $reviewer 로 화면을 확인하고 사용자에게 알린다."
    exit 0
fi

repo_path=$(sed -E 's#https://github\.com/([^/]+/[^/]+)/pull/([0-9]+)#repos/\1/pulls/\2#' <<<"$url")

emit "agy($reviewer) 에 $url 리뷰를 요청했다. 이어서 할 일:
1. $HC wait $reviewer 로 리뷰가 끝나기를 기다린다. 한 번의 도구 호출에 wait 하나만 쓰고, timeout 은 실패가 아니라 중간 확인이므로 새 호출로 다시 기다린다. sleep·반복문으로 기다리지 않는다.
   status 가 blocked 로 돌아오면 agy 가 명령 실행 허락을 기다리는 것이다. $HC read $reviewer 로 무엇을 묻는지 보고, 대신 승인하지 말고 사용자에게 agy pane 에서 승인해 달라고 알린다. 리뷰가 이미 올라갔는지는 2번으로 확인한다.
2. 끝나면 리뷰를 읽는다: gh pr view $url --comments, gh api $repo_path/reviews, gh api $repo_path/comments
3. 지적마다 실제 코드로 타당한지 확인한다. 타당한 것만 고치고, 검증한 뒤 커밋·push 한다.
4. 받아들이지 않은 지적은 이유와 함께 사용자에게 보고한다.
재리뷰는 자동으로 돌지 않는다. 필요하면 ~/.claude/hooks/agy-review-request.sh $url 을 실행한다."
exit 0
