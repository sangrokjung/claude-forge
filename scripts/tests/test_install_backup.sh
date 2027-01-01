#!/usr/bin/env bash
# 실제 설치기를 격리된 저장소/HOME에서 끝까지 실행한다. 외부 도구는 가짜다.
# 사용: bash scripts/tests/test_install_backup.sh [비교할 install.sh]
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INSTALLER="${1:-$ROOT/install.sh}"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

setup_case() {
    CASE=$(mktemp -d "$TMP/case.XXXXXX")
    REPO="$CASE/repo"
    mkdir -p "$REPO" "$CASE/home/.claude" "$CASE/bin"
    cp -R "$ROOT/." "$REPO/"
    cp "$INSTALLER" "$REPO/install.sh"
    # cc-chips is absent/empty in some checkouts: only fill the test copy.
    mkdir -p "$REPO/cc-chips"
    if [ -z "$(ls -A "$REPO/cc-chips")" ]; then
        printf 'fixture\n' > "$REPO/cc-chips/fixture"
    fi
    export HOME="$CASE/home"
    TARGET="$HOME/.claude"
    for tool in node npx claude git; do
        printf '#!/bin/sh\nexit 0\n' > "$CASE/bin/$tool"
    done
    cat > "$CASE/bin/date" <<'STUB'
#!/bin/sh
printf '20300102_030405\n'
STUB
    chmod +x "$CASE/bin/"*
    export PATH="$CASE/bin:$ORIGINAL_PATH"
    BACKUP="$TARGET/.backup-20300102_030405"
}

seed_user() {
    for name in agents commands hooks; do
        mkdir -p "$TARGET/$name"
        printf 'user %s\n' "$name" > "$TARGET/$name/personal"
    done
    printf '{"personal":true}\n' > "$TARGET/settings.json"
    printf 'leave alone\n' > "$TARGET/settings.local.json"
}

run_install() {
    # read -n 1 consumes one character; supply enough n answers for both versions.
    printf 'nnnnnnnnnnnnnnnn' | bash "$REPO/install.sh" "$@" > "$CASE/out" 2> "$CASE/err"
}

check_user_backup() {
    local folder="$1" name
    for name in agents commands hooks; do
        test "$(cat "$folder/$name/personal")" = "user $name"
        test -L "$TARGET/$name"
        test "$(readlink "$TARGET/$name")" = "$REPO/$name"
    done
    test "$(cat "$folder/settings.json")" = '{"personal":true}'
    test -L "$TARGET/settings.json"
    cmp "$TARGET/settings.json" "$REPO/settings.json"
    test "$(cat "$TARGET/settings.local.json")" = 'leave alone'
    test "$(find "$TARGET" -maxdepth 1 -name '.backup-*' | wc -l | tr -d ' ')" = 1
    python3 - "$folder" <<'PY'
import os, stat, sys
assert stat.S_IMODE(os.stat(sys.argv[1]).st_mode) == 0o700
PY
    grep -F "$folder" "$CASE/out" >/dev/null
    grep -Ei 'restore|되돌' "$CASE/out" >/dev/null
}

case_upgrade() { seed_user; run_install --upgrade; check_user_backup "$BACKUP"; }
case_decline() { seed_user; run_install; check_user_backup "$BACKUP"; }
case_accept() {
    # y 는 예전처럼 폴더를 통째로 옮긴다. 따로 옮길 것이 없으니 .backup- 폴더는 없어야 한다.
    local whole="$TARGET.backup.20300102_030405" name
    seed_user
    printf 'ynnnnnnnnnnnnnnn' | bash "$REPO/install.sh" > "$CASE/out" 2> "$CASE/err"
    for name in agents commands hooks; do
        test "$(cat "$whole/$name/personal")" = "user $name"
    done
    test "$(cat "$whole/settings.json")" = '{"personal":true}'
    test "$(cat "$whole/settings.local.json")" = 'leave alone'
    grep -F "Backed up to $whole" "$CASE/out" >/dev/null
    test -L "$TARGET/agents"
    test -z "$(find "$TARGET" -maxdepth 1 -name '.backup-*' -print)"
}

case_failure() {
    local tool="$1" rc=0
    seed_user
    if [ "$tool" = mv ]; then
        printf '#!/bin/sh\nexit 73\n' > "$CASE/bin/mv"
    else
        cat > "$CASE/bin/mkdir" <<'STUB'
#!/bin/sh
for arg do
    case "$arg" in */.backup-*) exit 73 ;; esac
done
exec /bin/mkdir "$@"
STUB
    fi
    chmod +x "$CASE/bin/$tool"
    run_install --upgrade || rc=$?
    test "$rc" -ne 0
    test -d "$TARGET/agents" && test ! -L "$TARGET/agents"
    test "$(cat "$TARGET/agents/personal")" = 'user agents'
    test "$(cat "$TARGET/commands/personal")" = 'user commands'
    test "$(cat "$TARGET/hooks/personal")" = 'user hooks'
    test "$(cat "$TARGET/settings.json")" = '{"personal":true}'
    test ! -e "$TARGET/rules"
    test ! -e "$TARGET/.forge-meta.json"
    grep -F "$TARGET/agents" "$CASE/err" >/dev/null
}

