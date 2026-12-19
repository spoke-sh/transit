# Transit handbook

Docusaurus renders Transit's user and Internals documentation from the owning repository
Markdown files. Start with [the introduction](guides/introduction.md).
The site is a static frontend; it does not connect to Transit or hold credentials.
This directory owns the site project plus `guides/`, `reference/` and `internals/`.
The top-level [documentation index](../README.md) describes the repository's
other documentation owners. Roadmap, design and history stay outside this project.

From the repository root, inside `nix develop` (or the smaller `nix develop .#docs`):

```sh
just transit-docs::install
just transit-docs::dev
```

Open `http://localhost:3000/transit/`. `just transit-docs::build` writes `dist/` in this
package. `just transit-docs::serve` previews that production output. All commands
use locked workspace dependencies through Vite+; Docusaurus owns its site builder.
[Docusaurus 3.10.2](https://docusaurus.io/docs/installation) and Mermaid 11 are
pinned together with the supported ELK peer. This package intentionally omits
`type: module`: Docusaurus 3's generated webpack registry uses mixed module syntax.
Its TypeScript sources still use imports/exports. The strict tsconfig is local
because the upstream preset retains `baseUrl`, removed by our pinned TypeScript 7.
There is no dependency on Board's runtime or a running Transit installation.

## Sources and navigation

`catalog.ts`, `sdk-catalog.ts` and `internals-catalog.ts` map each owned Markdown file to a readable route and sidebar label.
The first reading path introduces data representations, computation lifetimes,
policies and the evidence that a declaration has been fulfilled. The quickstart
creates and evolves a dataset before introducing custom workers. Data model,
Queries and derived data, and Policies and lifecycle precede the interface
references: CLI, SQL, SDKs, HTTP APIs/OpenAPI, reactive APIs/AsyncAPI,
Flight SQL/ADBC and the native protocol. Usage guides and wire contracts sit with
their interface; execution mechanisms and custom applications have their own
sections. Existing page routes
stay stable when their navigation location changes. Internals has a navbar entry
beside CLI, SQL and SDKs and its own compact sidebar for nine scientific
accounts, the overview, standard and template. The SDK sidebar includes
foundations and installation guides for each language. All sections share the
same site and search index.

The site reads tracked Markdown in `sdk-guides/`. The SDK repository owns the
originals. To refresh the guides, update `build/sdk-source.json` and the matching
pinned links, then run `python3 -B tasks/handbook_sdks.py ../transit-sdks` from
the Transit root in the docs shell. The local mirror must contain that commit. The refresh checks
relative link targets, compares the published SDK excerpts with the actual
examples and records digests in `sources.json`. Review and commit those outputs
together. Builds verify the digests and need only this repository. SDK source
links retain the original revision. The local examples are checked directly.

The [SQL reference](reference/sql.md) indexes every statement in the
checked query/extension grammar, its historical-read fragment and the separate
application declaration language. Statement pages live in `docs/handbook/reference/sql/`
and distinguish executable queries, offline definitions, grammar-only syntax and
absent operations. Types, functions/operators and streaming/effect boundaries
have dedicated pages. Unsupported command entries remain searchable alongside
implemented statements and explain the available application API alternatives.
The [grammar surface inventory](reference/sql/grammar-surface.md)
also publishes planned language targets with explicit checked/proposed/undecided
syntax labels. Illustrative proposed forms use text blocks; `sql` examples remain
inputs to the existing grammar check. Publishing a target adds no parser support.

Every page in `docs/handbook/guides/`, `docs/handbook/reference/` and `docs/handbook/internals/` must appear
in the catalog. Usage guides and references explain current capabilities;
Internals consolidates mechanisms and rationale under the
[scientific standard](internals/standard.md). Roadmap (`docs/roadmap/`),
UI/UX design (`docs/design/`) and historical source accounts (`docs/history/`)
remain separate repository owners, linked without publishing their individual
records in the catalog or search. Component guides stay beside their
implementation. Search labels results as Internals or guides/reference so their
purpose remains visible before opening a page.

Usage/reference pages, included component guides, generated API content/downloads
and every wire contract in `contracts/` are checked for milestone labels and
roadmap references. The contributor ownership index may describe those separate
source sections. Internals can cite scoped proof records as evidence; it contains
no delivery plans or design-review series.
Optional links to technical reasoning are allowed; operating an interface must
not require reconstructing its semantics from an engineering record. See
[documentation ownership](../README.md#where-documentation-lives).

Published command examples use `transit` on `PATH` and state the required
installed bundle. Repository environment setup and task-runner commands stay
in repository tooling guides outside the catalog and search. The public launcher
overview retains its route and links to the repository runbook. Content checks
reject repository tool commands and path-qualified CLI invocations in published
code, including included component guides and generated reference content.

Use direct interface language in the homepage and documentation. Describe
operations, compatibility, configuration and errors without maturity labels or
blanket readiness disclaimers. State specific limits where readers need them.

The docs plugin reads those files directly. A Markdown AST transform maps links
to included pages onto site routes and other repository links onto GitHub source.
Literal code examples are untouched. Original edit links point at the owning file.
Markdown uses CommonMark mode; Mermaid fences render as diagrams. No separate
copy of the foundations or generated wire schema is maintained here.

The [interface and architecture map](reference/interfaces.md) is the coverage
index: CLI/configuration, native SQL sessions, PostgreSQL/MySQL, language SDKs,
signed native HTTP, Table mediation, Serving, reactive APIs, Board, Arrow/Flight
and outbound connectors each lead to usage, contracts and technical accounts.
Runtime coverage includes authority, delivery, state, Station, query execution,
storage/concurrency/cleanup, deployment and observability. When an interface
changes, update its public owner and this map, then the relevant Internals account
if the mechanism or its evidence changes. Keep historical measurements tied to
their source revisions; documentation checks are not new runtime qualification.

The [workload gallery](guides/workload-examples.md) uses excerpts from
complete executable examples. A `source-excerpt` HTML comment before a code fence
names its repository-relative owner; content tests require the block to match
contiguous source lines, allowing only common indentation. Keep imports, setup
and run commands linked to the complete example. This guards documentation drift;
it does not replace the language checks or the example's real-authority proof.

`lib/specs.ts` renders API operations/messages and recursive field/variant tables
from checked Board/serving OpenAPI and reactive AsyncAPI descriptions. Builds copy
the same bytes to `specs/` for downloads. `lib/downloads.ts` also publishes native
message schemas and the setting registry, indexed by
[Contracts and schema downloads](reference/contracts.md). These files are copied
exactly, without treating native messages as OpenAPI. Regenerate descriptions with their
owners, not in this package; `just transit-board::contract` and
`just test::reactive-descriptions` detect upstream drift. Build/start clear Docusaurus compilation caches so changes to external schemas
and link transforms cannot leave old rendered contracts behind. The generated reference
is read-only, with no credential collection or live request console.

Search downloads a static text index on demand and filters locally; it has no
external service, API key or analytics. Restart the dev server after editing the
catalog, API descriptions or search-index content; ordinary Markdown pages hot
reload, but the index is built when configuration loads.

## Visual theme and homepage

The Refraction theme extends Docusaurus classic within this site.
[`src/css/custom.css`](src/css/custom.css) owns shared paper/graphite/vermilion
colors, the charcoal/silver dark palette, typography, focus and documentation navigation
styles. Use the theme's stable classes and Infima variables; do not target
hashed upstream CSS-module names. Reading pages retain the existing sidebar,
breadcrumbs, table of contents, search and source routes.

The shared reading experience lives in
[`src/css/handbook.css`](src/css/handbook.css). Wrappers for `DocItem/Layout`,
`DocItem/Footer` and `MDXComponents/Heading` retain Docusaurus navigation, anchors,
metadata and source links while adding chapter markers, editorial typography,
quieter tables and task-oriented onward paths. `MDXComponents` makes Markdown
tables keyboard-focusable in server-rendered HTML, so readers can use arrow keys
to scroll wide tables on narrow screens, including with JavaScript disabled.
The route lookup uses the existing catalog; it creates no second page inventory.
These styles cover guides,
reference, SDKs and Internals, including narrow screens and dark mode.
The introduction reuses the original light/dark artwork as a quiet chapter
illustration. The Prism themes in `docusaurus.config.ts` use matching paper and
ink palettes with readable syntax colors in both modes.

The introduction's [application studies](src/components/PossibilityAtlas.tsx)
connect concrete application needs to their supported data, query and execution
interfaces. They use native exclusive `details` controls, so keyboard interaction
and exploration also work without JavaScript. The diagrams are explanatory;
they neither execute queries nor imply an integrated application is provided.
The Markdown introduction carries the same application patterns for repository
readers and search. Keep implemented building blocks and proposed experiences
distinct when changing these studies.

[`src/pages/index.tsx`](src/pages/index.tsx) owns the custom React homepage.
[`HeroArtwork`](src/components/HeroArtwork.tsx) imports the selected light [Refraction artwork](../design/transit-artwork/images/d1-refraction-graphite.jpg)
and dark [radiograph](../design/handbook-theme/images/d6-radiograph.jpg) from their
design owners. Docusaurus fingerprints the images with the page's assets; their
URLs follow the configured publication base path. Both hero images are present in
server HTML, and the native `data-theme` attribute selects the visible composition
before hydration. Docusaurus still owns stored choices and system preferences.
[`static/img/refraction-social.jpg`](static/img/refraction-social.jpg) scales the
light Refraction artwork to a 1200×630 social card with paper padding for `og:image` and
`twitter:image` previews. The root README continues
to use that same source image. [`src/css/home.css`](src/css/home.css) scopes the
homepage layout and visual layers.

The original hero image files remain unchanged. A decorative SVG layer adds a
small, slender graphite fire lookout tower and translucent amber/lilac/blue channel
highlights to the light composition. Pointer proximity reveals the structure
and its faint amber window light together. A soft beam shines to the right from
the raised cabin, and moving away fades the tower and light completely out;
touch layouts use the summit's viewport position while scrolling. Light shifts
are bounded and event-driven, with one pending frame while visible, rather than
an idle animation loop. Channel colors ease in and out over 1.4 seconds, returning
to the original grayscale at rest. Reduced motion retains a static composition.
The dark radiograph has a separate overlay: a small vermilion ember at the cavern's
vanishing point emerges with pointer proximity or touch scrolling. Its pale halo
rests inside the folds, where the red thread ends.
[`src/css/hero-artwork.css`](src/css/hero-artwork.css) owns these layers and controls.
The transparent [fire lookout asset](src/assets/hero-fire-lookout.webp) was
generated with the built-in image-generation tool using this
[saved prompt](src/assets/hero-fire-lookout.prompt.txt), then downscaled to a 448-pixel
WebP with its alpha preserved. Its graphite shading blends into the summit
without replacing or editing the original landscape.

The sequence's arrow-only play button fades in on hover or keyboard focus and remains visible
on touch screens and during playback. In dark mode, the silver control sits on the
red thread at the left of the cavern. [`hero-score.ts`](src/components/hero-score.ts)
synthesizes a quiet original four-chord score in light mode and a soft, low double
heartbeat at 68 beats per minute in dark mode with the browser's Web Audio API;
it downloads no audio and creates no audio context until a click, tap or keyboard
activation. Stop fades out and releases the context; another play starts the score
again. A theme change, navigation, a hidden tab or an audio interruption stops playback, without
automatic resumption. Unsupported browsers and no-JavaScript pages omit the play
control. While music plays, the window's small amber glow gently breathes,
and staggered highlights travel through the channels. These animations share the
score's chord duration and are separate from the proximity lighting. The dark
ember blooms twice at the heartbeat's cadence, then settles between pairs.
Each theme's animation pauses offscreen and only runs in its own scene.
Stopping playback fades its lighting away, leaving any
current proximity lighting. Reduced motion uses steady illumination during
explicitly requested music, with no pulses or traveling highlights.

The homepage follows a delivery through three connected chapters: keep what
happened, keep answers current, then turn changes into work. STREAM retains the
events, DOCUMENT preserves context, KV supplies application rules, TABLE and
DATAFLOW maintain useful answers, and QUEUE carries follow-up work. Its recorded
outcome returns to the event history. Each short sequence leads into a longer
story; a shared journey links all three. The data-model story connects their
roles. The hero also retains a direct entry to the runnable first-dataset story.

[`src/stories.ts`](src/stories.ts) owns the runnable task examples and combined
search entries. Those SQL excerpts are checked against the quickstart.
[`src/delivery-story.ts`](src/delivery-story.ts) owns the forward-looking delivery
scenario, with target examples highlighted as SQL and visibly labeled proposed.
[`src/theme/prism-include-languages.ts`](src/theme/prism-include-languages.ts)
extends the standard SQL highlighter with Transit declaration and workload
keywords from [the SQL grammar](../../contracts/sql/TransitExtensions.g4).
It preserves the standard rules for comments, strings and quoted identifiers.
The source basis is [Streams and Queues](../roadmap/06-streams-queues-and-durable-runtime.md),
[Documents](../roadmap/07-document-storage-and-station-decoupling.md),
[dataflows](../roadmap/14-sql-and-dataflows.md) and
[branch review](../roadmap/22-branches-merges-and-restore.md).
The [grammar direction](../roadmap/45-sql-grammar-and-dialect-ergonomics.md)
preserves workload-specific verbs and shared lifecycle controls. The stories
illustrate the existing declaration shapes and proposed `STREAM_SLICE` form;
they do not invent settled Document mutations, KV query adapters or automatic
dataflow-to-queue syntax. Adding these examples implements no grammar or runtime
behavior. Public story links lead to current interface owners, not delivery plans.

[`StoryPage`](src/components/StoryPage.tsx) renders the six stories under
`src/pages/stories/`, with chapter anchors, scenario context, expected outcomes
and links to the owning guides and references. `StoryJourney` connects the
delivery chapters from every story, including the runnable entry. These static
pages execute no queries.
[`src/css/stories.css`](src/css/stories.css) supplies the reading layout: a chapter
rail and paired explanation/evidence on wide screens, a single column on narrow
screens, and ordinary document scrolling throughout. Reduced motion and short
screens keep chapter navigation in flow. All story content and links work without
JavaScript and are included in local search and the sitemap.

In light mode, [`RefractionStory`](src/components/RefractionStory.tsx) imports the selected
[lateral resonance portrait](../design/handbook-theme/images/d3-lateral-basin.jpg)
directly from its design owner. Falling graphite waves widen sideways into
overlapping resonance rings, connected by a vermilion thread. Translucent folds
and shading carry the depth; the horizontal transformation is part of the artwork.
On desktop with no reduced-motion preference, a sticky viewport travels vertically
through the portrait in response to native scrolling. The travel distance comes
from the rendered image and viewport heights, so the first and last positions
stay within the artwork. The definition and query chapters share this portrait.
Its framing uses those chapters plus the schema-evolution copy height,
independently of the longer fabric illustration, preserving the selected R1 view.

[`ContextFabric`](src/components/ContextFabric.tsx) continues below the resonance
zones with a [single tall drawing](../design/handbook-theme/images/d5-fabric-pockets.jpg).
The fabric straightens, forms small pockets, and ends in an angled opening with
an indistinct form behind its rim. Native scrolling reveals the complete 1:3
image in sequence. On tall desktop screens, CSS sticky positioning briefly
holds the final pocket in view before it leaves with the page. The track reserves
45vh of additional scroll distance; the image's lower edge rests two rem above
the viewport bottom. Container-relative units derive its height from the selected
1:3 aspect ratio. The accompanying copy stays alongside the drawing. Reversing
scroll restores the earlier view immediately; no animation loop, scroll lock,
crop or image transform is involved. A soft mask blends the image's ends into
the page. The imagery is an abstract metaphor, not a display of data or a runtime
guarantee.

Light-mode Activity uses a passive scroll listener and one pending animation frame while
the story is visible. Media changes and unmount cleanup cancel pending work and
remove its motion property. Narrow layouts, reduced-motion preference and
no-JavaScript rendering show the complete illustrations in normal flow. Short
screens also omit the Context hold; browsers without container-relative units
keep its image in flow. Context's text precedes its fabric on narrow screens.
All narrative and handbook links are server-rendered; motion never gates
navigation or access to content.

In dark mode, [`Radiograph`](src/components/Radiograph.tsx) replaces the two light
illustrations with a single depth passage beside the same definition, query and
schema-evolution story. [`src/css/radiograph.css`](src/css/radiograph.css) owns its layout,
translucency and perspective. Three distinct D6 image layers sit at z = 80, −240
and −650px under a fixed 900px perspective. Scrolling down advances the shared
camera transform from 0 to 650px; scrolling up retraces it immediately. Near
surfaces enlarge faster than distant ones. Text remains at its reading scale.
No wheel interception, camera tilt, timed easing or browser-zoom override is used.

The camera runs only in dark mode at widths of at least 997px and heights of at
least 700px, with no reduced-motion preference, and after all three images decode.
Its three chapters each reserve 110vh; the art stays below the navbar. A visible
pause button freezes the camera, resuming adopts the current scroll position,
and a skip link goes directly to the handbook directory. This is perspective
composition of planar artwork, not a reconstructed mesh or data visualization.

Narrow/short layouts, reduced motion, image failure and the pre-hydration dark
page show one static radiograph with ordinary text flow. Additional depth images
are requested only when dark desktop motion is eligible. With all JavaScript
disabled, the native theme bootstrap is also disabled: Docusaurus uses its default
light layout, with complete static illustrations and working links. Theme and
preference changes release the previous motion state; unmount cancels pending
frames, observers and listeners. Painting is coalesced into one pending frame
and stops when the track or tab is hidden. Resizing and returning to a visible tab
recompute the camera from current document geometry.

The introduction's [three-plane map](static/img/architecture/three-plane-architecture.svg),
Architecture's [responsibility map](static/img/architecture/system-responsibilities.svg),
and Internals' [storage and activation map](static/img/architecture/storage-and-activation.svg)
are editable SVGs in the same paper, graphite and vermilion palette. Their text,
arrows and line styles carry meaning independently of color. The Internals map
labels the target composition explicitly and links to its owning storage account;
it is not an inventory of installed capabilities.
Relative links to static assets resolve to full-size files under the configured
publication base path, while the same Markdown links remain usable in GitHub.

For structural changes beyond CSS, wrap the specific Docusaurus theme component
in `src/theme/` before considering a larger theme replacement. Keep the shared
Markdown sources in CommonMark mode; custom React pages can host richer graphics
without changing the handbook's content format.

## Validation and hosting

`just transit-docs::check` runs Vite+ lint/format, strict TypeScript, reference/link
transform tests and a production build with broken links/anchors treated as
errors. `just check all` includes it. The installation-ui CI lane owns it on ordinary runs;
documentation-only PRs run it through the dedicated documentation job. This
includes site code and assets under `docs/handbook`; shared dependency, contract
and runtime changes still select the full CI path. Markdown links across the
repository are checked separately by `python3 -B tests/runner/docs.py`.

```sh
just transit-docs::browser-install
just transit-docs::browser
TRANSIT_DOCS_BASE_URL=/handbook/ just transit-docs::browser
```

The browser proof builds and serves real output, checking desktop/mobile navigation,
search, generated references, exact spec downloads, diagrams and accessibility.
It checks keyboard focus and horizontal table scrolling with and without JavaScript.
It checks light-mode scroll motion, dark-mode perspective and exact reversal,
pause/resume, native theme changes, static fallbacks and no-JavaScript navigation,
and the introduction’s vector architecture figure.
Hero checks exercise cursor/scroll lighting, reduced motion, keyboard/touch play,
thread-aligned dark controls, the cavern ember, native audio generation (including
the heartbeat's paired output pulses), cleanup on theme changes, and missing or rejected audio support.
It follows the homepage into the data model and dataset tutorial, and finds the
shared data/computation/policy model through search.
It also follows statement stories into their reference owners, checks expected
observations and search discovery, and exercises direct story routes on mobile
with reduced motion and JavaScript disabled.
It follows the top-level interface sections into executable SELECT, grammar-only
DDL and application declarations, and finds a statement through search.
It opens Internals from desktop/mobile navigation, finds its scientific standard
through labeled search results, follows the template and technical accounts,
renders their diagrams, and verifies Roadmap/Design links target source indexes.
It also follows the workload gallery into performance evidence and shared
session semantics, checking highlighted language blocks and search discovery.
Publication checks cover direct new-reference routes, canonical URLs, sitemap,
robots, search entries, the 404 artifact and exact schema downloads.
It uses a private loopback port (4179 by default, `TRANSIT_DOCS_TEST_PORT` to change).
No Transit deployment is started or modified.

Release archives also contain directory indexes for clean page routes on a
standard static HTTP server. The release workflow extracts the actual archive to
`.cache/release-handbook/` and runs the same browser checks with
`TRANSIT_DOCS_TEST_ARCHIVE=1`, `TRANSIT_DOCS_BASE_URL=/` and the release commit in
`TRANSIT_DOCS_REVISION`. This serves the extracted `site/` with Python's HTTP
server, as documented in the archive, without Node at runtime.

`just test::sql-grammar` also parses the public SQL examples and checks that they
cover every statement rule and the historical-read fragment. This verifies syntax,
not execution of administrative forms. `just test::application-grammar` validates
the complete published application program through the independent grammar and
real offline compiler, including its canonical model round-trip.

## Static publication contract

The canonical origin defaults to `https://spoke-sh.github.io`, with base path `/transit/`
and no trailing slash on page routes. Local development still listens at
`http://localhost:3000/transit/`; canonical URLs do not select the listening interface.
Override `TRANSIT_DOCS_URL` and optionally `TRANSIT_DOCS_BASE_URL` for a different
publication target. A base path must begin and end with `/`.

From the repository root:

```sh
nix develop .#docs --command just transit-docs::install
nix develop .#docs --command just transit-docs::check
```

The publication artifact is **`docs/handbook/dist/`**, not the repository root.
It contains static HTML, fingerprinted assets, `404.html`, `sitemap.xml`,
`robots.txt`, the local `search-index.json` and exact `specs/` downloads. It needs
no running Node or Transit service. Source Markdown, roadmap, design and history
are not copied into this artifact; selected source links lead back to GitHub.

The `trailingSlash: false` setting emits `.html` files for clean page routes,
as supported by [Docusaurus on GitHub Pages](https://docusaurus.io/docs/deployment#deploying-to-github-pages).
Assets, internal links, search results, canonical URLs and schema downloads carry
the `/transit/` prefix. GitHub controls CDN caching and serves `404.html` for
missing pages. This build has no catch-all SPA success response.

## GitHub Pages publication

[Publish handbook](../../.github/workflows/handbook.yml) builds pull requests and
every push to `main`, including changes to component guides and contract owners
outside this directory. It installs the locked dependencies in the Nix docs shell,
checks repository links, runs `transit-docs::check`, then uploads only `dist/` as
the `github-pages` artifact. Artifacts are retained for 14 days. Local build and
preview commands do not publish anything.

Only `main` can deploy, using the `github-pages` environment. The deployment job
has `pages: write` and `id-token: write`; build jobs have read-only repository
access. No personal token, deployment secret, custom domain or DNS record is
needed. The workflow uses GitHub's
[artifact deployment actions](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages),
without a publishing branch or a Jekyll build. Deployments are serialized; a
superseded revision or an old workflow rerun is skipped after checking current
`main`. A failed build leaves the last successful deployment in place.

The repository's **Settings → Pages → Build and deployment → Source** must be
**GitHub Actions**. Keep the `github-pages` environment restricted to the `main`
branch. Accepted `main` revisions publish
[the handbook](https://spoke-sh.github.io/transit/). The deployment records the
commit and site URL; the final step checks the public homepage, an interface
reference, search index and SQL session schema over HTTPS.

To republish current `main`, use **Actions → Publish handbook → Run workflow**
with branch `main`, or `gh workflow run handbook.yml --ref main`. To roll back a
content or site regression, revert the offending change through a PR and merge
it into `main`; that new revision goes through the same checks and deployment.
Rerunning a superseded commit does not roll the site back.

The [publication evidence](../history/qualification/interfaces.md#published-handbook-observations-2026-10-21)
records successful deployments and direct public-content checks. Live browser
coverage, controlled revert/republication and superseded-run recovery checks
remain unqualified. Local Docusaurus preview does not verify GitHub's CDN routing
or cache behavior.
The site describes the checked-out source capabilities.

## Release snapshots

`TRANSIT_DOCS_REVISION` pins repository source links to a full Git commit; it
defaults to `main`. Release builds set `TRANSIT_DOCS_BASE_URL=/`, check the site,
and archive `dist/` with matching source and contract metadata through
`tasks/package_handbook.py`. The archive includes the generated specifications
and local search index. Ordinary hosted builds retain their configured base path.
