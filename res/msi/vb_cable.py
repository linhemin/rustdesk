"""Stage the standard VB-Audio distribution for both native Windows MSI targets."""

import hashlib
import io
import os
import platform
import shutil
import subprocess
import urllib.request
import zipfile
from pathlib import Path


ARCHIVE = "VBCABLE_Driver_Pack46.zip"
SOURCE = f"https://download.vb-audio.com/Download_CABLE/{ARCHIVE}"
SHA256 = "bc44e8974191a5a2427d6c979e2dab08dbb09925f3f435dfa2f0ba3e45b6eb90"
CATALOG = "vbaudio_cable64_win10.cat"
MEMBERS = ("vbMmeCable64_win10.inf", "vbaudio_cable64_win10.sys", "vbaudio_cable64arm_win10.sys")


def find_signtool():
    tool = shutil.which("signtool.exe")
    if tool:
        return tool
    # setup-msbuild does not add the Windows SDK tools to PATH.
    kits = Path(os.environ["ProgramFiles(x86)"]) / "Windows Kits/10/bin"
    arch = "arm64" if platform.machine().lower() == "arm64" else "x64"
    tools = sorted(kits.glob(f"10.*/{arch}/signtool.exe"))
    if not tools:
        raise FileNotFoundError("Install Windows SDK SignTool or add signtool.exe to PATH")
    return tools[-1]


def stage_driver(destination):
    archive = destination / ARCHIVE
    if os.environ.get("RUSTDESK_VBCABLE_ARCHIVE"):
        data = Path(os.environ["RUSTDESK_VBCABLE_ARCHIVE"]).read_bytes()
    elif archive.is_file():
        data = archive.read_bytes()
    else:
        with urllib.request.urlopen(SOURCE, timeout=60) as response:
            data = response.read()
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError(f"Unexpected SHA256 for {ARCHIVE}")

    # Ship the unmodified donationware archive alongside the signed driver files.
    destination.mkdir(parents=True, exist_ok=True)
    archive.write_bytes(data)
    with zipfile.ZipFile(io.BytesIO(data)) as package:
        for name in (CATALOG, *MEMBERS, "readme.txt"):
            (destination / name).write_bytes(package.read(name))
    tool = find_signtool()
    for name in MEMBERS:
        subprocess.run(
            [tool, "verify", "/kp", "/c", destination / CATALOG, destination / name],
            check=True,
        )
