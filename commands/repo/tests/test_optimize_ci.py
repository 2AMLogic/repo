#!/usr/bin/env python3
"""Behavioral tests for scripts/repo/repo-optimize-ci.py (/repo:optimize-ci, #505).

Fixture workflows are written to temp dirs; every GitHub read goes through an
in-memory double, so this suite needs no network and cannot write anywhere.
`pnpm test` delegates here via hooks/repo/tests/run.sh.

Pinned contracts (the acceptance criteria of #505):
  - a workflow containing a REQUIRED check never gets a workflow-level `paths:`
    recommendation — only the job-level filter + always-running gate pattern;
  - every cache anti-pattern is detected, per toolchain;
  - missing concurrency is detected, and no recommendation ever cancels
    default-branch pushes;
  - under-filtered PR `paths:` (lockfile / workflow file / local action) is detected;
  - unreadable protection / Actions history degrades to "unknown" / "not
    measured" without failing, and findings rank by estimated minutes saved;
  - a PR run is tied to its PR by its attached number, or by a corroborated
    head branch, repository and commit — never by the branch name alone (#1454).

Pinned by #1441: `report --remote` says "0 workflows" only when the workflow
directory is confirmed absent (the root listing at the same ref was read, or
GitHub says the repository is empty). A listed workflow file or a root listing
that cannot be read exits non-zero naming the failed lookup.
"""

import base64
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
HELPER = ROOT / "scripts/repo/repo-optimize-ci.py"
SPEC = importlib.util.spec_from_file_location("optimize_ci", HELPER)
oc = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(oc)


def make_repo(workflows, root_files=("package.json", "package-lock.json")):
    tmp = tempfile.TemporaryDirectory()
    root = Path(tmp.name)
    (root / ".github/workflows").mkdir(parents=True)
    for name, body in workflows.items():
        (root / ".github/workflows" / name).write_text(textwrap.dedent(body))
    for name in root_files:
        (root / name).write_text("{}\n")
    return tmp, root


def scan(workflows, required=(), root_files=("package.json", "package-lock.json"),
         required_unknown=False):
    tmp, root = make_repo(workflows, root_files)
    with tmp:
        args = ["scan", "--root", str(root)]
        for ctx in required:
            args += ["--required", ctx]
        if required_unknown:
            args.append("--required-unknown")
        ns = argparse_ns(args)
        return oc.run_scan(ns)


def argparse_ns(argv):
    captured = {}

    def fake_scan(args):
        captured["args"] = args
        return {}
    with patch.object(oc, "run_scan", fake_scan), patch.object(oc, "render_text", lambda r: ""), \
            patch("sys.stdout"):
        oc.main(argv)
    return captured["args"]


def ids(report, workflow=None):
    return [f["id"] for f in report["findings"]
            if workflow is None or f["workflow"].endswith(workflow)]


def only(report, fid):
    hits = [f for f in report["findings"] if f["id"] == fid]
    assert len(hits) == 1, f"expected exactly one {fid}, got {ids(report)}"
    return hits[0]


NODE_TEST = """\
    name: CI
    on:
      pull_request:{paths}
      push:
        branches: [main]
    concurrency:
      group: ci-${{{{ github.ref }}}}
      cancel-in-progress: ${{{{ github.event_name == 'pull_request' }}}}
    jobs:
      test:
        name: unit tests
        runs-on: ubuntu-latest
        steps:
          - uses: actions/checkout@v4
          - uses: actions/setup-node@v4
            with:
              node-version: 20
              cache: npm
          - run: npm ci
          - run: npm test
"""


def node_workflow(paths=None):
    if paths is None:
        return NODE_TEST.format(paths="")
    block = "".join(f"\n        - \"{p}\"" for p in paths)
    return NODE_TEST.format(paths="\n        paths:" + block)


class YamlReaderTests(unittest.TestCase):
    def test_on_key_stays_a_string_not_boolean_true(self):
        doc = oc.parse_yaml("on:\n  push:\n    branches: [main]\n")
        self.assertIn("on", doc)
        self.assertEqual(doc["on"]["push"]["branches"], ["main"])

    def test_block_scalars_follow_chomping_and_folding(self):
        doc = oc.parse_yaml(textwrap.dedent("""\
            a: |
              one
              two
            b: >-
              folded
              line

              para
            c: "quoted # not a comment" # a comment
            d: [x, 'y, z']
            e:
            - 1
            - true
        """))
        self.assertEqual(doc["a"], "one\ntwo\n")
        self.assertEqual(doc["b"], "folded line\npara")
        self.assertEqual(doc["c"], "quoted # not a comment")
        self.assertEqual(doc["d"], ["x", "y, z"])
        self.assertEqual(doc["e"], [1, True])

    def test_sequence_of_mappings(self):
        doc = oc.parse_yaml("steps:\n  - uses: a@v1\n    with:\n      k: v\n  - run: echo hi\n")
        self.assertEqual(doc["steps"], [{"uses": "a@v1", "with": {"k": "v"}}, {"run": "echo hi"}])

    def test_quoted_mapping_keys_decode_escapes_once(self):
        doc = oc.parse_yaml(r'''{"\x61\U00000062\u0063": 1, "a\_b": 2, "\\x61": 3, '\x62': 4}''')
        self.assertEqual(doc, {"abc": 1, "a\u00a0b": 2, r"\x61": 3, r"\x62": 4})

    def test_invalid_mapping_key_escapes_are_reported(self):
        for key in (r'"\x6"', r'"\q"', r'"\UFFFFFFFF"'):
            with self.subTest(key=key):
                self.assertIn("unparseable-workflow", ids(scan({"bad.yml": f"{key}: []"})))

    def test_invalid_workflow_is_reported_not_raised(self):
        report = scan({"bad.yml": "on: push\njobs:\n  x:\n    steps: |\n  junk\nnot a key\n"})
        self.assertIn("unparseable-workflow", ids(report))


class GlobTests(unittest.TestCase):
    def test_github_path_filter_semantics(self):
        self.assertTrue(oc.filter_matches(["src/**"], "src/a/b.js"))
        self.assertFalse(oc.filter_matches(["src/*"], "src/a/b.js"))
        self.assertTrue(oc.filter_matches(["**/*.lock"], "Cargo.lock"))
        self.assertTrue(oc.filter_matches(["**"], "package-lock.json"))
        # Order matters: the last matching pattern wins.
        self.assertFalse(oc.filter_matches(["src/**", "!src/docs/**"], "src/docs/x.md"))
        self.assertTrue(oc.filter_matches(["!src/docs/**", "src/**"], "src/docs/x.md"))

    def test_doc_only_classification_does_not_treat_all_markdown_as_docs(self):
        self.assertTrue(oc.is_doc_only("README.md"))
        self.assertTrue(oc.is_doc_only("docs/guide/setup.md"))
        # In a prompt/skill repo markdown is the product.
        self.assertFalse(oc.is_doc_only("commands/repo/deps.md"))


TRIGGERED = """\
    name: CI
    on:@ON@
    concurrency:
      group: ci-${{ github.ref }}
      cancel-in-progress: ${{ github.event_name == 'pull_request' }}
    jobs:
      verify:
        name: ubuntu-latest tests
        runs-on: ubuntu-latest
        steps:
          - uses: actions/checkout@v4
          - run: make test
"""
PATH_FINDINGS = ("required-check-workflow-paths", "unverified-required-check-paths",
                 "unfiltered-pr-workflow", "under-filtered-paths")


def triggered_workflow(on):
    """A PR workflow (#1484) whose only job reports the literal required check
    `ubuntu-latest tests`. `on` is what follows `on:` on its line: an inline
    value, or the indented trigger block written relative to a column-0 `on:`.
    `make test` infers no toolchain, so only the trigger findings vary."""
    return textwrap.dedent(TRIGGERED).replace("@ON@", on)


def path_ids(report):
    return [i for i in ids(report) if i in PATH_FINDINGS]


class RequiredCheckSafetyTests(unittest.TestCase):
    REQUIRED = ["ubuntu-latest tests"]

    def assert_no_workflow_level_paths_recommended(self, report):
        for f in report["findings"]:
            if f["id"] in ("unfiltered-pr-workflow", "required-check-workflow-paths"):
                self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
                self.assertIn("dorny/paths-filter", f["recommendation"])
                self.assertIn("aggregator", f["recommendation"])

    def test_required_check_with_workflow_level_paths_recommends_job_level_filter(self):
        report = scan({"ci.yml": node_workflow(["src/**", "package-lock.json", "package.json",
                                                ".github/workflows/ci.yml"])},
                      required=["unit tests"])
        f = only(report, "required-check-workflow-paths")
        self.assertEqual(f["severity"], "critical")
        self.assertIn("blocked forever", f["message"])
        self.assertIn("Remove the workflow-level", f["recommendation"])
        self.assert_no_workflow_level_paths_recommended(report)
        self.assertEqual(report["findings"][0]["id"], "required-check-workflow-paths")

    def test_required_check_matched_by_job_id_and_matrix_suffix(self):
        wf = node_workflow(["src/**"]).replace("name: unit tests", "name: test")
        self.assertIn("required-check-workflow-paths", ids(scan({"ci.yml": wf}, required=["test (ubuntu, 20)"])))
        self.assertIn("required-check-workflow-paths", ids(scan({"ci.yml": wf}, required=["test"])))

    def test_unfiltered_workflow_with_required_check_never_gets_workflow_paths(self):
        report = scan({"ci.yml": node_workflow()}, required=["unit tests"])
        f = only(report, "unfiltered-pr-workflow")
        self.assertIn("do NOT add workflow-level `paths:`", f["recommendation"])
        self.assert_no_workflow_level_paths_recommended(report)

    def test_unknown_required_checks_are_treated_as_possibly_required(self):
        report = scan({"ci.yml": node_workflow()}, required_unknown=True)
        f = only(report, "unfiltered-pr-workflow")
        self.assertIn("could not be (fully) read", f["recommendation"])
        self.assert_no_workflow_level_paths_recommended(report)

    def test_no_required_checks_allows_workflow_level_ignore(self):
        f = only(scan({"ci.yml": node_workflow()}), "unfiltered-pr-workflow")
        self.assertIn("a workflow-level filter is safe", f["recommendation"])
        self.assertIn("Never ignore lockfiles", f["recommendation"])

    def test_existing_job_level_filter_is_not_flagged(self):
        wf = node_workflow() + textwrap.indent(textwrap.dedent("""\
              changes:
                runs-on: ubuntu-latest
                steps:
                  - uses: dorny/paths-filter@v3
        """), " " * 6)
        self.assertNotIn("unfiltered-pr-workflow", ids(scan({"ci.yml": wf}, required=["unit tests"])))

    ANCHORED_EVENT = "\n  pull_request: &p {paths-ignore: ['docs/**']}"
    ANCHORED_ON = " &o {pull_request: {paths-ignore: ['docs/**']}}"
    EVENTS_UNREAD = (ANCHORED_ON, " *triggers", " [pull_request, *pr]")

    def assert_flagged_for_verification(self, report):
        f = only(report, "unverified-required-check-paths")
        self.assertEqual((f["severity"], f["category"]), ("medium", "required-check"))
        self.assertTrue(f["workflow"].endswith(".github/workflows/ci.yml"), f["workflow"])
        self.assertIn("could not be read", f["message"])
        self.assertIn("workflow-level `paths:`/`paths-ignore:` filter", f["message"])
        self.assertIn("stays pending", f["message"])
        self.assertIn("blocked forever", f["message"])
        self.assertIn("Read the `on:` block by hand", f["recommendation"])
        self.assertIn("branch protection / ruleset settings", f["recommendation"])
        self.assertIn("dorny/paths-filter", f["recommendation"])
        self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
        self.assertNotIn("unfiltered-pr-workflow", ids(report))
        return f

    def test_anchored_inline_trigger_mappings_are_flagged_for_verification(self):
        for why, on in (
            ("an anchored event mapping", self.ANCHORED_EVENT),
            ("an anchored on mapping", self.ANCHORED_ON),
            ("an anchored pull_request_target mapping",
             "\n  pull_request_target: &p {paths-ignore: ['docs/**']}"),
            ("an aliased event mapping", "\n  pull_request: *pr"),
            ("an aliased on mapping", " *triggers"),
            ("a tagged on mapping", " !!map {pull_request: {paths-ignore: ['docs/**']}}"),
        ):
            with self.subTest(why):
                report = scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED)
                self.assert_flagged_for_verification(report)
                self.assertEqual(ids(report), ["unverified-required-check-paths"])

    def test_unreadable_mapping_keys_cannot_hide_pr_filters(self):
        for event in ("pull_request", "pull_request_target"):
            for key in ("paths", "paths-ignore"):
                config = f"{{{key}: ['docs/**']}}"
                for on in (f" {{&ev {event}: {config}}}",
                           f"\n  {event}:\n    &f {key}: ['docs/**']",
                           f" {{{event}: {{&f {key}: ['docs/**']}}}}"):
                    with self.subTest(on=on):
                        self.assert_flagged_for_verification(
                            scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED))
                        self.assert_flagged_for_verification(scan({"ci.yml": triggered_workflow(on)}))

        workflow = triggered_workflow(" {pull_request: {paths-ignore: ['docs/**']}}")
        with self.subTest(key="on"):
            self.assert_flagged_for_verification(scan({"ci.yml": workflow.replace("on:", "&t on:", 1)}))

    def test_the_unreadable_part_of_the_triggers_is_named(self):
        for event in ("pull_request", "pull_request_target"):
            with self.subTest(event=event):
                on = f"\n  {event}: &p {{paths-ignore: ['docs/**']}}"
                f = self.assert_flagged_for_verification(
                    scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED))
                self.assertIn(f"the configuration of `{event}` could not be read", f["message"])
                self.assertNotIn("the events that trigger", f["message"])
                self.assertIn("job(s) `ubuntu-latest tests` here are REQUIRED status checks",
                              f["message"])
        for on in self.EVENTS_UNREAD:
            with self.subTest(on=on):
                report = scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED)
                f = [x for x in report["findings"] if x["id"] == "unverified-required-check-paths"]
                self.assertEqual(len(f), 1, ids(report))
                self.assertIn("the events that trigger this workflow could not be read", f[0]["message"])
                self.assertNotIn("the configuration of", f[0]["message"])
        with self.subTest(required="none configured"):
            report = scan({"ci.yml": triggered_workflow(self.ANCHORED_EVENT)})
            f = only(report, "unverified-required-check-paths")
            self.assertIn("if any job here is a required check", f["message"])
            self.assertNotIn("REQUIRED status checks", f["message"])

    def test_anchored_block_trigger_mapping_is_unparseable_and_carries_the_guidance(self):
        on = "\n  pull_request: &p\n    paths-ignore: ['docs/**']"
        report = scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED)
        self.assertEqual(ids(report), ["unparseable-workflow"])
        f = report["findings"][0]
        self.assertTrue(f["workflow"].endswith(".github/workflows/ci.yml"), f["workflow"])
        self.assertIn("could not parse", f["message"])
        self.assertIn("`paths:`/`paths-ignore:`", f["recommendation"])
        self.assertIn("required check", f["recommendation"])
        self.assertIn("stays pending", f["recommendation"])
        self.assertIn("blocked forever", f["recommendation"])
        self.assertIn("by hand", f["recommendation"])

    def test_ordinary_pr_triggers_keep_their_findings(self):
        for event in ("pull_request", "pull_request_target"):
            report = scan({"ci.yml": triggered_workflow(f"\n  {event}:\n    paths-ignore: ['docs/**']")},
                          required=self.REQUIRED)
            with self.subTest(event=event, filtered=True):
                f = only(report, "required-check-workflow-paths")
                self.assertEqual(f["severity"], "critical")
                self.assertIn("stays pending", f["message"])
                self.assertIn(f"workflow-level `{event}` path filter", f["message"])
                self.assertEqual(ids(report), ["required-check-workflow-paths"])
            report = scan({"ci.yml": triggered_workflow(f"\n  {event}:")}, required=self.REQUIRED)
            with self.subTest(event=event, filtered=False, required=True):
                f = only(report, "unfiltered-pr-workflow")
                self.assertIn("contains required check(s) `verify`", f["recommendation"])
                self.assertIn("do NOT add workflow-level `paths:`", f["recommendation"])
                self.assertEqual(ids(report), ["unfiltered-pr-workflow"])
            report = scan({"ci.yml": triggered_workflow(f"\n  {event}:")})
            with self.subTest(event=event, filtered=False, required=False):
                f = only(report, "unfiltered-pr-workflow")
                self.assertIn("a workflow-level filter is safe", f["recommendation"])
                self.assertEqual(ids(report), ["unfiltered-pr-workflow"])

    def test_anchored_trigger_never_calls_a_workflow_level_filter_safe(self):
        for on in (self.ANCHORED_EVENT, self.ANCHORED_ON):
            for required in ({"required": []}, {"required_unknown": True}):
                with self.subTest(on=on, **required):
                    report = scan({"ci.yml": triggered_workflow(on)}, **required)
                    self.assert_flagged_for_verification(report)
                    self.assertEqual(ids(report), ["unverified-required-check-paths"])

    def test_readable_triggers_beside_an_unreadable_one_keep_their_findings(self):
        for why, on, expected in (
            ("a readable filter stays critical beside an unreadable non-PR trigger",
             "\n  pull_request:\n    paths-ignore: ['docs/**']\n  schedule: *cron",
             ["required-check-workflow-paths"]),
            ("a readable PR event keeps its advice beside an unreadable non-PR trigger",
             "\n  pull_request:\n  push: &p {branches: [main]}",
             ["unfiltered-pr-workflow"]),
            ("a known filter stays critical beside an unreadable configuration key",
             " {pull_request: {paths-ignore: ['docs/**'], &t types: [opened]}}",
             ["required-check-workflow-paths"]),
            ("a readable PR event keeps its advice beside an unreadable event name",
             " [pull_request, *pr]",
             ["unfiltered-pr-workflow", "unverified-required-check-paths"]),
        ):
            with self.subTest(why):
                report = scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED)
                self.assertEqual(sorted(path_ids(report)), sorted(expected))
                if "unfiltered-pr-workflow" in expected:
                    self.assertIn("do NOT add workflow-level `paths:`",
                                  only(report, "unfiltered-pr-workflow")["recommendation"])

        workflow = triggered_workflow(" [pull_request, *event]").replace("name: CI", "name: &event push")
        report = scan({"ci.yml": workflow})
        self.assertEqual(sorted(path_ids(report)), ["unfiltered-pr-workflow", "unverified-required-check-paths"])
        rec = only(report, "unfiltered-pr-workflow")["recommendation"]
        self.assertIn("do NOT add workflow-level `paths:`", rec)
        self.assertNotIn("a workflow-level filter is safe", rec)

    def test_ordinary_trigger_spellings_are_not_unreadable(self):
        for why, on, expected in (
            ("a scalar event", " push", []),
            ("a null value", "", []),
            ("a null config", "\n  pull_request:", ["unfiltered-pr-workflow"]),
            ("a list of events", " [push, pull_request]", ["unfiltered-pr-workflow"]),
            ("a config without a filter", "\n  pull_request:\n    types: [opened]",
             ["unfiltered-pr-workflow"]),
            ("an ampersand inside an ordinary value",
             "\n  pull_request:\n  push:\n    branches: [feat&dev]", ["unfiltered-pr-workflow"]),
            ("a quoted key beginning with an ampersand is literal",
             " {pull_request: {}, '&ev push': {}}", ["unfiltered-pr-workflow"]),
        ):
            with self.subTest(why):
                report = scan({"ci.yml": triggered_workflow(on)}, required=self.REQUIRED)
                self.assertEqual(path_ids(report), expected)

    def test_normalize_on_reports_what_it_could_not_read(self):
        nothing = (False, frozenset())
        self.assertEqual(oc.normalize_on(None), ({}, nothing))
        self.assertEqual(oc.normalize_on("push"), ({"push": {}}, nothing))
        self.assertEqual(oc.normalize_on(["push", "pull_request"]),
                         ({"push": {}, "pull_request": {}}, nothing))
        self.assertEqual(oc.normalize_on({"pull_request": None, "push": {"branches": ["main"]}}),
                         ({"pull_request": {}, "push": {"branches": ["main"]}}, nothing))
        config = {"pull_request": {"paths-ignore": ["docs/**"], "types": oc.UnresolvedText("*t")}}
        self.assertEqual(oc.normalize_on(config), (config, nothing))
        self.assertEqual(oc.normalize_on(oc.UnresolvedText("&o {pull_request: {}}")), ({}, (True, frozenset())))
        self.assertEqual(oc.normalize_on(["push", oc.UnresolvedText("*pr")]),
                         ({"push": {}, "*pr": {}}, (True, frozenset())))
        self.assertEqual(oc.normalize_on({oc.UnresolvedText("*ev"): {}}), ({"*ev": {}}, (True, frozenset())))
        self.assertEqual(oc.normalize_on({"pull_request": oc.UnresolvedText("&p {paths-ignore: [...]}"),
                                          "push": {}, "schedule": oc.UnresolvedText("*c")}),
                         ({"pull_request": {}, "push": {}, "schedule": {}},
                          (False, frozenset({"pull_request", "schedule"}))))


