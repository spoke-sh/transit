"""Identified candidates and selected artifacts; neither grants execution rights."""
import hashlib
import json
import os
from pathlib import Path
import shutil

from common import ROOT, DEFINITION, run, write

# Match the hosted ReleaseSafe runtime preparation ceiling; runtime startup,
# readiness and recovery deadlines remain separate per-operation bounds.
BUILD_TIMEOUT = 2400
ROLES = {"node": "transit", "counter": "example-counter",
         "board": "transit-board", "controller": "transit-runtime-controller"}


def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


class Artifacts:
    def __init__(self, installation):
        self.installation = installation
        self.path = ROOT / ".cache/launcher-artifacts" / installation.profile / installation.name

    @property
    def mapping(self):
        return getattr(self.installation, "artifact_roles", ROLES)

    def read(self, kind):
        file = self.path / (kind + ".json")
        if not file.exists():
            return {}
        value = json.loads(file.read_text())
        if value.get("definition") != DEFINITION:
            raise RuntimeError("Incompatible launcher artifacts; preserve this installation and use its matching build")
        return value

    def roles(self, names):
        available = [r for r in self.mapping if r != "controller" or self.installation.profile == "reference"]
        names = names or available
        if set(names) - set(available):
            raise ValueError("Build/update services: " + ", ".join(available))
        # A shared executable is deployed consistently across its service roles.
        artifacts = {self.mapping[name] for name in names}
        return [r for r in available if self.mapping[r] in artifacts]

    def native(self, names, target=None):
        prefix = self.path / ("build-" + (target or "native"))
        argv = ["zig", "build", *sorted(set(names)), "-Doptimize=ReleaseSafe", "--prefix", prefix]
        if target:
            argv.append("-Dtarget=" + target)
            # The composed runtime embeds SQL TLS. An explicit musl target
            # alone does not replace the development shell's shared OpenSSL.
            argv = ["nix", "develop", str(ROOT) + "#release-checks", "--command", *argv]
        run(argv, cwd=ROOT, timeout=BUILD_TIMEOUT, own_session=True)
        result = {}
        for name in set(names):
            source = prefix / "bin" / name
            if target:
                if 'INTERP' in run(['readelf', '-l', source], capture=True) or '(NEEDED)' in run(['readelf', '-d', source], capture=True):
                    raise RuntimeError(f"Container artifact {name} requires a loader or shared library")
            sha = digest(source)
            destination = self.path / "objects" / sha / name
            if not destination.exists():
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, destination)
                destination.chmod(0o555)
            result[name] = {"sha256": sha, "path": str(destination), "target": target or "native"}
        return result

    def build(self, names=None):
        roles = self.roles(names)
        names = sorted({self.mapping[r] for r in roles})
        print("Building: " + ", ".join(roles), flush=True)
        candidates = self.read("candidates")
        helper_names = []
        if "tools/transit-client-host" not in candidates or any(r in roles for r in ("node", "counter", "controller")):
            helper_names.append("transit-client-host")
        if self.installation.example == "station" and ("tools/example-station-ledger" not in candidates or "example-station-ledger" in names):
            helper_names.append("example-station-ledger")
        target = None
        architecture = None
        if self.installation.profile != "local":
            architecture = run(["docker", "info", "--format", "{{.Architecture}}"], capture=True).strip()
            target = {"x86_64": "x86_64-linux-musl", "aarch64": "aarch64-linux-musl"}.get(architecture)
            if target is None:
                raise RuntimeError("Application images require a Linux x86_64 or aarch64 Docker engine")
        if target is None or (os.uname().sysname == "Linux" and os.uname().machine == architecture):
            combined = self.native(sorted(set(names) | set(helper_names)), target)
            helpers = {name: dict(combined[name]) for name in helper_names}
            built = {name: dict(combined[name]) for name in names}
        else:
            helpers = self.native(helper_names) if helper_names else {}
            built = self.native(names, target)
        candidates.update({"tools/" + name: value for name, value in helpers.items()})
        for name, artifact in built.items():
            if target:
                context = self.path / "images" / name
                context.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(artifact["path"], context / name)
                (context / name).chmod(0o755)
                # Reference controller packaging adds the pinned provider client.
                if name == "transit-runtime-controller":
                    artifact["image"] = self.controller_image(context, artifact)
                else:
                    write(context / "Dockerfile", f'FROM scratch\nCOPY {name} /bin/{name}\nUSER 65532:65532\nENTRYPOINT ["/bin/{name}"]\n')
                    iid = context / "image.id"
                    run(["docker", "build", "--iidfile", iid, context], timeout=300)
                    artifact["image"] = iid.read_text().strip()
            candidates[name] = artifact
        provenance = {"commit": run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture=True).strip(),
                      "dirty": bool(run(["git", "status", "--porcelain"], cwd=ROOT, capture=True)),
                      "zig": run(["zig", "version"], capture=True).strip(),
                      "flake_lock": digest(ROOT / "flake.lock"), "optimize": "ReleaseSafe"}
        candidates["provenance"] = provenance
        candidates["definition"] = DEFINITION
        write(self.path / "candidates.json", candidates)
        return candidates

    def controller_image(self, context, artifact):
        # Nix's closure supplies the CLI and its loader on the target platform.
        # The controller itself is static; external CLI remains upstream Go.
        outputs = json.loads(run(["nix", "build", ".#kubectl-ate", "--no-link", "--json"], cwd=ROOT, capture=True, timeout=900, own_session=True))
        package = outputs[0]["outputs"]["out"]
        closure = run(["nix-store", "--query", "--requisites", package], capture=True).splitlines()
        for entry in closure:
            destination = context / entry.lstrip("/")
            if not destination.exists():
                shutil.copytree(entry, destination, symlinks=True)
        (context / "nix").chmod(0o755)
        (context / "nix/store").chmod(0o755)
        write(context / "Dockerfile", 'FROM scratch\nCOPY --chmod=0555 nix /nix\nCOPY transit-runtime-controller /bin/transit-runtime-controller\nUSER 65532:65532\nENTRYPOINT ["/bin/transit-runtime-controller"]\n')
        write(context / "provider.json", {"cli": package + "/bin/kubectl-ate"})
        artifact["provider_cli"] = package + "/bin/kubectl-ate"
        iid = context / "image.id"
        run(["docker", "build", "--iidfile", iid, context], timeout=300)
        return iid.read_text().strip()

    def initialize(self):
        if self.read("selected"):
            if "transit" not in self.read("selected"):
                raise RuntimeError("Incomplete launcher artifacts; preserve the selection and restore its matching build")
            return
        if self.installation.manifest.exists():
            raise RuntimeError("Missing launcher artifacts; preserve this installation and restore its original selection")
        candidates = self.build()
        write(self.path / "selected.json", candidates)

    def binary(self, name):
        selected = self.read("selected")
        value = selected.get("tools/" + name) or selected.get(name)
        if value is None:
            raise RuntimeError("No selected artifact; run launcher up first")
        return Path(value["path"])

    def select(self, selection):
        if selection.get("definition") != DEFINITION:
            raise RuntimeError("Incompatible launcher artifacts; preserve this installation and use its matching build")
        write(self.path / "selected.json", selection)

    def plan(self, names, no_build=False):
        roles = self.roles(names)
        candidates = self.read("candidates") if no_build else self.build(roles)
        selected = self.read("selected")
        target = dict(selected)
        for name in {self.mapping[r] for r in roles}:
            if name not in candidates:
                raise RuntimeError(f"No candidate for {name}; run build first")
            target[name] = candidates[name]
        for name, value in candidates.items():
            if name.startswith("tools/") or name == "provenance":
                target[name] = value
        changed = [role for role in roles if target[self.mapping[role]] != selected.get(self.mapping[role])]
        return target, changed
