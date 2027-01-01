"""Read-only E11d checker. Only for the one-source, one-video-track fixture.

Do not launch MLT on a supplied project. Pass locally decoded reference and
output frames independently. Kdenlive uses an inclusive end time.
"""
import argparse
import json
import re
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path


def frame(timecode, fps):
    match = re.fullmatch(r"([0-9]{2}):([0-5][0-9]):([0-5][0-9])\.([0-9]{3})", timecode)
    if not match:
        raise ValueError("invalid editor timecode")
    h, m, s, ms = map(int, match.groups())
    ticks = ((h * 3600 + m * 60 + s) * 1000 + ms) * fps
    nearest = (ticks + 500) // 1000
    if 2 * abs(nearest * 1000 - ticks) > fps:
        raise ValueError("not rounded to an integer frame")
    return nearest


def verify(project, source, fps, spans):
    if not 1 <= fps <= 120 or not spans or not all(0 <= a < b for a, b in spans):
        raise ValueError("unexpected fixture")
    with project.open("rb") as handle:
        data = handle.read(2**20 + 1)
    if len(data) > 2**20 or b"<!" in data or b"\0" in data:
        raise ValueError("unexpected XML")
    doc = ET.fromstring(data)

    def unique(values):
        if len(values) != 1:
            raise ValueError("missing or ambiguous element")
        return values[0]

    def prop(node, key):
        return unique(node.findall(f'./property[@name="{key}"]')).text

    profile = unique(doc.findall("profile"))
    if doc.tag != "mlt" or profile.get("frame_rate_num") != str(fps) or profile.get("frame_rate_den") != "1":
        raise ValueError("wrong frame clock")
    nodes = {}
    for child in doc:
        if (name := child.get("id")) is not None:
            if not name or name in nodes:
                raise ValueError("duplicate ID")
            nodes[name] = child
    # A blank is significant even if the nominal length is correct.
    tracks = [p for p in doc.findall("playlist") if p.get("id") != "main_bin" and
              any(node.tag != "property" for node in p)]
    playlist = unique(tracks)
    actual = []
    for entry in playlist:
        if entry.tag == "property":
            continue
        asset = nodes.get(entry.get("producer"))
        if entry.tag != "entry" or asset is None or asset.tag != "chain" or prop(asset, "resource") != source:
            raise ValueError("blank or wrong source")
        actual.append((frame(entry.get("in", ""), fps), frame(entry.get("out", ""), fps) + 1))
    if actual != spans:
        raise ValueError("wrong cut or order")
    length = sum(b - a for a, b in spans)

    def duration(node):
        if frame(node.get("in", ""), fps) != 0 or frame(node.get("out", ""), fps) + 1 != length:
            raise ValueError("wrong enclosing duration")

    # Trace exactly one path from the playlist to the top-level output.
    child = playlist
    for depth in range(3):
        parent, track = unique([(p, t) for p in doc.findall("tractor") for t in p.findall("track")
                                if t.get("producer") == child.get("id")])
        if track.get("hide") not in (None, "audio"):
            raise ValueError("hidden video")
        duration(parent)
        if depth == 2 or "in" in track.attrib or "out" in track.attrib:
            duration(track)
        if depth == 1 and prop(parent, "kdenlive:maxduration") != str(length):
            raise ValueError("wrong sequence duration")
        if depth == 2 and (prop(parent, "kdenlive:projectTractor") != "1" or len(parent.findall("track")) != 1):
            raise ValueError("wrong output")
        child = parent
    return length


def compare(reference, output, spans):
    if not spans or not all(0 <= start < end <= len(reference) for start, end in spans):
        raise ValueError("range outside the reference")
    expected = [digest for start, end in spans for digest in reference[start:end]]
    if not output or expected != output:
        raise ValueError("rendered frame count, contents or order changed")
    return len(output)


def read_hashes(records, fps):
    lines = records.splitlines()
    if [row for row in lines if row.startswith("#tb")] != [f"#tb 0: 1/{fps}"]:
        raise ValueError("wrong output clock")
    digests = []
    for row in lines:
        if not row or row.startswith("#"):
            continue
        stream, dts, pts, duration, size, digest = map(str.strip, row.split(","))
        if (stream != "0" or int(dts) != len(digests) or int(pts) != len(digests)
                or duration != "1" or int(size) <= 0 or not re.fullmatch("[a-f0-9]{64}", digest)):
            raise ValueError("invalid decoded frame or cadence")
        digests.append(digest)
    if not 0 < len(digests) <= 16384:
        raise ValueError("unexpected frame count")
    return digests


def hashes(movie, fps):
    records = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-copyts", "-protocol_whitelist", "file,pipe",
        "-f", "matroska", "-i", movie.resolve(), "-map", "0:v:0", "-fps_mode", "passthrough",
        "-frames:v", "16385", "-f", "framehash", "-hash", "sha256", "-"
    ], text=True, timeout=60)
    return read_hashes(records, fps)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, help="lighthouse.json from compare_readers.py")
    parser.add_argument("project", type=Path, help="saved Kdenlive XML")
    parser.add_argument("reference", type=Path, help="lossless MKV of source through the same MLT profile")
    parser.add_argument("render", type=Path, help="lossless MKV of saved project")
    parser.add_argument("--source", default="海风.mp4", help="expected project resource name")
    parser.add_argument("--ending", type=int, help="explicit replacement start in source frames")
    args = parser.parse_args()
    report = json.loads(args.report.read_bytes())
    starts = report["selection"]["ids"]
    if args.ending is not None:
        starts[-1] = args.ending
    spans = [(i, i + report["length"]) for i in starts]
    if verify(args.project, args.source, report["fps"], spans) != 12 * report["fps"]:
        raise SystemExit("expected twelve seconds of footage")
    reference = hashes(args.reference, report["fps"])
    if len(reference) != report["frames"]:
        raise SystemExit("wrong source frame count")
    print("Confirmed output frames", compare(reference, hashes(args.render, report["fps"]), spans))