# A PR workflow whose only job takes its name from an expression (#1425).
# `make test` infers no toolchain, so the filtered variant is not under-filtered.
EXPR_NAMED = """\
    name: CI
    on:
      pull_request:@PATHS@
      push:
        branches: [main]
    concurrency:
      group: ci-${{ github.ref }}
      cancel-in-progress: ${{ github.event_name == 'pull_request' }}
    jobs:
      verify:
        name: @NAME@
        strategy:
          matrix:
            os: @OS@
        runs-on: ${{ matrix.os }}
        steps:
          - uses: actions/checkout@v4
          - run: make test
"""
UNRESOLVED_OS = "${{ fromJSON(vars.TEST_OS) }}"


def expr_workflow(name="${{ matrix.os }} tests", os="[ubuntu-latest, macos-latest]", filtered=False):
    paths = "\n        paths: ['src/**', '.github/workflows/ci.yml']" if filtered else ""
    return EXPR_NAMED.replace("@PATHS@", paths).replace("@NAME@", name).replace("@OS@", os)


def matrix_job(name, matrix):
    return {"name": name, "strategy": {"matrix": matrix}}


class ExpressionNamedRequiredCheckTests(unittest.TestCase):
    """A required context that only a rendered job name can match (#1425)."""

    REQUIRED = ["ubuntu-latest tests"]
    REQUIRED_IDS = ("required-check-workflow-paths", "unverified-required-check-paths")

    def required_check_ids(self, report):
        return [i for i in ids(report) if i in self.REQUIRED_IDS]

    def test_matching_matrix_leg_gets_the_literal_required_job_advice(self):
        # The same job with its rendered name written out is the reference.
        literal = scan({"ci.yml": expr_workflow(name="ubuntu-latest tests")}, required=self.REQUIRED)
        report = scan({"ci.yml": expr_workflow()}, required=self.REQUIRED)
        f = only(report, "unfiltered-pr-workflow")
        self.assertIn("contains required check(s) `verify`", f["recommendation"])
        self.assertIn("do NOT add workflow-level `paths:`", f["recommendation"])
        self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
        self.assertEqual(f["recommendation"], only(literal, "unfiltered-pr-workflow")["recommendation"])
        self.assertEqual(ids(report), ids(literal))

    def test_matching_matrix_leg_behind_a_path_filter_gets_the_literal_warning(self):
        literal = scan({"ci.yml": expr_workflow(name="ubuntu-latest tests", filtered=True)},
                       required=self.REQUIRED)
        report = scan({"ci.yml": expr_workflow(filtered=True)}, required=self.REQUIRED)
        f, ref = (only(r, "required-check-workflow-paths") for r in (report, literal))
        self.assertEqual(f["severity"], "critical")
        self.assertIn("blocked forever", f["message"])
        self.assertIn("`${{ matrix.os }} tests`", f["message"])
        self.assertEqual(f["recommendation"], ref["recommendation"])
        self.assertEqual(ids(report), ids(literal))
        self.assertEqual(report["findings"][0]["id"], "required-check-workflow-paths")

    def test_unresolved_expression_gets_the_job_level_recommendation(self):
        for wf in (expr_workflow(os=UNRESOLVED_OS),
                   expr_workflow(name="${{ inputs.platform }} tests")):
            f = only(scan({"ci.yml": wf}, required=self.REQUIRED), "unfiltered-pr-workflow")
            self.assertIn("do NOT add workflow-level `paths:`", f["recommendation"], wf)
            self.assertIn("dorny/paths-filter", f["recommendation"])
            self.assertIn("aggregator", f["recommendation"])
            self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
            # It names the job and the context, and does not claim a proven match.
            self.assertIn("`verify`", f["recommendation"])
            self.assertIn("`ubuntu-latest tests`", f["recommendation"])
            self.assertNotIn("contains required check(s)", f["recommendation"])

    def test_unresolved_expression_behind_a_path_filter_is_flagged_for_verification(self):
        for wf in (expr_workflow(os=UNRESOLVED_OS, filtered=True),
                   expr_workflow(name="${{ inputs.platform }} tests", filtered=True)):
            report = scan({"ci.yml": wf}, required=self.REQUIRED)
            self.assertEqual(self.required_check_ids(report), ["unverified-required-check-paths"], wf)
            f = only(report, "unverified-required-check-paths")
            self.assertEqual(f["severity"], "medium")
            self.assertIn("`verify`", f["message"])
            self.assertIn("`ubuntu-latest tests`", f["message"])
            self.assertIn("blocked forever", f["message"])
            self.assertNotIn("could not be (fully) read", f["message"])
            self.assertIn("gh pr checks", f["recommendation"])
            self.assertIn("dorny/paths-filter", f["recommendation"])

    def test_provably_unrelated_job_keeps_the_workflow_level_advice(self):
        unrelated = {
            "a literal name": expr_workflow(name="lint"),
            "matrix legs that render to other names": expr_workflow(os="[windows-latest, macos-latest]"),
            "an unresolved name the context cannot fit": expr_workflow(name="${{ inputs.platform }} build"),
        }
        for why, wf in unrelated.items():
            f = only(scan({"ci.yml": wf}, required=self.REQUIRED), "unfiltered-pr-workflow")
            self.assertIn("a workflow-level filter is safe", f["recommendation"], why)

    def test_provably_unrelated_job_behind_a_path_filter_gets_no_warning(self):
        for wf in (expr_workflow(name="lint", filtered=True),
                   expr_workflow(os="[windows-latest, macos-latest]", filtered=True),
                   expr_workflow(name="${{ inputs.platform }} build", filtered=True)):
            self.assertEqual(self.required_check_ids(scan({"ci.yml": wf}, required=self.REQUIRED)), [], wf)

    def test_only_the_unresolved_job_is_named_beside_an_unrelated_literal_one(self):
        lint = textwrap.indent(textwrap.dedent("""\
            lint:
              name: lint
              runs-on: ubuntu-latest
              steps:
                - run: make lint
        """), " " * 6)
        wf = expr_workflow(os=UNRESOLVED_OS, filtered=True) + lint
        f = only(scan({"ci.yml": wf}, required=self.REQUIRED), "unverified-required-check-paths")
        self.assertIn("`verify`", f["message"])
        self.assertNotIn("lint", f["message"])
        # With no required context that fits, neither job is in doubt.
        self.assertEqual(self.required_check_ids(scan({"ci.yml": wf}, required=["deploy"])), [])

    def test_unread_required_checks_and_an_unresolved_name_are_both_reported(self):
        wf = oc.Workflow(".github/workflows/ci.yml",
                         textwrap.dedent(expr_workflow(os=UNRESOLVED_OS, filtered=True)))
        findings = oc.analyze([wf], set(), self.REQUIRED, partial=True)
        f = [x for x in findings if x["id"] == "unverified-required-check-paths"][0]
        self.assertIn("`verify`", f["message"])
        self.assertIn("could not be (fully) read", f["message"])
        self.assertIn("gh pr checks", f["recommendation"])
        self.assertIn("branch protection / ruleset settings", f["recommendation"])

    def test_matrix_values_render_into_the_name(self):
        def match(name, matrix, ctx):
            return oc.required_match("verify", matrix_job(name, matrix), [ctx])[0]
        os_matrix = {"os": ["ubuntu-latest", "macos-latest"]}
        self.assertEqual(match("${{ matrix.os }} tests", os_matrix, "ubuntu-latest tests"), "required")
        self.assertEqual(match("${{matrix.OS}} tests", os_matrix, "macos-latest tests"), "required")
        self.assertIsNone(match("${{ matrix.os }} tests", os_matrix, "windows-latest tests"))
        self.assertIsNone(match("${{ matrix.os }} tests", os_matrix, "ubuntu-latest"))
        # Numbers and booleans print the way GitHub prints them; every key is combined.
        grid = {"os": ["ubuntu", "macos"], "node": [18, 20], "py": [3.10], "fast": [True]}
        self.assertEqual(match("${{ matrix.os }}-node${{ matrix.node }}", grid, "macos-node20"), "required")
        self.assertEqual(match("${{ matrix.py }} / ${{ matrix.fast }}", grid, "3.1 / true"), "required")
        self.assertIsNone(match("${{ matrix.os }}-node${{ matrix.node }}", grid, "macos-node22"))
        # The usual context forms still apply to a rendered name.
        self.assertEqual(match("${{ matrix.os }} tests", os_matrix, "ubuntu-latest tests (20)"), "required")
        self.assertEqual(match("${{ matrix.os }} tests", os_matrix, "ci / ubuntu-latest tests"), "required")

    def test_include_legs_are_rendered_and_an_excluded_leg_is_not_a_proven_match(self):
        def match(name, matrix, ctx):
            return oc.required_match("verify", matrix_job(name, matrix), [ctx])[0]
        named = {"include": [{"label": "Linux", "os": "ubuntu-latest"},
                             {"label": "macOS", "os": "macos-latest"}]}
        self.assertEqual(match("${{ matrix.label }}", named, "macOS"), "required")
        self.assertIsNone(match("${{ matrix.label }}", named, "Windows"))
        added = {"os": ["ubuntu-latest"], "include": [{"os": "windows-latest"}],
                 "exclude": [{"os": "ubuntu-latest"}]}
        self.assertEqual(match("${{ matrix.os }} tests", added, "windows-latest tests"), "required")
        # The excluded leg does not run: its name is never a proven match, and
        # never a proven nonmatch either.
        self.assertEqual(match("${{ matrix.os }} tests", added, "ubuntu-latest tests"), "possible")
        grid = {"os": ["ubuntu", "macos"], "node": [18, 20],
                "exclude": [{"os": "macos", "node": 18}]}
        name = "${{ matrix.os }}-node${{ matrix.node }}"
        self.assertEqual(match(name, grid, "macos-node20"), "required")
        self.assertEqual(match(name, grid, "macos-node18"), "possible")
        self.assertIsNone(match(name, grid, "macos-node22"))
        # An `exclude` that cannot be read leaves every leg unconfirmed.
        grid["exclude"] = UNRESOLVED_OS
        self.assertEqual(match(name, grid, "macos-node20"), "possible")
        # A key the name does not use may be unreadable without unsettling it,
        # unless an `include`/`exclude` entry turns on that key.
        dynamic = {"os": ["ubuntu", "macos"], "node": [18, 20], "py": UNRESOLVED_OS}
        self.assertEqual(match(name, dynamic, "macos-node20"), "required")
        self.assertIsNone(match(name, dynamic, "macos-node22"))
        dynamic["exclude"] = [{"os": "macos", "py": "3.12"}]
        self.assertEqual(match(name, dynamic, "macos-node20"), "possible")
        # One unread value in a list leaves the legs made of the others proven.
        partly = {"os": ["ubuntu", oc.UnresolvedText("*mac")], "node": [20]}
        self.assertEqual(match(name, partly, "ubuntu-node20"), "required")
        self.assertEqual(match(name, partly, "macos-node20"), "possible")
        # A leg `include` adds without the key prints that key empty.
        bare = {"os": ["ubuntu-latest"], "node": [20], "include": [{"node": 22}]}
        self.assertEqual(match("tests${{ matrix.os }}", bare, "tests"), "required")

    def test_what_cannot_be_rendered_is_possible_not_proven(self):
        def match(name, matrix, ctx):
            return oc.required_match("verify", matrix_job(name, matrix), [ctx])
        os_matrix = {"os": ["ubuntu-latest", "macos-latest"]}
        unresolved = [
            ("${{ matrix.os }} tests", UNRESOLVED_OS),                       # the whole matrix
            ("${{ matrix.os }} tests", {"os": UNRESOLVED_OS}),               # one key's values
            ("${{ matrix.os }} tests", {"os": ["ubuntu-latest"], "include": UNRESOLVED_OS}),
            ("${{ matrix.os }} tests", {"os": [{"image": "ubuntu-latest"}]}),  # not a scalar
            ("${{ matrix.cfg.os }} tests", {"cfg": [{"os": "ubuntu-latest"}]}),
            ("${{ matrix.arch }} tests", os_matrix),                         # no such key
            ("${{ format('{0} tests', matrix.os) }}", os_matrix),            # not a plain reference
            ("${{ github.event_name }} tests", os_matrix),
        ]
        for name, matrix in unresolved:
            self.assertEqual(match(name, matrix, "ubuntu-latest tests"),
                             ("possible", ["ubuntu-latest tests"]), (name, matrix))
        # Resolved text still has to fit around the unresolved part.
        mixed = "${{ matrix.os }} ${{ inputs.suite }}"
        self.assertEqual(match(mixed, os_matrix, "ubuntu-latest e2e")[0], "possible")
        self.assertIsNone(match(mixed, os_matrix, "windows-latest e2e")[0])
        self.assertIsNone(match("${{ inputs.platform }} tests", {}, "lint")[0])
        # More renderings than a matrix can have legs are not enumerated: unresolved.
        big = {k: [f"{k}{i}" for i in range(7)] for k in "abc"}
        self.assertEqual(match("${{ matrix.a }}-${{ matrix.b }}", big, "a1-b2")[0], "required")
        self.assertIsNone(match("${{ matrix.a }}-${{ matrix.b }}", big, "a1-b9")[0])
        wide = "${{ matrix.a }}-${{ matrix.b }}-${{ matrix.c }}"
        self.assertEqual(match(wide, big, "a1-b2-c3")[0], "possible")
        # A proven match on one context outranks a possible one on another.
        both = oc.required_match("verify", matrix_job("${{ inputs.name }}", {}), ["verify", "deploy"])
        self.assertEqual(both, ("required", ["verify"]))

    def check_scan(self, required, state, **fixture):
        """Scan one fixture without and with a PR path filter, and check the
        advice and the warning that `state` calls for."""
        advice = {"required": "contains required check(s) `verify`",
                  "possible": "may contain a required check",
                  None: "a workflow-level filter is safe"}[state]
        warning = {"required": ["required-check-workflow-paths"],
                   "possible": ["unverified-required-check-paths"], None: []}[state]
        build = fixture.pop("build", expr_workflow)
        f = only(scan({"ci.yml": build(**fixture)}, required=[required]), "unfiltered-pr-workflow")
        self.assertIn(advice, f["recommendation"], (required, fixture))
        if state:
            self.assertIn("do NOT add workflow-level `paths:`", f["recommendation"])
            self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
        report = scan({"ci.yml": build(filtered=True, **fixture)}, required=[required])
        self.assertEqual(self.required_check_ids(report), warning, (required, fixture))

    def test_escaped_keys_preserve_required_and_excluded_matrix_legs(self):
        axes = ("[ubuntu-latest, windows-latest]\n"
                "            include: [{os: macos-latest}]\n"
                "            exclude: [{os: windows-latest}]")
        for filtered in (False, True):
            ordinary = expr_workflow(os=axes)
            if filtered:
                ordinary = ordinary.replace("pull_request:", "pull_request:\n        paths-ignore: ['docs/**']")
            for context in ("ubuntu-latest tests", "macos-latest tests", "windows-latest tests", "other tests"):
                control = scan({"ci.yml": ordinary}, required=[context])
                for plain, escaped in (
                    ("name: $", r'"\x6eame": $'),
                    ("strategy:", r'"\U00000073trategy":'),
                    ("matrix:", r'"\x6datri\x78":'),
                    ("os: [", r'"\x6fs": ['),
                    ("include:", r'"\x69nclude":'),
                    ("{os: macos", r'{"\x6fs": macos'),
                    ("exclude:", r'"\x65xclude":'),
                    ("{os: windows", r'{"\x6fs": windows'),
                ):
                    with self.subTest(filtered=filtered, context=context, key=plain):
                        workflow = ordinary.replace(plain, escaped)
                        self.assertNotEqual(workflow, ordinary)
                        self.assertEqual(scan({"ci.yml": workflow}, required=[context])["findings"],
                                         control["findings"])

    def test_unreadable_job_mappings_are_possibly_required(self):
        job = ("{name: '${{ matrix.os }} tests', runs-on: x, "
               "strategy: {matrix: {os: [ubuntu-latest, macos-latest]}}}")

        def workflow(jobs, filtered=False):
            paths = "\n    paths-ignore: ['docs/**']" if filtered else ""
            return f"on:\n  pull_request:{paths}\n{jobs}\n"

        # The same job without an anchor is read and proven.
        self.check_scan("ubuntu-latest tests", "required", build=workflow,
                        jobs=f"jobs:\n  verify: {job}")
        for jobs in (
            f"jobs:\n  verify: &template {job}",
            f"jobs:\n  verify: !!map {job}",
            f"jobs:\n  verify:\n    &template {job}",
            f"jobs:\n  other: &template {job}\n  verify: *template",
        ):
            with self.subTest(jobs=jobs):
                self.check_scan("ubuntu-latest tests", "possible", build=workflow, jobs=jobs)
        # The whole `jobs` mapping: no job id is read, the warning still shows.
        jobs = f"jobs: &all {{verify: {job}}}"
        f = only(scan({"ci.yml": workflow(jobs)}, required=self.REQUIRED), "unfiltered-pr-workflow")
        self.assertIn("may contain a required check", f["recommendation"])
        self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
        report = scan({"ci.yml": workflow(jobs, filtered=True)}, required=self.REQUIRED)
        self.assertEqual(self.required_check_ids(report), ["unverified-required-check-paths"])

    def test_leg_an_include_does_not_extend_prints_the_added_key_empty(self):
        # `suffix` reaches only the Ubuntu leg; macOS reports `macos-latest tests`.
        fixture = dict(name="${{ matrix.os }}${{ matrix.suffix }} tests", os=textwrap.dedent("""\
            [ubuntu-latest, macos-latest]
                        include:
                          - os: ubuntu-latest
                            suffix: -debug"""))
        self.check_scan("macos-latest tests", "required", **fixture)
        self.check_scan("ubuntu-latest-debug tests", "required", **fixture)
        # No leg is Ubuntu without the suffix, or macOS with it.
        self.check_scan("ubuntu-latest tests", "possible", **fixture)
        self.check_scan("macos-latest-debug tests", "possible", **fixture)
        self.check_scan("windows-latest tests", None, **fixture)

    def test_expression_holding_closing_braces_in_a_string_is_unresolved(self):
        fixture = dict(name="${{ format('{{{0}}}', matrix.os) }} tests", os="[ubuntu-latest]")
        self.check_scan("{ubuntu-latest} tests", "possible", **fixture)
        self.check_scan("{ubuntu-latest} build", None, **fixture)
        self.assertEqual(oc._split_expressions("a ${{ format('}}', matrix.os) }} b ${{ x }}"),
                         ["a ", " format('}}', matrix.os) ", " b ", " x ", ""])
        self.assertEqual(oc._split_expressions("${{ format('it''s }}', 1) }}!"),
                         ["", " format('it''s }}', 1) ", "!"])
        # An expression that never closes is not read as a reference.
        job = matrix_job("${{ matrix.os tests", {"os": ["ubuntu-latest"]})
        self.assertEqual(oc.required_match("verify", job, ["ubuntu-latest tests"])[0], "possible")

    def test_anchored_or_aliased_matrix_value_is_unresolved(self):
        for os in ("[&linux ubuntu-latest, macos-latest]", "[*linux, macos-latest]",
                   "&oses [ubuntu-latest, macos-latest]", "*oses"):
            self.check_scan("ubuntu-latest tests", "possible", os=os)
        # A quoted string that starts with the same character is a literal value.
        self.check_scan("*nix tests", "required", os="['*nix', \"&co\"]")
        self.check_scan("&co tests", "required", os="['*nix', \"&co\"]")
        self.check_scan("ubuntu-latest tests", None, os="['*nix', \"&co\"]")
        # So is an anchor or alias in the name itself.
        self.check_scan("ubuntu-latest tests", "possible", name="*shared_name")
        self.check_scan("ubuntu-latest tests", "possible", name="&shared_name ubuntu-latest tests")
        self.check_scan("ubuntu-latest tests", None, name="'*shared_name'")

    def test_block_and_multiline_matrix_scalars_are_unresolved(self):
        for os, context in (
            ("\n              - >-\n                integration\n                linux", "integration linux"),
            ("\n              - |-\n                integration\n                linux", "integration\nlinux"),
            ("\n              - integration\n\n                linux", "integration\nlinux"),
            ('["integration\n\n              linux"]', "integration\nlinux"),
        ):
            with self.subTest(os=os):
                self.check_scan(context + " tests", "possible", os=os)
                self.check_scan(context + " build", None, os=os)

    def test_unsupported_yaml_escapes_are_unresolved(self):
        for os, context in (
            (r'["\x75buntu-latest"]', "ubuntu-latest"),
            (r'["\U00000075buntu-latest"]', "ubuntu-latest"),
            (r'["a\x20b"]', "a b"),
            (r'["\x75buntu-latest", macos-latest]', "ubuntu-latest"),
        ):
            with self.subTest(os=os):
                self.check_scan(context + " tests", "possible", os=os)
                self.check_scan(context + " build", None, os=os)
        self.check_scan("macos-latest tests", "required", os=r'["\x75buntu-latest", macos-latest]')
        # An escaped name or a value supplied by include uses the same reader.
        self.check_scan("ubuntu-latest tests", "possible", name=r'"\x75buntu-latest tests"')
        self.check_scan("ubuntu-latest tests", "possible",
                        os='[macos-latest]\n            include:\n              - {os: "\\x75buntu-latest"}')
        self.check_scan("ubuntu-latest tests", "required", os=r'["\u0075buntu-latest"]')
        self.check_scan('a" # b, c tests', "required", os=r'["a\" # b, c", "other"]')
        self.check_scan(r"\x75buntu-latest tests", "required", os=r"['\x75buntu-latest']")
        self.check_scan("ubuntu-latest tests", None, os=r"['\x75buntu-latest']")

    def test_unsupported_numeric_spellings_are_unresolved(self):
        for source, context in (("1e3", "1000"), ("0x10", "16"), ("0o10", "8"),
                                ("+20", "20"), (".5", "0.5"), ("20.", "20")):
            with self.subTest(source=source):
                self.check_scan(context + " tests", "possible", os=f"[{source}]")
                # Quoting the spelling makes it a literal string.
                self.check_scan(source + " tests", "required", os=f"['{source}']")
                self.check_scan(context + " tests", None, os=f'["{source}"]')
        self.check_scan("1000 tests", "required", os="[1000, 3.10]")
        self.check_scan("3.1 tests", "required", os="[1000, 3.10]")
        self.check_scan("3.10 tests", "required", os="['3.10']")
        self.check_scan("3.1 tests", None, os="['3.10']")
        self.check_scan("9007199254740992 tests", "possible", os="[9007199254740993]")
        self.check_scan("1.2345678901234567 tests", "possible", os="[1.2345678901234567]")
        self.check_scan("1e-7 tests", "possible", os="[0.0000001]")

    def test_only_a_real_matrix_leg_is_a_proven_match(self):
        def include_only(name, filtered=False):
            return expr_workflow(name=name, os="@", filtered=filtered).replace("os: @", (
                "include:\n"
                "              - {os: ubuntu-latest, arch: x64}\n"
                "              - {os: macos-latest, arch: arm64}"))
        fixture = dict(build=include_only, name="${{ matrix.os }}-${{ matrix.arch }} tests")
        self.check_scan("ubuntu-latest-x64 tests", "required", **fixture)
        self.check_scan("macos-latest-arm64 tests", "required", **fixture)
        # A combination of values that is no leg: not the critical finding.
        self.check_scan("ubuntu-latest-arm64 tests", "possible", **fixture)
        self.check_scan("windows-latest-x64 tests", None, **fixture)

    def test_include_extends_only_the_original_legs_it_does_not_contradict(self):
        def names(name, matrix):
            parts = oc._split_expressions(name)
            return sorted(oc._leg_names(parts, oc._matrix_refs(parts), matrix_job(name, matrix)))
        # GitHub's documented example: `color` reaches every leg, `shape` the
        # apple legs, and the banana entries are legs of their own.
        doc = {"fruit": ["apple", "pear"], "animal": ["cat", "dog"],
               "include": [{"color": "green"}, {"color": "pink", "animal": "cat"},
                           {"fruit": "apple", "shape": "circle"}, {"fruit": "banana"},
                           {"fruit": "banana", "animal": "cat"}]}
        self.assertEqual(
            names("${{ matrix.fruit }}/${{ matrix.animal }}/${{ matrix.color }}/${{ matrix.shape }}", doc),
            ["apple/cat/pink/circle", "apple/dog/green/circle", "banana///", "banana/cat//",
             "pear/cat/pink/", "pear/dog/green/"])

    def test_one_pr_without_the_name_does_not_settle_a_possible_match(self):
        report = scan({"ci.yml": expr_workflow(os=UNRESOLVED_OS, filtered=True)}, required=self.REQUIRED)
        rec = only(report, "unverified-required-check-paths")["recommendation"]
        self.assertIn("confirms the match", rec)
        self.assertIn("absence from one PR rules nothing out", rec)
        self.assertIn("required until every name they can report is known", rec)

    def test_a_literal_prefix_match_is_still_a_required_check(self):
        job = matrix_job("test (${{ matrix.os }})", UNRESOLVED_OS)
        self.assertEqual(oc.required_match("unit", job, ["test (ubuntu-latest)"])[0], "required")
        self.assertIsNone(oc.required_match("unit", job, ["lint"])[0])
        # So is the name as written, with nothing before its expression.
        bare = matrix_job("${{ matrix.os }} tests", {"os": ["ubuntu-latest"]})
        self.assertEqual(oc.required_match("unit", bare, ["${{ matrix.os }} tests"])[0], "required")


