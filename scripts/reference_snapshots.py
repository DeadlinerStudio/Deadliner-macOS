"""Copy only this passing XCTest run's images. Never erase TestHost or an earlier reference."""
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import zlib


def png_dimensions(data: bytes, image: Path) -> tuple[int, int]:
    """Check all chunk lengths and CRCs, including payloads from live captures."""
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"{image}: invalid PNG signature")
    cursor = 8
    has_data = False
    width = height = 0
    while cursor + 12 <= len(data):
        size = int.from_bytes(data[cursor:cursor + 4], "big")
        kind = data[cursor + 4:cursor + 8]
        end = cursor + size + 8
        if end + 4 > len(data) or zlib.crc32(data[cursor + 4:end]) != int.from_bytes(data[end:end + 4], "big"):
            raise ValueError(f"{image}: invalid PNG chunk")
        if cursor == 8:
            if kind != b"IHDR" or size != 13:
                raise ValueError(f"{image}: invalid first chunk")
            width = int.from_bytes(data[16:20], "big")
            height = int.from_bytes(data[20:24], "big")
        elif kind == b"IDAT" and size > 0:
            has_data = True
        elif kind == b"IEND":
            if size == 0 and end + 4 == len(data) and width and height and has_data:
                return width, height
            break
        cursor = end + 4
    raise ValueError(f"{image}: incomplete PNG")


def collect(log: Path, source: Path, output: Path, language: str, *, saved: bool) -> set[str]:
    text = log.read_text()
    if not re.search(rf"-testLanguage\s+{re.escape(language)}(?:\s|$)", text):
        raise ValueError(f"{log}: unexpected language")
    if "** TEST SUCCEEDED **" not in text or "** TEST FAILED **" in text:
        raise ValueError(f"{log}: xcodebuild did not succeed")
    if not re.search(r"Executed [1-9]\d* tests?, with 0 failures", text):
        raise ValueError(f"{log}: no clean suite")
    def stamp(phase):
        found = re.findall(r"Test Suite '(?:All|Selected) tests' " + phase + r" at ([0-9-]+ [0-9:.]+)\.", text)
        if len(found) != 1:
            raise ValueError(f"{log}: missing or ambiguous {phase} timestamp")
        return datetime.fromisoformat(found[0]).timestamp()

    start, end = stamp("started"), stamp("passed")
    expected = json.loads((source / "manifest.json").read_text()) if saved else None
    if output.exists():
        raise FileExistsError(output)
    manifest = {}
    for image in sorted(source.glob("*.png")):
        if image.is_symlink() or not image.is_file() or not start - 0.1 <= image.stat().st_mtime <= end + 0.1:
            continue
        data = image.read_bytes()
        width, height = png_dimensions(data, image)
        manifest[image.name] = {"sha256": hashlib.sha256(data).hexdigest(), "width": width, "height": height}
    if not manifest or (saved and expected != manifest):
        raise ValueError(f"{source}: stale, missing or modified captures")
    output.mkdir()
    for name in manifest:
        shutil.copy2(source / name, output / name)
        if hashlib.sha256((output / name).read_bytes()).hexdigest() != manifest[name]["sha256"]:
            raise ValueError(f"{source}: {name} changed during export")
    (output.parent / f"{language}.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return set(manifest)


if __name__ == "__main__":
    log, source, output, language, mode = sys.argv[1:]
    names = collect(Path(log), Path(source), Path(output), language, saved=mode == "saved")
    print(f"{language}: {len(names)} screenshots")
