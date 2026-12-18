#!/usr/bin/env bash
# Build build/<driver>.c4z for every src/<driver>/driver.xml with Control4's
# dp3 packager. The staged driver.xml gets <version> = git commit count.
# Environment: DP3 (default ~/c4-tools/drivers-driverpackager/dp3/driverpackager.py).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DP3="${DP3:-$HOME/c4-tools/drivers-driverpackager/dp3/driverpackager.py}"
[ -f "$DP3" ] || { echo "dp3 packager not found at $DP3 (set DP3=...)" >&2; exit 1; }
version="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)"
mkdir -p "$ROOT/build"
for xml in "$ROOT"/src/*/driver.xml; do
	src="$(dirname "$xml")"
	name="$(basename "$src")"
	stage="$ROOT/build/stage/$name"
	rm -rf "$stage" && mkdir -p "$stage"
	cp -r "$src"/. "$stage"/
	sed -i "s|<version>[0-9]*</version>|<version>${version}</version>|" "$stage/driver.xml"
	rm -f "$ROOT/build/$name.c4z"
	python3 "$DP3" "$stage" "$ROOT/build" >"$ROOT/build/stage/$name.log" 2>&1 \
		|| { cat "$ROOT/build/stage/$name.log" >&2; exit 1; }
	[ -f "$ROOT/build/$name.c4z" ] || { echo "dp3 did not produce build/$name.c4z" >&2; cat "$ROOT/build/stage/$name.log" >&2; exit 1; }
	echo "build/$name.c4z (version $version)"
done
