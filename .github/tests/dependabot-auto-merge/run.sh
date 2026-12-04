#!/usr/bin/env bash
# Tests for the "Classify update" step of .github/workflows/dependabot-auto-merge.yml.
#
# The step is extracted from the workflow and run as GitHub runs a default-shell
# step (bash -e), with a fake `gh` that answers `gh pr diff --name-only`.
# Fixtures marked "run" are fetch-metadata outputs and titles of real runs in
# versiontracker (2026-10-26 to 2026-11-16), ported from its pytest suite.
#
# Usage: bash .github/tests/dependabot-auto-merge/run.sh   (from the repo root)
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
WORKFLOW="$ROOT/.github/workflows/dependabot-auto-merge.yml"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

python3 - "$WORKFLOW" "$TMP/classify.sh" <<'PY' || { echo "FAIL: could not extract the Classify step"; exit 1; }
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["auto-merge"]["steps"]
run = [s["run"] for s in steps if s.get("id") == "classify"]
assert len(run) == 1, "expected one step with id 'classify'"
assert "${{" not in run[0], "PR-controlled data must reach the script through env, not ${{ }}"
open(sys.argv[2], "w").write(run[0])
PY

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = "pr diff" ]; then printf '%s' "$STUB_FILES"; exit 0; fi
echo "unexpected: gh $*" >&2; exit 2
EOF
chmod +x "$TMP/bin/gh"

P='"version-update:semver-patch"'; MI='"version-update:semver-minor"'; MA='"version-update:semver-major"'
# dep <name> <type> <updateType JSON> <prevVersion>
dep() { jq -cn --arg n "$1" --arg t "$2" --argjson u "$3" --arg p "$4" '{dependencyName:$n, dependencyType:$t, updateType:$u, prevVersion:$p}'; }

pass=0; fail=0
# check <expected decision> <deps json> [title] [files, newline-separated] [hold-packages] [minor-dev]
check() {
  local expected=$1 deps=$2 title=${3:-} files=${4-constraints.txt} hold=${5-ruff} minor_dev=${6:-true}
  local out="$TMP/out" sum="$TMP/sum" log="$TMP/log" got rc
  : > "$out"; : > "$sum"
  (cd "$TMP" && PATH="$TMP/bin:$PATH" DEPS_JSON="$deps" TITLE="$title" STUB_FILES="$files" HOLD="$hold" \
    MINOR_DEV="$minor_dev" PR_URL=https://github.com/o/r/pull/0 GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$sum" \
    bash --noprofile --norc -e "$TMP/classify.sh") > "$log" 2>&1
  rc=$?
  got=$(sed -n 's/^decision=//p' "$out")
  if [ "$rc" = 0 ] && [ "$got" = "$expected" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: expected '$expected', got '$got' (exit $rc) — deps=$deps title=$title"
    sed 's/^/    /' "$log"
  fi
}

# --- policy ---------------------------------------------------------------
check merge  "[$(dep requests direct:production "$P" 2.31.0)]"
check merge  "[$(dep pytest direct:development "$MI" 8.1.0)]"
check review "[$(dep requests direct:production "$MI" 2.31.0)]"
check review "[$(dep urllib3 indirect "$MI" 2.0.0)]"
check major  "[$(dep django direct:production "$MA" 4.2.0)]"
check major  "[$(dep actions/checkout direct:production "$MA" 4)]"
check merge  "[$(dep actions/checkout direct:production "$P" 4.1.0)]"
check review "[$(dep pytest direct:development "$MI" 8.1.0)]" "" "" ruff false
# grouped PRs: every dependency must qualify; any major labels the PR
check review "[$(dep pytest direct:development "$MI" 8.1.0),$(dep urllib3 indirect "$MI" 2.0.0)]"
check merge  "[$(dep pytest direct:development "$MI" 8.1.0),$(dep urllib3 indirect "$P" 2.0.0)]"
check major  "[$(dep a direct:production "$P" 1.0.0),$(dep b direct:development "$MA" 1.0.0)]"
check major  "[$(dep ruff direct:development "$MA" 0.8.1)]"
# unknown level (e.g. a docker digest update) or no metadata: review; empty
# fields must not shift the others
check merge  "[$(dep a "" "$P" 1.0.0)]"
check review "[$(dep a direct:production "\"\"" '1.0,>=0.9')]" "deps(deps): update a requirement from <1.0,>=0.9 to >=0.9.1,<1.0" ""
check review "[$(dep python direct:production null 3.12)]"
check review "[$(dep a direct:production "$P" 1.0.0),$(dep b direct:production null 1.0)]"
check review "[]"
check review ""

# --- hold-packages: whole-name, case-insensitive ------------------------------
check review "[$(dep ruff direct:development "$P" 0.17.0)]"
check review "[$(dep Ruff direct:development "$P" 0.17.0)]"
check review "[$(dep mypy direct:development "$P" 1.0.0),$(dep ruff direct:development "$P" 0.17.0)]"
check merge  "[$(dep trufflesecurity/trufflehog direct:production "$P" 3.99.2)]"   # run: contains 'ruff'
check merge  "[$(dep ruff-lsp direct:development "$P" 0.1.0)]"
check merge  "[$(dep ruff direct:development "$P" 0.17.0)]" "" "" ""
check review "[$(dep cryptography direct:production "$P" 42.0.0)]" "" "" "ruff, cryptography,requests"