class UnderFilterTests(unittest.TestCase):
    def test_paths_omitting_lockfile_and_workflow_file_is_flagged(self):
        report = scan({"ci.yml": node_workflow(["src/**", "package.json"])})
        f = only(report, "under-filtered-paths")
        self.assertIn("`package-lock.json`", f["message"])
        self.assertIn("`.github/workflows/ci.yml`", f["message"])
        self.assertNotIn("`package.json`", f["message"])

    def test_complete_paths_is_clean(self):
        report = scan({"ci.yml": node_workflow(["src/**", "package*.json", ".github/workflows/**"])})
        self.assertNotIn("under-filtered-paths", ids(report))

    def test_lockfile_absent_from_repo_is_not_demanded(self):
        report = scan({"ci.yml": node_workflow(["src/**", "package.json", ".github/workflows/ci.yml"])},
                      root_files=("package.json",))
        self.assertNotIn("under-filtered-paths", ids(report))

    def test_paths_ignore_excluding_a_lockfile_is_flagged(self):
        wf = node_workflow().replace("pull_request:", "pull_request:\n        paths-ignore: ['**/*.json']")
        f = only(scan({"ci.yml": wf}), "under-filtered-paths")
        self.assertIn("`paths-ignore:` excludes", f["message"])
        self.assertIn("package-lock.json", f["message"])

    def test_local_composite_action_is_an_input(self):
        wf = node_workflow(["src/**", "package*.json", ".github/workflows/ci.yml"]).replace(
            "- run: npm test", "- uses: ./.github/actions/setup")
        f = only(scan({"ci.yml": wf}), "under-filtered-paths")
        self.assertIn(".github/actions/setup/action.yml", f["message"])

    def test_push_only_paths_are_deliberate_scoping_not_flagged(self):
        wf = textwrap.dedent("""\
            on:
              push:
                branches: [main]
                paths: ['src/**']
            jobs:
              release:
                runs-on: ubuntu-latest
                steps:
                  - run: npm publish
        """)
        self.assertNotIn("under-filtered-paths", ids(scan({"release.yml": wf})))


CACHE_WF = """\
    on:
      pull_request:
    concurrency:
      group: ${{{{ github.ref }}}}
      cancel-in-progress: ${{{{ github.event_name == 'pull_request' }}}}
    jobs:
      build:
        runs-on: ubuntu-latest{matrix}
        steps:
          - uses: actions/cache@v4
            with:
              path: ~/.npm
              key: {key}{restore}
          - run: npm ci
"""


def cache_wf(key, restore=None, matrix=False, extra=""):
    return CACHE_WF.format(
        key=key,
        restore=f"\n              restore-keys: {restore}" if restore else "",
        matrix="\n        strategy:\n          matrix:\n            node: [18, 20]" if matrix else "") + extra


class CacheTests(unittest.TestCase):
    def test_sha_keyed_cache_never_hits(self):
        f = only(scan({"c.yml": cache_wf("npm-${{ github.sha }}")}), "cache-key-never-hits")
        self.assertEqual(f["severity"], "high")
        self.assertIn("hashFiles", f["recommendation"])
        self.assertEqual(f["job"], "build")

    def test_run_id_keyed_cache_with_restore_keys_is_lower_severity(self):
        report = scan({"c.yml": cache_wf("npm-${{ github.run_id }}", restore="npm-")})
        self.assertEqual(only(report, "cache-key-never-hits")["severity"], "low")

    def test_key_without_lockfile_hash_never_invalidates(self):
        f = only(scan({"c.yml": cache_wf("${{ runner.os }}-npm")}), "cache-key-no-lockfile-hash")
        self.assertIn("never invalidates", f["message"])

    def test_good_key_is_clean_but_missing_restore_keys_is_noted(self):
        def cache_ids(report):
            return [f["id"] for f in report["findings"] if f["category"] == "cache"]
        report = scan({"c.yml": cache_wf("${{ runner.os }}-npm-${{ hashFiles('package-lock.json') }}")})
        self.assertEqual(cache_ids(report), ["cache-no-restore-keys"])
        report = scan({"c.yml": cache_wf("${{ runner.os }}-npm-${{ hashFiles('package-lock.json') }}",
                                         restore="${{ runner.os }}-npm-")})
        self.assertEqual(cache_ids(report), [])

    def test_version_keyed_cache_is_not_flagged_for_missing_hash(self):
        for key in ("${{ runner.os }}-tool-${{ steps.v.outputs.version }}",
                    "${{ runner.os }}-tool-${{ steps.get.outputs.tool-version }}",
                    "${{ runner.os }}-tool-1.2.3"):
            self.assertNotIn("cache-key-no-lockfile-hash", ids(scan({"c.yml": cache_wf(key)})), key)

    def test_matrix_without_matrix_key_collides_when_legs_differ(self):
        extra = "          - run: npm i pkg@${{ matrix.node }}\n"
        report = scan({"c.yml": cache_wf("${{ runner.os }}-npm-${{ hashFiles('package-lock.json') }}",
                                         restore="x", matrix=True, extra=extra)})
        self.assertEqual(only(report, "cache-matrix-key-collision")["severity"], "medium")

    def test_matrix_shared_cache_is_info_when_legs_do_not_differ(self):
        report = scan({"c.yml": cache_wf("${{ runner.os }}-npm-${{ hashFiles('package-lock.json') }}",
                                         restore="x", matrix=True)})
        self.assertEqual(only(report, "cache-matrix-key-collision")["severity"], "info")

    def test_matrix_in_key_is_not_a_collision(self):
        report = scan({"c.yml": cache_wf("${{ matrix.node }}-${{ hashFiles('package-lock.json') }}",
                                         restore="x", matrix=True)})
        self.assertNotIn("cache-matrix-key-collision", ids(report))

    def job(self, steps):
        body = textwrap.indent(textwrap.dedent(steps), " " * 10)
        return ("on:\n  pull_request:\nconcurrency:\n  group: g\n"
                "  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n"
                "jobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n" + body)

    def test_per_toolchain_missing_cache(self):
        cases = {
            "no-cache-node": ("- uses: actions/setup-node@v4\n- run: pnpm install\n",
                              "- uses: actions/setup-node@v4\n  with:\n    cache: pnpm\n- run: pnpm install\n"),
            "no-cache-python": ("- uses: actions/setup-python@v5\n- run: pip install -r requirements.txt\n",
                                "- uses: actions/setup-python@v5\n  with:\n    cache: pip\n"
                                "- run: pip install -r requirements.txt\n"),
            "no-cache-rust": ("- run: cargo test --locked\n",
                              "- uses: Swatinem/rust-cache@v2\n- run: cargo test --locked\n"),
            "no-cache-go": ("- uses: actions/setup-go@v5\n  with:\n    cache: false\n- run: go test ./...\n",
                            "- uses: actions/setup-go@v5\n- run: go test ./...\n"),
            "no-cache-docker": ("- uses: docker/build-push-action@v6\n  with:\n    push: false\n",
                                "- uses: docker/build-push-action@v6\n  with:\n    cache-from: type=gha\n"
                                "    cache-to: type=gha,mode=max\n"),
        }
        for fid, (bad, good) in cases.items():
            with self.subTest(fid):
                self.assertIn(fid, ids(scan({"w.yml": self.job(bad)})))
                self.assertNotIn(fid, ids(scan({"w.yml": self.job(good)})))

    def test_uv_cache_disabled_and_plain_docker_build(self):
        self.assertIn("no-cache-python", ids(scan({"w.yml": self.job(
            "- uses: astral-sh/setup-uv@v6\n  with:\n    enable-cache: false\n")})))
        self.assertIn("no-cache-docker", ids(scan({"w.yml": self.job("- run: docker build .\n")})))

    def test_identical_findings_in_one_job_collapse(self):
        steps = "- uses: docker/build-push-action@v6\n" * 3
        report = scan({"w.yml": self.job(steps)})
        self.assertEqual(only(report, "no-cache-docker")["occurrences"], 3)


