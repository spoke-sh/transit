"""Stage a specific SDK checkout for the combined Transit handbook."""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def pinned_revision():
    return json.loads((ROOT / "build/sdk-source.json").read_text())["revision"]


def prepare(revision, parent=None):
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise SystemExit("TRANSIT_DOCS_SDK_REVISION must be a full commit")
    parent = parent or ROOT / "handbook-sdk-input"
    parent.mkdir(parents=True, exist_ok=True)
    with (parent / ".prepare.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        checkout = parent / revision
        if not checkout.exists():
            source = os.getenv("TRANSIT_DOCS_SDK_SOURCE") or os.getenv("SDK_SOURCE_MIRROR")
            if not source:
                sibling = ROOT.parent / "transit-sdks"
                local = sibling.is_dir() and subprocess.run(
                    ["git", "-C", sibling, "cat-file", "-e", f"{revision}^{{commit}}"],
                    capture_output=True,
                ).returncode == 0
                source = str(sibling) if local else "https://github.com/spoke-sh/transit-sdks.git"
            if Path(source).is_dir():
                source = str(Path(source).resolve())
            with tempfile.TemporaryDirectory(dir=parent) as staging:
                directory = Path(staging) / "checkout"
                subprocess.run(["git", "init", "-q", directory], check=True)
                subprocess.run(["git", "fetch", "--quiet", "--depth=1", "--no-tags", source, revision], cwd=directory, check=True)
                subprocess.run(["git", "checkout", "--quiet", "--detach", revision], cwd=directory, check=True)
                directory.rename(checkout)
        actual = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=checkout, text=True).strip()
        if actual != revision or subprocess.check_output(["git", "status", "--porcelain"], cwd=checkout):
            raise SystemExit(f"Expected clean SDK sources at {revision} in {checkout}")
        return checkout


if __name__ == "__main__":
    prepare(os.getenv("TRANSIT_DOCS_SDK_REVISION") or pinned_revision())
