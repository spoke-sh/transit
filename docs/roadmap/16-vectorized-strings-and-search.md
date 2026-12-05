# 16. First-class strings, perfect hashing and vectorized search execution

[Roadmap](README.md) · [Performance #76](https://github.com/spoke-sh/transit/issues/76) · [Standards & Multi-Model #31](https://github.com/spoke-sh/transit/issues/31) · **Status:** In Progress

[Design](#design) · [Delivery](#delivery-checklist) · [Acceptance](#acceptance-checklist) · [Evidence](#delivered-scope-and-evidence)

## Outcome and scope

Deliver first-class strings, safe lookup and snapshot-bound lexical, vector and hybrid search.

**Next delivery:** Finish owned predicate preparation and retained operator keys; settle shared index contracts before durable searchable generations.

**Planning review target:** 2026-12-11. Set or revise the completion forecast
after reviewing the next delivery unit, its blockers and the remaining acceptance
work. No implementation completion date is asserted by this documentation review.

## Design

### Prerequisites and scope

The proposed [issue #194 implementation plan](15-data-structures-and-performance.md#allocation-and-resource-implementation-units)
defines the shared allocation contract and sequences this milestone's string,
lookup and search gates in phase H. This milestone retains ownership of those
capabilities and their prerequisites; the plan does not establish support.

Consume the qualified [local engine](02-storage-and-query-performance.md),
[installed cutover](03-live-storage-and-sql-cutover.md),
[results](04-statement-results-and-consumption.md),
[transactions](05-transactions-and-atomic-composition.md),
[collations and historical catalogs](10-standards-and-catalogs.md),
[indexing](11-indexing-and-access-paths.md),
[analytical SQL](14-sql-and-dataflows.md) and
[data structures and resource metering](15-data-structures-and-performance.md).
Start from [queries](../handbook/reference/queries.md),
[tables](../handbook/reference/tables.md),
[storage mechanisms](../handbook/internals/storage-runtime.md),
[query mechanisms](../handbook/internals/query-engine.md) and the
[benchmark tooling](../../tests/performance/query/README.md).

Keep logical types and span projections ($\tau$: `UTF8`, `BINARY`, biological
sequences `BIO_SEQ`, molecular graphs `MOLECULE`), collations and deterministic
analyzers/segmenters ($\kappa$: `utf8_binary`, `ascii_ci`, `ebcdic_cp037`,
`icu:<locale>`, versioned token/span boundaries, reference genome assembly
$\kappa_{\text{genome}}$ and canonical chemical tautomer/stereochemistry rules
$\kappa_{\text{chem}}$) and physical codecs and index
profiles ($\epsilon$: `.dictionary`, `.fsst`, `.rle`, `EBCDIC`, `.seq_2bit`,
`.cram_ref_delta`, `.fm_bwt`, `.geno_pbwt`, `.mol_graph`, `.audio_fingerprint`,
posting blocks, trigram/substring bitmaps, suffix/automaton structures) orthogonal. Declarative
match, substring/pattern, proximity (`NEAR` / `WITHIN`), sequence-alignment and ranking contracts
must remain independent of any single physical index or bag-of-words heuristic
so `Fuze` can swap physical access paths behind an exact scalar reference oracle.
Every string representation, sort prefix, hash probe and search index evaluation
must preserve five-state cell semantics (`missing`, `null`, `type_error`,
`conflict`, `value`), snapshot pins, `.tdel` deletion visibility and
current-authority disclosure checks.

### Required capability coverage

1. **Deliver 16-byte collation-prefixed inline strings ("Umbra / German Strings") in `Fuze` vectors and working state.**
   Adapt the 16-byte string representation introduced by [Umbra](https://umbra-db.com/)
   and [CedarDB](https://cedardb.com/) (Neumann & Freitag, CIDR 2020) for
   variable-length `UTF8` and `BINARY` column lanes in `Batch` vectors,
   join/group hash tables and sort buffers
   (`[len: u32][collation_sort_prefix: 4B][inline_or_offset: 8B]`):
   - Strings up to 12 bytes store their complete payload inline inside the 16-byte
     slot with zero out-of-line arena dereferences.
   - Strings longer than 12 bytes store the first 4 bytes of the column's
     **collation-normalized sort key** alongside an owned/borrowed payload
     reference. Retain original bytes independently of comparison weights.
     Use each admitted collation's exact prefix encoder, including PAD SPACE;
     an ICU prefix requires a future admitted versioned collation contract.
     The production Batch layout uses an immutable payload pointer; retained
     offset/handle layouts require explicit relocation and lifetime rules.
   - Equality (`=`, `!=`), range (`<`, `<=`, `>`, `>=`), `ORDER BY` radix/merge
     sorts and hash-join probes use sound prefix decisions before touching
     out-of-line payloads, then compare complete keys on ties. Raw byte length
     is neither lexical order nor a general collation-equivalence test. Short
     values retain all 12 raw bytes inline and normalize during comparison.
2. **Execute string predicates directly in the compressed domain over `.dictionary` and `.fsst` pages.**
   Push string equality (`col = 'lit'`), `IN (...)` sets, range comparisons and
   prefix/substring (`STARTS_WITH`, `LIKE 'prefix%'`, `CONTAINS`) filters down
   into `.tseg` column readers before materializing `Batch` string views:
   - On **`.dictionary` pages**, resolve string literals against the sorted or
     perfect-hashed page dictionary once per row group, converting string equality
     into integer code equality and `IN (...)` into a compact bitset test over
     bitpacked dictionary codes.
   - On **`.fsst` (Fast Static Symbol Table) pages**, evaluate prefix and fixed-
     pattern comparisons against the bounded 1–8 byte symbol table or decode
     only candidate lanes selected by prior predicate bitmasks (late
     materialization) inside a stack/batch-scoped scratch buffer.
3. **Deliver pure-Zig `comptime` and segment-sealed perfect hash tables with branchless 16-byte SIMD comparisons.**
   Implement a shared zero-dependency perfect-hash package in Zig using greedy
   association-table construction (`slot = (len + asso[key[i]] + asso[key[j]]) & mask`
   with power-of-two table sizes) paired with branchless 16-byte `@Vector(16, u8)`
   SIMD shuffle-mask string comparisons:
   - **Compile-time (`comptime`) lookup tables:** Replace linear `std.mem.eql`
     chains and runtime hash maps in SQL/application lexers, DDL option parsers,
     PostgreSQL/MySQL/HTTP wire-protocol header/setting routers and diagnostic
     registries with collision-free `comptime` perfect hash maps.
   - **Plan-bound and segment-sealed perfect hash directories:** Build compact
     frozen perfect hash directories at SQL `Plan.bind()` time for constant
     `WHERE col IN ('a', 'b', ...)` literal lists, at `TableSchema` initialization
     for column-name resolution, and at `.tseg` flush time for immutable
     `.dictionary` pages and row-group equality directories.
   - **Safe wide SIMD loads:** Guarantee 16–64 bytes of trailing zero-padding on
     `.tseg` page buffers, `Batch` string arenas and `comptime` key literals so
     16-byte `@Vector(16, u8)` loads execute unconditionally on internal buffers;
     use bounds-safe loads, scalar tails or a copy into padded scratch for
     external unpadded slices. Staying inside a mapped 4 KiB page does not prove
     that a load is inside the caller's allocation.
4. **Separate declarative text search and proximity contracts from swappable `.tseg` index profiles, and qualify vectorized 256-doc Block-Max BM25 first.**
   Define declarative text index and match specifications (`CREATE FULLTEXT INDEX`
   and swappable `USING <profile>` bindings) with versioned analyzer/segmenter
   pipelines (Unicode word/span boundaries, ASCII/case folding, configurable stop
   words, and n-gram, substring or code/structural segmenters) stored as
   immutable `.tseg`-aligned index segments and verified against a finite scalar
   reference oracle:
   - **Swappable index and scoring boundary:** Keep the logical match, phrase/span
     proximity (`NEAR` / `WITHIN`) and ranking contracts decoupled from the
     physical index layout so `Fuze` is never locked into bag-of-words tokenization.
     An index profile is selected only when its bound segmenter/collation digest,
     predicate coverage and exactness/recall contract match the query; otherwise
     `Fuze` falls back to another qualified index profile or the bounded scalar
     reference scan.
   - **Initial qualified lexical profile — 256-document bitpacked posting blocks with Block-Max impact weights:**
     Partition inverted posting lists into fixed 256-document blocks aligned with
     `.tseg` row groups. Encode doc ID deltas, term frequencies (`tf`) and
     optional positional/span streams with SIMD bitpacking (`StreamVByte` /
     `BitWeaver`) and store per-block upper-bound impact metadata (`max_tf`,
     `min_doc_len`, quantized max block score).
   - **Vectorized `MAXSCORE` and Block-Max WAND execution in `Fuze`:** Evaluate
     multi-term disjunctive (`OR`) and conjunctive (`AND`) top-$k$ queries as
     native vectorized `Fuze` operators that maintain a dynamic top-$k$ threshold
     heap and skip entire 256-document blocks whose block-max score upper bound
     cannot enter the top-$k$.
   - **SIMD bitmask intersection and late materialization:** Intersect candidate
     posting or substring/trigram blocks directly in SIMD registers with `.tdel`
     deletion bitmaps, MVCC snapshot visibility masks and relational predicate
     selection vectors (`WHERE tenant_id = ? AND MATCH(body, ?)`), deferring
     document/row payload decoding until final top-$k$ row IDs are selected.
   - **Biological sequence (`BIO_SEQ`), biobank genotype (`.geno_pbwt`), chemical substructure (`MOLECULE`) and spectral constellation (`.audio_fingerprint`) codecs and index profiles:**
     Extend the swappable `.tseg` codec and inverted/succinct index architecture to
     non-word-tokenized scientific and signal domains:
     - *`BIO_SEQ(alphabet)` (`DNA`, `RNA`, `IUPAC_NUCLEOTIDE`, `AMINO_ACID`) with `.seq_2bit` & `.cram_ref_delta`:*
       pack 4 nucleotides per byte (32 bases per `u64` SIMD lane) in `.seq_2bit`
       with a sparse Roaring bitmap for ambiguous IUPAC codes and RLE/quantized
       Phred quality scores; for aligned reads (`BAM`/`CRAM`), encode
       `.cram_ref_delta` tuples `(ref_contig_id, start_pos, cigar_ops, mismatch_edits)`
       against a catalog-pinned reference genome $\kappa_{\text{genome}}$
       (`GRCh38.p14`, `T2T-CHM13v2.0`) for $10\times\text{–}50\times$ compression
       and direct delta-stream pileup scans.
     - *Succinct FM-Index / Run-Length BWT (`.fm_bwt` / `r-index`) & $(w, k)$-Minimizer Roaring Index (`USING FM_INDEX` / `USING MINIMIZER`):*
       combine [Milestone 7's](07-document-storage-and-station-decoupling.md)
       succinct wavelet-tree `rank`/`select` bitvectors with Roaring $(w, k)$-minimizer
       posting lists to execute $O(|q|)$ exact seed matching, $k$-mer containment /
       Jaccard similarity (`SEQ_KmerJaccard`), and SIMD Myers bit-parallel /
       Wavefront Alignment (`WFA`, `SEQ_Align(read, ref, scoring)`).
     - *Positional Burrows–Wheeler Transform (`.geno_pbwt`) for Biobank Cohort Matrices (`VCF`/`BCF`):*
       compress population genotype columns (`0/0` hom-ref, `0/1` het, `1/1`
       hom-alt, and `./.` mapped natively to 5-state `IS MISSING`) via Durbin's
       `PBWT` and rare-variant Roaring bitmaps so minor-allele frequency (`MAF`),
       Hardy–Weinberg equilibrium and GWAS case-control association scans execute
       as vectorized bitwise `@popCount` intersections.
     - *Cheminformatics (`MOLECULE` / `.mol_graph`) & Spectral Constellation Hashing (`.audio_fingerprint`):*
       canonicalize molecular graphs (`SMILES` / `InChI` / `SDF`) under
       $\kappa_{\text{chem}}$, pre-filtering substructure queries
       (`MOL_ContainsSubstructure(mol, smarts)`) and Tanimoto similarity
       (`MOL_Tanimoto`) with 2048-bit Morgan/ECFP fingerprint SIMD bitwise screens
       (`(fp_mol & fp_query) == fp_query`), and index 2D time-frequency spectrogram
       peak pairs `(f1, f2, delta_t)` as 32-bit `.audio_fingerprint` hashes in
       Roaring posting lists for sub-millisecond acoustic/seismic matching
       ([Milestone 21](21-game-asset-pipelines-and-simulation-streaming.md)).
5. **Compose pluggable multi-signal and hybrid search under one snapshot, and hand off multi-model, reactive-context and corpus-synthesis extensions.**
   Combine vectorized lexical/structural search operators (starting with
   Block-Max BM25) and segmented HNSW / IVF-PQ approximate nearest-neighbor
   (ANN) vector indexes (`VECTOR(d)`) under a single pinned Table snapshot cut.
   Support reciprocal rank fusion (`RRF`) and calibrated linear score combination
   in `Fuze` without multiple round-trips or external search engines, preserving
   per-morsel CPU/memory/IOPS metering from
   [Milestone 15](15-data-structures-and-performance.md).
   Hand off the multi-format Document Type Library (`JSON`, `XML`, `HTTP`, `FTP`,
   `EDI`) and unified gateway/connector exchange lifecycle to
   [Milestone 18](18-document-profiles-and-gateway-exchange-lifecycle.md),
   multi-model Document/Graph structural search and foreign-format
   projections to [Milestone 20](20-multi-model-and-foreign-relations.md),
   governed reactive context assembly to
   [Milestone 34](34-reactive-context-and-agent-activation.md), and speculative
   research into declarative span/proximity maps (`NEAR`), context-conditioned
   sequence continuation and branch-verified agency to
   [Milestone 48](48-declarative-language-context-and-synthesis.md).

### Candidate structures and selection evidence

| Work and candidate | Evidence required before selection |
| --- | --- |
| 16-byte collation-prefixed strings ("German Strings") | Short ($\le 12\text{B}$), medium and long UTF-8/EBCDIC/binary distributions, shared-prefix adversarial inputs, collation sort-key fidelity across `utf8_binary`, `ascii_ci`, `ebcdic_cp037` and `icu:<locale>`, five-state tag preservation and arena memory footprint |
| Compressed-domain `.dictionary` and `.fsst` string kernels | Predicate selectivity sweep ($0.01\%$ to $90\%$), dictionary cardinality, FSST symbol compression ratio, late-materialization decode savings and equivalence against decoded scalar oracle |
| `comptime` and segment-sealed perfect hashing (`ConstexprCore/perfect_hash` style) | Construction bound at `comptime` and `.tseg` flush time, fallback behavior when key sets exceed greedy association budgets, cycles/ns per lookup on 6–1,000 keys, 4 KiB page-boundary safety and zero false positives on non-member probes |
| Swappable `.tseg` search profiles: vectorized 256-doc Block-Max BM25 (`turbopuffer` style), positional/proximity streams, n-gram/trigram bitmaps and hybrid `RRF`/linear fusion | 256-doc posting block compression ratio, block-skip rate on top-$k$ ($k \in \{10, 100, 1000\}$), filtered lexical/proximity + relational predicate selectivity, `.tdel` tombstone filtering, cold/warm NVMe cache behavior and exact top-$k$ score/order agreement with the unpruned scalar reference oracle |
| Biological sequence (`BIO_SEQ`: `.seq_2bit`, `.cram_ref_delta`, `.fm_bwt`, `.geno_pbwt`), chemical (`MOLECULE`: `.mol_graph` + Morgan bitvectors) & acoustic (`.audio_fingerprint`) profiles | `.seq_2bit` / `.cram_ref_delta` / `.geno_pbwt` compression ratio vs. `BAM`/`CRAM`/`BCF`, `FM_INDEX` / $(w,k)$-minimizer seed recall and SIMD Wavefront Alignment (`WFA`) equivalence against dynamic-programming reference oracle, 5-state `IS MISSING` preservation on `./.` genotypes, Morgan fingerprint zero-false-negative substructure pruning (`(fp_mol & fp_query) == fp_query`), and `.audio_fingerprint` time-offset recall under additive noise |

[Umbra's string layout](https://db.in.tum.de/~freitag/papers/p29-neumann-cidr20.pdf),
[FSST](https://www.vldb.org/pvldb/vol13/p2649-boncz.pdf),
[ConstexprCore/perfect_hash](https://github.com/ConstexprCore/perfect_hash) and
[turbopuffer's fully-vectorized search engine](https://turbopuffer.com/blog/fully-vectorized-search-engine)
are named architectural inputs. Keep upstream algorithms and license attribution
separate from evidence for Transit's Zig implementations.

### Contract and correctness decisions before exposure

1. **Preserve values independently of comparison keys.** A compact comparison
   header can normalize case, EBCDIC weights or trailing spaces; result values,
   string functions and Arrow/SDK exports must retain original logical bytes.
   Specify the raw-value owner alongside the comparison representation. Equality,
   ordering, hashing, grouping and joins must use the same admitted collation.
   Prefix inequality may decide order only under its proved profile; a prefix
   tie needs the full key. Raw byte length is not lexical order or a general
   collation-equivalence test. Cover embedded NUL/control bytes and PAD SPACE
   ordering; do not assume zero-fill is a valid pad weight.
2. **Make padding and lifetimes real.** Reserve, initialize and charge internal
   padding and 64-byte-aligned vector storage. A 16-byte header need not itself
   have 16-byte alignment unless the chosen load interface requires it. External
   slices require bounds-safe loads even inside a mapped page. Define which
   output can borrow a page/workspace and which must detach; prevent generation
   wrap or wrong-arena reuse from making old handles valid. A durable pin and a
   resident buffer lease serve different purposes.
3. **Bind search meaning before selecting a method.** Define typed segmentation,
   normalization, stop-word/version commitments, byte/token/span coordinates,
   repeated query terms, AND/OR/phrase/ordered and unordered proximity, pattern
   escaping and score parameters. Pin Unicode rules explicitly; a profile name
   is not evidence of a full Unicode segmentation algorithm. Define admissible
   non-finite/negative parameters and score accumulation order. Extend the actual
   [query contract](../../contracts/UNIFIED_QUERY_V1.md),
   [type contract](../../contracts/FUZE_TYPES_V1.md),
   [index contract](../../contracts/INDEX_LIFECYCLE_V1.md) and
   [SQL grammar](../../contracts/sql/README.md); the earlier proposed
   `FUZE_PLAN_V1.md` is not a file in this baseline. Proposed `CREATE FULLTEXT
   INDEX`, `MATCH`, `NEAR` and `WITHIN` spellings require grammar and execution
   decisions; examples in the earlier plan do not make them runnable.
4. **Make coverage and ranking snapshot-specific.** Bind source object/definition,
   stable column and row/version identities, branch, analyzer, method generation,
   complete data/deletion cut, statistics and index-root commitment. A `.ready`
   flag cannot replace exact coverage, including accepted unflushed WAL rows and
   transaction-local writes. Select a complete qualified scan when coverage is
   absent; index-plus-delta requires a proved gap-free composition. Define BM25
   document count, term frequency and average length over a pinned logical corpus
   so segment splits/compaction do not change scores. Bounds computed for different
   statistics cannot be reused without a proof of conservativeness.
5. **Preserve failure order and disclosure.** Apply current authorization and any
   qualified security-barrier visibility before observable scores, snippets,
   counts or errors. Preserve the existing eager row/instruction failure frontier;
   ordinary relational filters do not automatically suppress errors in another
   evaluated atom. Rank pruning must not hide an earlier visible failure. Re-read
   authority through the owner after buffering and before every disclosure,
   including metadata, empty results and completion. Define permitted ranking
   statistics under RLS with M28; do not leak hidden corpus facts through scores.
6. **Distinguish exact and approximate outcomes.** Exact lexical top-k requires
   sound upper bounds and stable row-identity tie-breaking across segments. Q16
   saturation must never round an upper bound below a possible score: use a
   proved admissible range or a conservative overflow representation. Hybrid
   fusion specifies candidate limits, missing-leg scores, normalization and
   recall. Finite per-leg overfetch alone cannot establish exact global fused
   top-k. ANN results must retain their explicit approximation profile.
7. **Keep one authority and current-v1 definition.** General build operations
   use catalog admission, original operation identity, fences, dependency edges,
   progress, conditional publication and retained roots. Incompatible stored,
   wire or ABI changes replace the shared definition and migrate affected
   consumers/fixtures together under the [cutover policy](../handbook/reference/versioning.md).
   Internal optimizations that preserve those definitions need no invented wire
   format change. No legacy decoder, missing-definition default or automatic
   data reset is permitted.

### Contract handoff before durable search

The first search contract review must produce these artifacts before dependent
SQL, storage or Board changes. Names below describe proposed responsibilities,
not new request names or runnable syntax.

| Contract owner | Required decision/artifact | Dependent implementation |
| --- | --- | --- |
| M10/M12/M15: `FUZE_TYPES_V1`, `UNIFIED_QUERY_V1`, grammar/capability ledger | Exact text input, analyzer identity, term/span coordinates, AND/OR/proximity and score semantics; first single-Table profile, top-k tie order, five-state outcomes and budgets. Admit an exact scan independently of an index. | R0/R6 compiler and scan oracle; R1 independently admits constant IN/NOT IN with canonical saved/bound semantics. |
| M11/M15: `INDEX_LIFECYCLE_V1`, Catalog operations | Extend the offline ordered-key descriptors for search methods, immutable definitions, source/branch binding, original build identity, fenced progress, conditional coverage publication and retirement. Define inspect rights separately from builder rights. | R4 typed lifecycle, SQL lowering and shared read-only inspection. |
| M11/storage: retained roots and original decisions | Define who owns every staged posting/norm/directory object before publication; register roots before collection can observe them, transfer protection on commit and close abandoned work only after original uncertainty resolves. | R5 writer, recovery, rebuild/compaction and collection. |
| M15/M28: disclosure and scoring corpus | Bind statistics to the exact admitted corpus. Initially use current whole-source authorization; RLS-aware scores, counts and errors require M28's security-barrier/statistics contract before exposure. | R6/R7 rank pruning, result batches and metadata; filters alone cannot establish an RLS boundary. |
| M14/M15: resource accounting | Enumerate bytes, decode/comparison/position work, top-k state, build batches and host I/O/cancellation boundaries; declare refusal/spill behavior and frozen benchmark budgets. | R2–R7 kernels and installed workload qualification; memory-only `Budget` is not CPU/IOPS enforcement. |

PR #328's transaction-owned `TXR1` records are a concrete precedent, not an
automatic index storage format. Reuse the owning neutral registration and
retained-graph rules where their transaction lifetime fits. An online build may
span many bounded operations; M11 must define its durable owner and root-transfer
protocol rather than hold one unbounded transaction or repurpose a managed-result
manifest. Declaration/work-record cleanup is still unfinished upstream. Keep
unregistered families protected and prove stage-before-attach, lost-reply,
abort/commit and create-during-collection races for the chosen index owner.

The source basis includes the owned-staging current-v1 cutover. Regenerate new
fixtures from that definition, not the earlier string increment's identifier.
An incompatible index or saved-query extension replaces the shared definition
under the normal hard-cutover policy; this planning change replaces none.

### Additional profile gates within M15

The first Table lexical release is a delivery checkpoint, not a reduction of the
milestone. Document, structural, biological, chemical and audio scope remains
open. Extend R0/R4 contracts, R5 persistence, R6 operators and R8/R9 callers/proofs
for each profile; do not append unrelated algorithms to the lexical fast path.
The following order starts only when its logical type and source owner is usable.

| Profile and incoming owner | Implementation sequence | Required exit evidence |
| --- | --- | --- |
| Document text/code spans; M7 direct lifecycle and M17 profiles | Bind Document interpretation/revision/path and exact part byte ranges; persist positional/structural projections through the shared index lifecycle; add bounded pattern/proximity execution. Reuse M17's JSON/XML events only within their documented coverage. | Real retained Document reads survive edits/restart; missing/null/type-error/conflict provenance and raw spans remain exact. Unsupported parsers or incomplete part coverage cannot establish search completeness. |
| `BIO_SEQ`, `.seq_2bit`, `.cram_ref_delta`; M10/type admission and M19 source adapters | Define alphabet, ambiguity, strand, reference-genome digest, coordinate and quality semantics first; implement bounded codecs, FM/r-index and minimizer candidates; then exact seed matching and metered alignment. | Lossless/declared-lossy codec contracts, reference mismatch rejection, ambiguity and strand cases, minimizer recall and alignment agreement with an independent dynamic-programming oracle. Report occurrence/output work as well as pattern length. |
| `.geno_pbwt` cohort profiles; M19 inputs and shared logical types | Bind sample/variant ordering, reference alleles, ploidy/phasing and missing-genotype interpretation; implement paged PBWT/rare-variant bitmap scans and exact aggregate kernels. | Independent decode/count/statistical fixtures, missing versus NULL preservation, bounded cohort growth and restart with the same interpretation. Validate aggregate definitions independently of codec round trips. |
| `MOLECULE`, `.mol_graph`; M10/type admission and M19 adapters | Define canonicalization, aromaticity, isotope, stereochemistry and tautomer rules; implement canonical graph storage, candidate fingerprints and exact substructure verification. | Independent canonicalization/subgraph fixtures, explicit work limits and a proved no-false-negative screen for the selected fingerprint/profile. Do not assume Morgan fingerprint inclusion alone is sound for every substructure query. |
| `.audio_fingerprint`; M20 signal assets | Bind sample/time/frequency coordinates and fingerprint parameters; persist peak-pair directories/postings; add bounded offset voting and match scoring. | Known-offset/noise fixtures, collision handling, recall/false-positive and offset-error measurements, exact source attribution and durable reopen. Latency claims need a declared corpus, hardware and budgets. |

These gates preserve the existing roadmap's scientific search scope; they do
not add executable type or SQL declarations. Codec compression ratios and
sub-millisecond targets in the delivery direction are hypotheses until measured.
Domain preparation belongs to its source owner; search method correctness,
coverage and ranking remain M15 responsibilities. M16 compilation, M18 spatial
semantics and M20 simulation are not prerequisites for the first finite lexical
Table path. ICU stays explicitly unavailable until its own versioned semantic
and implementation gate passes.

### Accepted architectural decisions

1. **`D1` — 16-byte collation-prefixed string layout (`GermanString`) with proved `NO PAD` / `PAD SPACE` prefix soundness and explicit handle lifetimes:**
   - Represent variable-length `UTF8` and `BINARY` lanes in `Batch` vectors,
     sort buffers, and hash/group tables as an `extern struct` of exactly 16
     bytes aligned to 16 bytes (`GermanString`):
     - When `len <= 12`: `[len: u32][inline_bytes: [12]u8]` (remaining trailing
       bytes zero-padded; zero out-of-line arena dereferences).
     - When `len > 12`: `[len: u32][collation_sort_prefix: [4]u8][handle: PayloadHandle]`
       where `PayloadHandle` (`packed struct(u64) { offset: u32, source_id: u16, generation: u16 }`)
       addresses a `transit-memory` `Workspace` slab or pinned `.tseg` page
       buffer and is checked against `generation` in debug/test builds so
       borrowed views never outlive their backing page or scratch reset.
   - Five-state cell semantics (`missing`, `null`, `type_error`, `conflict`,
     `value`) remain orthogonal in `Batch`/`VectorPage` `states` and `details`
     streams; non-`value` lanes store a canonical zeroed `GermanString` slot so
     SIMD masks never inspect uninitialized prefix bytes.
   - **Collation prefix & length soundness oracle (`Collation.zig`):**
     - The 4-byte `collation_sort_prefix` stores the first 4 bytes of the
       column's declared **collation sort key** (`utf8_binary` raw bytes,
       `ascii_ci` ASCII-lowercased bytes, `ebcdic_cp037` / `ebcdic_1047_nopad`
       CP037/CP1047 sort weights, or `icu_root` primary collation weights).
     - For `<`, `<=`, `>`, `>=`, and `ORDER BY`, comparing the 4-byte
       `collation_sort_prefix` as a big-endian `u32` (via `@byteSwap` on
       little-endian targets) is a sound strict-order decision whenever
       `prefix_a != prefix_b`; raw `len` is **never** used to decide `<` or `>`
       before prefix comparison.
     - For `=` and `!=`: under `NO PAD` collations whose mapping is length-
       preserving (`utf8_binary`, `ascii_ci`, `ebcdic_cp037`,
       `ebcdic_1047_nopad`), `(len_a != len_b) or (prefix_a != prefix_b)`
       soundly proves inequality (`!=`) in a single 64-bit register comparison,
       and when `len <= 12` under injective encodings (`utf8_binary`,
       `ebcdic_cp037`, `ebcdic_1047_nopad`), identical 16-byte words prove
       equality (`=`) without out-of-line reads (for `ascii_ci` with `len <= 12`,
       inline bytes are ASCII-lowercased in a single `@Vector(16, u8)` SIMD
       comparison). Under `PAD SPACE` collations (`ebcdic_037_pad`), `len` in
       the header stores the **rtrimmed canonical byte length** (excluding
       trailing collation pad characters `0x40` / `' '`) so `'a'` and `'a   '`
       normalize to identical `(canonical_len, prefix)` headers and never suffer
       false-negative equality rejections.
2. **`D2` — Compressed-domain `.dictionary` and `.fsst` execution with `Workspace`-bounded late materialization:**
   - Extend `.tseg` `.dictionary` pages (`PhysicalCodecs.zig`) so dictionary
     entries are sorted in declared-collation order at segment flush time, codes
     are bitpacked to the minimum bit width $\lceil \log_2(D) \rceil$, and an
     optional segment-sealed perfect-hash directory is attached when $D \ge 8$.
     Equality (`col = 'lit'`) resolves to a single code comparison; range
     predicates (`<`, `<=`, `>`, `>=`) and prefix predicates (`STARTS_WITH`,
     `LIKE 'prefix%'` under `utf8_binary` / `ascii_ci`) binary-search the
     collation-sorted dictionary into a contiguous code range `[code_lo, code_hi]`;
     and `IN (...)` / `CONTAINS` evaluate once against the dictionary entries to
     populate a `transit-bitmap` or 64-bit word bitset tested directly against
     the encoded code stream without constructing `Values.Cell` or `GermanString`
     views for rejected rows.
   - Upgrade `.fsst` pages (`PhysicalCodecs.zig`) from the prototype 64-entry
     4-byte table to a canonical 255-entry 1–8 byte Fast Static Symbol Table
     (`0xFF` escape byte) stored in the `.tseg` page header. Evaluate anchored
     prefix predicates (`STARTS_WITH`, `LIKE 'prefix%'`) directly against initial
     symbol codes where unambiguous, and decode only rows whose bit is set in
     the incoming selection vector (late materialization) into a reusable
     `transit-memory` `Workspace` scratch slice.
3. **`D3` — Pure-Zig `comptime` and segment-sealed perfect hashing paired with page-safe 16-byte SIMD comparisons:**
   - Implement a shared zero-dependency `PerfectHash` module in `transit-fuze`
     using greedy association-table displacements over power-of-two slot tables
     (`slot = (len +% asso[@as(usize, key[i]) + shift] +% asso[@as(usize, key[j])]) & mask`)
     paired with branchless 16-byte `@Vector(16, u8)` shuffle-mask key
     verification for keys $\le 16$ bytes (and prefix + tail verification for
     longer keys).
   - Bound construction work deterministically: at `comptime`, exceed-budget key
     sets fail compilation with an explicit diagnostic; at runtime (`Plan.bind()`
     for `IN (...)` or `.tseg` flush for `.dictionary` pages), if a key set
     exceeds the greedy construction step budget or maximum cardinality bound,
     deterministic fallback selects a sorted binary-search / Robin-Hood lookup
     directory recorded in the plan/segment metadata—never an unbounded retry loop
     or silent false positive.
   - Enforce a **64-byte trailing zero-padding invariant** on `.tseg` page
     buffers, `Batch` string arenas, `Workspace` late-materialization slabs, and
     `comptime` key tables so internal `@Vector(16, u8)` loads execute
     unconditionally; for external caller-supplied slices, guard 16-byte loads
     with `((@intFromPtr(ptr) & 0xfff) <= 4080)` and fall back to a branchless
     scalar byte read across 4 KiB page boundaries.
4. **`D4` — Orthogonal declarative search contracts ($\kappa_{\text{search}}$) and finite scalar reference oracle decoupled from physical `.tseg` index profiles ($\epsilon$):**
   - Separate what a search expression means from how an index accelerates it:
     - **Declarative segmenter/analyzer contract ($\kappa_{\text{search}}$):** A
       versioned, deterministic function mapping a UTF-8 `SpanText` / byte slice
       into an ordered sequence of `TokenSpan { term_bytes, ordinal_position, start_byte, end_byte }`
       under a declared profile (`unicode_word_v1`, `ascii_fold_v1`,
       `code_identifier_v1`, `ngram_3_v1`, or `raw_bytes_v1`).
     - **Logical match, proximity, and score oracle:** Define a finite scalar
       reference evaluator in `Fuze` for conjunctive/disjunctive term matching
       (`MATCH`), ordered and unordered token/span proximity
       (`NEAR(terms, max_distance, ordered)` / `WITHIN`), substring/pattern
       matching (`STARTS_WITH`, `CONTAINS`, `LIKE`), and exact BM25 scoring
       ($\text{score}(D, Q) = \sum_{t \in Q} \text{IDF}(t) \cdot \frac{f(t, D) \cdot (k_1 + 1)}{f(t, D) + k_1 \cdot (1 - b + b \cdot \frac{|D|}{\text{avgdl}})}$
       evaluated in deterministic IEEE 754 `f64` with quantized `dl` norm rules
       and `(score DESC, row_id ASC)` tie-breaking).
     - `Fuze` selects a physical `.tseg` search index profile ($\epsilon$) only
       when its catalog-bound `(segmenter_digest, collation, parameters)` match
       the query and its index state in `IndexLifecycle` (`ILC1`) is `.ready`;
       otherwise execution falls back to another qualified index or the bounded
       scalar reference scan.
5. **`D5` — 256-document bitpacked Block-Max BM25 posting blocks and vectorized `MAXSCORE` / Block-Max WAND execution:**
   - Partition inverted posting lists inside `.tseg`-aligned search segments into
     fixed **256-document blocks** aligned with `.tseg` row-group boundaries and
     `transit-bitmap` (`RBC1`) 65,536-row Roaring containers ($256 \times 256 = 65,536$).
   - Each 256-document block stores:
     - SIMD-bitpacked (`StreamVByte` / `BitWeaver` 32-bit/16-bit lanes) document
       ID deltas and term frequencies (`tf: u16`), plus an optional separate
       bitpacked positional/span sub-stream decoded only when `NEAR` / `WITHIN`
       or phrase verification is requested after block/candidate filtering.
     - A conservative **Block-Max impact header** (`max_doc_id: u32`,
       `max_tf: u16`, `min_norm_dl: u8`, `max_block_impact_q16: u16`) whose
       upper bound is proved $\ge$ the exact BM25 contribution of every live
       document in the block.
   - `Fuze` executes multi-term top-$k$ queries via native vectorized `MAXSCORE`
     (partitioning query terms into essential and non-essential sets as the
     min-heap threshold $\theta$ rises) and **Block-Max WAND** (skipping entire
     256-doc blocks whose sum of `max_block_impact` upper bounds is $< \theta$).
     Candidate blocks are intersected in SIMD registers (`@Vector(4, u64)`) with
     `.tdel` deletion bitmaps, MVCC snapshot visibility masks, security-barrier
     RLS masks, and relational filter bitmasks (`WHERE tenant_id = ?`) *before*
     scoring or reading positional streams, and full row payloads are
     late-materialized only for final surviving top-$k$ row IDs.
6. **`D6` — Single-snapshot hybrid search (`RRF` and calibrated linear combination) over Block-Max BM25 and `VectorMetric` ANN:**
   - Combine lexical/proximity top-$k$ streams and dense/binary `VECTOR(dim, T)`
     similarity streams (`VectorMetric.zig` exact slab scans and `.tseg`-aligned
     segmented IVF/HNSW ANN probes from Milestone 11/15) inside a single `Fuze`
     plan pinned to one `Snapshot` and `CatalogCut`.
   - Support two deterministic fusion contracts with `(fused_score DESC, row_id ASC)`
     canonical tie-breaking:
     - **Reciprocal Rank Fusion (`RRF`):**
       $\text{score}_{\text{RRF}}(d) = \sum_{m \in M} \frac{w_m}{k_{\text{rrf}} + \text{rank}_m(d)}$
       (default $k_{\text{rrf}} = 60$, configurable positive constant and weights
       $w_m$).
     - **Calibrated linear combination:**
       $\text{score}_{\text{lin}}(d) = \alpha \cdot \text{norm}_{\text{lex}}(s_{\text{lex}}(d)) + (1 - \alpha) \cdot \text{norm}_{\text{vec}}(s_{\text{vec}}(d))$
       with explicit min-max or theoretical-bound normalization modes declared in
       the query so score scales are never mixed silently.
7. **`D7` — Single current-v1 contract cutover and Issue #194 Phase H allocation enforcement:**
   - Evolve `.tseg` column-page / search-segment definitions (`TCP1` / `TSF1`),
     `INDEX_LIFECYCLE_V1.md` (`ILC1`), `FUZE_PLAN_V1.md` (`FQP1`), and
     `StandardsLedger.zig` through a single coordinated current-v1 cutover with
     explicit definition-ID validation and zero fallback decoders.
   - Register every Milestone 15 hot path (`GermanString` vector comparison/sort,
     `.dictionary`/`.fsst` compressed scan, `PerfectHash` lookup, Block-Max WAND
     top-$k$ evaluation, and hybrid `RRF` fusion) in
     `tests/performance/allocations.json` with `steady_state_allocations = 0`
     under `transit-memory.AllocationProbe`.

```mermaid
flowchart TD
    Decl["SQL / Table / Index Declarations (tau, kappa, epsilon)"] --> Ledger["StandardsLedger & OperatorTraits"]
    Decl --> PlanBind["Fuze Plan.bind() & AccessPath Selection"]

    subgraph Storage["Direct Data Plane (.tseg & transit-bitmap)"]
        DictPage[".dictionary Page (Collation-Sorted + PerfectHash + Bitpacked Codes)"]
        FsstPage[".fsst Page (255-Symbol 1-8B Table + 64B Trailing Pad)"]
        SearchSeg[".tseg Search Segment (256-Doc Bitpacked Posting + Block-Max Header + Span Stream)"]
        VecSeg[".tseg Vector Slab / Segmented ANN (VectorMetric 64B-Aligned)"]
        TDelMask["transit-bitmap Roaring (.tdel + MVCC + RLS Selection Mask)"]
    end

    subgraph Execution["Fuze Vectorized Execution (transit-memory Workspace & Slabs)"]
        CompPush["Compressed-Domain Filter (Code Bitset / Symbol Prefix)"]
        GermanVec["16B GermanString Lanes ([len:u32][collation_prefix:4B][inline_or_handle:8B])"]
        PerfProbe["PerfectHash & 16B SIMD Shuffle-Mask Probe"]
        BM25Wand["Vectorized MAXSCORE & Block-Max WAND (256-Doc Block Skip)"]
        HybridFuse["Single-Snapshot Hybrid Fusion (RRF / Calibrated Linear)"]
        LateMat["Late Materialization (Top-k / Surviving Rows Only)"]
    end

    PlanBind --> CompPush
    DictPage --> CompPush
    FsstPage --> CompPush
    TDelMask --> CompPush
    CompPush --> GermanVec
    GermanVec --> PerfProbe

    PlanBind --> BM25Wand
    SearchSeg --> BM25Wand
    TDelMask --> BM25Wand
    BM25Wand --> HybridFuse
    VecSeg --> HybridFuse
    HybridFuse --> LateMat
    FsstPage --> LateMat
    DictPage --> LateMat
    LateMat --> Result["StatementResult / ResultSet (policy_epoch Checked)"]
```

## Delivery checklist

- [ ] [R0 — Settle semantics, capability evidence and measurement scope](#r0--settle-semantics-capability-evidence-and-measurement-scope).
- [ ] [R1 — Bounds-safe lookup and real consumers](#r1--bounds-safe-lookup-and-real-consumers).
- [ ] [R2 — First-class string lanes and retained operator state](#r2--first-class-string-lanes-and-retained-operator-state).
- [ ] [R3 — Compressed predicates in the installed scan path](#r3--compressed-predicates-in-the-installed-scan-path).
- [ ] [R4 — Durable declarations, builds and query eligibility](#r4--durable-declarations-builds-and-query-eligibility).
- [ ] [R5 — Persistent posting, position and substring artifacts](#r5--persistent-posting-position-and-substring-artifacts).
- [ ] [R6 — Exact vectorized search in finite query execution](#r6--exact-vectorized-search-in-finite-query-execution).
- [ ] [R7 — Hybrid semantics, stored vectors and ANN](#r7--hybrid-semantics-stored-vectors-and-ann).
- [ ] [R8 — Shared results, inspection and downstream interfaces](#r8--shared-results-inspection-and-downstream-interfaces).
- [ ] [R9 — Correspondence, benchmarks and completion review](#r9--correspondence-benchmarks-and-completion-review).

### Next review units

Except for the delivered traversal increment above, these are proposed changes,
not new completion claims. Each unit
includes its public owner updates, positive/negative capability cases and the
owning tests. Keep the existing R labels so earlier evidence remains attributable.

- [ ] **R0 follow-up: freeze the integrated correctness and measurement baseline.**
   Reuse `string_execution.py` and its Zig driver across all five admitted
   collations, including the added CP037 PAD SPACE and CP1047 cases. Extend
   independent expectations to retained grouping/join/spill outputs as those
   operators change, preserving prefix ties, control bytes below pad weight,
   equivalent spellings and raw projection. Exercise the installed direct reader
   over WAL-only, flushed, mixed-codec and historical cuts through
   `transit-query-direct` and the shared SQL result reader. Retain the existing
   X004 implemented/staged split and X005/X007 rejection controls. Exit with
   attributable correctness results and frozen baseline binaries/workload
   manifests; unresolved normal-maintenance failures prevent a clean installed
   baseline, even when an isolated kernel passes.
- [ ] **R1: admit constant string membership through the shared finite compiler.**
   M12's expression owner and M15 jointly define typed IN/NOT IN semantics,
   empty/NULL lists, all five states, collation-equivalent duplicates, parameter
   binding, canonical plan bytes and exact diagnostics. Connect `PerfectHashIn`
   to that owner and `ColumnPredicate` rather than adding a console parser.
   Own literals once per bound plan; bound directory construction by bytes and
   steps and retain exact verification on every hit. Prepared rebind and saved
   reopen must not borrow prior literals. Exit through native SQL and applicable
   gateway callers with scan/encoded equality and zero allocation on warm probes.
   Review whether saved-plan semantics require a current-v1 cutover before coding.
- [ ] **R2: replace retained string keys one operator at a time.**
   Start with grouping in `RelationalKernel`, then join build/probe and sort
   state, preserving the current relational profile and its first-contributor
   spelling, NULL rules, multiplicity and ordered failure witnesses. Use the
   production `StringVector` value lifetime; normalized keys remain separate.
   Add relocation/rehydration for partitioning and spill through
   `transit-query-direct`. Exit with forced spill, source reset/close, prefix
   collisions and collation-equivalence differential tests plus bounded backing
   reservations. Broader ORDER BY syntax or join forms remain M12 work.
- [ ] **R3: reuse one validated page and literal preparation across predicates.**
   The first increment shares `TSegReader`/`PhysicalCodecs` page validation and
   dictionary traversal without suppressing eager failures. Extend this to
   plan-owned literal preparation and shared filter/projection ownership.
   Carry incoming selections into decoding; stream only proved FSST patterns
   and use bounded decoding for the others. Benchmark once-per-owner schema
   directories and page directories before adopting them. Keep optional packed
   code/directory storage changes in a separate cutover from transient caching.
   Exit with production counters, malformed-unselected-value controls and
   installed multi-batch raw-output equivalence, including post-buffer denial.
- [ ] **R0/R4/R6: establish the first search contract and usable scan path.**
   First bind one direct Table text column, analyzer identity, stable row/version
   identity, scoring corpus, AND/OR and deterministic top-k semantics in the
   shared query/type contracts. Add exact bounded scalar execution through Fuze
   and the SQL owner, including typed budget refusal; do not infer SQL spelling
   from the prototype. In the same dependency phase, extend M11's neutral
   lifecycle with lexical methods and implement declare/inspect/build/retire
   through catalog operations and existing operation recovery. These can be
   separate reviews: scan execution needs no index; accepted index declarations
   remain non-eligible until the next unit publishes verified coverage.
- [ ] **R4/R5: build, persist and reopen one lexical generation.**
   Implement a bounded term-directory/posting/norm writer and range reader,
   staged roots, recoverable backfill/catch-up and conditional publication.
   Use M11's owner and the Table history/pin/collection graph, including WAL
   rows and exact deletion cuts. Exit with disk process replacement before and
   after staging, acceptance and publication; original lost-reply recovery;
   revoked/stale builders; fresh-process reads of actual posting bytes; and
   old-reader/branch preservation through rebuild and compaction. Index absence
   or incomplete coverage chooses the exact scan or a typed required-index
   refusal, never an incomplete search answer.
- [ ] **R5/R6: optimize exact lexical execution, then add positions/patterns.**
   Compare unpruned stored-posting execution to the independent scan before
   introducing packed decode, MAXSCORE, Block-Max WAND and the bounded top-k
   heap. Add positions, phrase/NEAR/WITHIN and trigram candidate profiles in
   follow-up reviews with exact verification and metered repetitive inputs.
   Exit with multi-segment, quantization/overflow, equal-threshold/tie, deletion,
   relational-filter and error-frontier counterexamples; record actual pruning
   and decode savings through installed SQL. No performance claim follows from
   naming a loop WAND or issuing vector loads.
- [ ] **R7: connect stored vectors and exact hybrid, then ANN.**
   Consume M10's real vector/metric schema and value APIs at the same retained
   cut used by lexical search. First qualify exact vector scans and a declared
   fusion domain; then select and implement segmented ANN using the shared
   lifecycle and predeclared recall/build/memory budgets. Exit with concurrent
   writes/deletes, late materialization, historical reads, current authorization
   and explicit approximation evidence. HNSW and IVF-PQ remain open until their
   scoped gates pass; selecting one does not silently close the other.
- [ ] **R8/R9: close each exposed profile through callers and common evidence.**
   Add inspection and logical results with every unit, then run the combined
   acceptance matrix against committed source. Include the actual console/native
   SQL path and each advertised PostgreSQL/MySQL/Flight/SDK mapping, original
   operation recovery, empty/terminal disclosure, cancellation and retained
   buffers. Integrate downstream profiles through the gates below. Publish
   measured budgets, excluded profiles and failures with the owning references;
   update milestone completion only after all retained scope is satisfied.

Start unit 4's remaining preparation work with the concrete slice below, carrying
unit 1's baseline and evidence in the same change. Units 2–4 can improve ordinary
queries while units 5–6 settle index ownership; unit 7's indexed optimization
requires unit 6's complete persisted coverage.
Unit 8 follows exact lexical execution. This ordering does not wait for M11's
entire ordered-index program, M12's general incremental engine or M16's compiler.

### First implementation slice: owned predicate preparation

**Implemented R0/R3 mechanism; qualification scoped below:** existing finite text SELECTs prepare literals at the
bound execution/scan entry and reuse them within that owner's bounded lifetime.
Preparation must preserve scalar answers, original failure order
and projected bytes while avoiding repeated literal validation/normalization
where the admitted comparison permits it. The current shared traversal remains
the control. This unit introduces no SQL syntax, persisted index or new result
protocol; it does not implement R1 membership by bypassing M12 admission.

Commits `55497142b` and `d5c1de2c9` add owned preparation and its bounded
`scanSnapshotFiltered` integration. Preparation binds the exact schema;
continuations and cached decisions retain their separate source/plan checks.
The [component guide](../../packages/zig/transit-fuze/README.md) owns the API and
memory contract. The [page experiment](../../tests/performance/query/README.md#owned-predicate-preparation)
measures construction and repeated codec evaluation; it does not establish
installed SELECT performance or whole-request zero allocation. The review gates
below remain the scope for qualification, including installed performance.
The [executed preparation account](../history/qualification/query.md#owned-predicate-preparation-and-codec-reuse--2026-11-02)
records independent outcomes, allocation/refusal controls, signed retained-reader
checks, clean fast validation and the 100-sample codec experiment. Its EBCDIC
savings and mixed binary/ASCII timings do not close the installed-performance or
full clean runtime-lane gates.

| Review step | Owning implementation | Deliverable and exit condition |
| --- | --- | --- |
| Freeze control and cases | [string execution oracle](../../tests/query/logical/string_execution.py), `german_string_and_codecs_test.zig`, `tseg_reader_test.zig`, [query benchmarks](../../tests/performance/query/README.md) | Retain outputs and construction/scan counters at the source basis. Cover comparisons under all five admitted collations, repeated/interleaved column atoms, selected raw output and failure witnesses. Record compilation/preparation separately from warm execution. |
| Define preparation and lifetime | [ColumnPredicate](../../packages/zig/transit-fuze/src/ColumnPredicate.zig), [DirectTableQuery](../../packages/zig/transit-query-direct/src/DirectTableQuery.zig), [DirectTableReader](../../packages/zig/transit-catalog/src/DirectTableReader.zig) | Add an execution-owned prepared form with charged instruction/literal/comparison-key storage, explicit deinit and fallible construction. Bind exact plan fingerprint, source interpretation and collation. Preserve original literal bytes separately from normalized keys. Parameter rebind creates new owned preparation; saved reopen reconstructs it from canonical plan bytes. |
| Integrate the production reader | [TablePartition.scanSnapshotFiltered](../../packages/zig/transit-storage/src/TablePartition.zig), [TSegReader](../../packages/zig/transit-fuze/src/TSegReader.zig), [PhysicalCodecs](../../packages/zig/transit-fuze/src/PhysicalCodecs.zig) | Prepare at the actual storage scan owner, then reuse prepared atoms in the existing one-column traversal. Keep outcome vectors in original instruction positions, complete page/value validation and bounded decoding for unsupported compressed shortcuts. Prepared literal storage survives row-group scratch reset; decoded data never borrows that scratch after release. |
| Prove ownership and cost | Existing oracle/reader tests, [AllocationProbe](../../packages/zig/transit-memory/src/AllocationProbe.zig), direct-query tests | Free/reset the original SQL/binding input, fetch several groups, then close/fail/rebind. Require exact output/failure agreement, no stale literal or cross-schema reuse, counted reserve/padding and zero backing attempts on the claimed warmed path. Exhausted budgets refuse without growing a corpus-sized cache. |
| Exercise installed delivery and publish evidence | Shared SQL reader and [installed workload tooling](../../tests/performance/load/installed.md) | Run ordinary SELECT through WAL-only, flushed dictionary/FSST and mixed historical cuts; include repeated/empty/terminal delivery and denial after buffering. Compare full completion and preparation costs under frozen budgets. Promote measured behavior in the component/reference owners and record failures separately. |

Charge preparation independently from page-local outcomes and dictionary scratch;
the existing `k * n + k * d` bound is not reduced merely by moving work to bind
time (`k` active atoms, `n` rows, `d` physical dictionary entries). Client-side
plan ownership alone cannot amortize server-side work: `scanSnapshotFiltered`
currently lowers the plan for each bounded request, while segment decisions
have their own cache. First reuse preparation inside that request; any later
reuse across requests needs a charged, bounded owner with exact binding checks
and eviction. Never retain pointers into a decoded request or treat cached
preparation as permission. Measure both cold preparation and warm reuse.

Do not validate only selected dictionary entries or stop validating an
FSST value after its comparison is decided. Ordinary Boolean false results do
not authorize suppressing an earlier eager failure. Parameters, PAD SPACE
equivalence, prefix ties and original spelling must use the same `Collation`
owner as decoded execution.

Keep filter/projection page reuse as the next R3 review: it must identify a
bounded page owner and release point before retaining extra encoded pages, and
show a measured I/O benefit. Prepared schema/page perfect-hash directories also
need evidence that construction amortizes at their owner lifetime. Packed
dictionary storage, new pattern admission and retained-key spill remain separate
changes with their existing contract gates.

**Ready for review:** the patch includes the production call site, independent
oracle extension, literal-lifetime and memory refusal controls, installed
result/disclosure evidence and measured construction versus execution costs.
If measurement finds no useful saving, retain that result and reconsider the
optimization; do not expand caches or relax correctness to meet a target.

### Detailed work packages

#### R0 — Settle semantics, capability evidence and measurement scope

Maintain the corrected `X004-GERMAN-STRING`, `X005-SEARCH-WAND` and
`X007-PERFECT-HASH-IN` states against compiler, binder, runtime, recovery and
transport behavior in the neutral
[standards ledger](../../contracts/sql/standards-ledger.json). Regenerate
`StandardsLedgerData.zig`; never edit that projection independently. Preserve
component evidence while adding explicit unavailable/rejected cases for public
syntax. Agree the decisions above with M10/M11/M12 and record the exact contract
cutover boundary before persisted descriptors or messages change.

Extend the delivered five-collation Zig-versus-Python string harness to retained
operators and add independent segmentation/ranking/fusion execution.
Do not count the older fixture-regeneration search check as that execution.
Record baseline binaries/revision, datasets, supported query profiles and numeric
latency/throughput/resource budgets before performance changes. Separate kernel,
decode, full direct-query and installed result costs; unsupported ClickBench
syntax remains a recorded coverage gap rather than a skipped success.

**Exit:** positive/negative capability tests reach real owners; scalar string,
segmentation, ranking and fusion cases are executable across both implementations;
benchmark manifests name hardware, cache state, sizes and admission budgets.

#### R1 — Bounds-safe lookup and real consumers

Preserve the repaired external short-slice comparisons. Retain padded internal
fast paths only through an API that establishes the allocation bound. Test short
allocations, zero-length inputs, arbitrary alignments, guard pages and SIMD tails. Qualify
non-members, long identical prefixes, collation-equivalent duplicates and frozen
directory fallback. Bound construction by bytes, steps and resident scratch;
the 1,024-key helper limit must be a bounded artifact limit, not a database-wide
dictionary or search-vocabulary ceiling.

Reuse the existing SQL/LogDdl maps and measure other closed keyword/option/header
sets before replacing dispatch. Join M12's `PerfectHashIn` to actual typed
constant binding, including NULL/NOT IN and five-state behavior. Build immutable
schema/page directories once per bound owner, with exact identity/lifetime checks.
If cross-package consumers need a neutral library, extract one real Zig package
with its own manifest/tests rather than importing sibling source or making wire
codecs depend on the query engine.

**Exit:** exact lookup equivalence, bounded pathological construction/fallback,
zero post-warmup backing attempts for probes, and a production caller test for
each migrated consumer. Record build/code-size cost as well as lookup latency.

#### R2 — First-class string lanes and retained operator state

Build on the integrated `VectorKernel.Storage`/views, `Batch` and comparison
kernels; extend compact lanes to sort buffers and relational hash/group keys.
Preserve original bytes separately where normalized comparison data cannot
reconstruct them. Reuse
`Collation` for equal/order/hash consistency; do not enable ICU or broaden
schema collation admission as a side effect. Define byte/handle/alignment bounds
and relocation across batches, retained output, hash partitions and spill.

Use charged workspace/slab reserves, with explicit copying or page leases for
long strings. Exercise source closure, scratch reset, arena replacement and
generation rollover while retaining results. Non-value lanes keep canonical
initialized slots and independent error/conflict evidence. M12 receives these
keys for its operators only as those operators are integrated.

**Exit:** exact comparisons, grouping, join multiplicity and ordering against
the scalar path; lossless projection of mixed case, Unicode and padded strings;
five-state failure attribution; bounded memory and zero steady-state allocations
in each claimed warm path. Exported values outlive their original source owner
only through an explicit retained/detached lifetime.

#### R3 — Compressed predicates in the installed scan path

Extend the existing compiled predicate path through `ColumnPredicate`,
`PhysicalCodecs`, `TSegReader`, `BatchExecution` and the retained direct Table
scan. Preserve full page integrity/encoding validation, semantic failure order
and selected-row identity. Reuse a validated encoded page and prepared literal directory across
atoms instead of rebuilding them per row or per predicate call.

Implement collation-ordered dictionary lookup and bitpacked codes with exact
equivalence classes: different spellings may compare equal without being the
same projected value. Prepare matching-code sets once. For FSST, define the
actual symbol/escape format (the helper currently admits at most 254 symbols),
prove each compressed shortcut and decode ambiguous candidates in reusable
scratch. Patterns spanning symbols and multi-byte boundaries require the same
answer as decoded execution. Carry incoming selection masks, but do not use
them to suppress required integrity checks or eager semantic failures.

**Exit:** installed finite SELECT exercises the new reader path across plain,
dictionary and FSST pages, WAL tails and mixed encodings. Empty selections,
malformed skipped values, retained output, multi-batch results and post-buffer
revocation match the existing path. Counters demonstrate actual code-domain
filtering and bounded selected decoding, not just a component function call.

#### R4 — Durable declarations, builds and query eligibility

Extend M11's exact declaration/generation/coverage model for search semantics
and physical methods; replace the local search lifecycle interpretation with
that shared owner. Implement typed declare/inspect/build-or-rebuild/retire
operations through `DirectCatalog`, then lower the agreed SQL forms to them.
Bind source/column identities and register dependencies before publication.
Distinguish the accepted DDL outcome from build completion and query eligibility.

Build from a retained exact cut, including committed unflushed rows; persist
paged progress, consume complete intervening commits and conditionally publish
validated coverage under a fenced owner. Bound backfill and catch-up work.
Use the [contract handoff](#contract-handoff-before-durable-search) to register
staged-root ownership before writes become visible to collection; reuse the
transaction/storage owners without assuming a managed computation is an index.
Retain original identity after lost acknowledgements, cancellation or restart.
When the requested cut cannot be covered, report the reason and use the qualified
scan (or explicit required-index refusal). Keep M5's conservative read-conflict
tracking until M11 proves any narrower search predicate tracking.

**Exit:** typed and SQL callers observe the same accepted definition, progress,
coverage and failure. Disk reopen/lost-reply tests cover each publication boundary,
schema changes, source DROP/recreation, stale builders, revoked permissions and
incomplete history. No partially built or merely newer generation is eligible.

#### R5 — Persistent posting, position and substring artifacts

Replace header-only `TSS1` evidence with a complete bounded writer/range reader:
term directory, postings, optional positions/spans, norms, five-state summaries,
statistics binding and integrity commitments. Store doc-ID deltas and frequencies
in measured packed blocks of up to 256 postings. Specify their mapping to
256-row visibility windows, row groups and 65,536-offset Roaring containers;
sparse postings need not align one-to-one with windows. Decode across all those
boundaries, including partial final blocks.

Page vocabularies, directories and build state so corpus growth exceeds the
current 65,536-document/1,024-term resident helper bounds. Translate local
offsets into stable source row/version identities. Publish objects before their
coverage root, preserve old generations for readers/branches, and integrate
updates, deletes, flush, compaction and collection with the existing storage
owners. Index creation is derived work; failure cannot lose accepted base data.
Implement the positional/span and trigram candidate profiles with exact
verification; do not advertise an enum tag as a working access method.

**Exit:** fresh-process reopen answers from persisted bytes without rebuilding
an in-memory corpus. Corruption/truncation and foreign definitions reject;
interrupted staging/publication recovers the original outcome. Compaction and
changed physical segmentation preserve logical scores, ties, provenance and
branch-held results. Measure build/write amplification, cold range I/O and
bounded memory with more data and terms than one resident window can hold.

#### R6 — Exact vectorized search in finite query execution

Bind `MATCH`/proximity/pattern/ranking operations through the actual SQL compiler
and finite plan, then select complete scan or persisted index access. Establish
an exhaustive reference result before optimizing. Implement packed SIMD decode,
candidate-mask intersection, real MAXSCORE essential/nonessential term handling
and Block-Max WAND advancement, plus a bounded logarithmic top-k heap and
cross-segment merge. Preserve original query-term order for proximity after any
cursor reordering; include repeated terms and adversarial frequency ordering.

Prove conservative score bounds at parameter/quantization extremes and equality
at the top-k threshold. Define accumulation order so SIMD/cursor reordering
does not silently alter scores or ties. Preserve source/instruction error
witnesses before skipping candidates. Decode positions only when required and
meter proximity work, including highly repetitive documents; recursive exhaustive
position combinations cannot run without a work bound. Apply deterministic work
charges and host-owned I/O/cancellation checks at morsel boundaries. Use typed
budget refusal when no qualified spill path exists.

**Exit:** independent exact `(stable row identity, score, order, failure)`
agreement for AND/OR, phrases and proximity; deletion/filter selectivity sweeps;
all five states; multiple pages/segments and large vocabularies. Installed SQL
shows the selected algorithm and measured pruning, with the same answer after
concurrent commits, flush and compaction at its retained cut.

#### R7 — Hybrid semantics, stored vectors and ANN

First compose lexical search with a qualified exact stored-vector scan. Consume
M10's integrated schema/value/metric binding for `VECTOR` and qualify its use by
this reader; do not substitute `VectorMetric` helpers for source acquisition.
Obtain one retained source cut through the database owner and bind
lexical rows, vectors, deletions, statistics and projected payloads to it. For
multiple sources, use an admitted common transaction cut or explicitly report
an independent basis; matching integer LSNs do not create atomicity.

Specify deterministic RRF/linear normalization, candidate limits, missing-leg
scores and ties. Either define fusion over the declared finite candidate domain
or implement bounds/exhaustive consumption sufficient for exact corpus ranking.
Then implement and benchmark segmented ANN methods under R4's lifecycle. Select
the first HNSW/IVF-family profile using declared recall, filter selectivity,
memory, build and recovery budgets; retain the other planned methods as open
scope until qualified. Exact scans remain the correctness/recall baseline.

**Exit:** concurrent-write tests prove both legs and late materialization use
the original cut; current-owner authorization is checked before each result
batch. ANN tests report recall and approximation metadata, restart/build/drop
behavior and bounded candidate/state costs. Neither row-count equality nor a
constant epoch argument can satisfy this gate.

#### R8 — Shared results, inspection and downstream interfaces

Expose selected/fallback access paths, analyzer/collation commitments, coverage,
exactness, budgets and aggregate counters through shared typed plan/inspection
results. `EXPLAIN` remains metadata-only; actual blocks decoded/skipped and rows
materialized are execution observations, never invented planning counts.
Distinguish rows returned by top-k from total matches unless exhaustive counting
is explicitly requested and completed. Respect metadata/source rights.

Use [SQL_RESULTS_V1](../../contracts/SQL_RESULTS_V1.md), the shared client and
existing gateway mappings. Internal string headers and borrowed arena handles
never cross native/Arrow/language boundaries. Exercise the console and native
SQL caller first, then each supported PostgreSQL/MySQL/Flight profile; record
unavailable type/operator mappings explicitly. Board consumes authorized public
inspection/results without a second catalog or raw storage access.

Follow the merged [independent computation inspection contract](../../contracts/DATAFLOW_V1.md#independent-reader-metadata-inspection)
as an access-boundary precedent: a reader uses its own current rights, keeps the
publisher/build attribution intact and cannot recover private builder tokens.
Define the equivalent index operation in M11 before adapting Board. Typed
missing definition/generation, missing coverage, denied access, unavailable
authority and exhausted read budget remain distinct. A retained completed
generation can coexist with a pending/blocked successor; empty search output
does not mean the generation or completion record is missing. Inspection must
not start a build, acquire data pins or read result payloads implicitly.

**Exit:** declare, inspect, query, update, rebuild, retire and recover journeys
run through real callers. Include empty and multi-batch results, early close,
lease expiry, exact fetch retry, missing terminal evidence and revocation after
buffering. Update owning public references/component guides as each behavior
lands; the roadmap must not become its usage specification.

#### R9 — Correspondence, benchmarks and completion review

Extend M23's [collation proof](../../contracts/sql/CollationOrder.lean) and
five-state/rewrite correspondence for the admitted compact-key and encoded-filter
profiles. Add the Block-Max pruning obligation with explicit scoring-domain,
rounding, tie and coverage assumptions. Connect proofs to actual Zig vectors
and negative controls; a theorem about an abstract order does not establish
that a concrete prefix encoder or posting decoder implements it.

Run the qualification matrix below on committed source. Retain raw evidence,
failed/incomplete attempts, binary/toolchain/fixture hashes, configuration and
baseline comparisons in [qualification history](../history/qualification/README.md).
Promote only proven capability states. Completion requires the milestone's
advertised string, search and hybrid profiles, including resource and installed
recovery gates; an early exact lexical slice does not close the remaining scope.

## Acceptance checklist

- [ ] Execute the milestone-specific caller or experiment criteria below; retain
  failures, incomplete outcomes and the limits of each profile.
- [ ] Verify the required dependency, authorization, recovery and resource boundaries
  through their owning checks before declaring the profile complete.
- [ ] Link executed results, update the public owners, and review every delivery
  and acceptance item before changing the milestone and index to Completed.

### Acceptance criteria

- [ ] 16-byte collation-prefixed strings, compressed-domain `.dictionary`/`.fsst`
  predicates, `comptime`/immutable perfect hashing and vectorized search
  operators (starting with the 256-doc Block-Max BM25 profile) pass differential
  equivalence and fuzz checks against the independent scalar `Fuze` oracle
  across all supported collations, analyzer/segmenter bindings, five-state error
  lanes, snapshots and `.tdel` deletions.
- [ ] Hot-path string comparisons, dictionary probes and search block evaluations run
  with zero steady-state heap allocations after warmup and enforce per-morsel
  CPU, memory and IOPS budgets from [Milestone 15](15-data-structures-and-performance.md).
- [ ] Benchmarks on ClickBench string-heavy queries (`LIKE`, `REGEXP`, `GROUP BY`
  strings, `IN (...)`) and standard information-retrieval workloads (lexical
  top-$k$, substring/proximity filtering and hybrid search) meet predeclared
  latency, throughput and allocation budgets in the
  [qualification scorecard](46-qualification-and-benchmarks.md).

### Qualification matrix and measurement gates

These are required future runs, not results of preparing this plan.

| Gate | Required cases and observable evidence |
| --- | --- |
| Value and collation correctness | Boundary lengths 0/4/12/13 and long values; identical prefixes; embedded NUL/control bytes; Unicode and EBCDIC; PAD/NO PAD helper cases; unsupported ICU rejection; lossless raw output; compare/hash/group/join agreement and exact failure witnesses. |
| SIMD and ownership | Exact-size allocations and guard pages, all tail lengths/alignments, padding charged/initialized, stale/wrong-arena handles and rollover, source closure/reset while retaining batches, independent Arrow/output ownership and bounded cleanup after refusal. |
| Encoded execution | Plain/dictionary/FSST equivalence for admitted comparisons, IN/NOT IN and patterns; duplicate collation keys; patterns across symbols; malformed unselected values; dictionary cardinality and 0.01%–90% selectivity sweeps; production reader counters. |
| Index lifecycle and storage | Original-operation recovery before/after ownership registration, object staging and coverage publication; create-during-collection/abort/commit races; stale fence, denied build/inspect/read, committed WAL tail, transaction-local writes, missing history, incompatible definitions, corrupted postings, deletion/compaction races and branch-retained generations. |
| Exact search and fusion | `k` of 0, 1, 10, 100, 1,000 and admitted boundary; empty/no-match corpora; repeated terms and score ties; Q16 overflow/rounding; 0%–100% deletions; all five states; ordered/unordered proximity; multi-segment global statistics; exact oracle/fusion-domain agreement. |
| Public completion and authority | Same pinned rows/scores across concurrent mutation and source rename/drop; fresh checks on repeated, empty and terminal batches; early close, transport EOF and cancellation remain incomplete; no SQL restart or snapshot splice. Independent metadata readers retain their own identity and cannot read builder work tokens. Missing, denied, unavailable and budget-limited observations stay distinct. Metadata-only EXPLAIN acquires no data scan or effect. |
| Memory and work | Sealed probes below each reusable owner, varied data after finite warmup, no allocation/growing-resize/remap attempts on claimed paths; full reserve/padding/stack accounting; large corpus independent of resident state; deterministic budget refusal and cancellation without starvation. M14 F/G/J compose source/cache/host CPU/I/O evidence separately. |
| Performance and quality | Frozen ClickBench string subset plus IR lexical/proximity/substring and hybrid corpora; warm/cold cache, size/skew/cardinality, filters and tombstones; first result and verified completion, throughput, p50/p95/p99 where sampled, CPU, RSS, decoded bytes, page I/O, build/compaction amplification and ANN recall. Compare identical semantics and durability with predeclared numeric budgets; report regressions and unsupported queries. |

Use the existing owning checks while developing: Fuze package `zig build test`
(including `perfect_hash_and_oracle_test`, `german_string_and_codecs_test` and
`vectorized_search_test`), protocol/catalog/storage tests for changed owners,
`just test::sql`, `just test::sql-sessions`, `just test::direct-catalog-abi`,
`just test::sql-result-allocations` and `just test::sql-rewrites` as applicable,
inside `nix develop`. Extend the fixture driver and
[query benchmark tooling](../../tests/performance/query/README.md) with real
execution before counting those gates. Before implementation pushes, run affected
`just ci clean --lane NAME` lanes against committed HEAD; cross-domain cutovers
require dependent lanes. Final common-revision qualification belongs with M45.

For the next string unit, run `zig build test-string-execution` (also part of
`just test::fuze-types`) and the changed collation/reader/operator suites first.
Extend [query performance workloads](../../tests/performance/query/README.md)
and [installed measurement tooling](../../tests/performance/load/installed.md)
only for executable profiles. Freeze the control revision, binaries, current
definition, datasets, compiler/CPU flags, cache state and numeric budget file
before measuring an optimization. Use matched alternating runs on the same
host; correctness success and performance-budget success are separate outcomes.

Report four measurement scopes separately: prepared lookup/compare kernels;
encoded reader and selected decoding; full direct query through verified result
completion; and installed mixed load with ordinary maintenance and recovery.
Include construction/compaction cost, memory and I/O alongside query latency.
Start with boundary-length/collation/cardinality/selectivity matrices and grow
the corpus beyond resident state. Freeze throughput/tail budgets from enough
baseline samples before accepting improvements; do not borrow M8's SQL target
or PR #325's Node import ratio as a string/search target. Phase H's warm-kernel
zero-allocation gate remains exact and separate from M14's unqualified composed
CPU/I/O and service allocation boundaries.

## Delivered scope and evidence

### First production strings increment

PR #316 delivered the first production strings increment in R0–R3.
This record preserves that increment's original scope; it does not complete
Milestone 15 or qualify the later search components.

| Package | Delivered in this increment | Explicit next boundary |
| --- | --- | --- |
| R0 | Corrected X004/X005/X007 stage claims; real compiler rejection controls; independent Python-to-Zig string execution with retained corpus/output/provenance | Ranking/fusion correspondence and end-to-end benchmark qualification accompany their production integration |
| R1 | External SIMD reads bounded by slice length, including exact allocations and protected-page tails; existing SQL/LogDdl maps retained | Constant IN/NOT IN binding follows M12 expression admission; schema/page directories need bound-owner reuse and measured benefit |
| R2 | Lossless 16-byte Batch string lanes, cached long-string prefixes, aligned arrays, owned/borrowed lifetimes, five-state sidecars and sealed allocation tests across 300 resets | Compact retained relational keys, partitions/spill and M14 page-lease integration remain separate operator work |
| R3 | Production FSST streaming comparisons/prefixes, shared full validation and late projection; dictionary outcome caching without the prototype's 1,024-entry ceiling or rejection of equivalent spellings; the follow-up below shares each column traversal across atoms | Literal preparation, additional pattern kernels and format-level packed directories need their own qualification |

The old separate compressed-string evaluator and normalized-key materializer
are removed. Production reads use `evaluateColumnPage` and
`decodeColumnPageSelected`; normalized `GermanString` helper keys do not supply
raw projections. Canonical values, saved plans and TCP1 bytes are unchanged.
Malformed conflict details are rejected using the existing logical value rules;
synthetic eager-failure fixtures now contain valid multi-alternative conflicts.

Its original frozen test scope was UTF-8 values under UTF8_BINARY, ASCII_CI
and CP037, six comparisons, all five states, dictionary/FSST pages and selected raw output.
The runtime oracle exercises 222 cases / 4,758 rows. Resource controls cover
64 KiB Batch reservations with zero backing attempts after warmup, short inline
payloads without arena growth, and a real TSeg predicate over a 16 KiB value
within a 4 KiB decoded-work budget. Projection has its own charged decode budget.
These are deterministic resource/correctness controls, not throughput or latency
qualification. No new end-to-end performance improvement is claimed.

R4–R9 remain explicitly open: durable search admission/build/publication and
reopenable postings, exact vectorized lexical/proximity execution, retained-cut
vector/hybrid composition, installed result delivery and final qualification.
Their dependencies on M10 type admission, M11 lifecycle, M12 expressions,
M14 resource control and M28 policy remain the gates described below.

### Source audit: reusable components and missing execution paths

| Area | Reuse at the source basis | Remaining implementation boundary |
| --- | --- | --- |
| String representation | [StringVector.Value](../../packages/zig/transit-fuze/src/StringVector.zig), [VectorKernel.Storage.strings](../../packages/zig/transit-fuze/src/VectorKernel.zig) and Batch now retain lossless 16-byte UTF-8/BINARY lanes, 64-byte-aligned arrays and explicit borrowed/owned payloads. | Retained relational sort/join/group state, relocation and spill still need compact-key integration. [GermanString](../../packages/zig/transit-fuze/src/GermanString.zig) remains a separate normalized-key helper with an 8-bit arena generation; do not substitute it for lossless output or infer indefinite stale-handle detection. Existing text relational operators are the semantic baseline, not new SQL capabilities to claim for a layout optimization. |
| Perfect hashing | [PerfectHash](../../packages/zig/transit-sql-frontend/src/PerfectHash.zig) provides closed-set maps, bounded frozen directories and sorted fallback. External short loads now copy into initialized stack padding. SQL reserved words and [LogDdl](../../packages/zig/transit-sql-frontend/src/LogDdl.zig) options/units use the maps. | [TableSchema.NameDirectory](../../packages/zig/transit-sql-frontend/src/TableSchema.zig) and [PerfectHashIn.StringInSet](../../packages/zig/transit-fuze/src/PerfectHashIn.zig) still have test-only construction call sites. Production IN/NOT IN binding, cached schema/page directories and measured adoption remain open. Do not repeat the repaired SIMD safety work. |
| Encoded predicates | [PhysicalCodecs.evaluateColumnPredicates](../../packages/zig/transit-fuze/src/PhysicalCodecs.zig) and [TSegReader](../../packages/zig/transit-fuze/src/TSegReader.zig) now share one predicate-column read, validation and traversal across atoms. Dictionary outcomes retain each atom's result; mixed FSST predicates decode a value once when required. | `ColumnPredicate.Program` still borrows literals; preparation and filter/projection reuse remain open. Projection rereads its pages. Retained outcomes cost `k * n` bytes and dictionary scratch adds `k * d`; sharing traversal does not eliminate or unbound these charges. CP037/CP1047 and complex patterns retain bounded decoding. Packed dictionaries need a separate format/cutover decision. |
| Search declarations | [SearchOracle](../../packages/zig/transit-fuze/src/SearchOracle.zig) and [TSearchSegment](../../packages/zig/transit-fuze/src/TSearchSegment.zig) define finite segmentation, scoring and local access-path descriptors. | Their local lifecycle enum and default `.ready` are not catalog acceptance or coverage. [IndexLifecycle](../../contracts/INDEX_LIFECYCLE_V1.md) is an offline contract that currently excludes inverted/vector profiles; installed index operations and search grammar/lowering must be implemented. |
| Search storage and execution | `TSearchSegment.Segment` builds resident posting/position arrays; [VectorizedSearch](../../packages/zig/transit-fuze/src/VectorizedSearch.zig) filters 256-row windows with block upper bounds and a bounded result array. | `encodeHeaderEnvelope` writes header metadata, not a reopenable posting/position artifact. Postings are unpacked `u32`/`u16` arrays; scoring loops are scalar and top-k replacement scans the result array. This is a useful reference implementation, not the planned packed SIMD MAXSCORE/WAND pipeline or durable index. |
| Hybrid search | [HybridSearch](../../packages/zig/transit-fuze/src/HybridSearch.zig) combines lexical candidates and exact caller-owned vector bytes using RRF/linear fusion. M10 now carries dense vector values, metric descriptors and finite `VECTOR_DISTANCE` expressions through shared owners. | Connect those stored values to real retained-source reads. Caller-supplied LSN/catalog/epoch fields and row counts do not acquire or validate a common cut or re-read authority. No segmented ANN path is connected. Truncated candidate fusion needs an explicit candidate-domain contract. |
| Evidence | The independent [string execution driver](../../tests/query/logical/string_execution.py) invokes Zig and verifies Batch/codec outcomes and raw projections; M10 expanded it to five admitted collations, including PAD SPACE and CP1047 punctuation. [X004/X005/X007](../../contracts/sql/standards-ledger.json) now distinguish implemented string execution, staged recovery/transport and rejected public search/IN. Component suites and the [Phase H inventory](../../tests/performance/allocations.json) remain reusable. | Extend actual cross-language execution to retained operators, ranking and fusion. The older [search fixture check](../../tests/query/logical/vectorized_strings_and_search.py) still does not establish Zig-versus-Python search execution. Neither an allocation inventory entry nor a corrected capability label is an executed installed pass. |

### Recent progress and prerequisite handoffs

Statuses refer to the roadmap at the source basis. Completed milestones supply
their qualified profiles, not every proposed extension in their older plans.

| Owner and status | Progress to consume | Boundary for this plan |
| --- | --- | --- |
| [M1](01-declarative-data-lifecycle.md), [M2](02-storage-and-query-performance.md), [M4](04-statement-results-and-consumption.md), [M5](05-transactions-and-atomic-composition.md) — Completed | Stable definitions, local WAL/segments, bounded logical results and local Table transactions/common cuts. | Reuse exact row/source identities, pins, transaction decisions, ordered failures and verified result completion. Search does not create a second transaction or result protocol. |
| [M3](03-live-storage-and-sql-cutover.md), [M6](06-streams-queues-and-durable-runtime.md) — In Progress | Direct database/SQL separation, named KV and mixed Table/KV/Stream/Queue transactions; PR #333 closes selected installed claim/ACK and unordered Queue cold-recovery gates, and #336 adds original SQL NACK settlement. Shared Roaring serves `.tdel` and `.tack`. | Reuse direct owners and bitmap primitives; do not repeat the closed fixture gates or route indexing through Station. Renewal, groups/waits, `STREAM_SLICE`, Station cutovers and complete resource/fault baselines remain open. Queue cache improvements are not search-posting performance evidence. Stream search still needs an admitted finite binding. |
| [M7](07-document-storage-and-station-decoupling.md) — In Progress | PR #319 connects `applyCausal` map evaluation to paged `.tseg`/WAL acceptance and authenticated retained path reads; accepted roots enter retention traversal. | This is a private storage-library slice. BP topology, shredded subcolumns, list/span edits, direct public lifecycle/scans and transaction participation remain gates. Bind future Document search to exact revision/path/part provenance; do not build on Station's old scalar ceiling. |
| [M8](08-gateway-architecture-and-protocol-ingress.md), [M9](09-client-foundation-and-language-apis.md) — In Progress | Co-hosted direct execution, resumable wire/session work, bounded client contexts and original SQL submission/recovery are available. | Extend shared typed plans/results once; adapters carry canonical values and diagnostics, never internal string handles. Reuse session cancellation, exact fetch retries and current disclosure checks. |
| [M10](10-standards-and-catalogs.md) — In Progress | PR #320 integrates CP037 PAD SPACE/CP1047 NO PAD, the expanded string oracle, companion VECTOR values and metric semantics, lazy projection, historical catalogs/SQL and versioned definitions. | Reuse those collation cases for retained keys and installed scans. Bind search to historical source/column interpretation before compiling and use current rights. Stored vector integration can begin; common-cut transfer and all affected consumer/recovery gates still require qualification. ICU remains rejected. |
| [M11](11-indexing-and-access-paths.md) — Planned | Exact index declarations, generations, source cuts and conditional coverage descriptors exist offline. | Co-deliver the minimum durable lifecycle needed by search. M11 owns generic publication/maintenance/retirement; M15 owns lexical, positional/substring and ANN methods. Do not wait for every ordered/covering/constraint feature or invent a search-only catalog. |
| [M14](14-sql-and-dataflows.md) — In Progress | PR #318 supplies installed finite single-Table recomputation; #324 retains `DFR1` revisions; #328 registers candidate pages/manifests as transaction-owned `TXR1` records, with abort collection and committed retention. PR #339 adds independent metadata reads through the Catalog owner. | Reuse original transaction ownership, neutral reachability and guarded inspection where applicable. Declaration/work-record closure and full finite qualification remain open. Neither finite recomputation nor output notifications provide gap-free index catch-up; M11 consumes storage history. IN/NOT IN still needs shared production expression admission, independently of the full analytical-SQL program. |
| [M15](15-data-structures-and-performance.md) — In Progress | Issue #194 A–E provides workspaces, slabs, quotas, allocation probes and bounded result/transport ownership. F/G/J still track source, cache, CPU/I/O and composed-process gaps. | H can qualify bounded kernels now. End-to-end zero-allocation and per-morsel CPU/I/O claims wait for those owners; `Budget` currently accounts memory, not a complete CPU/IOPS system. |
| [M22](22-branches-merges-and-restore.md#local-table-branch-increment) — In Progress | Recent immutable single-Table branches retain exact definition/data pins and original outcomes. | Bind index coverage to branch and source interpretation. Preserve branch-held generations during compaction/retirement. Writable branches, catalog-wide cuts and merge support remain separate gates. |
| [M8 performance follow-up](08-gateway-architecture-and-protocol-ingress.md#delivery-checklist), M9 and M14 — In Progress | PR #330 extends installed measurements with generated SDK validators, original captured-read recovery and a passing default-maintenance console profile. The [November 2 packet](../history/qualification/performance.md#sdk-validator-initialization-and-captured-read-recovery--2026-11-02) retains all-language SDK acquisition failures and exact measurement boundaries. | Reuse workload/provenance tooling. Do not repeat the earlier claim that no ordinary console baseline passes, or count import/first-metadata gains as string-query gains. Rebaseline SELECT completion with ordinary maintenance, original pin recovery and current rights on the M15 implementation revision. |
| [M18](18-document-profiles-and-gateway-exchange-lifecycle.md) — In Progress | PR #327 adds bounded JSON/XML construction and compound manifest verification to the pure profile libraries. | Reuse exact profile and part/span commitments for future segmentation. Construction is not a persisted searchable Document; M7 binding, installed publication and exchange replacement remain prerequisites. |
| [M32](32-board-reimplementation.md) — In Progress | PRs #332/#338 establish observation ownership and readable storage; #339/#340 add signed independent computation inspection and a bounded Board feature with retained/empty/missing revision distinctions. | Reuse those read/disclosure patterns for index evidence. A separate reader cannot borrow publisher credentials or generic work tokens. No index inspection API exists yet; M11/R4 must supply it. Broader installation, latency and heap gates remain open. |

### Encoded predicate reuse increment — 2026-11-01

The first implementation follow-up addresses the production traversal portion of
R3 and extends R0's independent oracle; it merged in PR #329 (`f8f083a01`).
`TSegReader` groups nonconstant atoms by
column, reads and validates each predicate page once per group, and retains
independent outcomes at their original instruction positions. `PhysicalCodecs`
visits each dictionary entry or FSST value once for all atoms. Dictionary caches
reserve only the active predicate width; mixed FSST predicates decode a value
once if any atom requires decoding. Selected projection remains a separate read.
The [component owner](../../packages/zig/transit-fuze/README.md) and
[query internals](../handbook/internals/query-engine.md#logical-types-and-physical-codecs-and-collation-semantics) describe
the current behavior and budgets. The
[qualification record](../history/qualification/query.md#shared-encoded-predicate-traversal--2026-11-01)
separates executed correspondence, allocation and signed-reader checks from
performance and lifecycle claims.

This is a transient execution change: it adds no stored format, saved-plan
semantics, SQL syntax or index authority. The current-v1 definition does not
change. Literal preparation, incoming-selection fusion, additional patterns,
schema/page directory experiments and the installed performance baseline remain
open; this increment does not complete R0, R3 or Milestone 15. The rest of the
review sequence below retains its original capability gates.

### Delivered implementation evidence — 2026-10-30

This preserves the earlier component inventory and its work-package labels.
Those labels do not establish completed production integration, persisted search
recovery, independent Zig-versus-Python execution or installed performance. The
[current source audit](#source-audit-reusable-components-and-missing-execution-paths)
states the narrower evidence boundaries and remaining work. Preparing this plan
did not rerun these runtime suites.

| Work package | Delivered implementation & contracts | Executable verification |
| --- | --- | --- |
| **`P0` & `P1`: Collation sort-prefix oracle, scalar search reference oracle & `comptime`/frozen `PerfectHash`** | [`Collation.zig`](../../packages/zig/transit-sql-frontend/src/Collation.zig) (`canonicalSliceProfile`, `canonicalByteLenProfile`, `computeSortPrefix4BProfile`, `compareSortPrefix4B`), [`PerfectHash.zig`](../../packages/zig/transit-sql-frontend/src/PerfectHash.zig) (`ComptimeMap`, `FrozenDirectory` with `.sorted_fallback`, `padding_bytes = 64`, `simdEql16Padded`, `simdEql16PageSafe`, `ReservedSqlKeywordMap`, `DdlOptionMap`, `WireHeaderMap`), [`Sql.zig`](../../packages/zig/transit-sql-frontend/src/Sql.zig), [`TableSchema.zig`](../../packages/zig/transit-sql-frontend/src/TableSchema.zig) (`NameDirectory`), [`SearchOracle.zig`](../../packages/zig/transit-fuze/src/SearchOracle.zig) (`SegmenterProfile`, `computeSegmenterDigest`, `segmentText`, `evaluatePatternCell`, `nearTokens`, `quantizeNormDl`/`dequantizeNormDl`, `quantizeImpactQ16`/`dequantizeImpactQ16`, `fuseRrf`, `fuseLinear`) | [`perfect_hash_and_oracle_test.zig`](../../packages/zig/transit-fuze/src/perfect_hash_and_oracle_test.zig) (`mprotect` `PROT_NONE` 4 KiB guard-page test, `AllocationProbe` zero-allocation checks) |
| **`P2` & `P3`: 16-byte collation-prefixed `GermanString` vectors & compressed-domain `.dictionary`/`.fsst` execution** | [`GermanString.zig`](../../packages/zig/transit-fuze/src/GermanString.zig) (`GermanString` 16B layout with inline $\le 12\text{B}$ collation weights and $> 12\text{B}$ generation-checked `PayloadHandle` into 64B-padded `StringArena`, `GermanCell`, `filterSliceMask64`), [`VectorKernel.zig`](../../packages/zig/transit-fuze/src/VectorKernel.zig), [`ColumnPredicate.zig`](../../packages/zig/transit-fuze/src/ColumnPredicate.zig) (`.in_set`, `.starts_with`, `.contains`, `.like`), [`PhysicalCodecs.zig`](../../packages/zig/transit-fuze/src/PhysicalCodecs.zig) (254-symbol 1–8B `.fsst` harvester, `evaluateCompressedStringPage`, `lateMaterializeSelectedGermanStrings`), [`DocumentShredder.zig`](../../packages/zig/transit-storage/src/DocumentShredder.zig) (`min_prefix_u32`, `max_prefix_u32`) | [`german_string_and_codecs_test.zig`](../../packages/zig/transit-fuze/src/german_string_and_codecs_test.zig) (`A1` compressed-domain vs scalar equivalence, late materialization under `AllocationProbe`) |
| **`P4`–`P7`: Declarative search access paths, 256-doc Block-Max BM25 segments (`TSS1`), vectorized WAND & single-snapshot hybrid search** | [`TSearchSegment.zig`](../../packages/zig/transit-fuze/src/TSearchSegment.zig) (`SearchIndexDescriptor`, `selectSearchAccessPath`, `BlockHeader`, `TermMetadata`, `Segment`, `encodeHeaderEnvelope`, `validateHeaderEnvelope`), [`VectorizedSearch.zig`](../../packages/zig/transit-fuze/src/VectorizedSearch.zig) (`executeBlockMaxSearch` with `.tdel` and visibility `transit-bitmap` intersection, 5-state eager failure frontier, Block-Max WAND pruning, lazy `NEAR`/`WITHIN` verification), [`HybridSearch.zig`](../../packages/zig/transit-fuze/src/HybridSearch.zig) (`SnapshotBinding`, `VectorSlab`, `executeHybridSearch` with `RRF` and calibrated linear combination, `policy_epoch` disclosure check, `Quota` accounting, late materialization, `ExplainSummary`) | [`vectorized_search_test.zig`](../../packages/zig/transit-fuze/src/vectorized_search_test.zig) (`A5` differential equivalence against `SearchOracle`, `.tdel`/visibility skipping, `AllocationProbe`) |
| **`P8`: Standards ledger (`X004-GERMAN-STRING`, `X005-SEARCH-WAND`), Phase H allocation gate & independent conformance oracle** | [`StandardsLedger.zig`](../../packages/zig/transit-fuze/src/StandardsLedger.zig), [`OperatorTraits.zig`](../../packages/zig/transit-sql-frontend/src/OperatorTraits.zig) (`forSearchQuery`), [`contracts/sql/standards-ledger.json`](../../contracts/sql/standards-ledger.json), [`tests/performance/allocations.json`](../../tests/performance/allocations.json) (`strings_search` Phase H executable gate), [`contracts/sql/vectorized-strings-and-search-fixtures.json`](../../contracts/sql/vectorized-strings-and-search-fixtures.json) | [`standards_ledger.py`](../../tests/query/logical/standards_ledger.py), [`vectorized_strings_and_search.py`](../../tests/query/logical/vectorized_strings_and_search.py) |

[Planning provenance and earlier records](../history/roadmap.md#m16)
retain the original source, decisions and qualification limits. The checklists
above own current delivery; earlier plans do not add another execution sequence.
