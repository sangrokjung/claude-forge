#!/bin/bash
# Router/agent inventory regression. Optional path checks an older document:
# git show HEAD:commands/agent-router.md > /tmp/agent-router-before.md
# bash scripts/tests/test_agent_router.sh /tmp/agent-router-before.md
set -uo pipefail
export LC_ALL=C
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ROUTER="${1:-$ROOT/commands/agent-router.md}"
[ -r "$ROUTER" ] || { echo "FAIL: router document missing: $ROUTER"; exit 1; }
PASS=0; FAIL=0
ok(){ printf '  ok   %s\n' "$1"; PASS=$((PASS+1)); }
no(){ printf '  FAIL %s\n' "$1"; FAIL=$((FAIL+1)); }
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT

# Read only the YAML frontmatter name, not names mentioned in descriptions.
for file in "$ROOT"/agents/*.md; do
  awk 'NR == 1 { next } /^---$/ { exit }
    /^name:/ { sub(/^name:[[:space:]]*/, ""); print; exit }' "$file"
done | sort -u > "$WORK/agents"
[ -s "$WORK/agents" ] || { no "agent inventory is empty"; exit 1; }

# The routing table uses column 2 for names. Include every non-header cell,
# so a typo or an unavailable skill/command target cannot silently disappear.
awk -F '|' '/^\|/ {
  name=$3
  gsub(/[`[:space:]]/, "", name)
  if (name != "에이전트" && name !~ /^[-:]*$/) print name
}' "$ROUTER" | sort -u > "$WORK/routed"

# Boundary notes quote agent names in backticks; validate those references too.
awk '{
  while (match($0, /`[a-z][a-z0-9]*(-[a-z0-9]+)+`/)) {
    print substr($0, RSTART+1, RLENGTH-2)
    $0=substr($0, RSTART+RLENGTH)
  }
}' "$ROUTER" > "$WORK/notes"
sort -u "$WORK/routed" "$WORK/notes" > "$WORK/references"

UNKNOWN=$(comm -23 "$WORK/references" "$WORK/agents")
MISSING=$(comm -23 "$WORK/agents" "$WORK/routed")
if [ -z "$UNKNOWN" ]; then
  ok "all router references are deployed agents"
else
  no "unknown agent references: $UNKNOWN"
fi
if [ -z "$MISSING" ]; then
  ok "all deployed agents appear in the routing table"
else
  no "agents missing from routing table: $MISSING"
fi
while IFS= read -r name; do
  [ -f "$ROOT/agents/$name.md" ] || no "agent name has no matching file: $name"
done < "$WORK/agents"
echo "PASS=$PASS FAIL=$FAIL"
exit $((FAIL > 0))