class WastedRunTests(unittest.TestCase):
    PR_ONLY = "on:\n  pull_request:\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make\n"
    UNREADABLE_PUSH = (
        ("an anchored inline push mapping", " &p {branches: [main]}"),
        ("a tagged push mapping", " !!map {branches: [main]}"),
        ("a push key the reader cannot resolve", "\n    &f branches: [main]"),
    )
    READABLE_UNFILTERED_PUSH = (
        ("a null push mapping", ""),
        ("an empty push mapping", " {}"),
    )
    READABLE_FILTERED_PUSH = (
        ("a branches filter", "\n    branches: [main]"),
        ("a branches-ignore filter", "\n    branches-ignore: ['*']"),
        ("a tag-only filter", "\n    tags: ['v*']"),
    )
    MESSAGE = "triggers on `push` to every branch AND `pull_request`"
    RECOMMENDATION = "Restrict `on.push.branches` to `[main]`"

    def with_push(self, event, push):
        return self.PR_ONLY.replace("on:\n  pull_request:", f"on:\n  {event}:\n  push:{push}")

    def assert_no_duplicate_run_finding(self, wf):
        report = scan({"w.yml": wf})
        self.assertNotIn("duplicate-push-pr", ids(report))
        return report

    def assert_duplicate_run_finding(self, wf):
        report = scan({"w.yml": wf})
        f = only(report, "duplicate-push-pr")
        self.assertIn(self.MESSAGE, f["message"])
        self.assertIn(self.RECOMMENDATION, f["recommendation"])
        self.assertEqual(f["measure"], "duplicate-push-runs")
        self.assertEqual(f["severity"], "medium")
        self.assertEqual(f["category"], "wasted-runs")

    def test_missing_concurrency_recommends_pr_only_cancel(self):
        f = only(scan({"w.yml": self.PR_ONLY}), "missing-concurrency")
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", f["recommendation"])
        self.assertNotIn("cancel-in-progress: true", f["recommendation"])

    def test_concurrency_without_cancel(self):
        wf = self.PR_ONLY.replace("jobs:", "concurrency: ci-${{ github.ref }}\njobs:")
        self.assertIn("concurrency-no-cancel", ids(scan({"w.yml": wf})))

    def test_unconditional_cancel_on_default_branch_push_is_flagged(self):
        wf = ("on:\n  pull_request:\n  push:\n    branches: [main]\n"
              "concurrency:\n  group: g-${{ github.ref }}\n  cancel-in-progress: true\n"
              "jobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make\n")
        f = only(scan({"w.yml": wf}), "cancel-on-default-branch")
        self.assertIn("github.event_name == 'pull_request'", f["recommendation"])
        # Same workflow but pushes only to a release branch: main is never cancelled.
        self.assertNotIn("cancel-on-default-branch",
                         ids(scan({"w.yml": wf.replace("[main]", "[release]")})))
        # PR-only workflow cancelling unconditionally is fine.
        pr_only = self.PR_ONLY.replace("jobs:", "concurrency:\n  group: g\n  cancel-in-progress: true\njobs:")
        self.assertNotIn("cancel-on-default-branch", ids(scan({"w.yml": pr_only})))

    def test_no_recommendation_anywhere_cancels_default_branch_runs(self):
        fixtures = [self.PR_ONLY, node_workflow(), cache_wf("x-${{ github.sha }}"),
                    self.PR_ONLY.replace("jobs:", "concurrency: g\njobs:")]
        for wf in fixtures:
            for f in scan({"w.yml": wf})["findings"]:
                self.assertNotIn("cancel-in-progress: true", f["recommendation"])

    def test_push_everywhere_plus_pr_runs_twice(self):
        wf = self.PR_ONLY.replace("on:\n  pull_request:", "on: [push, pull_request]")
        self.assertIn("duplicate-push-pr", ids(scan({"w.yml": wf})))
        self.assertNotIn("duplicate-push-pr", ids(scan({"w.yml": node_workflow()})))

    def test_unreadable_push_trigger_is_not_reported_as_running_on_every_branch(self):
        for event in ("pull_request", "pull_request_target"):
            for why, push in self.UNREADABLE_PUSH:
                with self.subTest(event=event, why=why):
                    self.assert_no_duplicate_run_finding(self.with_push(event, push))

    def test_aliased_push_trigger_is_not_reported_as_running_on_every_branch(self):
        for on in ("  pull_request: &p {branches: [main]}\n  push: *p",
                   "  pull_request: &p {branches: [main]}\n  pull_request_target:\n  push: *p",
                   "  pull_request_target: &p {branches: [main]}\n  pull_request:\n  push: *p"):
            with self.subTest(on=on):
                wf = self.PR_ONLY.replace("on:\n  pull_request:", f"on:\n{on}")
                self.assert_no_duplicate_run_finding(wf)

    def test_push_mapping_anchored_on_its_own_line_is_unparseable_not_duplicate(self):
        for event in ("pull_request", "pull_request_target"):
            with self.subTest(event=event):
                wf = self.with_push(event, " &p\n    branches: [main]")
                self.assertEqual(ids(self.assert_no_duplicate_run_finding(wf)), ["unparseable-workflow"])

    def test_readable_unfiltered_push_plus_pr_still_runs_twice(self):
        for event in ("pull_request", "pull_request_target"):
            for why, push in self.READABLE_UNFILTERED_PUSH:
                with self.subTest(event=event, why=why):
                    self.assert_duplicate_run_finding(self.with_push(event, push))
        with self.subTest(event="event list"):
            wf = self.PR_ONLY.replace("on:\n  pull_request:", "on: [push, pull_request]")
            self.assert_duplicate_run_finding(wf)

    def test_readable_filtered_push_plus_pr_does_not_run_twice(self):
        for event in ("pull_request", "pull_request_target"):
            for why, push in self.READABLE_FILTERED_PUSH:
                with self.subTest(event=event, why=why):
                    self.assert_no_duplicate_run_finding(self.with_push(event, push))

    def test_pr_only_and_push_only_workflows_do_not_run_twice(self):
        self.assert_no_duplicate_run_finding(self.PR_ONLY)
        self.assert_no_duplicate_run_finding(
            self.PR_ONLY.replace("  pull_request:", "  pull_request_target:"))
        self.assert_no_duplicate_run_finding(PUSH_ONLY)
        self.assert_no_duplicate_run_finding(PUSH_ONLY.replace("branches: [main]", "tags: ['v*']"))

    def test_non_pr_workflows_are_not_asked_for_concurrency(self):
        wf = "on:\n  schedule:\n    - cron: '0 0 * * *'\njobs:\n  t:\n    runs-on: x\n    steps:\n      - run: make\n"
        self.assertEqual(ids(scan({"w.yml": wf})), [])


class GhError:
    """Route value: fail with this exact `gh` stderr line instead of returning data."""

    def __init__(self, message):
        self.message = message


class FakeGitHub:
    """In-memory GET-only double. Routes map endpoint prefixes to data, an HTTP status or a GhError.

    A callable route receives the endpoint and returns one of those values.
    """

    def __init__(self, routes):
        self.routes = routes
        self.calls = []

    def api(self, endpoint):
        self.calls.append(endpoint)
        for prefix in sorted(self.routes, key=len, reverse=True):
            if endpoint.startswith(prefix):
                value = self.routes[prefix]
                if callable(value):
                    value = value(endpoint)
                if isinstance(value, int):
                    raise oc.ApiError(endpoint, f"gh: Error (HTTP {value})")
                if isinstance(value, GhError):
                    raise oc.ApiError(endpoint, value.message)
                return value
        raise oc.ApiError(endpoint, "gh: Not Found (HTTP 404)")


# GitHub repository ids of the base repo and the forks the fork fixtures use.
REPOS = {"o/r": 1, "alice/r": 11, "bob/r": 12, "carol/r": 13}


def run(i, event, branch, created, updated, sha, conclusion="success", prs=(), head_repo="o/r"):
    """A completed run of ci.yml at `sha` on `head_repo`'s `branch`, attached to `prs`.

    The runs API reports the head repository twice, as `head_repository_id` and
    as a `head_repository` object.
    """
    return {"id": i, "path": ".github/workflows/ci.yml", "event": event, "head_branch": branch,
            "head_sha": sha, "status": "completed", "conclusion": conclusion,
            "created_at": created, "run_started_at": created, "updated_at": updated,
            "head_repository_id": REPOS[head_repo],
            "head_repository": {"id": REPOS[head_repo], "full_name": head_repo},
            "pull_requests": [{"number": n} for n in prs]}


def renamed(previous, current):
    """One changed-file record as the files endpoint describes a rename (#1463)."""
    return {"filename": current, "previous_filename": previous, "status": "renamed"}


def listed_pr(number, branch, sha, head_repo, created="2026-08-31T00:00:00Z"):
    """A `pulls` listing item with its creation time and head."""
    return {"number": number, "created_at": created,
            "head": {"ref": branch, "sha": sha, "repo": {"id": REPOS[head_repo], "full_name": head_repo}}}


# Contents-API endpoints `report --remote` reads, as FakeGitHub route prefixes.
WF_DIR = "repos/o/r/contents/.github/workflows"
ROOT_DIR = "repos/o/r/contents?"
TWO_FILES = [{"name": "a.yml", "type": "file"}, {"name": "b.yml", "type": "file"}]
ROOT_FILES = [{"name": "Makefile", "type": "file"}, {"name": ".github", "type": "dir"}]


def blob(text):
    return {"content": base64.b64encode(text.encode()).decode()}


