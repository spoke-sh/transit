"""Stage a specific SDK checkout for the combined Transit handbook."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def prepare(revision):
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise SystemExit("TRANSIT_DOCS_SDK_REVISION must be a full commit")
    parent = ROOT / "handbook-sdk-input"
    parent.mkdir(exist_ok=True)
    checkout = parent / revision
    if not checkout.exists():
        source = os.getenv("TRANSIT_DOCS_SDK_SOURCE", "https://github.com/spoke-sh/transit-sdks.git")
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


if __name__ == "__main__" and (selected := os.getenv("TRANSIT_DOCS_SDK_REVISION")):
    prepare(selected)
