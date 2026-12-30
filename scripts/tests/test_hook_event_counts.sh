#!/bin/bash
# Repository event inventory, not a check of the current official Claude Code spec.
# Run: bash scripts/tests/test_hook_event_counts.sh
# To check an older documentation tree:
#   HOOK_EVENT_ROOT=/path/to/tree bash scripts/tests/test_hook_event_counts.sh
# Uses only bash and jq; creates no temporary files.
set -uo pipefail

ROOT="${HOOK_EVENT_ROOT:-$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)}"
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

# Count example files separately from unique event names in their Event headers.
EXAMPLES=()
shopt -s nullglob
for file in "$ROOT"/hooks/examples/*.example; do
    event=""
    headers=0
    while IFS= read -r line; do
        if [[ "$line" == '# Event: '* ]]; then
            event="${line#\# Event: }"
            headers=$((headers + 1))
        fi
    done < "$file"
    if [[ "$headers" -eq 1 && "$event" =~ ^[A-Za-z]+$ ]]; then
        EXAMPLES+=("$event")
    else
        bad "one Event header in ${file##*/}"
    fi
done

COUNTS=$(printf '%s\n' "${EXAMPLES[@]}" | jq -Rn \
    --slurpfile settings "$ROOT/settings.json" --rawfile doc "$ROOT/hooks/README.md" '
    ($settings[0].hooks | keys) as $wired |
    ([inputs | select(length > 0)]) as $files |
    ($files | unique) as $examples |
    # Scope parsing to the catalog: other tables describe handler types and migration.
    ($doc | split("## Event Catalog\n")[1] | split("\n## ")[0]) as $catalog |
    ($catalog | split("### Additional events")[0] | split("\n") |
      map(select(test("^\\| [^|]+ \\| `[A-Za-z]+` \\|")) | split("|") |
        {category: .[1], event: (.[2] | capture("`(?<name>[A-Za-z]+)`").name)})) as $rows |
    ($rows | map(.event) | unique) as $main |
    ($catalog | split("### Additional events")[1] |
      [scan("(?m)^\\| `([A-Za-z]+)` \\|") | .[0]] | unique) as $additional |
    ($wired + $examples | unique) as $covered |
    ($main + $additional | unique) as $listed |
    {wired: ($wired | length), files: ($files | length), examples: ($examples | length),
     overlap: ($wired - ($wired - $examples) | length), covered: ($covered | length),
     rows: ($rows | length), main: ($main | length), additional: ($additional | length),
     categories: ($rows | map(.category) | unique | length), listed: ($listed | length),
     only: ($listed - $covered | length),
     missing: ($covered - $listed), main_only: ($main - $covered),
     additional_covered: ($additional - ($additional - $covered))}
') || { bad "read event inventory"; exit 1; }
printf 'Inventory: %s\n' "$COUNTS"

if jq -e '.wired > 0 and .files > 0 and .main > 0 and .additional > 0
    and .missing == [] and .additional_covered == []
    and .covered == (.wired + .examples - .overlap)
    and .listed == (.covered + .only)' <<< "$COUNTS" >/dev/null; then
    ok "catalog contains every wired and example event; additional events are list-only"
else
    bad "catalog event membership"
fi

# Each expression selects the current inventory wording, leaving historical release
# notes alone. All matches must have the computed counts; missing text also fails.
check() { # label file regex expected-counts-jq-expression
    local label="$1" file="$2" pattern="$3" expected="$4"
    local want
    want=$(jq -c "$expected" <<< "$COUNTS") || { bad "$label (expected counts)"; return; }
    if jq -en --rawfile doc "$ROOT/$file" --arg pattern "$pattern" --argjson want "$want" '
        [$doc | match($pattern; "g") | .captures[].string | tonumber] == $want
    ' >/dev/null; then ok "$label"; else bad "$label"; fi
}

check "hooks introduction" hooks/README.md \
    "wired for ([0-9]+) lifecycle events, plus examples for ([0-9]+) events \\(([0-9]+) distinct combined\\)" \
    '[.wired, .examples, .covered]'
check "catalog tables and categories" hooks/README.md \
    'lists \*\*([0-9]+) distinct event names\*\* below: ([0-9]+) in the main table across ([0-9]+) categories and ([0-9]+) in the additional table' \
    '[.listed, .main, .categories, .additional]'
check "catalog wiring and examples" hooks/README.md \
    '`settings.json` wires ([0-9]+) events; `hooks/examples/` has ([0-9]+) `.example` files covering ([0-9]+) events' \
    '[.wired, .files, .examples]'
check "catalog overlap and list-only events" hooks/README.md \
    '([0-9]+) events occur in both, so their union is ([0-9]+) events; the other ([0-9]+) are listed only' \
    '[.overlap, .covered, .only]'
check "additional event count" hooks/README.md \
    'following ([0-9]+) event names are listed separately' '[.additional]'
check "English overview" README.md \
    'Wires ([0-9]+) lifecycle events; examples cover ([0-9]+) events \(([0-9]+) distinct combined\)' \
    '[.wired, .examples, .covered]'
check "English examples" README.md \
    '([0-9]+) additional `.example` files live' '[.files]'
check "English event inventory" README.md \
    'Wired events: ([0-9]+); example events: ([0-9]+); union: ([0-9]+) distinct events; repository catalog: ([0-9]+) events \(([0-9]+) listed only\)' \
    '[.wired, .examples, .covered, .listed, .only]'
check "English example tree" README.md \
    'Opt-in .example files for ([0-9]+) events \(([0-9]+) files\)' '[.examples, .files]'
check "Korean examples" README.ko.md \
    '예제는 이벤트당 하나씩 ([0-9]+)개입니다' '[.files]'
check "Korean event inventory" README.ko.md \
    '연결된 이벤트는 ([0-9]+)개, 예제가 있는 이벤트는 ([0-9]+)개이며, 중복을 뺀 합집합은 ([0-9]+)개입니다. 저장소 목록에는 ([0-9]+)개가 있고, 그중 ([0-9]+)개는 연결이나 예제 없이 목록에만 있습니다' \
    '[.wired, .examples, .covered, .listed, .only]'
check "Korean example tree" README.ko.md \
    '([0-9]+)개 이벤트의 opt-in 예제 \(([0-9]+)개 파일\)' '[.examples, .files]'
check "Chinese overview" README.zh.md \
    '已连接 ([0-9]+) 个生命周期事件；示例涉及 ([0-9]+) 个事件（去重合计 ([0-9]+) 个）' \
    '[.wired, .examples, .covered]'
check "Chinese examples" README.zh.md \
    '额外 ([0-9]+) 个可选示例钩子' '[.files]'
check "Chinese event inventory" README.zh.md \
    '已连接事件 ([0-9]+) 个，示例涉及事件 ([0-9]+) 个，去重合计 ([0-9]+) 个；仓库目录列出 ([0-9]+) 个事件，其中 ([0-9]+) 个仅列名' \
    '[.wired, .examples, .covered, .listed, .only]'
check "Chinese example tree" README.zh.md \
    '([0-9]+) 个事件的可选示例（([0-9]+) 个文件）' '[.examples, .files]'

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