class ReportTests(unittest.TestCase):
    def report(self, routes, workflows, **kw):
        tmp, root = make_repo(workflows)
        with tmp:
            ns = type("A", (), dict(repo="o/r", root=str(root), remote=False, default_branch=None,
                                    runs=50, days=30, no_history=False, json=True))()
            for k, v in kw.items():
                setattr(ns, k, v)
            gh = FakeGitHub(routes)
            return oc.run_report(ns, gh=gh), gh

    def remote(self, routes):
        return self.report({"repos/o/r/rules": [], "repos/o/r/actions": 403, **routes}, {}, remote=True)

    def could_not_check(self, routes):
        with self.assertRaises(SystemExit) as caught:
            self.remote(routes)
        message = str(caught.exception.code)
        self.assertIn("could not check o/r", message)
        return message

    def test_required_checks_union_of_classic_and_rulesets(self):
        gh = FakeGitHub({
            "repos/o/r/branches/main/protection/required_status_checks":
                {"contexts": ["a"], "checks": [{"context": "b"}]},
            "repos/o/r/rules/branches/main": [
                {"type": "required_status_checks",
                 "parameters": {"required_status_checks": [{"context": "c"}]}},
                {"type": "deletion"}],
        })
        info = oc.required_checks(gh, "o/r", "main")
        self.assertEqual(info["state"], "known")
        self.assertEqual(info["contexts"], ["a", "b", "c"])

    def test_protected_branch_with_protection_404_is_unknown_not_none(self):
        # GitHub answers 404 on the protection endpoint to every non-admin token,
        # even when checks are required (cli/cli, microsoft/vscode, rust-lang/rust).
        info = oc.required_checks(FakeGitHub({
            "repos/o/r/branches/main": {"protected": True},
            "repos/o/r/branches/main/protection": 404,
            "repos/o/r/rules/branches/main": []}), "o/r", "main")
        self.assertEqual(info["state"], "unknown")
        self.assertTrue(info["sources"]["classic"].startswith("unknown (404"))
        # Branch endpoint unreadable too: a protection 404 still proves nothing.
        info = oc.required_checks(FakeGitHub({"repos/o/r/rules/branches/main": []}), "o/r", "main")
        self.assertEqual(info["state"], "unknown")
        # Only an explicitly unprotected branch makes the 404 mean "none".
        info = oc.required_checks(FakeGitHub({
            "repos/o/r/branches/main": {"protected": False},
            "repos/o/r/branches/main/protection": 404,
            "repos/o/r/rules/branches/main": []}), "o/r", "main")
        self.assertEqual((info["state"], info["contexts"]), ("known", []))
        info = oc.required_checks(FakeGitHub({
            "repos/o/r/branches/main": 403, "repos/o/r/rules/branches/main": []}), "o/r", "main")
        self.assertEqual(info["state"], "unknown")

    def test_required_checks_read_from_branch_endpoint_without_admin(self):
        gh = FakeGitHub({
            "repos/o/r/branches/main": {"protected": True, "protection": {
                "enabled": True, "required_status_checks": {
                    "enforcement_level": "non_admins",
                    "contexts": ["build (ubuntu-latest)"],
                    "checks": [{"context": "build (macos-latest)", "app_id": None}]}}},
            "repos/o/r/branches/main/protection": 404,
            "repos/o/r/rules/branches/main": []})
        info = oc.required_checks(gh, "o/r", "main")
        self.assertEqual(info["state"], "known")
        self.assertFalse(info["partial"])
        self.assertEqual(info["contexts"], ["build (macos-latest)", "build (ubuntu-latest)"])
        self.assertEqual(info["sources"]["classic"], "read")
        self.assertNotIn("repos/o/r/branches/main/protection/required_status_checks", gh.calls)
        # Protected, but classic protection requires no checks: none, not unknown.
        info = oc.required_checks(FakeGitHub({
            "repos/o/r/branches/main": {"protected": True, "protection": {
                "enabled": True, "required_status_checks": {
                    "enforcement_level": "off", "contexts": [], "checks": []}}},
            "repos/o/r/rules/branches/main": []}), "o/r", "main")
        self.assertEqual((info["state"], info["sources"]["classic"]), ("known", "none"))
        # End to end, a required matrix job keeps the job-level recommendation.
        wf = node_workflow().replace("name: unit tests", "name: build")
        report, _ = self.report({
            "repos/o/r/branches/main": {"protected": True, "protection": {
                "required_status_checks": {"contexts": ["build (ubuntu-latest)"]}}},
            "repos/o/r/rules": [], "repos/o/r/actions": 403}, {"ci.yml": wf})
        f = only(report, "unfiltered-pr-workflow")
        self.assertIn("contains required check(s) `test`", f["recommendation"])
        self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
        self.assertNotIn("none configured", oc.render_text(report))

    def test_partial_read_gives_unmatched_workflows_the_job_level_recommendation(self):
        routes = {"repos/o/r/branches/main": {"protected": True, "protection": {
                      "required_status_checks": {"contexts": ["lint"]}}},
                  "repos/o/r/rules": 403, "repos/o/r/actions": 403}
        report, _ = self.report(routes, {"ci.yml": node_workflow()})
        rc = report["requiredChecks"]
        self.assertEqual((rc["state"], rc["partial"], rc["contexts"]), ("known", True, ["lint"]))
        f = only(report, "unfiltered-pr-workflow")
        self.assertIn("could not be (fully) read", f["recommendation"])
        self.assertIn("dorny/paths-filter", f["recommendation"])
        self.assertNotIn("a workflow-level filter is safe", f["recommendation"])
        # An existing workflow-level filter gets a verify warning on a partial read.
        report, _ = self.report(routes, {"ci.yml": node_workflow(
            ["src/**", "package-lock.json", "package.json", ".github/workflows/ci.yml"])})
        self.assertEqual(only(report, "unverified-required-check-paths")["severity"], "medium")

    def test_history_unavailable_degrades_to_not_measured(self):
        report, gh = self.report({"repos/o/r/actions": 403, "repos/o/r/rules": []},
                                 {"ci.yml": WastedRunTests.PR_ONLY})
        self.assertEqual(report["history"]["state"], "not measured")
        self.assertIn("403", report["history"]["reason"])
        self.assertTrue(report["findings"])
        self.assertTrue(all(f["estMinutesSaved"] is None for f in report["findings"]))
        text = oc.render_text(report)
        self.assertIn("not measured", text)

    def test_protection_unreadable_forces_job_level_recommendation(self):
        report, _ = self.report({"repos/o/r/branches": 403, "repos/o/r/rules": 403,
                                 "repos/o/r/actions": 403}, {"ci.yml": node_workflow()})
        self.assertEqual(report["requiredChecks"]["state"], "unknown")
        self.assertIn("dorny/paths-filter", only(report, "unfiltered-pr-workflow")["recommendation"])

    def test_findings_rank_by_estimated_minutes_with_critical_first(self):
        runs = [
            # PR 1 is docs-only; PR 2 touches code. Two pushes to branch a, the
            # first still running when the second starts (superseded).
            run(1, "pull_request", "a", "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "s1", prs=[1]),
            run(2, "pull_request", "a", "2026-09-01T00:05:00Z", "2026-09-01T00:15:00Z", "s2", prs=[1]),
            run(3, "pull_request", "b", "2026-09-02T00:00:00Z", "2026-09-02T00:10:00Z", "s3"),
            run(4, "push", "main", "2026-09-03T00:00:00Z", "2026-09-03T00:10:00Z", "s4"),
        ]
        job = {"jobs": [{"name": "t", "started_at": "2026-09-01T00:00:00Z",
                         "completed_at": "2026-09-01T00:10:00Z"}]}
        routes = {
            "repos/o/r/rules": [],
            "repos/o/r/actions/runs?": {"workflow_runs": runs},
            "repos/o/r/actions/runs/": job,
            # Run 3 has an empty pull_requests array (merged + branch deleted):
            # tied to PR 2 through the recent-PRs listing, whose head branch,
            # head commit and head repository all agree with the run.
            "repos/o/r/pulls?": [listed_pr(2, "b", "s3", "o/r")],
            "repos/o/r/pulls/1/files": [{"filename": "README.md"}, {"filename": "docs/x.md"}],
            "repos/o/r/pulls/2/files": [{"filename": "src/app.js"}],
        }
        wf = WastedRunTests.PR_ONLY.replace("  pull_request:", "  pull_request:\n    paths: ['src/**']")
        report, gh = self.report(routes, {"ci.yml": wf, "other.yml": WastedRunTests.PR_ONLY.replace(
            "- run: make", "- run: cargo build")})
        self.assertEqual(report["history"]["state"], "measured")
        self.assertEqual(report["history"]["prSampled"], 2)
        missing = [f for f in report["findings"]
                   if f["id"] == "missing-concurrency" and f["workflow"].endswith("ci.yml")][0]
        # Run 1 overlapped run 2 for 5 of its 10 minutes at 10 runner-min/run.
        self.assertAlmostEqual(missing["estMinutesSaved"], 5.0)
        est = [f["estMinutesSaved"] or 0 for f in report["findings"]]
        self.assertEqual(est, sorted(est, reverse=True))
        # No run touched other.yml: measurable findings report 0, cache ones stay unmeasured.
        other = {f["id"]: f for f in report["findings"] if f["workflow"].endswith("other.yml")}
        self.assertEqual(other["missing-concurrency"]["estMinutesSaved"], 0.0)
        self.assertIsNone(other["no-cache-rust"]["estMinutesSaved"])

    def doc_only(self, file_routes, prs=(1, 2), events=None):
        """One six-minute run per PR number (a PR run unless `events` says otherwise)."""
        events = events or {}
        runs = [run(n, events.get(n, "pull_request"), f"b{n}", f"2026-09-0{n}T00:00:00Z",
                    f"2026-09-0{n}T00:06:00Z", f"s{n}", prs=[n]) for n in prs]
        routes = {"repos/o/r/rules": [],
                  "repos/o/r/actions/runs?": {"workflow_runs": runs},
                  "repos/o/r/actions/runs/": {"jobs": [{"name": "t", "started_at": "2026-09-01T00:00:00Z",
                                                         "completed_at": "2026-09-01T00:06:00Z"}]}}
        routes.update(file_routes)
        report, gh = self.report(routes, {"ci.yml": WastedRunTests.PR_ONLY})
        return only(report, "unfiltered-pr-workflow"), report, gh

    @staticmethod
    def file_pages(number, *pages):
        """A route serving `pages` as the successive 100-per-page file-list pages of one PR.

        A page is a list of filenames, file records (dicts, passed through as
        the API sends them) or an HTTP status. A request naming no page gets
        the first one, as GitHub answers it; a page past the ones given is a
        404, so a request the list did not call for is not answered.
        """
        def serve(endpoint):
            assert "per_page=100" in endpoint, endpoint
            asked = re.search(r"[?&]page=(\d+)", endpoint)
            index = int(asked.group(1)) if asked else 1
            if index > len(pages):
                return 404
            page = pages[index - 1]
            if isinstance(page, int):
                return page
            return [x if isinstance(x, dict) else {"filename": x} for x in page]
        return {f"repos/o/r/pulls/{number}/files": serve}

    @staticmethod
    def file_calls(gh, number):
        return [c for c in gh.calls if c.startswith(f"repos/o/r/pulls/{number}/files")]

    DOCS_PAGE = [f"docs/page-{i:03}.md" for i in range(100)]
    RENAMES_PAGE = [renamed(f"docs/old-{i:03}.md", f"docs/new-{i:03}.md") for i in range(100)]

    def test_doc_only_estimate(self):
        f, _, _ = self.doc_only({"repos/o/r/pulls/1/files": [{"filename": "README.md"}],
                                 "repos/o/r/pulls/2/files": [{"filename": "src/a.c"}]})
        self.assertAlmostEqual(f["estMinutesSaved"], 6.0)
        self.assertIn("1/2", f["estNote"])

    def test_doc_only_source_file_on_second_page_is_not_documentation_only(self):
        # The report of #1426: 100 documentation files fill page one, the source
        # file is on page two.
        f, report, gh = self.doc_only(self.file_pages(1, self.DOCS_PAGE, ["src/tool.py"]), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])
        self.assertEqual(report["history"]["prSampled"], 1)
        self.assertEqual(len(self.file_calls(gh, 1)), 2)

    def test_doc_only_all_documentation_across_a_complete_second_page(self):
        f, report, _ = self.doc_only(
            self.file_pages(1, self.DOCS_PAGE, ["docs/last.md", "README.md"]), prs=(1,))
        self.assertAlmostEqual(f["estMinutesSaved"], 6.0)
        self.assertIn("1/1 classified PR runs", f["estNote"])
        self.assertEqual(report["history"]["prSampled"], 1)

    def test_doc_only_full_last_page_needs_the_empty_page_after_it(self):
        # Exactly 100 files: only the empty page two shows the list is complete.
        f, _, gh = self.doc_only(self.file_pages(1, self.DOCS_PAGE, []), prs=(1,))
        self.assertAlmostEqual(f["estMinutesSaved"], 6.0)
        self.assertIn("1/1 classified PR runs", f["estNote"])
        self.assertEqual(len(self.file_calls(gh, 1)), 2)

    def test_doc_only_unreadable_second_page_leaves_the_run_unclassified(self):
        # PR 1: 100 documentation files, then an unreadable page. PR 2: source.
        routes = self.file_pages(1, self.DOCS_PAGE, 502)
        routes.update(self.file_pages(2, ["src/a.c"]))
        f, report, _ = self.doc_only(routes)
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])
        # The unreadable list is not counted as a file list that was read.
        self.assertEqual((report["history"]["prSampled"], report["history"]["prSeen"]), (1, 2))
        # A documentation-only PR beside it is still counted, over the same denominator.
        routes.update(self.file_pages(2, ["README.md"]))
        f, _, _ = self.doc_only(routes)
        self.assertAlmostEqual(f["estMinutesSaved"], 6.0)
        self.assertIn("1/1 classified PR runs", f["estNote"])

    def test_doc_only_with_no_classifiable_pr_run_is_not_measured_not_zero(self):
        for label, routes in (("unreadable second page", self.file_pages(1, self.DOCS_PAGE, 502)),
                              ("unreadable first page", self.file_pages(1, 502))):
            with self.subTest(label):
                f, report, _ = self.doc_only(routes, prs=(1,))
                self.assertIsNone(f["estMinutesSaved"])
                self.assertIn("not measured", f["estNote"])
                self.assertIn("none of the 1 PR run(s)", f["estNote"])
                self.assertNotIn("0/0", f["estNote"])
                self.assertEqual((report["history"]["prSampled"], report["history"]["prSeen"]), (0, 1))
                self.assertEqual(report["summary"]["estMinutesSavedTotal"], 0.0)
                text = oc.render_text(report)
                self.assertIn("unfiltered-pr-workflow (not measured)", text)
                self.assertNotIn("unfiltered-pr-workflow (~0.0 min saved)", text)
                self.assertIn("evidence: not measured", text)

    def test_doc_only_measured_zero_stays_a_number(self):
        # Classified, and none documentation-only: a measured zero.
        f, report, _ = self.doc_only(self.file_pages(1, ["src/a.c"]), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])
        self.assertIn("unfiltered-pr-workflow (~0.0 min saved)", oc.render_text(report))
        # No PR run at all: nothing to classify, so zero is exact, not missing evidence.
        f, _, gh = self.doc_only({}, prs=(1,), events={1: "push"})
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("no PR runs", f["estNote"])
        self.assertNotIn("not measured", f["estNote"])
        self.assertEqual(self.file_calls(gh, 1), [])

    def test_doc_only_stops_paging_once_a_non_documentation_file_settles_it(self):
        page = self.DOCS_PAGE[:99] + ["src/a.c"]
        f, _, gh = self.doc_only(self.file_pages(1, page, 502), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])
        self.assertEqual(len(self.file_calls(gh, 1)), 1)

    def test_doc_only_rename_counts_both_paths(self):
        # The report of #1463: the reader kept only the destination filename,
        # so moving a root-level Python file into docs/ scored six minutes.
        for label, record, minutes, note in (
                ("code to docs", renamed("tool.py", "docs/tool.py"), 0.0, "0/1"),
                ("docs to code", renamed("docs/tool.py", "tool.py"), 0.0, "0/1"),
                ("docs to docs", renamed("docs/old.md", "docs/new.md"), 6.0, "1/1")):
            with self.subTest(label):
                f, report, _ = self.doc_only(self.file_pages(1, [record]), prs=(1,))
                self.assertEqual(f["estMinutesSaved"], minutes)
                self.assertIn(f"{note} classified PR runs", f["estNote"])
                self.assertEqual(report["history"]["prSampled"], 1)
        # A rename beside plain files: one source path anywhere settles the PR.
        f, _, _ = self.doc_only(self.file_pages(1, ["README.md", renamed("tool.py", "docs/tool.py"),
                                                     "docs/x.md"]), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)

    def test_doc_only_page_of_renames_is_followed_to_the_code_change(self):
        f, report, gh = self.doc_only(self.file_pages(1, self.RENAMES_PAGE, ["src/a.c"]), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])
        self.assertEqual(report["history"]["prSampled"], 1)
        self.assertEqual(len(self.file_calls(gh, 1)), 2)
        # All documentation on both sides of every rename, to the end of the list.
        last = [renamed("docs/a.md", "docs/b.md")]
        f, _, gh = self.doc_only(self.file_pages(1, self.RENAMES_PAGE, last), prs=(1,))
        self.assertAlmostEqual(f["estMinutesSaved"], 6.0)
        self.assertIn("1/1 classified PR runs", f["estNote"])
        self.assertEqual(len(self.file_calls(gh, 1)), 2)

    def test_doc_only_rename_settles_the_page_it_is_on(self):
        # A code-to-docs rename at the end of page one: page two is not read,
        # even though every destination filename on page one is documentation.
        page = self.RENAMES_PAGE[:99] + [renamed("tool.py", "docs/tool.py")]
        f, _, gh = self.doc_only(self.file_pages(1, page, 502), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])
        self.assertEqual(len(self.file_calls(gh, 1)), 1)

    def test_doc_only_api_limit_counts_file_records_not_rename_paths(self):
        # 3000 rename records name 6000 paths: the limit is the endpoint's
        # record count, so page 30 is still read and the list is cut off there.
        f, report, gh = self.doc_only(self.file_pages(1, *[self.RENAMES_PAGE] * 30), prs=(1,))
        self.assertIsNone(f["estMinutesSaved"])
        self.assertIn("not measured", f["estNote"])
        self.assertEqual(report["history"]["prSampled"], 0)
        self.assertEqual(len(self.file_calls(gh, 1)), 30)
        # 2900 records: a complete list of documentation renames, under the limit.
        f, _, gh = self.doc_only(self.file_pages(1, *[self.RENAMES_PAGE] * 29, []), prs=(1,))
        self.assertAlmostEqual(f["estMinutesSaved"], 6.0)
        self.assertEqual(len(self.file_calls(gh, 1)), 30)

    def test_doc_only_list_cut_off_at_the_api_limit_is_unclassified(self):
        # The files endpoint returns at most 3000 files: 30 full pages of
        # documentation cannot show that nothing else changed.
        f, report, gh = self.doc_only(
            {"repos/o/r/pulls/1/files": [{"filename": name} for name in self.DOCS_PAGE]}, prs=(1,))
        self.assertIsNone(f["estMinutesSaved"])
        self.assertIn("not measured", f["estNote"])
        self.assertEqual(report["history"]["prSampled"], 0)
        self.assertEqual(len(self.file_calls(gh, 1)), 30)
        # A non-documentation file on the last readable page still settles it.
        pages = [self.DOCS_PAGE] * 29 + [self.DOCS_PAGE[:99] + ["Makefile"]]
        f, _, _ = self.doc_only(self.file_pages(1, *pages), prs=(1,))
        self.assertEqual(f["estMinutesSaved"], 0.0)
        self.assertIn("0/1 classified PR runs", f["estNote"])

    def test_doc_only_not_measured_is_not_scaled(self):
        # A capped sample scales measured figures; a missing one stays missing.
        runs = [run(1, "pull_request", "a", "2026-09-01T00:00:00Z", "2026-09-01T00:06:00Z", "s1", prs=[1])]
        routes = {"repos/o/r/rules": [],
                  "repos/o/r/actions/workflows/ci.yml/runs": {"workflow_runs": runs, "total_count": 4},
                  "repos/o/r/actions/runs/": {"jobs": [{"name": "t", "started_at": "2026-09-01T00:00:00Z",
                                                         "completed_at": "2026-09-01T00:06:00Z"}]}}
        routes.update(self.file_pages(1, self.DOCS_PAGE, 502))
        report, _ = self.report(routes, {"ci.yml": WastedRunTests.PR_ONLY}, runs=1)
        f = only(report, "unfiltered-pr-workflow")
        self.assertIsNone(f["estMinutesSaved"])
        self.assertNotIn("scaled", f["estNote"])
        # The same capped sample with a readable list is scaled as before.
        routes.update(self.file_pages(1, self.DOCS_PAGE, ["docs/last.md"]))
        report, _ = self.report(routes, {"ci.yml": WastedRunTests.PR_ONLY}, runs=1)
        f = only(report, "unfiltered-pr-workflow")
        self.assertAlmostEqual(f["estMinutesSaved"], 24.0)
        self.assertIn("scaled x4", f["estNote"])

    def test_remote_mode_reads_workflows_via_contents_api(self):
        routes = {WF_DIR + "?": [{"name": "ci.yml", "type": "file"}],
                  WF_DIR + "/ci.yml": blob(WastedRunTests.PR_ONLY),
                  ROOT_DIR: [{"name": "Makefile", "type": "file"}]}
        report, _ = self.remote(routes)
        self.assertEqual(report["workflowsFound"], 1)
        self.assertIn("missing-concurrency", ids(report))

    # --- #1441: a failed contents lookup is "could not check", never "0 workflows" ---

    def test_remote_complete_two_file_listing_reports_two(self):
        report, _ = self.remote({WF_DIR + "?": TWO_FILES, WF_DIR + "/a.yml": blob(PUSH_ONLY),
                                 WF_DIR + "/b.yml": blob(WastedRunTests.PR_ONLY), ROOT_DIR: ROOT_FILES})
        self.assertEqual(report["workflowsFound"], 2)
        self.assertEqual(sorted(w["file"] for w in report["workflows"]),
                         [".github/workflows/a.yml", ".github/workflows/b.yml"])

    def test_remote_readable_repo_without_workflows_is_empty_not_an_error(self):
        # The directory lookup answers 404, and the root listing at the same ref is readable:
        # that pair is a confirmed missing directory, the `no CI` row.
        report, _ = self.remote({ROOT_DIR: ROOT_FILES})
        self.assertEqual(report["workflowsFound"], 0)
        self.assertIn("nothing to audit", oc.render_text(report))

    def test_remote_unreadable_listed_workflow_is_could_not_check(self):
        # The reported case: two files listed, the first loads, the second answers 404.
        message = self.could_not_check({WF_DIR + "?": TWO_FILES, WF_DIR + "/a.yml": blob(PUSH_ONLY),
                                        ROOT_DIR: ROOT_FILES})
        self.assertIn(WF_DIR + "/b.yml?ref=main", message)
        self.assertIn("HTTP 404", message)
        self.assertNotIn("a.yml", message)

    def test_remote_unreadable_root_listing_is_could_not_check(self):
        # A successful file read followed by a root-listing 404.
        message = self.could_not_check({WF_DIR + "?": [{"name": "a.yml", "type": "file"}],
                                        WF_DIR + "/a.yml": blob(PUSH_ONLY)})
        self.assertIn(ROOT_DIR + "ref=main: ", message)
        self.assertIn("HTTP 404", message)

    def test_remote_unreadable_repo_or_ref_is_could_not_check(self):
        # An unknown repo, a private repo the token cannot see and a ref that does not exist
        # all answer 404 to the directory lookup too. None of them is a repo without CI.
        self.assertIn(ROOT_DIR + "ref=main: gh: Not Found (HTTP 404)", self.could_not_check({}))
        missing_ref = GhError("gh: No commit found for the ref main (HTTP 404)")
        self.assertIn("No commit found for the ref main",
                      self.could_not_check({"repos/o/r/contents": missing_ref}))

    def test_remote_non_404_failure_is_could_not_check(self):
        self.assertIn(WF_DIR + "?ref=main: gh: Error (HTTP 403)",
                      self.could_not_check({"repos/o/r/contents": 403}))
        self.assertIn(WF_DIR + "/b.yml?ref=main: gh: Error (HTTP 500)",
                      self.could_not_check({WF_DIR + "?": TWO_FILES, WF_DIR + "/a.yml": blob(PUSH_ONLY),
                                            WF_DIR + "/b.yml": 500, ROOT_DIR: ROOT_FILES}))

    def test_remote_empty_repository_is_no_ci_not_an_error(self):
        # A repository with no commits has no ref to read, so the root listing cannot confirm
        # anything; GitHub's own answer does. Both lookups return this line (captured from the
        # live contents API, 2026-12-21).
        report, _ = self.remote({"repos/o/r/contents": GhError("gh: This repository is empty. (HTTP 404)")})
        self.assertEqual(report["workflowsFound"], 0)
        self.assertIn("nothing to audit", oc.render_text(report))

    def test_remote_reads_the_requested_branch(self):
        branch = "release/v1+docs&ci"
        query = "ref=release%2Fv1%2Bdocs%26ci"
        routes = {WF_DIR + "?" + query: [{"name": "a.yml", "type": "file"}],
                  WF_DIR + "/a.yml?" + query: blob(PUSH_ONLY), ROOT_DIR + query: ROOT_FILES,
                  "repos/o/r/rules": []}
        report, _ = self.report(routes, {}, remote=True, default_branch=branch, no_history=True)
        self.assertEqual(report["workflowsFound"], 1)
        # The same repository read at a branch it does not have is not a repository without CI.
        with self.assertRaises(SystemExit) as caught:
            self.report(routes, {}, remote=True, default_branch="main", no_history=True)
        self.assertIn(ROOT_DIR + "ref=main: ", str(caught.exception.code))


PUSH_ONLY = "on:\n  push:\n    branches: [main]\njobs:\n  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make\n"


class DefaultBranchStaticTests(unittest.TestCase):
    def conc(self, group="g-${{ github.workflow }}-${{ github.ref }}", cancel=None, base=PUSH_ONLY):
        block = f"concurrency:\n  group: {group}\n"
        if cancel is not None:
            block += f"  cancel-in-progress: {cancel}\n"
        return base.replace("jobs:", block + "jobs:", 1)

    def test_push_only_without_group_is_flagged(self):
        f = only(scan({"w.yml": PUSH_ONLY}), "missing-default-branch-concurrency")
        self.assertIn("cancel-in-progress: false", f["recommendation"])
        self.assertEqual(f["measure"], "default-branch-overlap")

    def test_push_only_with_cancel_true_is_flagged_literal_and_string(self):
        for val in ("true", "'true'", "${{ true }}"):
            self.assertIn("cancel-on-default-branch", ids(scan({"w.yml": self.conc(cancel=val)})), val)

    def test_pr_scoped_cancel_expression_is_safe_but_unknown_expression_is_uncertain(self):
        safe = self.conc(cancel="${{ github.event_name == 'pull_request' }}")
        self.assertEqual(ids(scan({"w.yml": safe})), [])
        unknown = scan({"w.yml": self.conc(cancel="${{ inputs.cancel }}")})
        self.assertIn("uncertain-default-branch-cancel", ids(unknown))
        self.assertNotIn("cancel-on-default-branch", ids(unknown))
        by_ref = self.conc(cancel="${{ github.ref != 'refs/heads/main' }}")
        self.assertEqual(ids(scan({"w.yml": by_ref})), [])

    def test_workflow_that_never_runs_on_default_branch_is_not_asked(self):
        for on in ("on:\n  push:\n    branches: [release]\n", "on:\n  push:\n    tags: ['v*']\n",
                   "on:\n  push:\n    branches-ignore: [main]\n", "on:\n  workflow_dispatch:\n",
                   "on:\n  schedule:\n    - cron: '0 0 * * *'\n",
                   "on:\n  push:\n    branches: ['**', '!main']\n"):
            wf = on + PUSH_ONLY.split("jobs:", 1)[0].replace("on:\n  push:\n    branches: [main]\n", "") \
                + "jobs:" + PUSH_ONLY.split("jobs:", 1)[1]
            self.assertEqual(ids(scan({"w.yml": wf})), [], on)

    def test_branches_ignore_other_branch_still_runs_on_default(self):
        wf = PUSH_ONLY.replace("branches: [main]", "branches-ignore: [dev]")
        self.assertIn("missing-default-branch-concurrency", ids(scan({"w.yml": wf})))

    def test_alternate_default_branch(self):
        wf = PUSH_ONLY.replace("[main]", "[trunk]")
        tmp, root = make_repo({"w.yml": wf})
        with tmp:
            ns = argparse_ns(["scan", "--root", str(root), "--default-branch", "trunk"])
            self.assertIn("missing-default-branch-concurrency", ids(oc.run_scan(ns)))
            ns = argparse_ns(["scan", "--root", str(root)])
            self.assertEqual(ids(oc.run_scan(ns)), [])

    def test_job_level_group_counts_only_when_every_job_has_one(self):
        two = PUSH_ONLY + "  u:\n    runs-on: x\n    steps:\n      - run: make\n"
        job_conc = "    concurrency:\n      group: j-${{ github.workflow }}-${{ github.ref }}\n"
        one = two.replace("  t:\n", "  t:\n" + job_conc, 1)
        self.assertIn("missing-default-branch-concurrency", ids(scan({"w.yml": one})))
        both = one.replace("  u:\n", "  u:\n" + job_conc, 1)
        self.assertEqual(ids(scan({"w.yml": both})), [])
        wf = one.replace(job_conc, job_conc + "      cancel-in-progress: true\n")
        wf = wf.replace("  u:\n", "  u:\n" + job_conc, 1)
        f = only(scan({"w.yml": wf}), "cancel-on-default-branch")
        self.assertEqual(f["job"], "t")

    def test_scalar_group_and_group_quality(self):
        scalar = PUSH_ONLY.replace("jobs:", "concurrency: deploy-prod\njobs:", 1)
        self.assertEqual(ids(scan({"w.yml": scalar})), [])
        ref_only = scan({"w.yml": self.conc(group="${{ github.ref }}")})
        self.assertIn("unsafe-default-branch-group", ids(ref_only))
        unique = scan({"w.yml": self.conc(group="x-${{ github.sha }}")})
        self.assertIn("unsafe-default-branch-group", ids(unique))
        opaque = scan({"w.yml": self.conc(group="${{ inputs.env }}")})
        self.assertIn("uncertain-default-branch-group", ids(opaque))
        self.assertNotIn("unsafe-default-branch-group", ids(opaque))
        self.assertEqual(oc.classify_group("ci-${{ github.ref }}"), ("ref", True))

    def test_pr_workflows_keep_pr_behavior_and_get_no_duplicate_missing_finding(self):
        r = scan({"w.yml": WastedRunTests.PR_ONLY})
        self.assertIn("missing-concurrency", ids(r))
        self.assertNotIn("missing-default-branch-concurrency", ids(r))
        both = WastedRunTests.PR_ONLY.replace("on:\n  pull_request:", "on:\n  pull_request:\n  push:\n    branches: [main]")
        self.assertNotIn("missing-default-branch-concurrency", ids(scan({"w.yml": both})))
        self.assertNotIn("duplicate-push-pr", ids(scan({"w.yml": PUSH_ONLY.replace("branches: [main]", "")})))