# --- requirement-range updates (versiontracker runs) ---------------------------
T='deps(deps): update'
check merge  "[$(dep sphinx direct:production "$MA" '10.0.0,>=9.1.0')]" "$T sphinx requirement from <10.0.0,>=9.1.0 to >=9.1.1,<10.0.0"            # run #346
check merge  "[$(dep virtualenv direct:production "$MA" '22.0.0,>=21.14.6')]" "$T virtualenv requirement from <22.0.0,>=21.14.6 to >=21.14.13,<22.0.0"  # run #348
check review "[$(dep filelock direct:production "$MA" '5.0.0,>=4.1.1')]" "$T filelock requirement from <5.0.0,>=4.1.1 to >=4.2.4,<5.0.0"           # run #347: minor
check merge  "[$(dep filelock direct:development "$MA" '5.0.0,>=4.1.1')]" "$T filelock requirement from <5.0.0,>=4.1.1 to >=4.2.4,<5.0.0"          # minor dev
check merge  "[$(dep types-setuptools direct:production "$MA" '85.0.0,>=84.0.0.20260812')]" "$T types-setuptools requirement from <85.0.0,>=84.0.0.20260812 to >=84.0.0.20261006,<85.0.0"
check review "[$(dep pre-commit direct:production "$MA" '>=4.6.2')]" "$T pre-commit requirement from >=4.6.2 to >=4.7.0"                       # minor
check merge  "[$(dep sphinx direct:production "$MA" '10.0.0,>=9.1.0')]" "$T sphinx requirement from <10.0.0,>=9.1.0 to >=9.1.1,<10.0.0 in /docs"
# a moved or dropped upper bound is major
check major  "[$(dep coverage direct:production "$P" '8.0.0,>=7.16.2')]" "$T coverage requirement from <8.0.0,>=7.16.2 to >=7.16.2,<9.0.0"
check major  "[$(dep coverage direct:production "$P" '8.0.0,>=7.16.2')]" "$T coverage requirement from <8.0.0,>=7.16.2 to >=7.16.3"
# unreadable or normalisation-only titles, and multi-file PRs: a fetch-metadata
# major stays major (labelled for a human); any other level becomes unknown (review)
check major  "[$(dep x direct:production "$MA" '10.0.0,>=9.1.0')]" "deps(deps): something Dependabot never titles a range update"
check major  "[$(dep x direct:production "$MA" '10.0.0,>=9.1.0')]" "$T sphinx requirement from <10.0.0,>=9.1.0 to <10.0.0,>=9.1.0"
check major  "[$(dep x direct:production "$MA" '10,>=9.1')]" "$T x requirement from >=9.1,<10 to >=9.1.0,<10"
check review "[$(dep x direct:production "$P" '10,>=9.1')]" "$T x requirement from >=9.1,<10 to >=9.1.0,<10"
check major  "[$(dep x direct:production "$MA" '10.0.0,>=9.1.0')]" "$T sphinx requirement from <10.0.0,>=9.1.0 to >=9.1.1,<10.0.0" $'constraints.txt\nrequirements.txt'
check review "[$(dep x direct:production "$P" '10.0.0,>=9.1.0')]" "$T sphinx requirement from <10.0.0,>=9.1.0 to >=9.1.1,<10.0.0" $'constraints.txt\nrequirements.txt'
check major  "[$(dep x direct:production "$MA" '10.0.0,>=9.1.0')]" "$T sphinx requirement from <10.0.0,>=9.1.0 to >=9.1.1,<10.0.0" ""
check review "[$(dep x direct:production "$MA" '11,>=9.0')]" "$T x requirement from <11,>=9.0 to >=9.10,<11"   # 9.0 -> 9.10 is minor
check merge  "[$(dep x direct:production "$MA" '2,>=1.0.0')]" "$T x requirement from >=1.0.0,<2 to >=1.0.1,<2"   # a missing component is 0
check merge  "[$(dep x direct:production "$MA" '2,>=1.0')]" "$T x requirement from >=1.0,<2 to >=1.0.1,<2"
check major  "[$(dep x direct:production "$MA" '^1.2')]" "$T x requirement from ^1.2 to ^2.0"           # caret major, title unreadable

# --- PR-controlled strings are data, not code -----------------------------------
check major  "[$(dep x direct:production "$MA" '1.0,>=0.9')]" "$T x requirement from \$(touch pwned) to \`touch pwned2\`; touch \"pwned3\""
# shellcheck disable=SC2016  # the literal $(...) is the point
check merge  "[$(dep '$(touch pwned4)' direct:production "$P" 1.0.0),$(dep $'a\tb' direct:production "$P" 1.0.0)]"
if compgen -G "$TMP/pwned*" > /dev/null; then fail=$((fail + 1)); echo "FAIL: a PR-controlled string was executed"; else pass=$((pass + 1)); fi

echo "dependabot-auto-merge classify tests: $pass passed, $fail failed"
[ "$fail" = 0 ] && [ "$pass" -gt 0 ]