case_collision() {
    seed_user
    mkdir "$BACKUP"
    printf 'old backup\n' > "$BACKUP/sentinel"
    run_install --upgrade
    test "$(cat "$BACKUP/sentinel")" = 'old backup'
    test "$(cat "$BACKUP-2/agents/personal")" = 'user agents'
    # A second run with new user content must claim -3, never reuse -2.
    rm "$TARGET/agents"
    mkdir "$TARGET/agents"
    printf 'second\n' > "$TARGET/agents/personal"
    run_install --upgrade
    test "$(cat "$BACKUP-3/agents/personal")" = second
    test "$(cat "$BACKUP-2/agents/personal")" = 'user agents'
    test "$(cat "$BACKUP/sentinel")" = 'old backup'
}

case_repo_links() {
    local name
    for name in agents rules commands scripts skills hooks libs reference cc-chips cc-chips-custom settings.json; do
        ln -s "$REPO/$name" "$TARGET/$name"
    done
    # Also exercise a relative link to the same repository path.
    rm "$TARGET/agents"
    ln -s '../../repo/agents' "$TARGET/agents"
    run_install --upgrade
    test -L "$TARGET/agents"
    test -z "$(find "$TARGET" -maxdepth 1 -name '.backup-*' -print)"
}

case_foreign_link() {
    mkdir "$CASE/foreign"
    printf 'external\n' > "$CASE/foreign/personal"
    ln -s "$CASE/foreign" "$TARGET/agents"
    ln -s "$CASE/missing" "$TARGET/commands"
    ln -s "$CASE/missing-settings" "$TARGET/settings.json"
    run_install --upgrade
    test -L "$BACKUP/agents"
    test "$(readlink "$BACKUP/agents")" = "$CASE/foreign"
    test -L "$BACKUP/commands"
    test "$(readlink "$BACKUP/commands")" = "$CASE/missing"
    test -L "$BACKUP/settings.json"
    test "$(readlink "$BACKUP/settings.json")" = "$CASE/missing-settings"
    test "$(cat "$CASE/foreign/personal")" = external
    test "$(ls -A "$CASE/foreign")" = personal
}

snapshot() {
    python3 - "$CASE/home" "$REPO" <<'PY'
import os, sys, hashlib, json
result = []
for root in sys.argv[1:]:
    for path, dirs, files in os.walk(root, followlinks=False):
        for name in sorted(dirs + files):
            p = os.path.join(path, name)
            st = os.lstat(p)
            content = os.readlink(p) if os.path.islink(p) else (hashlib.sha256(open(p, 'rb').read()).hexdigest() if os.path.isfile(p) else '')
            result.append((p, st.st_mode, st.st_mtime_ns, content))
print(json.dumps(sorted(result)))
PY
}
case_dry_run() {
    seed_user
    ln -s "$CASE/missing" "$TARGET/rules"
    snapshot > "$CASE/before"
    run_install --upgrade --dry-run
    snapshot > "$CASE/after"
    cmp "$CASE/before" "$CASE/after"
    grep -E 'would (move|mv)' "$CASE/out" >/dev/null
}

case_wsl_copy() {
    # WSL 에서 저장소가 /mnt/ 아래면 링크 대신 복사한다. 시험 복사본만 그 갈래로 들어가게 바꾼다.
    local name
    seed_user
    sed -e 's|^detect_platform$|detect_platform; PLATFORM=wsl|' \
        -e "s|== /mnt/\* |== $CASE/* |" "$REPO/install.sh" > "$CASE/wsl.sh"
    test "$(diff "$REPO/install.sh" "$CASE/wsl.sh" | grep -c '^>')" = 2
    cp "$CASE/wsl.sh" "$REPO/install.sh"
    run_install --upgrade
    grep -F 'Using copies instead of symlinks' "$CASE/out" >/dev/null
    for name in agents commands hooks; do
        test "$(cat "$BACKUP/$name/personal")" = "user $name"
        test -d "$TARGET/$name" && test ! -L "$TARGET/$name"
        test ! -e "$TARGET/$name/personal"
        test -n "$(ls -A "$TARGET/$name")"
    done
    test "$(cat "$BACKUP/settings.json")" = '{"personal":true}'
    test ! -L "$TARGET/settings.json"
    cmp "$TARGET/settings.json" "$REPO/settings.json"
    test "$(cat "$TARGET/settings.local.json")" = 'leave alone'
    # 설치된 복사본을 고친 뒤 다시 올려도 그 내용이 새 백업 폴더에 남아야 한다.
    printf 'edited copy\n' > "$TARGET/agents/personal"
    run_install --upgrade
    test "$(cat "$BACKUP-2/agents/personal")" = 'edited copy'
    test "$(cat "$BACKUP/agents/personal")" = 'user agents'
}