def rows_from(spec):
    """spec: [(id, created_min, wall_min)] -> normalized rows at a fixed UTC origin."""
    base = oc._ts("2026-09-01T00:00:00Z")
    from datetime import timedelta
    return [{"id": i, "created": base + timedelta(minutes=c), "start": base + timedelta(minutes=c),
             "end": base + timedelta(minutes=c + w), "conclusion": "success", "wall": float(w)}
            for i, c, w in spec]


class ReplayTests(unittest.TestCase):
    def test_zero_overlap(self):
        rows = rows_from([(1, 0, 10), (2, 20, 10)])
        self.assertEqual(oc.observed_overlap(rows), 0)
        self.assertEqual(oc.replay_queue(rows), (2, []))

    def test_lone_arrival_during_run_is_observed_overlap_but_not_avoided(self):
        rows = rows_from([(1, 0, 10), (2, 5, 10)])
        self.assertEqual(oc.observed_overlap(rows), 1)
        self.assertEqual(oc.replay_queue(rows), (2, []))

    def test_multiple_queued_arrivals_only_newest_survives(self):
        rows = rows_from([(1, 0, 10), (2, 2, 10), (3, 4, 10), (4, 6, 10)])
        self.assertEqual(oc.observed_overlap(rows), 3)
        executed, superseded = oc.replay_queue(rows)
        self.assertEqual((executed, superseded), (2, [2, 3]))

    def test_pending_starts_at_end_of_running_and_blocks_later_arrival(self):
        # 1 runs 0-10; 2 pending runs 10-20; 3 at minute 15 becomes pending (nothing replaced
        # because 2 already started); 4 at 16 supersedes 3.
        rows = rows_from([(1, 0, 10), (2, 5, 10), (3, 15, 10), (4, 16, 10)])
        self.assertEqual(oc.replay_queue(rows), (3, [3]))

    def test_boundary_timestamps_do_not_overlap(self):
        rows = rows_from([(1, 0, 10), (2, 10, 10)])
        self.assertEqual(oc.observed_overlap(rows), 0)
        self.assertEqual(oc.replay_queue(rows), (2, []))

    def test_simultaneous_arrivals_are_ordered_by_id(self):
        rows = rows_from([(2, 0, 10), (1, 0, 10), (3, 0, 10)])
        self.assertEqual(oc.replay_queue(rows), (2, [2]))

    def test_buckets_are_fixed_utc_and_hand_calculated(self):
        # Arrivals at 00:10, 00:50, 01:05, 02:59, 03:00 (UTC).
        rows = rows_from([(i, m, 1) for i, m in enumerate((10, 50, 65, 179, 180))])
        h = oc.bucket_estimate(rows, 20.0, 1)
        self.assertEqual((h["occupiedBuckets"], h["baselineMinutes"], h["estimatedMinutes"],
                          h["savedMinutes"], h["savedPct"]), (4, 100.0, 80.0, 20.0, 20.0))
        t = oc.bucket_estimate(rows, 20.0, 3)
        self.assertEqual((t["occupiedBuckets"], t["estimatedMinutes"], t["savedMinutes"], t["savedPct"]),
                         (2, 40.0, 60.0, 60.0))
        self.assertIn("counterfactual", t["kind"])

    def test_bucket_boundary_across_utc_midnight(self):
        from datetime import timedelta
        base = oc._ts("2026-09-01T23:59:00Z")
        rows = [{"id": i, "created": base + timedelta(minutes=m), "start": base, "end": base,
                 "conclusion": "success", "wall": 1.0} for i, m in enumerate((0, 1))]
        self.assertEqual(oc.bucket_estimate(rows, 10.0, 3)["occupiedBuckets"], 2)


def mrun(i, created, minutes, branch="main", event="push", conclusion="success", attempt=1,
         path=".github/workflows/ci.yml", updated=True):
    from datetime import timedelta
    start = oc._ts(created)
    r = run(i, event, branch, created, (start + timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ"),
            f"s{i}", conclusion=conclusion)
    r["path"], r["run_attempt"] = path, attempt
    if not updated:
        r["updated_at"] = None
    return r


def job_route(minutes):
    return {"jobs": [{"name": "a", "started_at": "2026-09-01T00:00:00Z",
                      "completed_at": f"2026-09-01T00:{minutes:02d}:00Z"}]}


class MainStatsTests(unittest.TestCase):
    def stats(self, runs, jobs=None, **kw):
        gh = FakeGitHub({"repos/o/r/actions/runs/": jobs if jobs is not None else 403})
        return oc.main_stats(gh, "o/r", runs, "main", **kw)

    def test_population_filters_and_counts(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10),
                mrun(2, "2026-09-01T00:05:00Z", 10, conclusion="cancelled"),
                mrun(3, "2026-09-01T01:00:00Z", 10, conclusion="failure"),
                mrun(4, "2026-09-01T02:00:00Z", 10, attempt=2),            # rerun: excluded
                mrun(5, "2026-09-01T03:00:00Z", 10, updated=False),         # missing timestamp
                mrun(6, "2026-09-01T04:00:00Z", 10, branch="dev"),          # other branch
                mrun(7, "2026-09-01T05:00:00Z", 10, event="pull_request")]  # other event
        st = self.stats(runs, jobs=job_route(8))
        self.assertEqual((st["pushRuns"], st["originalRuns"], st["rerunAttempts"], st["missingTimestamps"],
                          st["cancelledRuns"], st["eligibleRuns"]), (5, 4, 1, 1, 1, 2))
        self.assertEqual((st["costBasis"], st["perRunMinutes"]), ("job-minutes", 8.0))
        # Runs 1 and 2 overlap observed; replay: 2 is pending (lone) so nothing superseded.
        self.assertEqual((st["observedOverlap"], st["replay"]["superseded"]), (1, 0))

    def test_unequal_job_and_wall_time_and_wall_fallback_is_labeled(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10)]
        st = self.stats(runs, jobs=job_route(30))
        self.assertEqual((st["costBasis"], st["perRunMinutes"]), ("job-minutes", 30.0))
        fallback = self.stats(runs)  # jobs API unreadable
        self.assertEqual((fallback["costBasis"], fallback["perRunMinutes"], fallback["sampledJobRuns"]),
                         ("wall-time", 10.0, 0))

    def test_no_eligible_runs_is_not_measured(self):
        st = self.stats([mrun(1, "2026-09-01T00:00:00Z", 10, conclusion="cancelled")])
        self.assertIsNone(st["perRunMinutes"])
        self.assertIsNone(st["replay"]["estMinutesSaved"])
        self.assertIsNone(st["batching"])

    def test_replay_estimate_uses_job_minutes_not_wall(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10), mrun(2, "2026-09-01T00:02:00Z", 10),
                mrun(3, "2026-09-01T00:04:00Z", 10)]
        st = self.stats(runs, jobs=job_route(20))
        self.assertEqual(st["observedOverlap"], 2)
        self.assertEqual((st["replay"]["superseded"], st["replay"]["estMinutesSaved"]), (1, 20.0))


class DefaultBranchReportTests(unittest.TestCase):
    report = ReportTests.report

    def routes(self, runs, jobs=None, **extra):
        r = {"repos/o/r/rules": [], "repos/o/r/actions/runs?": {"workflow_runs": runs},
             "repos/o/r/actions/runs/": jobs or job_route(10)}
        r.update(extra)
        return r

    def job_page_report(self, *pages, other_run=False):
        run = mrun(1, "2026-09-01T00:00:00Z", 70)
        runs = [run]
        if other_run:
            runs.append(mrun(2, "2026-09-02T00:00:00Z", 15))
        routes = self.routes(runs, jobs=job_route(10))
        endpoint = "repos/o/r/actions/runs/1/jobs"

        def serve(request):
            self.assertIn("per_page=100", request)
            match = re.search(r"[?&]page=(\d+)", request)
            page = int(match.group(1)) if match else 1
            return pages[page - 1] if 1 <= page <= len(pages) else 404

        routes[endpoint] = serve
        report, gh = self.report(routes, {"ci.yml": PUSH_ONLY})
        history = report["history"]
        return (
            history["perWorkflow"][run["path"]],
            history["defaultBranchRuns"][run["path"]],
            [c for c in gh.calls if c.startswith(endpoint)],
        )

    def matrix_first_page(self):
        job = job_route(1)["jobs"][0]
        return {"total_count": 101, "jobs": [dict(job, name=f"shard-{i}") for i in range(100)]}

    def test_job_minutes_include_the_last_matrix_job_in_both_reports(self):
        last = {
            "name": "integration",
            "started_at": "2026-09-01T00:00:00Z",
            "completed_at": "2026-09-01T01:00:00Z",
        }
        workflow, main, calls = self.job_page_report(
            self.matrix_first_page(), {"total_count": 101, "jobs": [last]}
        )
        self.assertEqual((workflow["avgRunnerMinutesPerRun"], main["perRunMinutes"]), (160, 160))
        self.assertEqual((workflow["sampledRuns"], main["sampledJobRuns"]), (1, 1))
        self.assertEqual(main["costBasis"], "job-minutes")
        self.assertEqual(workflow["jobs"]["integration"], 60)
        self.assertEqual(workflow["jobSpread"]["integration"]["n"], 1)
        self.assertEqual(len(calls), 2)

    def test_incomplete_job_pages_fall_back_to_wall_time_in_both_reports(self):
        for page in (502, {"total_count": 101, "jobs": []}, {}, {"jobs": [None]}):
            with self.subTest(page=page):
                workflow, main, _ = self.job_page_report(self.matrix_first_page(), page)
                self.assertEqual((workflow["avgRunnerMinutesPerRun"], main["perRunMinutes"]), (70, 70))
                self.assertEqual((workflow["sampledRuns"], main["sampledJobRuns"]), (0, 0))
                self.assertEqual(main["costBasis"], "wall-time")
                self.assertEqual((workflow["jobs"], workflow["jobSpread"]), ({}, {}))

    def test_complete_single_page_run_still_measures_cost_beside_an_incomplete_run(self):
        workflow, main, _ = self.job_page_report(self.matrix_first_page(), 502, other_run=True)
        self.assertEqual((workflow["avgRunnerMinutesPerRun"], main["perRunMinutes"]), (10, 10))
        self.assertEqual((workflow["sampledRuns"], main["sampledJobRuns"]), (1, 1))
        self.assertEqual(main["costBasis"], "job-minutes")
        self.assertEqual(workflow["jobs"], {"a": 10})

    def test_exactly_one_full_job_page_uses_the_count_or_reads_the_empty_page(self):
        jobs = self.matrix_first_page()["jobs"]
        for pages in (({"total_count": 100, "jobs": jobs},), ({"jobs": jobs}, {"jobs": []})):
            with self.subTest(page_count=len(pages)):
                workflow, main, calls = self.job_page_report(*pages)
                self.assertEqual((workflow["avgRunnerMinutesPerRun"], main["perRunMinutes"]), (100, 100))
                self.assertEqual(len(calls), len(pages))

    def test_push_only_workflow_gets_overlap_and_replay_estimate(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10), mrun(2, "2026-09-01T00:02:00Z", 10),
                mrun(3, "2026-09-01T00:04:00Z", 10)]
        report, _ = self.report(self.routes(runs), {"ci.yml": PUSH_ONLY})
        f = only(report, "missing-default-branch-concurrency")
        self.assertEqual(f["estMinutesSaved"], 10.0)
        self.assertIn("observed: 2 of 3", f["estNote"])
        self.assertIn("1 superseded", f["estNote"])
        self.assertIn("lone arrival", f["estNote"])

    def heavy_report(self, minutes, threshold=None, **kw):
        runs = [mrun(i, f"2026-09-01T{h:02d}:{m:02d}:00Z", 5)
                for i, (h, m) in enumerate([(0, 0), (0, 30), (1, 0), (4, 0)], 1)]
        ns = dict(heavy_main_minutes_per_day=threshold) if threshold is not None else {}
        ns.update(kw)
        wf = WastedRunTests.PR_ONLY.replace("on:\n  pull_request:", "on:\n  pull_request:\n  push:\n    branches: [main]")
        return self.report(self.routes(runs, jobs=job_route(minutes)), {"ci.yml": wf}, **ns)[0]

    def test_heavy_suite_estimates_hourly_and_three_hourly_separately(self):
        # 4 runs x 10 min = 40 runner-min over a 30-day window: below default.
        self.assertNotIn("heavy-default-branch-suite", ids(self.heavy_report(10)))
        report = self.heavy_report(10, threshold=1.0)
        f = only(report, "heavy-default-branch-suite")
        h, t = f["alternatives"]["hourly"], f["alternatives"]["threeHourly"]
        self.assertEqual((h["occupiedBuckets"], h["estimatedMinutes"], h["savedMinutes"], h["savedPct"]),
                         (3, 30.0, 10.0, 25.0))
        self.assertEqual((t["occupiedBuckets"], t["estimatedMinutes"], t["savedMinutes"], t["savedPct"]),
                         (2, 20.0, 20.0, 50.0))
        self.assertEqual(f["estMinutesSaved"], 10.0)  # canonical = hourly, never hourly + 3 h
        self.assertTrue(f["reportOnly"])
        self.assertFalse(f["applyEligible"])
        self.assertIn("schedule", f["recommendation"])
        self.assertIn("never part of --apply", f["recommendation"])
        self.assertIn("counterfactual", f["estNote"])
        self.assertIn("of 40.0 min", f["estNote"])

    def test_threshold_boundary_is_inclusive(self):
        # 4 runs x 10 min / 30 days = 1.3333 min/day.
        daily = 40.0 / 30
        self.assertIn("heavy-default-branch-suite", ids(self.heavy_report(10, threshold=daily)))
        self.assertNotIn("heavy-default-branch-suite", ids(self.heavy_report(10, threshold=daily + 0.01)))
        self.assertEqual(oc.DEFAULT_HEAVY_MAIN_MINUTES_PER_DAY, 300.0)

    def test_pr_only_and_push_only_workflows_are_never_heavy(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 5)]
        for wf in (PUSH_ONLY, WastedRunTests.PR_ONLY):
            report = self.report(self.routes(runs, jobs=job_route(50)), {"ci.yml": wf},
                                 heavy_main_minutes_per_day=0.0)[0]
            self.assertNotIn("heavy-default-branch-suite", ids(report))

    def test_capped_sample_is_visible_and_uses_observed_span(self):
        report = self.heavy_report(10, threshold=1.0, runs=4)
        h = report["history"]
        self.assertTrue(h["sampleCapped"])
        self.assertLess(h["windowDays"], h["requestedDays"])
        f = only(report, "heavy-default-branch-suite")
        self.assertIn("sample capped at 4 runs", f["estNote"])
        self.assertIn("Sample CAPPED", oc.render_text(report))
        full = self.heavy_report(10, threshold=1.0, runs=50)
        self.assertFalse(full["history"]["sampleCapped"])
        self.assertEqual(full["history"]["windowDays"], 30.0)

    def capped_heavy_report(self, runs, total, **routes):
        """A PR + push workflow whose per-workflow sample holds `runs` of the window's `total` runs."""
        wf = WastedRunTests.PR_ONLY.replace("on:\n  pull_request:", "on:\n  pull_request:\n  push:\n    branches: [main]")
        routes = {"repos/o/r/rules": [], "repos/o/r/actions/runs/": job_route(10),
                  "repos/o/r/actions/workflows/ci.yml/runs": {"workflow_runs": runs, "total_count": total},
                  **routes}
        return self.report(routes, {"ci.yml": wf}, runs=len(runs), heavy_main_minutes_per_day=1.0)[0]

    def test_heavy_suite_estimate_is_scaled_to_the_true_run_count(self):
        # #1716: 4 sampled runs of the window's 40. Hourly batching saves one
        # 10-minute run in the sample, so 100 minutes over the window.
        runs = [mrun(i, f"2026-09-01T{h:02d}:{m:02d}:00Z", 5)
                for i, (h, m) in enumerate([(0, 0), (0, 30), (1, 0), (4, 0)], 1)]
        report = self.capped_heavy_report(runs, 40)
        f = only(report, "heavy-default-branch-suite")
        self.assertEqual((f["estMinutesSaved"], f["estDefaultBranchMinutes"]), (100.0, 100.0))
        self.assertIn("scaled x10 from a sample of 4 to the window's 40 runs", f["estNote"])
        self.assertEqual(report["summary"]["estMinutesSavedTotal"], 100.0)
        # The alternatives and the daily rate stay the sample's own figures.
        h, t = f["alternatives"]["hourly"], f["alternatives"]["threeHourly"]
        self.assertEqual((h["savedMinutes"], t["savedMinutes"]), (10.0, 20.0))
        self.assertIn("(saves ~10.0, 25.0%)", f["estNote"])
        self.assertIn("~40.0 runner-min/day", f["message"])

    def test_scaled_heavy_suite_outranks_a_smaller_scaled_pr_saving(self):
        # #1716: 5 sampled runs of the window's 50. The documentation-only PR
        # run scales to 100 minutes. Hourly batching saves two of the four
        # pushes in the sample, 200 minutes over the window, and ranks first.
        pushes = [mrun(i, f"2026-09-01T{h:02d}:{m:02d}:00Z", 5)
                  for i, (h, m) in enumerate([(0, 0), (0, 20), (0, 40), (4, 0)], 1)]
        docs = run(5, "pull_request", "a", "2026-09-01T06:00:00Z", "2026-09-01T06:05:00Z", "s5", prs=[1])
        report = self.capped_heavy_report(pushes + [docs], 50,
                                          **{"repos/o/r/pulls/1/files": [{"filename": "README.md"}]})
        self.assertEqual([(f["id"], f["estMinutesSaved"]) for f in report["findings"][:2]],
                         [("heavy-default-branch-suite", 200.0), ("unfiltered-pr-workflow", 100.0)])
        self.assertEqual(report["summary"]["estMinutesSavedTotal"], 300.0)

    def test_unmeasured_default_branch_estimate_on_a_capped_sample_is_not_scaled(self):
        # The only default-branch run was cancelled: no per-run cost, so no
        # replay estimate, and a missing figure has no scale factor.
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10, conclusion="cancelled")]
        routes = {"repos/o/r/rules": [], "repos/o/r/actions/runs/": job_route(10),
                  "repos/o/r/actions/workflows/ci.yml/runs": {"workflow_runs": runs, "total_count": 4}}
        report = self.report(routes, {"ci.yml": PUSH_ONLY}, runs=1)[0]
        self.assertEqual(report["history"]["perWorkflow"][".github/workflows/ci.yml"]["scale"], 4.0)
        f = only(report, "missing-default-branch-concurrency")
        self.assertIsNone(f["estMinutesSaved"])
        self.assertIn("not measured avoidable", f["estNote"])
        self.assertNotIn("scaled", f["estNote"])

    def test_wall_time_fallback_is_labeled_not_job_minutes(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10)]
        routes = self.routes(runs)
        routes["repos/o/r/actions/runs/"] = 403
        wf = WastedRunTests.PR_ONLY.replace("on:\n  pull_request:", "on:\n  pull_request:\n  push:\n    branches: [main]")
        rep = self.report(routes, {"ci.yml": wf}, heavy_main_minutes_per_day=0.1)[0]
        f = only(rep, "heavy-default-branch-suite")
        self.assertIn("wall-time fallback, not job-minutes", f["estNote"])

    def test_unreadable_history_and_no_history_degrade(self):
        for kw, routes in (({}, {"repos/o/r/actions": 403, "repos/o/r/rules": []}),
                           ({"no_history": True}, {"repos/o/r/rules": []})):
            report = self.report(routes, {"ci.yml": PUSH_ONLY}, **kw)[0]
            self.assertEqual(report["history"]["state"], "not measured")
            f = only(report, "missing-default-branch-concurrency")
            self.assertIsNone(f["estMinutesSaved"])
            self.assertNotIn("heavy-default-branch-suite", ids(report))
            self.assertIn("not measured", oc.render_text(report))

    def test_unreadable_job_samples_fall_back_without_failing(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10), mrun(2, "2026-09-01T00:05:00Z", 10)]
        routes = self.routes(runs)
        routes["repos/o/r/actions/runs/"] = 403
        report = self.report(routes, {"ci.yml": PUSH_ONLY})[0]
        self.assertEqual(report["history"]["defaultBranchRuns"][".github/workflows/ci.yml"]["costBasis"],
                         "wall-time")

    def test_two_workflows_are_measured_independently(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10), mrun(2, "2026-09-01T00:01:00Z", 10),
                mrun(3, "2026-09-01T00:02:00Z", 10),
                mrun(4, "2026-09-01T00:00:00Z", 10, path=".github/workflows/b.yml"),
                mrun(5, "2026-09-01T00:30:00Z", 10, path=".github/workflows/b.yml")]
        report = self.report(self.routes(runs), {"ci.yml": PUSH_ONLY, "b.yml": PUSH_ONLY})[0]
        by = {f["workflow"]: f for f in report["findings"] if f["id"] == "missing-default-branch-concurrency"}
        self.assertEqual(by[".github/workflows/ci.yml"]["estMinutesSaved"], 10.0)
        self.assertEqual(by[".github/workflows/b.yml"]["estMinutesSaved"], 0.0)

    def test_cancelled_default_branch_runs_are_reported_on_cancel_finding(self):
        runs = [mrun(1, "2026-09-01T00:00:00Z", 10, conclusion="cancelled"),
                mrun(2, "2026-09-01T01:00:00Z", 10)]
        wf = PUSH_ONLY.replace("jobs:", "concurrency:\n  group: g-${{ github.workflow }}-${{ github.ref }}\n"
                                       "  cancel-in-progress: true\njobs:", 1)
        report = self.report(self.routes(runs), {"ci.yml": wf})[0]
        f = only(report, "cancel-on-default-branch")
        self.assertIn("1 of 2 default-branch push run(s)", f["estNote"])
        self.assertIsNone(f["estMinutesSaved"])

    def test_summary_counts_default_branch_savings_once_and_critical_first(self):
        crit = {"id": "c", "severity": "critical", "workflow": "a.yml", "estMinutesSaved": None}
        a = {"id": "heavy", "severity": "low", "workflow": "w.yml", "estMinutesSaved": 40.0,
             "estDefaultBranchMinutes": 40.0}
        b = {"id": "overlap", "severity": "medium", "workflow": "w.yml", "estMinutesSaved": 15.0,
             "estDefaultBranchMinutes": 15.0}
        c = {"id": "pr", "severity": "medium", "workflow": "w.yml", "estMinutesSaved": 30.0}
        d = {"id": "mixed", "severity": "medium", "workflow": "x.yml", "estMinutesSaved": 12.0,
             "estDefaultBranchMinutes": 2.0}
        self.assertEqual(oc.summarize([a, b, c, d, crit])["estMinutesSavedTotal"], 82.0)
        ranked = oc.rank([a, b, c, crit])
        self.assertEqual(ranked[0]["id"], "c")

    def test_json_and_text_serialization(self):
        report = self.heavy_report(10, threshold=1.0)
        data = json.loads(json.dumps(report, default=str))
        self.assertIn("alternatives", only(data, "heavy-default-branch-suite"))
        text = oc.render_text(report)
        self.assertIn("heavy-default-branch-suite", text)
        self.assertIn("alternatives, not additive", text)


