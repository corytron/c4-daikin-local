#!/usr/bin/env bash
# Run the comfortsim Monte Carlo (gpu-toolkit) for this checkout. Copyright 2026 Cory Fair. Apache-2.0.
# Arguments pass through to gpu_toolkit.comfortsim (docs/comfortsim-model.md §1):
#   tools/comfortsim.sh --trials 1000000 --seed 1
#   tools/comfortsim.sh --study            the design study of §7
#   tools/comfortsim.sh --write-fixture    rewrites tests/fixtures/comfortsim_traces.jsonl
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DAIKIN_REPO="$ROOT"
PY="$HOME/projects/gpu-toolkit/.venv/bin/python"
cd "$HOME/projects/gpu-toolkit"
if [ "${1:-}" = "--write-fixture" ]; then
	shift
	mkdir -p "$ROOT/tests/fixtures"
	exec "$PY" -m gpu_toolkit.comfortsim --emit-traces "$ROOT/tests/fixtures/comfortsim_traces.jsonl" --traces 2000 "$@"
fi
exec "$PY" -m gpu_toolkit.comfortsim "$@"
