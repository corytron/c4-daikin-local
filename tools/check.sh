#!/usr/bin/env bash
# Every check CI runs: luacheck, busted, ruff, Python tests, private data, build.
# The Lua checks and the build start with the first driver source (design.md gate G1).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if compgen -G "src/*/driver.xml" >/dev/null; then
	echo "== luacheck" && luacheck src tests
	echo "== busted" && busted
else
	echo "== luacheck, busted: no driver source yet (gate G1)"
fi
if compgen -G "tools/*.py" >/dev/null; then echo "== ruff" && ruff check tools; fi
if compgen -G "tools/tests/test_*.py" >/dev/null; then
	echo "== python tests" && python3 -m unittest discover -s tools/tests
fi
echo "== private data" && {
	if git ls-files --error-unmatch local >/dev/null 2>&1; then echo "local/ is tracked" >&2; exit 1; fi
	if git grep -nE '\b(192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]+\.[0-9]+\b|\b10\.0\.1\.[0-9]+\b' -- . ':!tools/check.sh'; then
		echo "a LAN address is tracked: use the placeholders in docs/design.md" >&2; exit 1
	fi
}
if compgen -G "src/*/driver.xml" >/dev/null; then echo "== build" && tools/build.sh; fi
echo "all checks passed"
