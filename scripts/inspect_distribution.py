"""Check the production bundle identity and the downloaded disk image against its manifest."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import re


ROOT = Path(__file__).resolve().parents[1]


def name(info):
    identity = {
        "CFBundleIdentifier": "app.fuyao.mac", "CFBundleExecutable": "FuYao",
        "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "26.0",
    }
    if any(info.get(key) != expected for key, expected in identity.items()):
        raise ValueError("expected the production macOS 26 bundle")
    version, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("invalid marketing version")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("invalid build version")
    return f"FuYao-{version}-{build}-macOS-arm64.dmg"


def check_manifest(text, info):
    match = re.fullmatch(r"([a-f0-9]{64})  " + re.escape(name(info)) + r"\n?", text)
    if not match:
        raise ValueError("expected one checksum for the matching bundle version")
    return match[1]


def inspect(directory, info):
    filename = name(info)
    checksum = directory / "SHA256SUMS"
    image = directory / filename
    if checksum.is_symlink() or image.is_symlink() or checksum.stat().st_size > 512:
        raise ValueError("unsafe package or checksum path")
    expected = check_manifest(checksum.read_text(encoding="ascii"), info)
    digest = hashlib.sha256()
    with image.open("rb") as stream:
        stream.seek(-512, 2)
        if stream.read(4) != b"koly":
            raise ValueError("missing disk image trailer")
        stream.seek(0)
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError("disk image checksum mismatch")
    return expected


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, nargs="?")
    parser.add_argument("--bundle", type=Path)
    options = parser.parse_args()
    source = plistlib.loads((ROOT / "apps/macos/Info.plist").read_bytes())
    if options.bundle:
        installed = plistlib.loads((options.bundle / "Contents/Info.plist").read_bytes())
        if name(installed) != name(source):
            raise ValueError("packaged build differs from the source version")
    if options.directory:
        print(inspect(options.directory, source), name(source))
    else:
        print(name(source))
