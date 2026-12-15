import hashlib
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import preprocess
import vb_cable


class CablePackagingTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.dist = self.root / "dist"
        package = self.root / "Package"
        package.mkdir()
        self.include = package / "Includes.wxi"
        self.include.write_text("<!--$PreVarsStart$-->\n<!--$PreVarsEnd$-->\n")
        self.archive = self.root / "source.zip"
        self.enter_patch(patch.object(sys, "argv", [str(self.root / "preprocess.py")]))
        self.enter_patch(patch.object(preprocess, "app_name", "RustDesk", create=True))
        self.enter_patch(patch.dict(os.environ, RUSTDESK_VBCABLE_ARCHIVE=str(self.archive)))

    def enter_patch(self, p):
        p.start()
        self.addCleanup(p.stop)

    def test_default_payload_includes_both_architectures_and_original_archive(self):
        with zipfile.ZipFile(self.archive, "w") as archive:
            for name in (*vb_cable.MEMBERS, vb_cable.CATALOG, "readme.txt"):
                archive.writestr(name, name)
        data = self.archive.read_bytes()
        with patch.object(vb_cable, "SHA256", hashlib.sha256(data).hexdigest()), \
                patch.object(vb_cable, "find_signtool", return_value="signtool"), \
                patch("subprocess.run") as verify:
            self.assertTrue(preprocess.gen_pre_vars(preprocess.make_parser().parse_args([]), self.dist))

        self.assertIn('<?define VBCable="1"', self.include.read_text())
        driver = self.dist / "third-party" / "VB-CABLE"
        self.assertEqual((driver / vb_cable.ARCHIVE).read_bytes(), data)
        for name in ("vbMmeCable64_win10.inf", "vbaudio_cable64_win10.sys", "vbaudio_cable64arm_win10.sys"):
            self.assertEqual((driver / name).read_text(), name)
            verify.assert_any_call(["signtool", "verify", "/kp", "/c", driver / vb_cable.CATALOG, driver / name], check=True)

    def test_untrusted_archive_stops_packaging(self):
        self.archive.write_bytes(b"modified archive")
        with self.assertRaisesRegex(ValueError, "SHA256"):
            preprocess.gen_pre_vars(preprocess.make_parser().parse_args([]), self.dist)
        self.assertFalse(self.dist.exists())

    def test_outgoing_only_and_opt_out_builds_do_not_require_archive(self):
        for flags in (["--conn-type", "outgoing"], ["--without-vb-cable"]):
            self.assertTrue(preprocess.gen_pre_vars(preprocess.make_parser().parse_args(flags), self.dist))
            self.assertNotIn("VBCable", self.include.read_text())
