"""dev/counting-review-check: a review that counts on a pull request into develop.

    python3 -m unittest tests/test_counting_review.py

Each fixture in tests/fixtures/counting-review/ is one pull request as the API
reads it. The check passes only on the one that has a counting review, and names
the reason on every other.
"""
import importlib.machinery
import contextlib
import importlib.util
import io
import os
import re
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
SCRIPT = os.path.join(ROOT, "dev", "counting-review-check")
FIXTURES = os.path.join(HERE, "fixtures", "counting-review")

loader = importlib.machinery.SourceFileLoader("counting_review_check", SCRIPT)
spec = importlib.util.spec_from_loader("counting_review_check", loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)

CASES = {
    "no-review": (1, "there is no review"),
    "older-head": (1, "not the head"),
    "review-before-head": (1, "submitted before the head's last commit"),
    "same-session": (1, "from the pull request's own session"),
    "no-session-line": (1, "has no session line as its first line"),
    "body-no-session": (1, "the pull request has no session line"),
    "dismissed": (1, "is DISMISSED, which does not count"),
    "changes-requested": (1, "says changes requested, which does not count"),
    "no-verdict-line": (1, "has no verdict line after its session line"),
    "counting": (0, "counts on head"),
}


def run_fixture(name):
    return subprocess.run(
        [sys.executable, SCRIPT, "--fixture", os.path.join(FIXTURES, name + ".json")],
        capture_output=True, text=True, timeout=30)


class Fixtures(unittest.TestCase):
    def test_every_fixture_has_its_verdict(self):
        on_disk = sorted(f[:-5] for f in os.listdir(FIXTURES) if f.endswith(".json"))
        self.assertEqual(on_disk, sorted(CASES))

    def test_each_case(self):
        for name, (code, reason) in sorted(CASES.items()):
            with self.subTest(case=name):
                result = run_fixture(name)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertIn(reason, result.stdout)


class SessionLine(unittest.TestCase):
    def test_first_line_only(self):
        self.assertEqual(module.session_of("<!-- session:panel-qa -->\n\nText"), "panel-qa")
        self.assertIsNone(module.session_of("Text\n<!-- session:panel-qa -->"))
        self.assertIsNone(module.session_of("<!-- session: panel-qa -->"))
        self.assertIsNone(module.session_of(""))
        self.assertIsNone(module.session_of(None))

    def test_crlf_first_line(self):
        self.assertEqual(module.session_of("<!-- session:plugin-devops -->\r\nText"), "plugin-devops")


