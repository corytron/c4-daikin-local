"""Unit tests for tools/setup-checks.sh without the upstream kit's lua-openssl lane: this driver needs
no lua-openssl (docs/scaffold-design.md, section 4), so neither the script nor a workflow installs it,
and the Lua jobs of the CI and Release workflows install one list of pinned rocks between them.

Ported from corytron/c4-xbox-driver@d9dbb44 tools/tests/test_setup_checks.py, whose lane tests are
not ported with the lane.

Run: python3 -m unittest discover -s tools/tests -v
"""

import os
import re
import shutil
import subprocess
import tempfile
import unittest

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(TOOLS)
SCRIPT = os.path.join(TOOLS, "setup-checks.sh")
WORKFLOWS = os.path.join(ROOT, ".github", "workflows")
BASH = shutil.which("bash")


def jobs_of(path):
    """The jobs of a workflow file: name -> the text of its block (the lines under `  name:`)."""
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    body = text.split("\njobs:\n", 1)[1]
    found = {}
    for block in re.split(r"\n(?=  [A-Za-z0-9_-]+:\n)", "\n" + body):
        match = re.match(r"\n?  ([A-Za-z0-9_-]+):\n", block)
        if match:
            found[match.group(1)] = block
    return found


class Script(unittest.TestCase):
    def run_script(self, *args):
        with tempfile.TemporaryDirectory() as home:
            done = subprocess.run(
                [BASH, SCRIPT, *args],
                env={"HOME": home, "PATH": os.environ.get("PATH", "/usr/bin:/bin")},
                capture_output=True,
                encoding="utf-8",
                errors="replace",
                check=False,
                cwd=home,
            )
        return done.returncode, done.stdout, done.stderr

    def test_an_unknown_argument_is_a_usage_error(self):
        code, _, err = self.run_script("--nope")
        self.assertEqual(code, 2)
        self.assertIn("usage: tools/setup-checks.sh", err)

    def test_lua_openssl_is_no_option(self):
        code, _, err = self.run_script("--lua-openssl")
        self.assertEqual(code, 2)
        self.assertIn("unknown argument: --lua-openssl", err)

    def test_help_exits_zero(self):
        code, out, _ = self.run_script("--help")
        self.assertEqual((code, out.strip()), (0, "usage: tools/setup-checks.sh"))

    def test_three_lanes_and_no_lua_openssl(self):
        with open(SCRIPT, encoding="utf-8") as handle:
            text = handle.read()
        self.assertIn("lanes=(lane_pip lane_actionlint lane_gitleaks)\n", text)
        self.assertNotIn("lane_lua_openssl", text)
        self.assertNotIn("LUA_OPENSSL", text)


class Workflows(unittest.TestCase):
    FILES = ("ci.yml", "release.yml")

    def test_no_workflow_installs_lua_openssl(self):
        for name in self.FILES:
            with self.subTest(workflow=name):
                with open(os.path.join(WORKFLOWS, name), encoding="utf-8") as handle:
                    text = handle.read()
                self.assertNotIn("--lua-openssl", text)
                self.assertNotIn("rock openssl", text)

    def test_the_pinned_rocks_are_one_list(self):
        lists = {}
        for name in self.FILES:
            for job, text in jobs_of(os.path.join(WORKFLOWS, name)).items():
                rocks = re.findall(r"^\s+rock (\S+) (\S+)$", text, re.M)
                if rocks:
                    lists[(name, job)] = rocks
        self.assertTrue(lists.get(("ci.yml", "test")))
        one = lists[("ci.yml", "test")]
        for (name, job), rocks in lists.items():
            with self.subTest(workflow=name, job=job):
                self.assertEqual(rocks, one)

    def test_check_sh_asks_busted_for_no_rock(self):
        with open(os.path.join(TOOLS, "check.sh"), encoding="utf-8") as handle:
            text = handle.read()
        self.assertIn("run python3 -I tools/parallel.py busted tests\n", text)
        self.assertNotIn("--require openssl", text)


if __name__ == "__main__":
    unittest.main()
