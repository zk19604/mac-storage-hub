#!/usr/bin/env bash
# Plain shell tests for scripts/. Run: tests/scripts/test-scripts.sh
# Uses throwaway fixture repos in a temp folder whose path contains spaces. Never builds or signs anything.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0
FAIL=0
WORK="$(mktemp -d "${TMPDIR:-/tmp}/storagehub script tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }
check_fails() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$name"; else ok "$name"; fi; }

# Variables and command substitutions must be quoted: strip comments and quoted strings, then look for a bare $.
unquoted_expansions() {
  python3 -I - "$1" <<'PY'
import re, sys
# Tracks quoting with a stack so nested forms like "$(dirname "$0")" and "${A[@]+"${A[@]}"}" are understood.
# Reports a $ expansion that appears in an unquoted context (top level or inside an unquoted $(...)).
bad = []
for n, line in enumerate(open(sys.argv[1], encoding="utf-8"), 1):
    s = line.rstrip("\n")
    if s.lstrip().startswith("#"):
        continue
    # Assignments, [[ ]] tests and arithmetic don't word-split.
    probe = re.sub(r"\$\(\(.*?\)\)", "", s)
    probe = re.sub(r"\[\[.*?\]\]", "", probe)
    # A plain assignment (NAME=value) never word-splits its value.
    if re.match(r"^\s*(local\s+|export\s+|readonly\s+)?[A-Za-z_][A-Za-z0-9_]*=", probe):
        continue
    stack, i, flagged = [], 0, False
    while i < len(probe):
        c, top = probe[i], (stack[-1] if stack else None)
        nxt = probe[i + 1] if i + 1 < len(probe) else ""
        if top == "sq":
            if c == "'": stack.pop()
        elif c == "\\":
            i += 1
        elif top in (None, "cmd") and c == "#" and (i == 0 or probe[i - 1] in " \t;"):
            break
        elif top == "dq":
            if c == '"': stack.pop()
            elif c == "$" and nxt == "(": stack.append("cmd"); i += 1
            elif c == "$" and nxt == "{": stack.append("brace"); i += 1
        elif top == "brace":
            if c == "}": stack.pop()
            elif c == '"': stack.append("dq")
            elif c == "'": stack.append("sq")
        else:  # unquoted: top level or inside $(...)
            if c == "'": stack.append("sq")
            elif c == '"': stack.append("dq")
            elif c == ")" and top == "cmd": stack.pop()
            elif c == "$" and re.match(r"[A-Za-z_{(@*#?0-9]", nxt):
                flagged = True
                if nxt == "(": stack.append("cmd"); i += 1
                elif nxt == "{": stack.append("brace"); i += 1
        i += 1
    if flagged:
        bad.append(f"{n}: {s.strip()}")
print("\n".join(bad))
PY
}

for script in build-dmg.sh bump-version.sh test-core.sh typecheck-app.sh measure-cpu.sh; do
  path="$ROOT/scripts/$script"
  check "$script exists and is executable" test -x "$path"
  [[ -f "$path" ]] || continue
  check "$script uses set -euo pipefail" grep -q '^set -euo pipefail' "$path"
  check "$script parses" bash -n "$path"
  found="$(unquoted_expansions "$path")"
  if [[ -z "$found" ]]; then ok "$script quotes every expansion"; else bad "$script quotes every expansion"; printf '%s\n' "$found" | sed 's/^/       /'; fi
done

# --- Fixture repo with spaces in its path ---------------------------------------------------------
make_fixture() {
  local dir="$1"
  mkdir -p "$dir/scripts"
  cp "$ROOT/scripts/bump-version.sh" "$ROOT/scripts/build-dmg.sh" "$dir/scripts/" 2>/dev/null || true
  cat > "$dir/project.yml" <<'YML'
name: StorageHub
settings:
  base:
    MARKETING_VERSION: "0.1.0"
    CURRENT_PROJECT_VERSION: "7"
YML
  printf '# Changelog\n\n## Unreleased\n- something\n' > "$dir/CHANGELOG.md"
  git -C "$dir" init -q
  git -C "$dir" -c user.name=t -c user.email=t@example.invalid add -A
  git -C "$dir" -c user.name=t -c user.email=t@example.invalid commit -qm init
}

FX="$WORK/repo with spaces"
make_fixture "$FX"

if [[ -x "$FX/scripts/bump-version.sh" ]]; then
  check_fails "bump-version: no argument fails" "$FX/scripts/bump-version.sh"
  check_fails "bump-version: invalid version fails" "$FX/scripts/bump-version.sh" "1.2"
  check_fails "bump-version: shell metacharacters rejected" "$FX/scripts/bump-version.sh" '1.2.3"; touch pwned; "'
  check "bump-version: project.yml untouched after failures" grep -q 'MARKETING_VERSION: "0.1.0"' "$FX/project.yml"
  check "no stray file from injection attempt" test ! -e "$FX/pwned"
  check "bump-version: sets 1.2.3" "$FX/scripts/bump-version.sh" "1.2.3"
  check "bump-version: marketing version written" grep -q 'MARKETING_VERSION: "1.2.3"' "$FX/project.yml"
  check "bump-version: build number incremented" grep -q 'CURRENT_PROJECT_VERSION: "8"' "$FX/project.yml"
  check "bump-version: changelog section added" grep -q '^## 1.2.3' "$FX/CHANGELOG.md"
  # The bump left the tree dirty: a second bump must refuse.
  check_fails "bump-version: refuses a dirty tree" "$FX/scripts/bump-version.sh" "1.2.4"
  check "bump-version: --allow-dirty overrides" "$FX/scripts/bump-version.sh" --allow-dirty "1.2.4"
else
  bad "bump-version.sh present in fixture"
fi

FX2="$WORK/repo two"
make_fixture "$FX2"
sed -i '' '/MARKETING_VERSION/d' "$FX2/project.yml"
git -C "$FX2" -c user.name=t -c user.email=t@example.invalid commit -qam "drop version"
if [[ -x "$FX2/scripts/build-dmg.sh" ]]; then
  out="$("$FX2/scripts/build-dmg.sh" 2>&1 || true)"
  if grep -qi 'version' <<<"$out" && ! "$FX2/scripts/build-dmg.sh" >/dev/null 2>&1; then ok "build-dmg: fails on a missing version"; else bad "build-dmg: fails on a missing version"; fi
  check "build-dmg: built nothing" test ! -d "$FX2/dist"
  touch "$FX/untracked file"
  out="$(REQUIRE_CLEAN=1 "$FX/scripts/build-dmg.sh" 2>&1 || true)"
  if grep -qi 'uncommitted' <<<"$out"; then ok "build-dmg: REQUIRE_CLEAN refuses a dirty tree"; else bad "build-dmg: REQUIRE_CLEAN refuses a dirty tree"; fi
else
  bad "build-dmg.sh present in fixture"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
