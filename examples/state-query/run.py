"""Fresh, owned finite SQL fixture for each public source kind."""
import argparse
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument("--profile", choices=("local", "compose", "reference"), default="local")
parser.add_argument("--source", choices=("kv", "table", "document"), default="table")
parser.add_argument("--artifacts", nargs=3, metavar=("PROOF", "REQUESTER", "SERVER"))
args = parser.parse_args()
if args.artifacts:
    binaries = [Path(arg).resolve() for arg in args.artifacts]
else:
    subprocess.run(["zig", "build", "direct-table-proof", "example-state-query", "transit", "-Doptimize=ReleaseSafe"], cwd=ROOT, check=True)
    binaries = [ROOT / "zig-out/bin" / name for name in ("transit-direct-table-proof", "example-state-query", "transit")]
from placed import run
run(args.profile, args.source, *binaries)
