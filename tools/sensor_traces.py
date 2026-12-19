#!/usr/bin/env python3
"""Write the sensor manager's trace fixture from the simulation's GPU model (docs/design.md §5.2).

Copyright 2026 Cory Fair. Apache-2.0.

  sensor_traces.py [--out FILE] [--seqs N] [--steps N] [--seed N]

Calls gpu_toolkit.comfortsim_straces of the gpu-toolkit, which drives the GPU model of §5.2
(gpu_toolkit/comfortsim_sport.py, the trusted model) with seeded random event sequences and writes one
JSON line per sequence; tests/spec/sensors_spec.lua replays them against src/daikin_local/dk/sensors.lua.
The line format is in that module's docstring. The toolkit is found through GPU_TOOLKIT (default
~/projects/gpu-toolkit) and must run with its own Python, which has torch:

  cd ~/projects/gpu-toolkit && PYTHONPATH=. .venv/bin/python <repo>/tools/sensor_traces.py

The committed fixture is the default (--seqs 100 --steps 80 --seed 1); a larger set goes under build/ and is
replayed with SENSOR_TRACES=<file> busted tests/spec/sensors_spec.lua.
"""

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    toolkit = os.path.expanduser(os.environ.get("GPU_TOOLKIT", "~/projects/gpu-toolkit"))
    sys.path.insert(0, toolkit)
    from gpu_toolkit import comfortsim_straces  # noqa: E402  (needs the toolkit's path first)

    argv = sys.argv[1:]
    if "--out" not in argv:
        argv = ["--out", os.path.join(ROOT, "tests", "fixtures", "sensor_traces.jsonl")] + argv
    return comfortsim_straces.main(argv)


if __name__ == "__main__":
    sys.exit(main())