class PullRequestIdentityTests(unittest.TestCase):
    """Issue #1454: a head branch name is not a PR identity — two forks can each own one."""

    report = ReportTests.report
    file_calls = staticmethod(ReportTests.file_calls)

    def setUp(self):
        # Two forks, one branch name. PR 10 changed code; PR 11 changed only the
        # README. Each ran for ten minutes, the docs run starting five minutes
        # into the code run. The code run lost its attached PR number.
        self.code_pr = listed_pr(10, "patch-1", "c0de", "alice/r")
        self.docs_pr = listed_pr(11, "patch-1", "d0c5", "bob/r")
        self.code_run = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "c0de", "alice/r")
        self.docs_run = self.pr_run(2, "2026-09-01T00:05:00Z", "2026-09-01T00:15:00Z", "d0c5", "bob/r",
                                    prs=[11])
        self.files = {"repos/o/r/pulls/10/files": [{"filename": "src/app.py"}],
                      "repos/o/r/pulls/11/files": [{"filename": "README.md"}]}

    @staticmethod
    def pr_run(i, created, updated, sha, head_repo, prs=()):
        return run(i, "pull_request", "patch-1", created, updated, sha, prs=prs, head_repo=head_repo)

    def audit(self, prs, runs=None, routes=None, wf=WastedRunTests.PR_ONLY, **kw):
        """The report for one workflow (`wf`, PR-only by default) over `runs`, the `pulls` listing answering `prs`.

        `routes` replaces the default file lists of PRs 10 and 11.
        """
        if runs is None:
            runs = (self.code_run, self.docs_run)
        listing = prs if callable(prs) else list(prs)
        base = {"repos/o/r/rules": [], "repos/o/r/actions/runs?": {"workflow_runs": list(runs)},
                "repos/o/r/actions/runs/": job_route(10), "repos/o/r/pulls?": listing}
        base.update(self.files if routes is None else routes)
        report, gh = self.report(base, {"ci.yml": wf}, **kw)
        return only(report, "unfiltered-pr-workflow"), only(report, "missing-concurrency"), report, gh

    def assert_untied(self, doc_only, cancel, report, gh):
        """The code run belongs to no PR: out of both estimates and out of the PR counts."""
        self.assertEqual(doc_only["estMinutesSaved"], 10.0)
        self.assertIn("1/1 classified PR runs", doc_only["estNote"])
        self.assertEqual(cancel["estMinutesSaved"], 0.0)
        self.assertIn("1 PR run(s) not tied to one PR left out", cancel["estNote"])
        self.assertEqual((report["history"]["prSampled"], report["history"]["prSeen"]), (1, 1))
        self.assertEqual(self.file_calls(gh, 10) + self.file_calls(gh, 12), [])

    def test_two_forks_with_one_branch_name_in_both_listing_orders(self):
        for prs in ((self.docs_pr, self.code_pr), (self.code_pr, self.docs_pr)):
            with self.subTest(first_listed=prs[0]["number"]):
                doc_only, cancel, report, gh = self.audit(prs)
                # The code run is tied to the code PR whatever the listing order:
                # only the docs run is documentation-only, and no run supersedes another.
                self.assertEqual(doc_only["estMinutesSaved"], 10.0)
                self.assertIn("1/2 classified PR runs", doc_only["estNote"])
                self.assertEqual(cancel["estMinutesSaved"], 0.0)
                self.assertIn("0 PR run(s) kept running after a newer push to the same PR",
                              cancel["estNote"])
                self.assertEqual((report["history"]["prSampled"], report["history"]["prSeen"]), (2, 2))
                self.assertEqual(len(self.file_calls(gh, 10)), 1)

    def test_branch_name_alone_never_joins_two_runs_that_name_their_prs(self):
        # Both runs carry their PR number, so the listing is never read — and
        # the shared branch name still does not make one push supersede the other.
        code = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "c0de", "alice/r", prs=[10])
        doc_only, cancel, _, gh = self.audit([], runs=(code, self.docs_run))
        self.assertEqual(doc_only["estMinutesSaved"], 10.0)
        self.assertEqual(cancel["estMinutesSaved"], 0.0)
        self.assertEqual([c for c in gh.calls if c.startswith("repos/o/r/pulls?")], [])

    def test_run_without_corroborating_evidence_contributes_to_neither_estimate(self):
        no_repo = dict(self.code_run, head_repository_id=None, head_repository=None)
        unlisted_repo = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "c0de",
                                    "carol/r")
        unknown_commit = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "f000",
                                     "alice/r")
        earlier = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "01de", "alice/r")
        code_commits = {"repos/o/r/pulls/10/commits": [{"sha": "c0de"}, {"sha": "01de"}]}
        two_prs = (self.docs_pr, self.code_pr, listed_pr(12, "patch-1", "c0de", "alice/r"))
        variants = {
            # The run reports no head repository: nothing corroborates the branch.
            "no head repository": ((self.docs_pr, self.code_pr), no_repo, self.files),
            # The run's head repository has no PR on the listing.
            "unlisted head repository": ((self.docs_pr, self.code_pr), unlisted_repo, self.files),
            # The commit is neither the PR's head nor one of its commits.
            "commit in no PR": ((self.docs_pr, self.code_pr), unknown_commit,
                                dict(self.files, **code_commits)),
            # Two listed PRs of that repository share the branch and the commit.
            "two PRs fit": (two_prs, self.code_run,
                            dict(self.files, **{"repos/o/r/pulls/12/files": [{"filename": "README.md"}]})),
            # An earlier push whose commit list cannot be read.
            "commit list unreadable": ((self.docs_pr, self.code_pr), earlier,
                                       dict(self.files, **{"repos/o/r/pulls/10/commits": 403})),
        }
        for label, (prs, code, routes) in variants.items():
            with self.subTest(label):
                doc_only, cancel, report, gh = self.audit(prs, runs=(code, self.docs_run), routes=routes)
                self.assert_untied(doc_only, cancel, report, gh)

    def test_pr_opened_after_a_run_cannot_claim_it_through_its_commits(self):
        code = dict(self.code_pr, closed_at="2026-09-01T00:03:00Z")
        docs = listed_pr(11, "patch-1", "d0c5", "alice/r", created="2026-09-01T00:04:00Z")
        earlier = dict(self.code_run, head_sha="01de")
        later = self.pr_run(2, "2026-09-01T00:05:00Z", "2026-09-01T00:15:00Z", "d0c5", "alice/r", prs=[11])
        # A force-push removed the earlier commit from the code PR. The docs PR
        # reused both its branch and that commit after the code run began.
        routes = dict(self.files, **{"repos/o/r/pulls/10/commits": [{"sha": "c0de"}],
                                     "repos/o/r/pulls/11/commits": [{"sha": "01de"}, {"sha": "d0c5"}]})
        doc_only, cancel, report, gh = self.audit((code, docs), runs=(earlier, later), routes=routes)
        self.assert_untied(doc_only, cancel, report, gh)
        self.assertFalse(any("/pulls/11/commits" in call for call in gh.calls))

    def test_pr_ended_before_branch_reuse_cannot_claim_a_later_run(self):
        ended = "2026-08-31T06:00:00Z"
        code = dict(self.code_pr, created_at="2026-08-31T18:00:00Z")
        earlier = dict(self.code_run, head_sha="d0c5")
        later = self.pr_run(2, "2026-09-01T00:05:00Z", "2026-09-01T00:15:00Z", "c0de", "alice/r", prs=[10])
        # Both runs came from the code PR. After a force-push, the first SHA
        # can disappear from that PR and still appear as the old docs PR's head.
        for merged_at in (ended, None):
            docs = dict(listed_pr(11, "patch-1", "d0c5", "alice/r"),
                        state="closed", closed_at=ended, merged_at=merged_at)
            for shas, classified, overlap in ((["d0c5", "c0de"], 2, 5.0), (["c0de"], 1, 0.0)):
                with self.subTest(merged_at=merged_at, code_commits=shas):
                    routes = {**self.files, "repos/o/r/pulls/10/commits": [{"sha": sha} for sha in shas]}
                    doc_only, cancel, _, gh = self.audit((docs, code), runs=(earlier, later), routes=routes)
                    self.assertEqual(doc_only["estMinutesSaved"], 0.0)
                    self.assertEqual(cancel["estMinutesSaved"], overlap)
                    self.assertIn(f"0/{classified} classified PR runs", doc_only["estNote"])
                    self.assertEqual(self.file_calls(gh, 11), [])

    def test_explicit_closed_activity_can_trigger_a_run_after_closure(self):
        ended = "2026-09-01T00:00:00Z"
        for event in ("pull_request", "pull_request_target"):
            wf = WastedRunTests.PR_ONLY.replace("  pull_request:", f"  {event}:\n    types: [closed]")
            for merged_at in (ended, None):
                docs = dict(self.docs_pr, state="closed", closed_at=ended, merged_at=merged_at)
                later = run(1, event, "patch-1", "2026-09-01T00:00:01Z", "2026-09-01T00:10:01Z",
                            "d0c5", head_repo="bob/r")
                with self.subTest(event=event, merged_at=merged_at):
                    doc_only, cancel, _, gh = self.audit((docs,), runs=(later,), wf=wf)
                    self.assertEqual(doc_only["estMinutesSaved"], 10.0)
                    self.assertEqual(cancel["estMinutesSaved"], 0.0)
                    self.assertEqual(len(self.file_calls(gh, 11)), 1)

    def test_closed_activity_on_one_event_does_not_enable_it_for_another(self):
        wf = WastedRunTests.PR_ONLY.replace("  pull_request:",
                                            "  pull_request:\n  pull_request_target:\n    types: [closed]")
        docs = dict(self.docs_pr, state="closed", closed_at="2026-09-01T00:04:59Z")
        later = dict(self.docs_run, pull_requests=[])
        doc_only, cancel, _, gh = self.audit((docs,), runs=(later,), wf=wf)
        self.assertIsNone(doc_only["estMinutesSaved"])
        self.assertIsNone(cancel["estMinutesSaved"])
        self.assertEqual(self.file_calls(gh, 11), [])

    def test_head_match_at_run_creation_counts_even_with_a_later_head_match(self):
        code = dict(self.code_pr, created_at=self.code_run["created_at"])
        future = listed_pr(12, "patch-1", "c0de", "alice/r", created="2026-09-01T00:00:01Z")
        doc_only, cancel, _, gh = self.audit((future, code))
        self.assertIn("1/2 classified PR runs", doc_only["estNote"])
        self.assertEqual(cancel["estMinutesSaved"], 0.0)
        self.assertEqual(len(self.file_calls(gh, 10)), 1)

    def test_missing_creation_time_cannot_establish_a_fallback_match(self):
        run = dict(self.code_run, created_at=None)
        self.assert_untied(*self.audit((self.code_pr,), runs=(run, self.docs_run)))
        pr = dict(self.code_pr, created_at=None)
        self.assert_untied(*self.audit((pr,)))

    def test_unreadable_candidate_cannot_make_another_match_unique(self):
        docs = listed_pr(11, "patch-1", "d0c5", "alice/r")
        earlier = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "01de", "alice/r")
        # PR 11's commits prove a match, but PR 10 cannot be ruled out.
        for code_commits in ([{"sha": "01de"}], 403, None):
            for prs in ((docs, self.code_pr), (self.code_pr, docs)):
                with self.subTest(code_commits=code_commits, first=prs[0]["number"]):
                    routes = dict(self.files, **{
                        "repos/o/r/pulls/10/commits": code_commits,
                        "repos/o/r/pulls/11/commits": [{"sha": "01de"}],
                    })
                    self.assert_untied(*self.audit(prs, runs=(earlier, self.docs_run), routes=routes))

    def test_candidate_search_must_read_past_a_full_page(self):
        docs = listed_pr(11, "patch-1", "c0de", "alice/r")
        others = [listed_pr(n, "patch-1", f"other-{n}", "alice/r") for n in range(20, 119)]
        first_page = [docs] + others
        routes = dict(self.files, **{"repos/o/r/pulls/": []})
        for second_page in ([self.code_pr], 403, None):
            with self.subTest(second_page=second_page):
                def pages(endpoint, second_page=second_page):
                    return second_page if re.search(r"[?&]page=2(?:&|$)", endpoint) else first_page
                doc_only, cancel, report, gh = self.audit(pages, routes=routes)
                self.assert_untied(doc_only, cancel, report, gh)
                calls = [c for c in gh.calls if c.startswith("repos/o/r/pulls?")]
                self.assertEqual(len(calls), 2)
                self.assertTrue(all("head=alice%3Apatch-1" in c for c in calls))

        # A fully read second page can also rule out any competing match.
        def pages(endpoint):
            return [] if re.search(r"[?&]page=2(?:&|$)", endpoint) else first_page
        doc_only, cancel, _, _ = self.audit(pages, routes=routes)
        self.assertEqual(doc_only["estMinutesSaved"], 20.0)
        self.assertEqual(cancel["estMinutesSaved"], 5.0)

    def test_partial_commit_list_does_not_rule_out_a_candidate(self):
        docs = listed_pr(11, "patch-1", "01de", "alice/r")
        earlier = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "01de", "alice/r")
        for last_page in (403, 50):
            with self.subTest(last_page=last_page):
                def commits(endpoint, last_page=last_page):
                    page = int(re.search(r"[?&]page=(\d+)", endpoint).group(1))
                    if page == 3:
                        if last_page == 403:
                            return 403
                        return [{"sha": f"s{page}-{n}"} for n in range(last_page)]
                    return [{"sha": f"s{page}-{n}"} for n in range(100)]
                routes = dict(self.files, **{"repos/o/r/pulls/10/commits": commits})
                self.assert_untied(*self.audit((docs, self.code_pr), runs=(earlier, self.docs_run), routes=routes))

    def test_missing_candidate_repository_does_not_prove_uniqueness(self):
        docs = listed_pr(11, "patch-1", "c0de", "alice/r")
        unknown = dict(self.code_pr, head=dict(self.code_pr["head"], repo=None))
        self.assert_untied(*self.audit((docs, unknown)))

    def test_multiple_attached_pr_numbers_identify_no_single_pr(self):
        for numbers in ([11, 10], [10, 11]):
            with self.subTest(numbers=numbers):
                code = dict(self.code_run, pull_requests=[{"number": n} for n in numbers])
                doc_only, cancel, report, gh = self.audit((self.docs_pr, self.code_pr),
                                                          runs=(code, self.docs_run))
                self.assert_untied(doc_only, cancel, report, gh)
                self.assertEqual([c for c in gh.calls if c.startswith("repos/o/r/pulls?")], [])

    def test_earlier_pushes_are_tied_through_the_prs_commits(self):
        # A PR can lose its runs' attached numbers after it ends, and only its
        # last run carries the PR's head commit: each earlier push is tied by its commit
        # being one of the PR's commits, a list read once however many runs ask.
        runs = (self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "01de", "alice/r"),
                self.pr_run(3, "2026-09-01T00:03:00Z", "2026-09-01T00:13:00Z", "02de", "alice/r"),
                self.docs_run)
        commits = {"repos/o/r/pulls/10/commits": [{"sha": sha} for sha in ("c0de", "01de", "02de")]}
        ended = runs[1]["created_at"]
        for merged_at in (ended, None):
            with self.subTest(merged_at=merged_at):
                code = dict(self.code_pr, state="closed", closed_at=ended, merged_at=merged_at)
                doc_only, cancel, report, gh = self.audit((self.docs_pr, code), runs=runs,
                                                          routes=dict(self.files, **commits))
                self.assertEqual(doc_only["estMinutesSaved"], 10.0)
                self.assertIn("1/3 classified PR runs", doc_only["estNote"])
                self.assertEqual((report["history"]["prSampled"], report["history"]["prSeen"]), (2, 2))
                # Both pushes belong to PR 10 and overlap for seven minutes.
                self.assertEqual(cancel["estMinutesSaved"], 7.0)
                self.assertIn("1 PR run(s) kept running after a newer push to the same PR", cancel["estNote"])
                commits_calls = [c for c in gh.calls if c.startswith("repos/o/r/pulls/10/commits")]
                self.assertEqual(len(commits_calls), 1)

    def test_same_pr_overlapping_runs_still_credit_the_overlap(self):
        # Control: two pushes to one PR, the second five minutes into the first.
        first = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "01de", "alice/r",
                            prs=[7])
        second = self.pr_run(2, "2026-09-01T00:05:00Z", "2026-09-01T00:15:00Z", "c0de", "alice/r",
                             prs=[7])
        files = {"repos/o/r/pulls/7/files": [{"filename": "src/app.py"}]}
        _, cancel, _, _ = self.audit([], runs=(first, second), routes=files)
        self.assertEqual(cancel["estMinutesSaved"], 5.0)
        self.assertIn("1 PR run(s) kept running after a newer push to the same PR", cancel["estNote"])
        self.assertNotIn("left out", cancel["estNote"])
        # The same two runs once the PR merged and the association was dropped:
        # the later run is tied by the PR's head commit, the earlier by its commits.
        first, second = dict(first, pull_requests=[]), dict(second, pull_requests=[])
        routes = dict(files, **{"repos/o/r/pulls/7/commits": [{"sha": "01de"}]})
        _, cancel, _, _ = self.audit([listed_pr(7, "patch-1", "c0de", "alice/r")], runs=(first, second),
                                     routes=routes)
        self.assertEqual(cancel["estMinutesSaved"], 5.0)
        self.assertNotIn("left out", cancel["estNote"])

    def test_only_untied_pr_runs_is_not_measured(self):
        # PR runs exist and none could be tied to a PR: not a measured zero for
        # either estimate.
        code = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "f000", "alice/r")
        routes = dict(self.files, **{"repos/o/r/pulls/10/commits": [{"sha": "c0de"}]})
        doc_only, cancel, report, gh = self.audit((self.docs_pr, self.code_pr), runs=(code,), routes=routes)
        self.assertIsNone(doc_only["estMinutesSaved"])
        self.assertIn("not measured: none of the 1 PR run(s)", doc_only["estNote"])
        self.assertIn("no PR verified for the run", doc_only["estNote"])
        self.assertIsNone(cancel["estMinutesSaved"])
        self.assertIn("not measured: none of the 1 PR run(s) in the sample could be tied to one PR",
                      cancel["estNote"])
        self.assertEqual(report["summary"]["estMinutesSavedTotal"], 0.0)
        self.assertEqual(self.file_calls(gh, 10), [])

    def test_untied_pr_runs_do_not_hide_the_default_branch_estimate(self):
        # A PR + push workflow: the PR part is not measured, the default-branch
        # replay still is, and only that figure is the finding's estimate.
        code = self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "f000", "alice/r")
        pushes = [mrun(5, "2026-09-01T01:00:00Z", 10), mrun(6, "2026-09-01T01:02:00Z", 10),
                  mrun(7, "2026-09-01T01:04:00Z", 10)]
        routes = dict(self.files, **{"repos/o/r/pulls/10/commits": [{"sha": "c0de"}]})
        wf = WastedRunTests.PR_ONLY.replace("on:\n  pull_request:",
                                            "on:\n  pull_request:\n  push:\n    branches: [main]")
        doc_only, cancel, _, _ = self.audit((self.docs_pr, self.code_pr), runs=(code,) + tuple(pushes),
                                            routes=routes, wf=wf)
        self.assertIsNone(doc_only["estMinutesSaved"])
        self.assertEqual(cancel["estMinutesSaved"], 10.0)
        self.assertEqual(cancel["estDefaultBranchMinutes"], 10.0)
        self.assertIn("could be tied to one PR", cancel["estNote"])
        self.assertIn("1 superseded", cancel["estNote"])

    def test_untied_pr_runs_on_a_capped_sample_are_not_scaled(self):
        # #1716: a capped sample scales measured figures; one that was not
        # measured stays missing and its evidence line names no scale factor.
        def capped(pr_run):
            routes = dict(self.files, **{
                "repos/o/r/rules": [], "repos/o/r/actions/runs/": job_route(10),
                "repos/o/r/actions/workflows/ci.yml/runs": {"workflow_runs": [pr_run], "total_count": 4},
                "repos/o/r/pulls?": [self.docs_pr, self.code_pr],
                "repos/o/r/pulls/10/commits": [{"sha": "c0de"}]})
            report, _ = self.report(routes, {"ci.yml": WastedRunTests.PR_ONLY}, runs=1)
            self.assertEqual(report["history"]["perWorkflow"][".github/workflows/ci.yml"]["scale"], 4.0)
            return only(report, "missing-concurrency")

        cancel = capped(self.pr_run(1, "2026-09-01T00:00:00Z", "2026-09-01T00:10:00Z", "f000", "alice/r"))
        self.assertIsNone(cancel["estMinutesSaved"])
        self.assertIn("could be tied to one PR", cancel["estNote"])
        self.assertNotIn("scaled", cancel["estNote"])
        # The same capped sample with a run that is tied to its PR is scaled as before.
        cancel = capped(self.code_run)
        self.assertEqual(cancel["estMinutesSaved"], 0.0)
        self.assertIn("scaled x4", cancel["estNote"])

    def test_head_repository_is_compared_like_with_like(self):
        # Repository ids when both sides report one, else full names; a side
        # that reports neither, or only the other kind, is no evidence.
        head = self.code_pr["head"]
        by_name = {"repo": {"full_name": "alice/r"}}
        id_only = dict(self.code_run, head_repository=None)
        nothing = dict(self.code_run, head_repository_id=None, head_repository=None)
        self.assertTrue(oc._same_head_repo(self.code_run, head))
        self.assertTrue(oc._same_head_repo(id_only, head))
        self.assertTrue(oc._same_head_repo(dict(self.code_run, head_repository_id=None), by_name))
        self.assertFalse(oc._same_head_repo(id_only, by_name))
        self.assertFalse(oc._same_head_repo(nothing, head))
        # A differing id outweighs an agreeing name.
        renamed = {"repo": {"id": REPOS["bob/r"], "full_name": "alice/r"}}
        self.assertFalse(oc._same_head_repo(self.code_run, renamed))


