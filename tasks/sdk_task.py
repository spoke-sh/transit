"""Run a qualification recipe from the SDK revision selected by Transit."""
import os
import subprocess
import sys

from handbook_sdks import ROOT, pinned_revision, prepare


def run(recipe, arguments):
    runtime = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    sdk = prepare(pinned_revision(), ROOT / ".cache/sdk-qualification" / runtime)
    env = os.environ | {"SDK_TRANSIT_REVISION": runtime}
    # The SDK verifies and sparsely checks out the committed candidate from this checkout.
    subprocess.run([sys.executable, "-B", "tasks/prepare.py", "--source", ROOT], cwd=sdk, env=env, check=True)
    subprocess.run(["nix", "develop", "--option", "eval-cache", "false", "--command", "just", "prepare", recipe, *arguments],
                   cwd=sdk, env=env, check=True)


if __name__ == "__main__":
    run(sys.argv[1], sys.argv[2:])
