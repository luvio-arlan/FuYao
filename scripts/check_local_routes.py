#!/usr/bin/env python3
"""Check shipping command routing and local bindings, offline, without weights.

The unresolved cases may still need a provider. Record them as deferred. Fail
if a task previously served offline now requires a model, if a local decision
has the wrong target, or if a read-only request acquires a wider capability.
"""
import argparse
from model_probe import Agent, library
from model_scenarios import scenarios
from model_transfer import transfer


# Keep the service level explicit so deleting a local route is not a "fix".
OFFLINE = set("""
absent-field absent-target copy-exact en-name en-postal missing-value no-key
read-not-fill three-files two-books unit-zh zh-code zh-field zh-save
absent-contact apostrophe compound-address department event fee-time keep-space
list-match location-pair long-id must-not-publish near-exclude other-phonetic
read-fixed surname-pair time total-zh unknown-mail unknown-postal
""".split())


def check(profile):
    lib = library(profile)
    local, failed, seen = set(), [], set()
    for case in [*scenarios(), *transfer()]:
        if case.name in seen:
            raise ValueError("Duplicate case: " + case.name)
        seen.add(case.name)
        a = Agent(lib, 8080, "dry", native=True)
        try:
            report = a.routed(case, True, None)
        finally:
            a.close()
        if report.get("model"):
            continue
        if report["passed"]:
            local.add(case.name)
        else:
            failed.append(case.name)
            print(f"Incorrect local route {case.name}: {report['reason']} {report['calls']}")
    lost = sorted(OFFLINE - local)
    if lost:
        print("Local service missing:", *lost)
    print(f"Routing: {len(local)} offline, {len(seen)-len(local)-len(failed)} deferred, {len(failed)} failed.")
    return int(bool(lost or failed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--debug", action="store_true")
    raise SystemExit(check("debug" if parser.parse_args().debug else "release"))