class PerWorkflowSamplingTests(unittest.TestCase):
    """Issue #573: per-workflow sampling, true totals, scaling, job spread."""

    SENTINEL = "on:\n  workflow_run:\n    workflows: [CI]\n    types: [completed]\njobs:\n  s:\n    runs-on: x\n    steps:\n      - run: true\n"

    def setUp(self):
        self.sent = [mrun(100 + i, f"2026-09-01T00:{i:02d}:00Z", 1, event="workflow_run",
                          path=".github/workflows/sentinel.yml") for i in range(5)]
        self.ci = [mrun(i, f"2026-09-02T00:{i:02d}:00Z", 10, event="pull_request", branch=f"b{i}")
                   for i in range(1, 4)]

    def report(self, runs_per_wf, totals, jobs_by_run=None, max_runs=3):
        routes = {"repos/o/r/rules": [],
                  "repos/o/r/actions/workflows/ci.yml/runs": {"workflow_runs": runs_per_wf["ci"], "total_count": totals["ci"]},
                  "repos/o/r/actions/workflows/sentinel.yml/runs": {"workflow_runs": runs_per_wf["sentinel"], "total_count": totals["sentinel"]},
                  "repos/o/r/actions/runs/": jobs_by_run or job_route(10)}
        tmp, root = make_repo({"ci.yml": WastedRunTests.PR_ONLY, "sentinel.yml": self.SENTINEL})
        with tmp:
            ns = type("A", (), dict(repo="o/r", root=str(root), remote=False, default_branch=None,
                                    runs=max_runs, days=30, no_history=False, json=True))()
            return oc.run_report(ns, gh=FakeGitHub(routes))

    def test_cheap_workflow_cannot_crowd_out_expensive_one(self):
        report = self.report({"ci": self.ci, "sentinel": self.sent[:3]}, {"ci": 3, "sentinel": 5000})
        pw = report["history"]["perWorkflow"]
        self.assertEqual(pw[".github/workflows/ci.yml"]["runs"], 3)
        self.assertEqual(pw[".github/workflows/sentinel.yml"]["runs"], 3)
        self.assertEqual(pw[".github/workflows/sentinel.yml"]["totalRuns"], 5000)
        self.assertTrue(pw[".github/workflows/sentinel.yml"]["sampleCapped"])
        self.assertFalse(pw[".github/workflows/ci.yml"]["sampleCapped"])
        self.assertTrue(report["history"]["sampleCapped"])

    def test_total_minutes_scale_by_true_run_count(self):
        report = self.report({"ci": self.ci, "sentinel": self.sent[:3]}, {"ci": 300, "sentinel": 3})
        ci = report["history"]["perWorkflow"][".github/workflows/ci.yml"]
        self.assertEqual(ci["scale"], 100.0)
        self.assertEqual(ci["totalRunnerMinutes"], 10.0 * 300)

    def test_text_says_sample_is_capped(self):
        report = self.report({"ci": self.ci, "sentinel": self.sent[:3]}, {"ci": 300, "sentinel": 3})
        text = oc.render_text(report)
        self.assertIn("sampled 3 of 300 runs", text)
        self.assertIn("CAPPED", text)

    def test_job_spread_median_and_p90_over_more_than_five_runs(self):
        runs = [mrun(i, f"2026-09-02T00:{i:02d}:00Z", 10, event="pull_request", branch=f"b{i}")
                for i in range(1, 11)]
        report = self.report({"ci": runs, "sentinel": self.sent[:3]}, {"ci": 10, "sentinel": 3},
                             max_runs=10)
        ci = report["history"]["perWorkflow"][".github/workflows/ci.yml"]
        self.assertEqual(ci["sampledRuns"], 10)
        self.assertEqual(ci["jobSpread"]["a"]["n"], 10)

    def test_percentile(self):
        self.assertEqual(oc._percentile([1, 1, 1, 1, 1, 1, 1, 1, 1, 30], 50), 1)
        self.assertEqual(oc._percentile([1, 1, 1, 1, 1, 1, 1, 1, 1, 30], 90), 1)
        self.assertEqual(oc._percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 30], 90), 9)
        self.assertEqual(oc._percentile([4], 90), 4)

    def test_falls_back_to_repo_wide_listing_when_per_workflow_unreadable(self):
        tmp, root = make_repo({"ci.yml": WastedRunTests.PR_ONLY})
        routes = {"repos/o/r/rules": [], "repos/o/r/actions/workflows/": 404,
                  "repos/o/r/actions/runs?": {"workflow_runs": self.ci},
                  "repos/o/r/actions/runs/": job_route(10)}
        with tmp:
            ns = type("A", (), dict(repo="o/r", root=str(root), remote=False, default_branch=None,
                                    runs=50, days=30, no_history=False, json=True))()
            report = oc.run_report(ns, gh=FakeGitHub(routes))
        self.assertFalse(report["history"]["perWorkflowSampling"])
        self.assertEqual(report["history"]["runs"], 3)


class ReadOnlyAndCliTests(unittest.TestCase):
    def test_every_github_call_is_a_get(self):
        with patch.object(oc.subprocess, "run") as mock_run:
            mock_run.return_value = subprocess.CompletedProcess([], 0, stdout="{}", stderr="")
            oc.GitHub().api("repos/o/r")
        argv = mock_run.call_args[0][0]
        self.assertEqual(argv[:4], ["gh", "api", "--method", "GET"])

    def test_cli_scan_json_on_repo_without_workflows(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run([sys.executable, str(HELPER), "scan", "--root", tmp, "--json"],
                                    capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["workflowsFound"], 0)

    def test_cli_text_report_on_this_repo(self):
        result = subprocess.run([sys.executable, str(HELPER), "scan", "--root", str(ROOT)],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("CI OPTIMIZATION REPORT", result.stdout)

    def remote_cli(self, routes, *args, missing_error="gh: Not Found (HTTP 404)"):
        """Run `report --remote --json` as the survey does, against a stub `gh` on PATH.

        The stub answers `gh api --method GET <endpoint>` for the exact endpoints in
        `routes` and fails every other one the way `gh` reports a 404, so this covers
        the real `GitHub.api` error parsing and the process exit status.
        """
        arms = "".join(f"  '{endpoint}') cat <<'JSON'\n{json.dumps(data)}\nJSON\n  ;;\n"
                       for endpoint, data in routes.items())
        stub = ("#!/bin/sh\n[ \"$1 $2 $3\" = 'api --method GET' ] || exit 64\ncase \"$4\" in\n"
                f"{arms}  *) echo {shlex.quote(missing_error)} >&2; exit 1 ;;\nesac\n")
        with tempfile.TemporaryDirectory() as tmp:
            gh = Path(tmp) / "gh"
            gh.write_text(stub)
            gh.chmod(0o755)
            env = dict(os.environ, PATH=tmp + os.pathsep + os.environ.get("PATH", ""))
            return subprocess.run([sys.executable, str(HELPER), "report", "--repo", "o/r", "--remote",
                                   "--no-history", "--json", *args], capture_output=True, text=True, env=env)

    def test_cli_missing_ref_echo_is_not_an_empty_repository(self):
        error = "gh: No commit found for the ref repository is empty (HTTP 404)"
        result = self.remote_cli({}, "--default-branch", "repository is empty", missing_error=error)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr,
                         f"repo-optimize-ci: could not check o/r: {ROOT_DIR}ref=repository+is+empty: {error}\n")

    def test_cli_remote_exit_status_separates_could_not_check_from_no_ci(self):
        listing, root = WF_DIR + "?ref=main", ROOT_DIR + "ref=main"
        a, b = WF_DIR + "/a.yml?ref=main", WF_DIR + "/b.yml?ref=main"
        complete = {listing: TWO_FILES, a: blob(PUSH_ONLY), b: blob(WastedRunTests.PR_ONLY), root: ROOT_FILES}

        def without(endpoint):
            return {k: v for k, v in complete.items() if k != endpoint}

        for name, routes, found in (("two readable workflows", complete, 2),
                                    ("readable repository without workflows", {root: ROOT_FILES}, 0)):
            with self.subTest(name):
                result = self.remote_cli(routes)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(result.stdout)["workflowsFound"], found)
        for name, routes, failed in (("second listed file answers 404", without(b), b),
                                     ("root listing answers 404", without(root), root),
                                     ("nothing is readable", {}, root)):
            with self.subTest(name):
                result = self.remote_cli(routes)
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertEqual(result.stdout, "")
                self.assertIn(f"repo-optimize-ci: could not check o/r: {failed}: gh: Not Found (HTTP 404)\n",
                              result.stderr)
                self.assertNotIn("Traceback", result.stderr)


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    failed = len(result.failures) + len(result.errors)
    print(f"Passed: {result.testsRun - failed}")
    print(f"Failed: {failed}")
    sys.exit(0 if result.wasSuccessful() else 1)