case_empty_cc_chips() {
    # ZIP 으로 받았거나 서브모듈을 못 받은 사본: cc-chips 를 설치하지 않으니, 쓰던 것에 손대면 안 된다.
    local theme before
    rm -rf "$REPO/cc-chips" && mkdir "$REPO/cc-chips"
    mkdir -p "$TARGET/cc-chips/themes"
    printf 'my engine\n' > "$TARGET/cc-chips/engine.sh"
    for theme in "$REPO/cc-chips-custom/themes/"*.sh; do
        printf 'my theme\n' > "$TARGET/cc-chips/themes/$(basename "$theme")"
    done
    before=$(cd "$TARGET/cc-chips" && find . -type f -exec cksum {} + | sort)
    run_install --upgrade
    grep -F 'Skipping cc-chips/' "$CASE/out" >/dev/null
    test "$(cd "$TARGET/cc-chips" && find . -type f -exec cksum {} + | sort)" = "$before"
}

case_repo_is_target() {
    # ~/.claude 가 이 저장소이거나 이 저장소를 가리키는 링크: 옮길 곳이 없으니 아무것도 바꾸지 않고 멈춘다.
    local how="$1" rc=0
    rmdir "$TARGET"
    if [ "$how" = link ]; then
        ln -s "$REPO" "$TARGET"
    else
        mv "$REPO" "$TARGET"
        REPO="$TARGET"
    fi
    mkdir "$CASE/mine" && printf 'mine\n' > "$CASE/mine/personal"
    rm -rf "$REPO/rules" && ln -s "$CASE/mine" "$REPO/rules"
    snapshot > "$CASE/before"
    run_install --upgrade || rc=$?
    snapshot > "$CASE/after"
    test "$rc" -ne 0
    cmp "$CASE/before" "$CASE/after"
}

case_dry_run_accept() {
    # y 면 폴더째 한 번 옮긴다. 미리 보기에 항목별 이동이 또 나오면 안 된다.
    seed_user
    printf 'y' | bash "$REPO/install.sh" --dry-run > "$CASE/out" 2> "$CASE/err"
    grep -F "would mv $TARGET" "$CASE/out" >/dev/null
    test "$(grep -c 'would move ' "$CASE/out")" = 0
}

case_late_failure() {
    # 몇 개를 바꾼 뒤 중간에서 옮기지 못하면: 옮긴 것은 백업에, 못 옮긴 것은 제자리에 있어야 한다.
    local rc=0
    seed_user
    cat > "$CASE/bin/mv" <<'STUB'
#!/bin/sh
case "$1" in */hooks) exit 73 ;; esac
exec /bin/mv "$@"
STUB
    chmod +x "$CASE/bin/mv"
    run_install --upgrade || rc=$?
    test "$rc" -ne 0
    test "$(cat "$BACKUP/agents/personal")" = 'user agents'
    test "$(cat "$BACKUP/commands/personal")" = 'user commands'
    test "$(cat "$TARGET/hooks/personal")" = 'user hooks'
    test "$(cat "$TARGET/settings.json")" = '{"personal":true}'
    grep -F "$BACKUP" "$CASE/out" >/dev/null
}

run_case() {
    local name="$1" want="$2" got rc
    shift 2
    ( set -e; setup_case; "$@" ) > "$TMP/detail" 2>&1
    rc=$?
    [ "$rc" -eq 0 ] && got=PASS || got=BLOCK
    if [ "$got" = "$want" ]; then
        printf '  ok   %-44s %s\n' "$name" "$got"
        PASS=$((PASS + 1))
    else
        printf '  FAIL %-44s want=%s got=%s\n' "$name" "$want" "$got"
        cat "$TMP/detail"
        FAIL=$((FAIL + 1))
    fi
}
ORIGINAL_PATH="$PATH"
run_case 'a: upgrade preserves user content' PASS case_upgrade
run_case 'b: declined prompt still preserves content' PASS case_decline
run_case 'accepted prompt still moves the whole folder' PASS case_accept
run_case 'c: move failure stops before replacement' PASS case_failure mv
run_case 'c: mkdir failure stops before replacement' PASS case_failure mkdir
run_case 'd: collisions and consecutive runs' PASS case_collision
run_case 'e: repository links need no backup' PASS case_repo_links
run_case 'f: foreign and dangling links are moved' PASS case_foreign_link
run_case 'g: dry-run changes no files' PASS case_dry_run
run_case 'h: WSL copy mode moves content first' PASS case_wsl_copy
run_case 'i: skipped cc-chips leaves yours alone' PASS case_empty_cc_chips
run_case 'j: ~/.claude is the repository' PASS case_repo_is_target folder
run_case 'j: ~/.claude links to the repository' PASS case_repo_is_target link
run_case 'k: dry-run answered y previews one move' PASS case_dry_run_accept
run_case 'l: a later move fails, nothing is lost' PASS case_late_failure
printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
