#!/usr/bin/env python3
"""Collect the license files of the pinned, active Rust dependency graph.
Reads Cargo's local cache only. Never include local paths in the resulting file.
"""
import argparse
import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]


def run(*command):
    return subprocess.check_output(command, cwd=ROOT / "Core", text=True)


def dependencies():
    host = next(s.split(": ", 1)[1] for s in run("rustc", "-vV").splitlines() if s.startswith("host: "))
    data = json.loads(run("cargo", "metadata", "--offline", "--locked", "--format-version", "1",
                          "--filter-platform", host))
    packages = {p["id"]: p for p in data["packages"]}
    nodes = {n["id"]: n for n in data["resolve"]["nodes"]}
    root = next(p["id"] for p in packages.values() if p["name"] == "fuyaffi" and not p["source"])
    visited = set()
    pending = [root]
    while pending:
        item = pending.pop()
        if item in visited:
            continue
        visited.add(item)
        for dep in nodes[item]["deps"]:
            # A dependency may be used in both normal and dev configurations.
            if any(kind["kind"] != "dev" for kind in dep["dep_kinds"]):
                pending.append(dep["pkg"])
    return sorted((packages[key] for key in visited if packages[key]["source"]),
                  key=lambda p: (p["name"], p["version"]))


def originals(package):
    directory = Path(package["manifest_path"]).parent
    paths = {p for p in directory.iterdir() if p.is_file() and p.name.upper().startswith(
        ("LICENCE", "LICENSE", "UNLICENSE", "COPYING", "NOTICE"))}
    if package["license_file"]:
        paths.add(directory / package["license_file"])
    if not paths:
        raise SystemExit("License file missing from " + package["name"])
    for file in sorted(paths):
        if file.resolve().parent != directory.resolve() or file.is_symlink() or file.stat().st_size > 2_000_000:
            raise SystemExit("Unexpected third-party file in " + package["name"])
        content = file.read_text(encoding="utf-8")
        if not content.strip():
            raise SystemExit("Empty license notice in " + package["name"])
        yield file.name, content


def collect():
    sections = ["FuYao • Rust dependencies\n\n"
                "These components include build dependencies of fuyaffi. Each package's "
                "license expression identifies the licenses applicable to it. "
                "Copies of the original notices and license files follow.\n"]
    packages = dependencies()
    if not packages:
        raise SystemExit("No Rust dependencies found")
    for item in packages:
        sections.append(f"\n{'='*72}\n{item['name']} {item['version']}\n"
                        f"https://crates.io/crates/{item['name']}/{item['version']}\n"
                        f"{item['license'] or 'See included license'}\n")
        for name, data in originals(item):
            sections.append(f"\n--- {name} ---\n{data}\n")
    return len(packages), "".join(sections)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    count, notices = collect()
    if args.output is not None:
        args.output.write_text(notices, encoding="utf-8")
    print(f"Included {count} third-party Rust packages ({len(notices.encode('utf-8')):,} bytes of notices).")
