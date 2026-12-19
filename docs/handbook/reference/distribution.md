# Release packages and installation

Transit release packages identify the software version, source commit and exact
contract definition. Package installation does not initialize an application,
grant permissions or migrate retained data. Follow the
[versioning policy](versioning.md) before replacing an executable used by an
existing installation.

## Artifacts and platforms

The [release workflow](../../../.github/workflows/release.yml) builds static
Linux x86_64 and ARM64 bundles using the pinned Zig compiler, musl and OpenSSL 3.6.4. Its
executables do not require Nix or host shared libraries. The archive includes
`transit` with embedded node and Board assets,
`transit-query-host` and `transit-board`, plus dependency notices and build metadata.

`transit server` supervises its required delivery work and declared Station services internally. New releases
do not include separate `transit-node`, `transit-delivery` or `transit-station-controller` executables or containers. The
installer removes their obsolete managed command links after a successful install;
original versioned bundles remain available for retained installations.

| Distribution | Location for a published version |
| --- | --- |
| Executables | GitHub Release asset `transit-<version>-linux-x86_64.tar.gz` and `transit-<version>-linux-aarch64.tar.gz` |
| Integrity and identity | `SHA256SUMS` and `release-manifest.json` on the same GitHub Release |
| Local server container | `ghcr.io/spoke-sh/transit:<version>` |
| Standalone component containers | `ghcr.io/spoke-sh/transit-query-host:<version>` and `ghcr.io/spoke-sh/transit-board:<version>` |
| Helm chart | `oci://ghcr.io/spoke-sh/transit/charts/transit`, chart version `<version>` |

macOS and Windows executables are not produced. The local supervisor requires
Linux process groups and parent-death signals; console editing requires Linux
terminal/inotify APIs, and the authority clock uses Linux `adjtimex`. Container images and native SDK packages target x86_64 and ARM64. Both executable
architectures have native build and installed-runtime jobs; additional Linux
architectures require separate qualification.
The Substrate runtime-controller image needs its pinned provider CLI and remains
outside this artifact set.

## SDK packages