def read(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as handle:
        return handle.read()


class VerdictLine(unittest.TestCase):
    def test_first_non_blank_line_after_the_session_line(self):
        self.assertEqual(module.verdict_of("<!-- session:panel-qa -->\n**Approved.**\nText"), "**Approved.**")
        self.assertEqual(module.verdict_of("<!-- session:panel-qa -->\r\n\r\n**Approved.**\r\n"), "**Approved.**")

    def test_the_session_line_is_not_a_verdict(self):
        self.assertIsNone(module.verdict_of("<!-- session:panel-qa -->"))
        self.assertIsNone(module.verdict_of("<!-- session:panel-qa -->\n\n"))
        self.assertIsNone(module.verdict_of(None))


class Workflow(unittest.TestCase):
    def test_pull_request_runs_on_the_types_the_rule_names(self):
        workflow = read(".github", "workflows", "counting-review.yml")
        self.assertIn("  pull_request:\n    branches: [develop]\n"
                      "    types: [opened, edited, synchronize, reopened]\n", workflow)

    def test_develop_has_no_merge_queue_so_no_merge_group_trigger(self):
        self.assertNotIn("merge_group", read(".github", "workflows", "counting-review.yml"))

    def test_the_check_comes_from_the_base_not_the_pull_request(self):
        workflow = read(".github", "workflows", "counting-review.yml")
        self.assertIn("ref: ${{ github.event.pull_request.base.sha }}", workflow)
        self.assertIn("run: python3 dev/counting-review-check", workflow)

    def test_the_job_is_named_as_the_required_context_on_develop(self):
        self.assertIn("\njobs:\n  counting-review:\n",
                      read(".github", "workflows", "counting-review.yml"))

    def test_no_other_workflow_names_a_job_counting_review(self):
        folder = os.path.join(ROOT, ".github", "workflows")
        for name in sorted(os.listdir(folder)):
            if name == "counting-review.yml" or not name.endswith((".yml", ".yaml")):
                continue
            workflow = read(".github", "workflows", name)
            self.assertIsNone(re.search(r"""^ {2,4}(?:(["']?)counting-review\1 *:|name: *(["']?)counting-review\2 *(?:#.*)?$)""", workflow, re.M),
                              "%s declares a job named counting-review" % name)

    def test_a_run_whose_review_counts_re_runs_the_failed_runs_on_the_head(self):
        workflow = read(".github", "workflows", "counting-review.yml")
        self.assertIn("actions/workflows/counting-review.yml/runs?head_sha=$HEAD", workflow)
        self.assertIn('gh api -X POST "repos/$REPO/actions/runs/$id/rerun"', workflow)
        self.assertLess(workflow.index("run: python3 dev/counting-review-check"),
                        workflow.index("- name: Re-run this check's failed runs on the head"))

    def test_only_the_job_may_re_run_and_no_run_cancels_another(self):
        workflow = read(".github", "workflows", "counting-review.yml")
        self.assertIn("\npermissions:\n  contents: read\n  pull-requests: read\n\njobs:", workflow)
        self.assertEqual(workflow.count("actions: write"), 1)
        self.assertNotIn("\nconcurrency:", workflow)
        self.assertNotIn("cancel-in-progress", workflow)


class CommitBase(unittest.TestCase):
    PULL = {"number": 9, "merged_at": "2026-01-01T00:00:00Z", "base": {"ref": "develop"}}

    def check(self, base):
        saved = module.api, module.read_pull_request
        module.api = lambda path, token: [self.PULL]
        module.read_pull_request = lambda repo, number, token: (
            {"html_url": "https://example.invalid/pull/9", "head": {"sha": "a" * 40}}, [],
            {"commit": {"committer": {"date": "2026-01-01T00:00:00Z"}}})
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                status = module.check_commit("sceny/omarchy-devices", "b" * 40, base, "token")
        finally:
            module.api, module.read_pull_request = saved
        return status, out.getvalue()

    def test_a_develop_commit_is_not_judged_against_main(self):
        status, out = self.check("main")
        self.assertEqual(status, 1)
        self.assertIn("no pull request into main brought this commit", out)

    def test_a_develop_commit_is_judged_on_its_develop_pull_request(self):
        status, out = self.check("develop")
        self.assertEqual(status, 1)
        self.assertNotIn("no pull request into", out)
        self.assertIn("https://example.invalid/pull/9", out)


class Anonymous(unittest.TestCase):
    def sent_for(self, token):
        sent = []

        class Response(io.BytesIO):
            headers = {}

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

        def fake_urlopen(request, timeout):
            sent.append(request)
            return Response(b"{}")

        saved = module.urllib.request.urlopen
        module.urllib.request.urlopen = fake_urlopen
        try:
            module.api("/repos/sceny/omarchy-devices/pulls/1", token)
        finally:
            module.urllib.request.urlopen = saved
        return sent[0]

    def test_without_a_token_no_authorization_header_is_sent(self):
        self.assertIsNone(self.sent_for(None).get_header("Authorization"))

    def test_with_a_token_it_is_sent_as_a_bearer(self):
        self.assertEqual(self.sent_for("t0k").get_header("Authorization"), "Bearer t0k")


class QueueBranch(unittest.TestCase):
    def test_pull_request_number_from_the_group_ref(self):
        event = {"merge_group": {
            "head_ref": "refs/heads/gh-readonly-queue/develop/pr-160-" + "a" * 40}}
        self.assertEqual(module.event_pull_request(event), 160)

    def test_pull_request_event(self):
        self.assertEqual(module.event_pull_request({"pull_request": {"number": 7}}), 7)

    def test_no_pull_request_named(self):
        self.assertIsNone(module.event_pull_request({"merge_group": {
            "head_ref": "refs/heads/gh-readonly-queue/develop/other"}}))


if __name__ == "__main__":
    unittest.main()
