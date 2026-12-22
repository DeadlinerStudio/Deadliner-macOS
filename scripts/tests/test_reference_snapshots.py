"""Run with python3 -B -m unittest discover -s scripts/tests."""
import base64
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
from reference_snapshots import collect

PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
LOG = """xcodebuild test -testLanguage en -testRegion US
Test Suite 'All tests' started at 2026-01-03 14:01:00.001.
Test Suite 'All tests' passed at 2026-01-03 14:02:00.001.
Executed 10 tests, with 0 failures (0 unexpected)
** TEST SUCCEEDED **
"""


class ExportTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root / "sample-snapshots"
        self.source.mkdir()
        self.output = self.root / "en"
        self.log = self.root / "sample.log"
        self.log.write_text(LOG)
        self.fresh = self.source / "current.png"
        self.fresh.write_bytes(PNG)
        stamp = datetime(2026, 1, 3, 14, 1, 35).timestamp()
        self.log_time = stamp
        os.utime(self.fresh, (stamp, stamp))
        self.manifest = {"current.png": {"width":1, "height":1, "sha256":hashlib.sha256(PNG).hexdigest()}}
        (self.source / "manifest.json").write_text(json.dumps(self.manifest))

    def test_failed_or_wrong_language_cannot_publish(self):
        for text in [LOG.replace("SUCCEEDED", "FAILED"), LOG.replace(" en ", " zh-Hans "),
                     LOG.replace("passed", "failed"), LOG.replace("0 failures","2 failures"), LOG + LOG]:
            self.log.write_text(text)
            with self.assertRaises(ValueError):
                collect(self.log, self.source, self.output, "en", saved=True)
            self.assertFalse(self.output.exists())

    def test_bad_digest_or_missing_image_cannot_publish(self):
        for manifest in [{}, dict(self.manifest, missing={}), {"current.png":{"sha256":"changed"}}]:
            (self.source / "manifest.json").write_text(json.dumps(manifest))
            with self.assertRaises(ValueError):
                collect(self.log, self.source, self.output, "en", saved=True)

    def test_live_export_ignores_stale_png_and_links_without_removing_them(self):
        stale = self.source / "before.png"
        stale.write_bytes(PNG)
        os.utime(stale, (1,1))
        (self.source / "another.png").symlink_to(self.fresh)
        self.assertEqual(collect(self.log, self.source, self.output, "en", saved=False), {"current.png"})
        self.assertEqual(stale.read_bytes(), PNG)
        self.assertTrue((self.source / "another.png").is_symlink())
        self.assertEqual((self.output / "current.png").read_bytes(), PNG)
        with self.assertRaises(FileExistsError):
            collect(self.log, self.source, self.output, "en", saved=False)

    def test_truncated_png_rejected(self):
        stamp = self.fresh.stat().st_mtime
        self.fresh.write_bytes(PNG[:-11])
        self.log_time = stamp
        os.utime(self.fresh, (stamp, stamp))
        with self.assertRaises(ValueError):
            collect(self.log, self.source, self.output, "en", saved=False)

    def test_corrupt_png_with_correct_header_and_trailer_cannot_publish(self):
        image = bytearray(PNG)
        image[42] ^= 1
        self.fresh.write_bytes(image)
        os.utime(self.fresh, (self.log_time, self.log_time))
        with self.assertRaises(ValueError):
            collect(self.log, self.source, self.output, "en", saved=False)

    def test_stale_reference_with_no_detail_or_permission_screens_fails(self):
        self.fresh.unlink()
        all_rows = {}
        for n in range(126):
            path = self.source / f"old-{n}.png"
            path.write_bytes(PNG)
            os.utime(path, (self.log_time, self.log_time))
            all_rows[path.name] = self.manifest["current.png"]
        (self.source / "manifest.json").write_text(json.dumps(all_rows))
        first = self.root / "zh.log"
        first.write_text(LOG.replace(" en ", " zh-Hans "))
        shutil.copytree(self.source, self.root / "zh-snapshots")
        output = self.root / "new"
        status = subprocess.run([SCRIPTS / "export-windows-reference.sh", output, first, self.log], capture_output=True)
        self.assertNotEqual(status.returncode, 0)
        self.assertIn(b"Incomplete bilingual reference", status.stderr)
        self.assertFalse(output.exists())

    def test_script_protects_existing_destination_and_stops_before_failed_second_suite(self):
        script = SCRIPTS / "export-windows-reference.sh"
        first = self.root / "zh.log"
        first.write_text(LOG.replace(" en ", " zh-Hans "))
        shutil.copytree(self.source, self.root / "zh-snapshots")
        self.log.write_text(LOG.replace("SUCCEEDED", "FAILED"))
        for output in [self.source, self.root / "new"]:
            status = subprocess.run([script, output, first, self.log], capture_output=True)
            self.assertNotEqual(status.returncode, 0)
            self.assertEqual(self.fresh.read_bytes(), PNG)
            self.assertFalse((self.root / "new").exists())
            if output == self.source:
                self.assertIn(b"Refusing to overwrite", status.stderr)
            else:
                self.assertIn(b"xcodebuild did not succeed", status.stderr)

    def test_mismatched_names_do_not_replace_previous_reference(self):
        first = self.root / "zh.log"
        first.write_text(LOG.replace(" en ", " zh-Hans "))
        shutil.copytree(self.source, self.root / "zh-snapshots")
        self.fresh.rename(self.source / "second.png")
        (self.source / "manifest.json").write_text(json.dumps({"second.png":self.manifest["current.png"]}))
        output = self.root / "new"
        status = subprocess.run([SCRIPTS / "export-windows-reference.sh", output, first, self.log], capture_output=True)
        self.assertNotEqual(status.returncode, 0)
        self.assertIn(b"Incomplete bilingual reference", status.stderr)
        self.assertFalse(output.exists())
