"""Aggregate an instrumented guard corpus. Only complete suites produce a table."""

import json
from pathlib import Path
import re
import sys


RANK = {"allow": 0, "ask": 1, "deny": 2}
POLICIES = ("shipped", "enforced")
# mktemp -d in the fixtures uses tmp.XXXXXXXXXX. Keep two different temp
# directories in one command distinct, even when that command is repeated.
TEMP_NAME = re.compile(r"\btmp\.[A-Za-z0-9]{10}(?![A-Za-z0-9])")


def normalize(command):
    names = {}

    def replace(match):
        return names.setdefault(match[0], f"<tmp-{len(names) + 1}>")

    return TEMP_NAME.sub(replace, command)


def verdict(path, bash):
    value = json.loads(path.read_bytes())
    if not isinstance(value, dict) or value.get("decision") not in RANK:
        raise ValueError(f"invalid {path.name} verdict")
    decision = value["decision"]
    parse = value.get("parse")
    if not isinstance(parse, str):
        parse = None
    if decision == "allow":
        completed = parse in ("understood", "unresolved")
    else:
        completed = isinstance(value.get("reason"), str)
    effective = decision if completed else bash
    return decision, effective, parse


def evaluation(record):
    status = (record / "status").read_text().split()
    if len(status) == 4 and status[3] == "injected":
        return "fault injection", None
    if len(status) != 3:
        raise ValueError("invalid recorder status")

    try:
        payload = json.loads((record / "input").read_bytes())
    except ValueError:
        payload = None
    if not isinstance(payload, dict) or payload.get("tool_name") != "Bash":
        return "outside corpus", None
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict) or not isinstance(tool_input.get("command"), str):
        return "outside corpus", None
    if status != ["0", "0", "0"]:
        raise ValueError(f"guard exit codes (bash/shipped/enforced) {status}")

    hook = (record / "bash").read_bytes()
    bash = json.loads(hook)["hookSpecificOutput"]["permissionDecision"] if hook.strip() else "allow"
    if bash not in RANK:
        raise ValueError("invalid Bash decision")
    command = normalize(tool_input["command"])
    shipped = verdict(record / "shipped", bash)
    enforced = verdict(record / "enforced", bash)
    return "measured", (command, bash, shipped, enforced)


def summarize(out, suites):
    distinct = set()
    totals = {"measured": 0, "fault injection": 0, "outside corpus": 0}
    for suite in suites:
        rc = (out / "suites" / f"{suite}.status").read_text().strip()
        if rc != "0":
            raise ValueError(f"{suite} exited {rc} (see suites/{suite}.log)")
        measured = 0
        for record in (out / "records" / suite).iterdir():
            try:
                kind, row = evaluation(record)
            except (OSError, ValueError, TypeError, KeyError) as error:
                raise ValueError(f"{suite}/{record.name}: {error}") from error
            totals[kind] += 1
            if row is not None:
                distinct.add(row)
                measured += 1
        if measured == 0 and suite == "test-guard-destructive-reason-assert.sh":
            print(f"{suite}: assertion helper checks passed (uses a stub guard)")
            continue
        if measured == 0:
            raise ValueError(f"{suite} recorded zero Bash evaluations")
        print(f"{suite}: {measured} evaluations")

    if not distinct:
        raise ValueError("zero Bash evaluations across all suites")
    print(f"Excluded requests: {totals['fault injection']} under fault injection, "
          f"{totals['outside corpus']} outside the Bash corpus")
    gated = sum(bash != "allow" for _, bash, *_ in distinct)
    print(f"{totals['measured']} measured calls, {len(distinct)} distinct evaluations, "
          f"{gated} distinct Bash ask/deny")
    print("| Policy | Raw weaker | Effective weaker | Raw stricter | Effective stricter |")
    print("|---|---:|---:|---:|---:|")
    for i, policy in enumerate(POLICIES):
        raw_weaker = effective_weaker = raw_stricter = effective_stricter = 0
        for _, bash, *results in distinct:
            raw, effective, _ = results[i]
            raw_weaker += RANK[raw] < RANK[bash]
            effective_weaker += RANK[effective] < RANK[bash]
            raw_stricter += RANK[raw] > RANK[bash]
            effective_stricter += RANK[effective] > RANK[bash]
        print(f"| {policy} | {raw_weaker} | {effective_weaker} | {raw_stricter} | {effective_stricter} |")


if __name__ == "__main__":
    try:
        summarize(Path(sys.argv[1]), sys.argv[2:])
    except (OSError, ValueError) as error:
        sys.exit(f"Incomplete comparison: {error}")
