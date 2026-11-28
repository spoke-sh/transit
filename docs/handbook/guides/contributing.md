# Contributing

This guide is for contributors building and checking the repository. Application
users can start with [Run Transit locally](quickstart.md); documentation
contributors use the [site guide](../README.md).

Prepare the checkout with the [development toolchain guide](../../../nix/README.md),
then use the [repository task reference](../../../tasks/README.md) for builds,
locked dependency installation and checks. The toolchain pins the compiler and
frontend dependencies; build dependent packages from the same checkout.

For persistent development systems, the
[launcher overview](launchers.md) compares local, Compose and reference placements.
Their [repository runbook](../../../launchers/README.md) owns setup, commands,
configuration and recovery. New resource-backed installations require Linux and
a synchronized trusted clock. Toolchain support for other platforms is separate
from these runtime requirements.

Incompatible protocol definitions require an explicit cutover. Automatic history
or signature conversion is not implemented; preserve existing recovery material.

## Shared documentation

Start changes from the [data model](../reference/data-model.md): what can an
application describe, what operation applies it, and what evidence shows the
result? Identify the owning definition, source/dependency basis, authorization,
execution lifetime and failure behavior. A worker or transport is an
implementation choice within those contracts.

Use the same definition and lifecycle operations across SQL, SDK and visual
interfaces. Preserve the distinction between validation, publication, activation
and completion; a declaration accepted by a compiler may have no executable
adapter. The [current capability map](../reference/data-model.md#declarations-and-current-interfaces)
identifies those gaps. Custom workers extend the supported data operations.

Follow the [versioning and hard-cutover policy](../reference/versioning.md) for
Transit-owned contracts. Before 1.0, replace the current v1 definition and remove
superseded paths, updating all consumers and proof fixtures in the same cutover.
Do not add a parallel compatibility implementation or claim that an unchanged
v1 label makes incompatible builds safe to combine.

Start from the same [public architecture](../reference/architecture.md),
[glossary](../reference/glossary.md) and topic reference that an application user
reads. Update behavior, limits, recovery and useful rationale there with code.
Use exact component/wire owners for API details and the proof ledger for measured
claims. Planning history must not be the only explanation of a current rule.
Follow the [ownership guide](../../README.md#where-documentation-lives).

## Documentation site

Edit the owning Markdown, not a copy in the frontend. The
[site guide](../README.md) owns preview and validation commands.
Site checks cover strict types, generated API rendering, published command
conventions and a production build with broken-link checks. Browser proofs
exercise both root and prefixed hosting.

## Guides by responsibility

| Task | Guide |
| --- | --- |
| Install, inspect, or update tools; understand CI caching | [Development toolchain](../../../nix/README.md) |
| Browse common and namespaced commands | [Task reference](../../../tasks/README.md) |
| Use a library or configure a service | [Component map](../reference/components.md) |
| Change public types or generate bindings | [transit-protocol](../../../packages/zig/transit-protocol/README.md) |
| Run proofs and interpret their limits | [Tests](../../../tests/README.md) |
| Run, inspect and update local, Compose or reference installations | [Launchers](../../../launchers/README.md) |
| Set up or tear down Kubernetes/Substrate | [Reference runbook](../../../deploy/reference/README.md) |
| Contribute code or documentation | [Agent instructions](../../../AGENTS.md), [documentation ownership](../../README.md#where-documentation-lives) |

## Source layout

`apps/` contains runtime entry points; `packages/` contains the shared libraries
needed to build Transit. Board and its TypeScript browser libraries stay there.
The sibling `spoke-sh/transit-sdks` repository contains consumer APIs, language packaging and installation
guides. SDKs may depend on shared packages; runtime apps and packages must not
depend on SDKs. Documentation catalogs can reference SDK Markdown sources.

The shared Zig client, Station and native binding bridge remain in `packages/zig/`.
The [Zig SDK](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/zig/README.md) exports their existing modules to consumers.
The SDK build exercises consumer examples against those public entry points. Transit builds runtime examples against the shared implementation. The [SDK tooling guide](https://github.com/spoke-sh/transit-sdks/blob/c2b12343781c69d5535c39cf1917ffe46cb66040/sdks/README.md) names the boundary
and isolated-consumer checks.

## Package workflow

Each Zig library owns `build.zig`, `build.zig.zon`, direct dependencies and an
exported module. Local dependencies allow coordinated monorepo changes;
consumers use module interfaces, not sibling source imports. The root build
composes those packages. The [task reference](../../../tasks/README.md) distinguishes
standalone package compilation, shared unit execution and focused engine proofs.
Package READMEs give integration requirements.

For SQL scalar or adapter changes, follow the
[SQL interface validation loop](../../../tasks/README.md#sql-interface-validation).
It checks shared contracts, database drivers and a copied ReleaseSafe server
through the native console, psql and MySQL, including disk restart. The
[protocol test owner](../../../tests/interfaces/sql_wire/README.md) explains the
independent corpus, required clients and evidence limits.

External dependencies belong to their consumer’s manifest with immutable
revision/hash pins. Libraries become static or shared artifacts only when
needed. Independent package releases are not available. Board frontend tooling
lives in a Vite+/pnpm workspace, connected through generated OpenAPI and shared
Transit contracts. [Board’s app guide](../../../apps/transit-board/README.md) owns
configuration, private access boundaries and focused validation.

## Verification

Use the [test index](../../../tests/README.md) to select the owning checks during
iteration and the affected caller/fault checks before submission. Documentation
changes need link/whitespace validation and affected site checks. Implementation,
fixture and build changes also need clean-checkout qualification of affected lanes
at committed HEAD; shared contracts and authority changes require their dependent
coverage. Full clean qualification remains an integration/release gate. The
[task reference](../../../tasks/README.md) owns these commands. Report the selected
scope and incomplete checks; a passing lane is not a full-suite pass.
Reference-cluster and physical-capacity proofs have explicit extra prerequisites;
passing local checks does not establish those deployment guarantees. Choose
additional proofs from the [test guide](../../../tests/README.md) for the boundary
you change. Record executed outcomes and remaining limits in
[qualification history](../../history/qualification/README.md) with linked raw
evidence. Keep the test index navigational and active investigations in issues/PRs.