The [SDK repository](https://github.com/spoke-sh/transit-sdks/releases) publishes
language packages separately from Transit. Its GitHub Releases contain `transit-sdk-<language>-<version>-linux-<architecture>.tar.gz` (`x86_64` or `aarch64`)
for `python`, `node`, `rust`, `ruby`, `c`, `java`, `dotnet`, `beam` and `go`.
Each archive groups the language's native client, ordinary client, available
Station adapter and examples. C includes C++ headers; BEAM includes Erlang and
Elixir packages. Go provides the ordinary client only. Install the ordinary
client and its native dependency independently of the optional Station packages.
Follow the language's [installation guide](sdks.md) using the extracted package
files as a local package source. Public npm, PyPI, crates.io and other registry
publication is not enabled.

Native SDK libraries and helper processes target Linux 5.10 or newer on x86_64 and ARM64,
with glibc 2.28 or newer. They use the system loader and archive-relative library paths, without
Nix dependencies. Language runtimes and their documented dependencies remain
separate requirements. `sdk-manifest.json` identifies the compiler, native target,
contract definition, SDK and Transit source commits and SHA-256 digest of every
language package. Use the SDK release's `SHA256SUMS` to verify the enclosing
archives. Check its recorded Transit revision and definition before choosing a
runtime. The two nightly schedules advance independently.

`transit-sdk-zig-<version>-source.tar.gz` preserves the public SDK's relative
shared-package dependencies and the work-items application. Build it with the
compiler recorded in the manifest and the [Zig SDK instructions](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/zig/README.md).
The SDK release workflow builds that application outside the checkout and exercises
installation, interrupted provisioning, current grants, retained data and
compatible worker replacement against the installed runtime.

## Install a published release

For a published version, the repository installer downloads its archive and
checks its SHA-256 digest before installing anything. To install the latest
published version into `~/.local`:

```sh
curl --proto '=https' --tlsv1.2 -fsSL \
  https://raw.githubusercontent.com/spoke-sh/transit/main/install.sh | sh
```

Pin both the script and package version when reproducing an installation:

```sh
curl --proto '=https' --tlsv1.2 -fsSL \
  https://raw.githubusercontent.com/spoke-sh/transit/v0.0.1/install.sh \
  | sh -s -- --version 0.0.1 --prefix "$HOME/.local"
```

Assets become available only after that tag's publication succeeds. A source
checkout or workflow dry run does not create a public release. The installer
requires Linux x86_64 or ARM64, `curl`, `tar`, `sha256sum` and ordinary POSIX utilities.
Checksums detect corrupted downloads; they share the release host's trust.

For an offline installation, download the archive, `SHA256SUMS` and `install.sh`
from the same release into one directory, then run:

```sh
sh install.sh --version 0.0.1 --from "$PWD" --prefix "$HOME/.local"
```

The offline path uses the same archive checks and installation rules.

Each version is installed beneath `<prefix>/lib/transit/<version>`, with command
symlinks in `<prefix>/bin`. Put that bin directory on `PATH` and run
`transit --version`. Installation refuses to overwrite an existing version
directory, unrelated binary or unrelated symlink. Previous version directories
remain available; no server starts and no installation data changes. Switching a
symlink back does not make an incompatible retained installation readable.
Use the [local guide](../guides/quickstart.md) after installation.

### Nightly channel

Nightlies package one captured `main` revision and use the same CI, installed
runtime, handbook and Homebrew gates as tagged releases. The daily workflow
runs at 07:17 UTC; GitHub may delay scheduled execution. An unchanged revision
already selected by the channel is skipped. Manual candidate builds do not
publish.

Select the last verified nightly explicitly:

```sh
curl --proto '=https' --tlsv1.2 -fsSL \
  https://raw.githubusercontent.com/spoke-sh/transit/main/install.sh \
  | sh -s -- --channel nightly --prefix "$HOME/.local"
```

`--channel stable` is the default when no version is supplied. `--version` pins
an exact stable or nightly software version and is mutually exclusive with
`--channel`. Offline installation requires that exact version. Nightly version
names and package-native mappings follow the [release policy](versioning.md#software-releases).

A nightly has an immutable Git tag, GitHub prerelease, versioned images and a
prerelease Helm chart. It does not become the latest stable GitHub Release.
The `nightly.json` record on the repository's `release-channels` branch selects
an immutable version and the checksum-list digest. The installer reads that
record once, verifies the digest and installs the corresponding versioned archive.
Use the record's exact version with Helm. OCI `:nightly` aliases point to verified
nightly images; pin the immutable version or digest for repeatable deployments.

Publication and channel selection are separate. Anonymous archive/image/chart
checks complete before promotion; failures keep the previous channel record.
Promotion checks source ancestry and updates the branch without forcing it, so
an older job cannot replace a newer source. OCI aliases update before the channel
record; updates across independent registries and Git are not atomic. An
interrupted promotion may leave aliases on different verified versions. Retrying
promotion completes selection without replacing immutable artifacts.

Published artifacts and tags are retained. Intermediate Actions artifacts are
retained for 14 days. Retry failed jobs using those original artifacts: rebuilding
an existing version with different bytes is refused. Installation selects binary
files only; it neither starts a server nor migrates retained data.

### Homebrew on Linux

Each release includes `transit.rb`, generated from that release's executable
archive hashes. With Homebrew 7, download the formula and `SHA256SUMS`, verify its
digest, then place it in a local tap and trust that formula:

```sh
brew tap-new --no-git transit/releases
cp transit.rb "$(brew --repository transit/releases)/Formula/transit.rb"
brew trust --formula transit/releases/transit
brew install transit/releases/transit
brew test transit/releases/transit
```

The formula selects x86_64 or ARM64 and installs into Homebrew's Cellar. It does
not start a server or change retained data. Homebrew on macOS is not supported.
The release workflow installs the exact formula using its checksummed candidate
archive in Homebrew's download cache, then exercises Board, SQL and restart.

## Versioned handbook and specifications

`transit-handbook-<version>.tar.gz` contains a static handbook, local search and
generated specification downloads matching the release's source and definition.
After extracting it, serve its `site` directory locally:

```sh
python3 -m http.server --bind 127.0.0.1 --directory site 8000
```

Open `http://127.0.0.1:8000/`. Source-code links point to the exact Git commit;
the archive's `build-info.json` records that identity. Serving the documentation
does not start Transit or require an installation.

## Containers and Helm

Each image version identifies an OCI index containing native `linux/amd64` and
`linux/arm64` images. The manifest records the index digest, each platform
manifest digest and its image configuration digest. Both native builds and
container checks must pass before the combined version can publish.

The local server container runs as UID/GID 65532. Its services retain their
loopback/private admission boundaries; publishing container ports does not expose
them on every interface. Use the in-container console or an explicit tunnel.
The supervisor also runs directly as PID 1. Provide persistent data and writable
temporary storage:

```sh
docker run -d --name transit --read-only \
  --mount type=volume,source=transit-data,target=/data \
  --tmpfs /tmp:rw,mode=1777 ghcr.io/spoke-sh/transit:0.0.1
docker exec -it transit transit console
```

The host must supply the synchronized clock required by the runtime. Configuration
uses the existing [server settings](../../../apps/transit-cli/docs/server.md).
Mount configuration and secret references explicitly; never put credentials in
images. The [standalone chart](../../../charts/transit/README.md) runs this same
server with a complete installation PVC and authenticated native SQL over TLS.
Fetch the versioned chart with:

```sh
helm pull --version 0.0.1 oci://ghcr.io/spoke-sh/transit/charts/transit
```

The chart requires an existing SQL password/TLS Secret and an immutable image
digest. The server provisions its own installation. Source-only Substrate
qualification uses the separate [reference chart](../../../deploy/reference/chart/README.md).

## Publication and retries

Tag pushes run full ordinary CI plus the distribution build, installed startup,
SQL/restart, container and Helm checks. Only successful stable-tag or scheduled/manual nightly publication runs can publish.
Downloaded artifacts also pass the real installer and embedded Board/SQL/restart
checks on a fresh runner before publication, without a Nix installation.
Board's Catalog, dataset previews and temporary Workbook use the installed
executable's embedded assets. Their API and browser checks use explicitly
configured data connections and run on both Linux architectures. Saved/shared
workbooks and governed review are not included; see the
[workbench's current limits](../../../apps/transit-board/docs/workbench.md).
Pull requests and manual release-candidate dispatches build artifacts without publishing.
The separate nightly workflow can publish from `main`. Stable tag names
must match `VERSION` at a clean commit. Builds retain artifacts in GitHub Actions;
publication uses those artifacts without rebuilding them.

The publisher checks existing image identities, chart bytes and release assets
before reusing them; different bytes under an existing version are refused.
Registry uploads can precede completion of the GitHub Release. A failed run leaves
those versioned objects visible; rerunning the same source/artifacts reuses
identical objects and fills missing ones. The GitHub Release remains a draft until
all uploads succeed. Published versions and their tags must not be replaced. A final job installs
from the public GitHub Release and checks anonymous container/chart downloads.
A failed public-download check leaves the release visible and requires fixing
its access or distribution failure; it never replaces versioned artifacts.

GitHub's repository token needs `packages: write` for GHCR and `contents: write`
for Release assets. Package visibility is configured in GitHub Packages; confirm
public access before advertising anonymous installation. Repository and
organization policy can restrict these permissions. See GitHub's
[container registry permissions](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry)
and Helm's [OCI registry semantics](https://docs.helm.sh/docs/topics/registries/).
