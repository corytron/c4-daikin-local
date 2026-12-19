#!/usr/bin/env python3
"""Write the comfort engine's trace fixture from the simulation's GPU model (design §4, §8).

Copyright 2026 Cory Fair. Licensed under the Apache License, Version 2.0.

  tools/engine_traces.py [--out FILE] [--trials K] [--hours H] [--seed S] [--batch N] [--batches B]
  tools/engine_traces.py --all N [--out FILE] [--hours H] [--seed S] [--batch N]

The GPU model of the comfort engine (`gpu_toolkit/comfortsim.py`, class Engine, run by class Sim with recording
on) is the reference: the toolkit's `gpu_toolkit/comfortsim_traces.py` records its engine events and outputs and
writes them as JSON lines in the Lua engine's own vocabulary, which tests/spec/engine_spec.lua replays against
src/daikin_local/dk/engine.lua. The toolkit is the checkout named by the environment variable GPU_TOOLKIT
(default ~/projects/gpu-toolkit), the same checkout tools/comfortsim.sh runs. It takes the GPU only through the
toolkit's `gpu.acquire`, one small batch per turn, and waits while the card is busy.

Without --all it records B batches of N trials (every other batch with every world of the model's §9.1 on) and
picks, greedily, K trials that together show every event kind, every report and every scenario family (with up
to two trials of the rare "origin unknown", found by a fast run of 512 more): the fixture (default
tests/fixtures/engine_traces.jsonl, at most 1.5 MB). With --all N it writes every one of N recorded trials (a
larger replay; default build/engine_traces_all.jsonl), which
`ENGINE_TRACES=<file> busted tests/spec/engine_spec.lua` replays. Either way it prints the count of each event
kind and each report written, and what no trial showed.

It needs the toolkit's Python (torch): run by any python3 it re-executes itself with $GPU_TOOLKIT/.venv/bin/python.
"""

import argparse
import collections
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOLKIT = os.path.expanduser(os.environ.get("GPU_TOOLKIT", "~/projects/gpu-toolkit"))
MAX_BYTES = 1_500_000


def _toolkit():
    """The toolkit's trace module, re-executing under its virtualenv when torch is missing here."""
    try:
        import torch  # noqa: F401
    except ImportError:
        py = os.path.join(TOOLKIT, ".venv", "bin", "python")
        here = os.path.realpath(sys.prefix) == os.path.realpath(os.path.join(TOOLKIT, ".venv"))
        if here or not os.path.exists(py):
            sys.exit(f"engine_traces: no torch here and no toolkit Python at {py} (set GPU_TOOLKIT)")
        os.execv(py, [py, os.path.abspath(__file__)] + sys.argv[1:])
    sys.path.insert(0, TOOLKIT)
    from gpu_toolkit import comfortsim_traces

    return comfortsim_traces


def counts(path):
    """(trials, events, Counter of event kinds, Counter of reports) of a trace file."""
    kinds, reports, trials, events = collections.Counter(), collections.Counter(), 0, 0
    with open(path) as fh:
        for line in fh:
            t = json.loads(line)
            trials += 1
            events += len(t["events"])
            kinds.update(e[0] for e in t["events"])
            reports.update(r for o in t["out"] for r in o["reports"])
    return trials, events, kinds, reports


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--out")
    p.add_argument("--trials", type=int, default=26, help="trials in the fixture (default 26)")
    p.add_argument("--all", type=int, metavar="N", help="record N trials and write every one")
    p.add_argument("--hours", type=int, default=2, help="simulated hours per trial (default 2)")
    p.add_argument("--seed", type=int)
    p.add_argument("--batch", type=int, default=24, help="trials per GPU turn (default 24)")
    p.add_argument("--batches", type=int, default=6, help="batches recorded for the fixture's pick (default 6)")
    a = p.parse_args(argv)
    ct = _toolkit()
    if a.all:
        out = a.out or os.path.join(ROOT, "build", "engine_traces_all.jsonl")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        ct.write_all(out, a.all, seed=a.seed or 4141, hours=a.hours, batch=a.batch)
        missing = None
    else:
        out = a.out or os.path.join(ROOT, "tests", "fixtures", "engine_traces.jsonl")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        _, _, missing = ct.write_traces(
            out, a.trials, seed=a.seed or 41, hours=a.hours, batch=a.batch, batches=a.batches
        )
    trials, events, kinds, reports = counts(out)
    size = os.path.getsize(out)
    print(f"{out}: {trials} trials, {events} events, {size} bytes")
    print("events:  " + ", ".join(f"{k} {v}" for k, v in sorted(kinds.items())))
    print("reports: " + ", ".join(f"{k} {v}" for k, v in sorted(reports.items())))
    if missing:
        print("not shown by any trial: " + ", ".join(missing))
    if not a.all and size > MAX_BYTES:
        sys.exit(f"engine_traces: {size} bytes is over the fixture's {MAX_BYTES}: fewer trials or hours")
    return 0


if __name__ == "__main__":
    sys.exit(main())
