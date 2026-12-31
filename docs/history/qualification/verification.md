# Verification and qualification: qualification history

[Archive index](README.md) · [Tests](../../../tests/README.md)

Formal checks, simulation, suite execution, CI costs and cross-domain qualification.

These records preserve their original dates, sources, failures and limits. They
do not define current interfaces or qualify later changes. Commands and then-open
work describe their recorded source; use the [task reference](../../../tasks/README.md)
and [test index](../../../tests/README.md) for current navigation.

## Native provisioning command timing — 2026-12-31

**Preparation consumed 82.3% to 82.6% of node time.** Across three fresh debug
launches the node spent 4.11–5.02 seconds preparing 53 mutations and
0.84–1.02 seconds committing them. Waiting for admission and taking
the submission lock together took less than 0.4 ms per installation.
The [native submission path](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/packages/zig/transit-core/src/growing.zig#L514-L550)
still validates the original request and conditionally appends each
accepted change. The measurements give no reason to expand concurrency
at admission.

**Installed comparison.** The [ordinary and diagnostic builds](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/tests/performance/README.md#time-native-provisioning-commands)
came from clean commit [`e3bb421c0`](https://github.com/spoke-sh/transit/tree/e3bb421c0b6580b7c812f3a68f6803678cc69d78).
Both reported that revision. Each ran six fresh installs and twelve
retained restarts on Linux x86-64, local ext4 on NVMe, CPUs 0–3,
Zig `0.17.0-dev.2267+48abf1a34`, ReleaseSafe and the pinned
`ci-experience` shell. The default profile kept synchronous durability
and Board enabled. OS caches were left warm between processes.
The ordinary collection ran first. Exclusive disk admission covered
each collection, with the other installed proof waiting for the lock.
All 38 ordinary and 37 diagnostic host samples showed one disk owner
and no competing compiler. All twelve drivers exited zero. Every restart
verified its retained identity and row. Each debug restart had zero
provisioning work spans.

The table gives mean milliseconds for each logging level. The last three
columns cover fresh launches. Readiness and the first verified
result were measured outside the server.

| Build / logging | Restart ready | Restart verified | Fresh ready | Fresh verified | Fresh provisioning |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ordinary / info | 1,556.04 | 1,860.14 | 13,388.06 | 13,739.40 | 7,207.91 |
| Ordinary / debug | 1,505.32 | 1,823.67 | 11,922.29 | 12,322.42 | 6,722.33 |
| Diagnostic / info | 1,514.82 | 1,820.15 | 12,387.71 | 12,691.85 | 6,760.91 |
| Diagnostic / debug | 1,463.95 | 1,777.99 | 12,291.29 | 12,595.66 | 7,192.25 |

At debug level the diagnostic build averaged 369 ms longer to fresh
readiness. At info level it averaged 1,000 ms shorter. Three starts per
level and the fixed order of builds do not isolate instrumentation cost
or establish a speedup.

**Command accounting.** All six fresh debug launches matched the
[earlier inventory](#fresh-provisioning-on-the-sdk-pin--2026-12-30)
of 53 submissions, 102 queries and 141 journal checkpoints. In the
three diagnostic debug launches each submission matched one client
request, one node handler, one engine attempt and one receipt. No
abandon, conflict, duplicate, timeout or lost record occurred in the
comparison. The supervisor and node clocks overlap. Read each group
separately. Entries are total milliseconds / mean milliseconds per
call, rounded only for display.

| Observation | Calls | 2-debug | 3-debug | 6-debug |
| --- | ---: | ---: | ---: | ---: |
| `native_submit` | 20 | 2,216.31 / 110.82 | 2,289.05 / 114.45 | 2,233.98 / 111.70 |
| `authorization_begin` | 16 | 1,582.52 / 98.91 | 1,643.22 / 102.70 | 2,359.00 / 147.44 |
| `authorization_advance` | 1 | 70.13 / 70.13 | 71.90 / 71.90 | 68.27 / 68.27 |
| `authorization_publish` | 16 | 1,132.39 / 70.77 | 1,135.37 / 70.96 | 1,442.91 / 90.18 |
| All submissions | 53 | 5,001.35 / 94.37 | 5,139.55 / 96.97 | 6,104.16 / 115.17 |
| Client request | 53 | 5,000.61 / 94.35 | 5,138.66 / 96.96 | 6,103.15 / 115.15 |
| Other submission time | 53 | 0.73907 / 0.01394 | 0.88959 / 0.01678 | 1.01500 / 0.01915 |
| Node handler | 53 | 4,989.51 / 94.14 | 5,125.83 / 96.71 | 6,092.04 / 114.94 |
| Lane admission | 53 | 0.26993 / 0.00509 | 0.32486 / 0.00613 | 0.27305 / 0.00515 |
| Decode and validation | 53 | 12.86 / 0.24 | 16.72 / 0.32 | 14.01 / 0.26 |
| Submission lock | 53 | 0.07003 / 0.00132 | 0.06530 / 0.00123 | 0.06714 / 0.00127 |
| Refresh | 53 | 0.34242 / 0.00646 | 0.47088 / 0.00888 | 0.38631 / 0.00729 |
| Authentication | 53 | 22.59 / 0.43 | 26.30 / 0.50 | 24.85 / 0.47 |
| Duplicate lookup | 53 | 0.00879 / 0.00017 | 0.01141 / 0.00022 | 0.01292 / 0.00024 |
| Preparation | 53 | 4,108.02 / 77.51 | 4,234.21 / 79.89 | 5,021.88 / 94.75 |
| Commit including append | 53 | 837.65 / 15.80 | 839.13 / 15.83 | 1,020.51 / 19.25 |
| Reply handling | 53 | 7.69695 / 0.14523 | 8.58824 / 0.16204 | 10.03 / 0.19 |
| Engine remainder | 53 | 0.00000 / 0.00000 | 0.00000 / 0.00000 | 0.00000 / 0.00000 |
| Handler remainder | 53 | 0.01128 / 0.00021 | 0.01043 / 0.00020 | 0.01035 / 0.00020 |

All three provisioning phases reconciled to the nanosecond. In run
order, their total times were 6,669.04, 6,795.35, 8,112.35 ms.
Time outside their immediate children was 11.46, 10.67, 12.87 ms.
Preparation includes [catalog mutation and page staging](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/packages/zig/transit-core/src/growing.zig#L433-L502)
and [flushing pages and blocks](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/packages/zig/transit-backend-local/src/PageStore.zig#L67-L74).
The last engine stage includes releasing the lock. Elapsed time cannot
identify individual file syncs, physical writes or provider attempts.

**Recovery control.** An initial installed fault test expected exactly
one timeout. The proxy held a reply across four client deadlines. The
first attempt committed and all four retries stopped at duplicate lookup.
The [corrected proof](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/tests/interfaces/installation/server_faults.py#L340-L399)
matched every retry to an independently observed byte-identical request
and receipt on the original node. The original case and the diagnostic
case both reached SQL readiness. A separate core test verified one
journal entry after an acknowledgement was lost. Synthetic controls for
eight conflicts, refusal, incomplete records and a full buffer establish
diagnostic behavior only.

**Next experiment.** Across the 16 authorization begins, preparation
took 1,317.49, 1,344.70, 1,965.60 ms.
Try staging the [change and optional registration](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/packages/zig/transit-core/src/growing_authorization.zig#L349-L369)
together with the caller sequence and receipt in the existing
[bounded catalog candidate](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/packages/zig/transit-core/src/catalog.zig#L379-L399)
for each begin. Keep one signed command, one journal transition and
one conditional append. Count pages staged, immutable batches and
time in `PageStore.finish` separately. Predict fewer intermediate pages
and lower preparation time per begin. Drop the change if staging does
not fall, cost moves into commit or fresh readiness does not improve.
Require the same grants, receipt identities, restart behavior and
recovered state. Check persisted identity and replay compatibility before
changing any root construction.

**Replay.** The [offline reader](https://github.com/spoke-sh/transit/blob/e3bb421c0b6580b7c812f3a68f6803678cc69d78/tests/performance/console/startup_review.py)
checked the source, empty diff, executable and helper hashes, logging
level, startup sequence, exits and transcript digests. Two passes per
collection produced byte-identical reports. A separate calculation
reconstructed each phase and all 159 timed command paths from the
private captures. The driver SHA-256 was
`e792765d5089aec482e3ab69ce28874bb90f9e0570494e144a53dfbc59f7b9c7` and the
additional diagnostic helper SHA-256 was
`a2358b15fd580dfbcb8acb1bd86fc1f1d72678e7af6601676fd41f7258b5b7a8`.
The reports retain individual helper hashes. Raw logs, trace identifiers
and installation state stay private.

| Artifact | Ordinary SHA-256 | Diagnostic SHA-256 |
| --- | ---: | ---: |
| ReleaseSafe binary | `3e1cd062bca964b5ca1e57651e4c29960f6be6b9374f6557490fcb1476e7d26a` | `edaf666e0ba1c982d9d08c959ff1f538ab0791d5daabdb9e15ce40067f45986b` |
| 1-info | `bc229d9d2157db5de0d6548274ce90cf075a9838fea7a8a504415d804eb315dd` | `b69033d59aeceeba81adb7c58ee81f4498e40713b92fc32914c2f51085889eaa` |
| 2-debug | `637742e868ab89538c31499274bd7b1d044a2b74f1f8cb440bd393a8ddc59e81` | `8906e646779ea69a6d57f44a7af3fce9243fff20b828f1221ab0a3631c268e03` |
| 3-debug | `ee59829dbf63625354b85c571c82ed1f8986f1115768ef507e426e947c086a84` | `835a424dc2aa19508f4ae571178d17b36e52c0f6da14e476717223e24363586f` |
| 4-info | `2deacb23a661457f64f1e707a2be6b2dbfe9c5dc32ea19027796d04de23a5a64` | `53d3b1c40b9e47e97afa03dfc15164e8c1fdd41735d410926084bc86a7fae6f7` |
| 5-info | `337c2a8738a9e0b261a8afa8c3795afa02bd120731edc745a0b56566d49fa8d3` | `9b6e5d1c2f95b2aa5db4f74afa4d88e4b3f3c281e591fba6851a8538836e6cdf` |
| 6-debug | `2154f1a7e15d8c6951d55b87dcec77d9cdc3c13d71ccfa4969443b1f1ceb1dfc` | `c32ebba324ab32fdf443b2f5a1e21de582b681d8298c14d7f0bcfde67dda601f` |
| Offline report | `5d58636be983310a19bcab0dc31be1e8dde5c7850ac11451a1d0c921d5dc1eb3` | `1be2a6430f6426de9ed162d7d5cd7488968321b21ca7623995613c44b402bca7` |

## Fresh provisioning on the SDK pin — 2026-12-30

**Command submissions accounted for about three quarters of provisioning.**
In each of three fresh debug launches, 53 calls to
[`Client.submit`](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/packages/zig/transit-client/src/root.zig#L426-L429)
took 5,034–5,041 ms. The 141 installation journal checkpoints took
1,483–1,524 ms. Every fresh info launch exceeded both startup limits in
the [original comparison](#console-qualification-on-the-sdk-pin--2026-12-30).
This diagnostic leaves all 46 misses open.

**Method.** The [collector and reader at `576b33651`](https://github.com/spoke-sh/transit/blob/576b3365187852fcdd53ec84c2d87d66af90096c/tests/performance/README.md#compare-fresh-provisioning-with-retained-starts)
used the clean [Transit source](https://github.com/spoke-sh/transit/tree/5b30b916a6a0466658e66dd11ecc94e404c2a212)
selected by the [SDK lock](https://github.com/spoke-sh/transit-sdks/blob/0f509bf29f1a9c1d0b4dd7d54720ad347515caaa/flake.lock).
The CLI matched the [verified ReleaseSafe executable](#core-and-installed-sql-on-the-sdk-pin--2026-12-30).
The review checked the source and binary revisions, empty diff, driver,
nine helpers, profile, process exits and transcript digests. Each
[installed run](../../../tests/performance/README.md#compare-fresh-provisioning-with-retained-starts)
used the pinned `ci-experience` shell, Zig `0.17.0-dev.2267+48abf1a34`,
Linux x86-64, CPUs 0–3 and local ext4 on NVMe. The original driver ran
with `--startup-default --startup-restarts 2`, adding `--startup-debug`
in one run per pair. Durability remained synchronous. The driver did
not evict OS caches between launches.

**Host activity.** Both collections held exclusive disk admission. In
the first, 64 host observations included an unrelated benchmark, builds
and other tests. The first fresh launch took 77,955 ms to reach readiness.
The failed attempt spent 31,063 ms in provisioning. The retry spent
another 10,721 ms there and succeeded. The comparison below uses a
separate collection.
The overlap alone cannot establish why the attempt failed.

The second collection ran from 18:21:52 to 18:23:53 UTC with 168 GiB
free at the start. All 38 host observations showed the collector's lock.
A background server remained active. No competing build, proof or
benchmark was observed. One-minute load at the headers ranged from
5.09 to 5.86. All 18 launches succeeded on the first attempt with no
reported telemetry loss. The [driver](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/performance/console/startup.py#L103-L131)
verified the empty read, a single changed row, retained `(1, 73)` and
unchanged installation, root, provisioning receipts and authorization
steps across both restarts.

**Second collection, in launch order.** Times are milliseconds. Each
restart column lists both observations. Readiness and first verified
result both start at launch. Provisioning is an internal phase.

| Pair / logging | Fresh ready | First result | Provisioning | Restart ready | Restart first result |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 / info | 12,668.92 | 12,990.91 | 7,581.84 | 1,468.61 / 1,560.02 | 1,759.77 / 1,892.61 |
| 1 / debug | 13,342.79 | 13,675.57 | 6,710.19 | 1,484.73 / 1,390.61 | 1,770.30 / 1,737.03 |
| 2 / debug | 11,840.76 | 12,184.39 | 6,729.43 | 1,398.15 / 1,752.71 | 1,706.78 / 2,062.35 |
| 2 / info | 11,824.62 | 12,144.99 | 6,722.81 | 1,446.18 / 1,542.94 | 1,756.41 / 1,834.81 |
| 3 / info | 12,256.49 | 12,554.41 | 7,123.27 | 1,462.94 / 1,415.85 | 1,772.43 / 1,772.70 |
| 3 / debug | 11,691.26 | 11,990.10 | 6,661.52 | 1,464.62 / 1,527.99 | 1,787.86 / 1,830.05 |

Retained provisioning took less than 0.01 ms each time. Each debug
restart recorded zero provisioning operations. The 32 work spans
elsewhere in each restart stayed separate. The debug launch in pair 1
spent 1,739 ms in Table readiness and 2,069 ms in SQL setup, so faster
provisioning alone did not predict faster readiness.

**Fresh debug provisioning.** Each column gives total exclusive
milliseconds and mean milliseconds per call. Every run had the same
counts and zero failed operations. The remainder includes time outside
the child spans. Rounding applies only to the displayed values.

| Operation | Calls | Pair 1 | Pair 2 | Pair 3 |
| --- | ---: | ---: | ---: | ---: |
| `native_submit` | 20 | 2,218.18 / 110.91 | 2,262.07 / 113.10 | 2,261.71 / 113.09 |
| `authorization_begin` | 16 | 1,612.11 / 100.76 | 1,565.26 / 97.83 | 1,570.75 / 98.17 |
| `journal_checkpoint` | 141 | 1,506.03 / 10.68 | 1,524.21 / 10.81 | 1,483.09 / 10.52 |
| `authorization_publish` | 16 | 1,140.67 / 71.29 | 1,143.34 / 71.46 | 1,135.95 / 71.00 |
| `authorization_query` | 49 | 86.71 / 1.77 | 83.81 / 1.71 | 71.61 / 1.46 |
| `authorization_advance` | 1 | 62.84 / 62.84 | 70.40 / 70.40 | 68.25 / 68.25 |
| `native_capabilities` | 53 | 71.19 / 1.34 | 68.81 / 1.30 | 60.08 / 1.13 |
| Remainder | — | 12.46 | 11.53 | 10.08 |

The four submission labels cover 20 ordinary commands, 16 authorization
begins, one advance and 16 publishes. Together they account for
75.02%, 74.91% and 75.61% of the phase. A second calculation joined
each phase to its descendant set in the raw transcripts and matched the
reader's counts, failures and times. The 296 provisioning spans were a
subset of 423 work spans per fresh debug launch. Counting the entire
attempt would instead charge 201 checkpoints and 27 ordinary submissions.

**Decision.** Measure the submission path first. The
[installation](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/apps/transit-cli/server/Installation.zig#L136-L176)
persists a signed request before dispatch and saves the receipt and
cleared pending state afterward. The client span includes waits. It
cannot separate admission, [preparation and journal append](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/packages/zig/transit-core/src/growing.zig#L493-L539)
or identify physical sync counts. The next measurement should split
those costs on the original request, including conflicts and retries.

One smaller candidate is visible in all three raw debug sequences.
All 16 authorization publishes per run were followed by a status query
and two consecutive checkpoints. The [query](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/apps/transit-cli/server/Installation.zig#L109-L123)
can advance the recorded position before `flush` records publication.
Test whether a verified published result at the exact receipt position
can persist both updates in one journal image. The prediction is 16
fewer checkpoints with unchanged submission counts and recovered identities.
Summing the first checkpoint of each pair gives 168 ms in run 2,
175 ms in run 3 and 168 ms in run 6.
That is too little to explain the 5,187 ms readiness gap. Reject the
change if the position fence, original pending request, authorization
or durable outcome changes across a crash or lost reply. No checkpoint
was removed or speedup measured here.

**Replay.** Both collections completed six fresh launches and twelve
restarts each. Two offline passes per collection produced byte-identical
reports. The raw captures remain private. Debug overhead, background
activity and the small sample count limit comparisons between runs.

| Artifact | First collection SHA-256 | Second collection SHA-256 |
| --- | --- | --- |
| 1-info | `7d16f701030dfe6f59a535718d3eadbb7c3c0fff5c06b7484e5fbdaa8e627f1c` | `c9be49d325a5b516a729ad12861e7f43205b27d3b0f1509193e513193beab8d9` |
| 2-debug | `e735d3ff108eb6af748e895a7fd26c47f44138eed8621bc358889e0982bca019` | `e4622795ac789f7862ab044e0fa5988accb98f1fa5b2a8e7283b004fd90b20cb` |
| 3-debug | `f294af7f11288975148b054fcb83522724e220bb89634f5c3ea47cf25614e377` | `ee2562a6552e9fcdce03dd4f9ba917903671f8d12b00e559fc67f1af325983b5` |
| 4-info | `0567d76c14115ddae8b70a47fea728b3166e04300025afd697dfa5c7cca265fc` | `46f860ee3b4760c7a00fa465026f80ac7eda99d8dffe7a19b1ed74894a7182b4` |
| 5-info | `41dcc7469b251519858cbce5ecf31e93ea1c720adc359e23381be44de29844df` | `1721373953cdd4b48ddb2c1c240eda078edbd7c4ad8ba7592ff1653a9e43a5c5` |
| 6-debug | `17907207350120c9773d61512fee2564960b4ec28b2d163bfbc70b605c8135b0` | `914e5696d455e544df48cd57296d80f09cae894e9eda1f52fa06c1600b8ac42d` |
| Report | `04430a231140d9a2fdc5359cf08ea3b889f3b77059111938600ece52237f76fb` | `c881f28b107746a4d4f4e342a86d3af21bbba0255462dd1160dd5c3ba0828f97` |

## Console qualification on the SDK pin — 2026-12-30

**G.1b remains open.** The [recovery checks](#core-and-installed-sql-on-the-sdk-pin--2026-12-30)
passed on [Transit `5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212)
with [SDK `0f509bf2`](https://github.com/spoke-sh/transit-sdks/blob/0f509bf29f1a9c1d0b4dd7d54720ad347515caaa/flake.lock).
The console completed all 70 comparisons and failed 46. The original
gate and the independent assessment of the saved transcripts both exited 1.

| Comparison | Passed | Over budget |
| --- | ---: | ---: |
| Startup | 2 | 2 |
| Statement classes | 3 | 9 |
| Individual statements | 15 | 35 |
| Resources | 4 | 0 |

**First failure.** Fresh readiness took 11,847.421 ms against 6,660.726 ms.
The first verified result took 12,162.388 ms against 6,894.529 ms. The
two restart medians passed at 1,604.975 and 1,915.501 ms respectively.
The fresh [server provisioning phase](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/apps/transit-cli/server/Server.zig#L231-L233)
alone took 6,705.73 ms. SQL setup took 1,591.68 ms and Table readiness
890.15 ms. These spans include waits. The info-level run cannot attribute
the delay to a particular write, sync or service call.

**Statement results.** The offline review used the pinned
[gate](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/performance/console/gate.py)
to extract each installation's medians in milliseconds. Each of the nine
failing classes and 35 failing individual cases was over its limit in all
five installations. The gate uses the highest installation median for
recurring cases and classes. It pools the five first reads for each cold
read comparison.

| Class | Run 0 | Run 1 | Run 2 | Run 3 | Run 4 | Limit |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Table warm read | 18 | 18 | 18 | 18 | 18 | 37.8 |
| Table refresh | 281 | 282 | 283 | 281 | 278 | 99.6 |
| Table write | 199 | 200 | 201 | 199 | 201 | 127.2 |
| Document warm read | 18 | 19 | 18 | 18 | 18 | 37.8 |
| Document refresh | 278 | 289 | 277 | 278 | 280 | 99.6 |
| Document write | 216 | 223 | 218 | 218 | 206 | 127.2 |
| KV read | 15 | 14 | 14 | 14 | 14 | 99.6 |
| KV write | 334 | 341 | 354 | 336 | 341 | 127.2 |
| Stream read | 445 | 446 | 444 | 448 | 447 | 170.4 |
| Stream write | 411 | 379 | 383 | 370 | 425 | 134.4 |
| Queue read | 301 | 299 | 307 | 298 | 305 | 162 |
| Queue write | 294 | 284 | 287 | 290 | 296 | 153.6 |

The individual misses covered ten Table, seven Document, four KV, five
Stream and nine Queue cases. Table INSERT reached 211 ms against 146.4 ms.
The first SELECT after INSERT reached 298 ms against 121.2 ms. Cold
Table and Document reads measured 215 and 258 ms against 121.2 ms.
The resource maxima were seven processes, 219 threads, 1,295,790,080
bytes of proportional set size and a growth ratio of 1.143.

**Execution and review.** On Linux x86-64 with Zig
`0.17.0-dev.2267+48abf1a34`,
`nix develop .#ci-experience --command just test console-latency-gate`
ran with synchronous durability and the checked-in budgets. The driver
selected CPUs 0–3 from 0–47. The host had 181 GiB free on local NVMe.
The [disk lock](../../../tests/runner/README.md#concurrent-local-disk-proofs)
reserved the measurement window after a 2.56 s launcher wait.
All 287 host samples under the gate's exclusive lock showed the other
storage lane waiting. No competing compilation, fault suite or benchmark
was observed. Background services remained active. One-minute load at
the six transcript headers ranged from 6.04 to 10.68.

Fresh startup and two retained restarts used new processes without
evicting OS caches. Each of five fresh statement installations shared
the node cache after bootstrap and completed 15 cycles, 795 timed
statements and 795 resource samples. The review matched the clean source
and binary revisions, empty source diff, ReleaseSafe executable, driver,
nine helpers and all six transcript digests. The executable matched the
[rebuilt SQL server](#core-and-installed-sql-on-the-sdk-pin--2026-12-30).

In the same shell,
`python3 -B tests/runner/launch.py tests/performance/console/gate.py --check-only --from-dir "$capture" --output "$review"`
produced a byte-identical report in a new directory. The private capture
retains every sample and comparison. The [older local failures](#pinned-table-recovery-runs--2026-12-21)
belong to a different pair. These observations establish neither a trend
nor the matched G.3 latency targets.

| Artifact | SHA-256 |
| --- | --- |
| Budgets | `d3fcbdc583e6e445d9c840aa7e51b91712597242aa28bc13e0b51d7fe8f3db67` |
| Console driver | `fb1223c2eca51603cb001bc388828a8c187935b952f925f9b29d23f0cc9890ac` |
| Startup | `e0d32506a56c7961c6198fbb3582f7aeb25a97fcb85511a76c50c32925e5e0b4` |
| Statements 0 | `3b2e47174354b3f7a1000b2d9fc9df97c9d007440d1b4fda5408945a3964230a` |
| Statements 1 | `58764ae532a1378a49b65d1cff28053bc818c15d00f927e9d5eb95d4bd49734c` |
| Statements 2 | `b8436a33b004389d31e4e17a6c2a9f40c475d800cda88e634203930ba4a559eb` |
| Statements 3 | `570276b85d3426be11bca8ac52fd503f3bbec2166e77a63e77520ec2fd42d9c1` |
| Statements 4 | `4b9e6932a0fa4d8526fd201842ca6de63f58ee58e35c2990a8f1d8f7bd7ce535` |
| Both reports | `66d6fb59e746a5d6b4948fa9fcd6d78ef9b3e10a674e639bf2a29bf61bf1fb52` |

## Core and installed SQL on the SDK pin — 2026-12-30

All 30 `core` tasks and all 30 installed SQL cases passed on
[Transit `5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212).
Only the third clean attempt completed the core lane.

**First attempt.** `nix develop --command just ci clean --lane core --work-root "$work"`
passed 29/30 tasks. The last task, `bindings::native`, failed
in the [growing authority fixture](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/interfaces/native/client_abi_growing.py)
during initialization. The node reported `ObjectProviderFailure` without
the provider status. The [run verifier](../../../tests/runner/capture.py)
rejected the incomplete lane.

**Capacity diagnostic.** On fresh local installations, the [pinned MinIO fixture](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/storage/providers/cold_storage.py)
returned HTTP 507 `XMinioStorageFull` on a small PUT with 2.57, 5.57,
9.95 and 12.90 GiB free. In each case the retained authority and client
binaries reproduced the initialization failure with 64 resident pages.
These probes establish a capacity failure on the same volume. The original
request's HTTP status remains unknown.

With 62.36 GiB available, the same PUT returned HTTP 200 and the original
authority initialized. A separate retry of `tests/interfaces/native/bindings.py`
through the pinned launcher with the five original binaries passed the
growing Station checks. It then failed with `AuthorityTimeout` during
`deliver()` in [the query schedule](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/interfaces/native/station_query_abi.py).
Another benchmark was active during the timeout. The cause and the
outcome of that delivery remain unknown.

**Partial coverage.** The review matched all six preparation and 30 task
logs to their recorded digests and checked the four complete nested reports.
The 74 fast checks included task coverage and a catalog of 105 invariants
and 75 classified bounds. All 18 contract checks and 49 package builds
passed. The native checks included 37 process kills each for native and
direct collection. These results cannot substitute for a complete lane.

**SQL interfaces.** `sql-wire-contracts` passed as task 15. In the
[saved SQL lane](#table-recovery-and-complete-storage-schedules--2026-12-25),
`sql-wire-gateway` ran the [types schedule](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/interfaces/sql_wire/gateway.py)
used by `sql-wire-types`. PostgreSQL and MySQL passed the text and binary
checks for values, aliases, typed empty results and NULLs, along with
the C clients and schema checks.

Separately, `nix develop --command just test server-sql-types` passed
30/30 cases. The [installed driver](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/interfaces/installation/server_sql_types.py)
checked the console, psql and MySQL against one copied ReleaseSafe
executable and reopened the local data after restart. The report matched
the clean source, lock and executable digest. This covers one task from
`installation-ui`.

| Artifact | SHA-256 |
| --- | --- |
| First core task results | `dcfc5dd8ebd48aa83d76aa30219c721b942eb677ce9a44e94afb16c67baca203` |
| Failed native task log | `3a4d45a7ab81d5cc39a3b522ec47e346332f88478538d4b77d8840d3b3328557` |
| MinIO | `46ae57b4d5a4530b2ef7e1a8f7d5d7a2aadbf90dec0e268224562bdcb0f51aef` |
| Installed SQL executable | `8837672a9f083cc0d3982d5e8552819a11137dfa29ff3640eed4ec84dd073ec3` |
| First installed SQL report | `ad125b2b16c8ae2364b53f30df6ddf09bf37114f77cf18ea1e573675db6a4813` |

**Repeat after loss of local artifacts.** The temporary work directory
disappeared during the second clean `core` attempt. That run is incomplete.
The earlier preparation, lane and SQL reports in that directory are no
longer available. Their digests above and in the
[first complete formal review](#table-routing-and-replay-on-the-sdk-pin--2026-12-29)
identify the original attempts. The retained binaries and the
[42-task storage and SQL pair](#table-recovery-and-complete-storage-schedules--2026-12-25)
survived separately.

The signed check passed again. The saved-run verifier reproduced the
[review report](#signed-table-recovery-on-the-sdk-pin--2026-12-29)
byte for byte. Repeating the [account observations](#sql-account-charges-on-the-sdk-pin--2026-12-30)
with the archived binaries reproduced their digest. A fresh installation
of the original executable passed all 30 SQL cases again.

Another clean `formal` run passed 15/15. The review of its retained copy
verified all 74 configurations and matched both replay files to their
original digests. The clean lanes used fresh clones and disk-backed test
data. The first series placed the Zig build cache in memory. The retained
repeats used the default disk cache.

**Complete core run.** The third attempt ran the full command in a fresh
checkout. The review matched all 30 tasks in order, including the SQL wire
contracts. The final `bindings::native` passed in 471.51 s, including growing
Station, query recovery and materialization. The run verifier checked
the retained lane and each nested report. All 74 fast checks, 18 contract
validators, native checks and 49 package builds passed in that attempt.
The review also checked the preparation phases, clean revision, lock,
profile digests and complete logs. Neither earlier attempt supplied a task.

A second `just test server-sql-types` build passed 30/30 again. Its
executable digest matched the prepared console build. Separately,
`nix develop --command just test local-data-collection` passed the Table
collection tests and the ReleaseSafe driver with 37 process kills.

| Retained repeat | SHA-256 |
| --- | --- |
| Installed SQL report on the original executable | `84cdfb6b7844ad01ad1be530f1fa44dd2b95be72b12df20a4b6ea775d7b7e91f` |
| Formal preparation | `bdfc548434f4aff045143de846da6fb5dcc5caa58b2718a23078adbc9659af98` |
| Formal task results | `c75963f58dbe588fbb5577aa18e03221d27df7629c899f820d5d7f49ac9cb8b1` |
| Write lifecycle evidence | `cb23fff6b2750329a40a87ec252b180ea096647b6666dc9feb4f07ccc796595d` |
| Zig adapter | `67355999f41414c676d31177adec1684401c2b52547859672f44bf3454433444` |
| Lifecycle and token replay results | `1738c4b92486a3642c5fb385a905255467c2cbe6b79eaec5b848fac60e95cbab` |
| Core preparation | `85a41d26928fad0acbc8d92744a02c5200cb0c6caeee83e8d77cdd4bbba1fcb0` |
| Core task results | `f1a8ea0723a1f64bbf13ffbcaf8806815af63eb8df14e5db3617bf34213c28ac` |
| Contract report | `63f95c00d285b9ff736475cbff096df2e3df77ef3af0f29fc8feb6eca2f048bf` |
| Rebuilt executable | `7f9f314ceede8ea1a5e2de41f0868562f3dccb0e685fbb43ed1d0ac76a521f8e` |
| Rebuilt server SQL report | `4cb130c56923d2d0e532d80a5318576bb7b5645f0a5c4c6e0891a674ff30df8f` |
| Local data collection log | `148192ff1b94d78240ff5819d06e5af246cb8575a2300602b18d2a1fa5ff0fc3` |

**Recovery coverage.** The [installed SDKs](#installed-sdks-on-the-storage-recovery-build--2026-12-29)
used this Transit source. The five [G.1b groups](../../roadmap/06-streams-queues-and-durable-runtime.md#g1b-acceptance)
below rely on the [verified storage and SQL tasks](#table-recovery-and-complete-storage-schedules--2026-12-25).
The SDK suites cover their own client operations. The console regression
gate remains a separate requirement for closure.

| Group | Evidence on `5b30b916a` |
| --- | --- |
| Competing owners | The [four admission orders](#table-routing-and-replay-on-the-sdk-pin--2026-12-29) each produced a single winner and preserved both accounts' histories. |
| Process loss | Each of INSERT and reset ran through eight interruption points. Only `before` and `partial` lacked a recovered decision before retry. The three [lost-reply histories](#signed-table-recovery-on-the-sdk-pin--2026-12-29) preserved the later insert. |
| Coverage and retention | Checkpoints 4, 11 and 18 covered the decision at 7 and reset at 14. The 65-entry inventory survived collection and name reuse. Three damaged histories refused to open. |
| Authorization and capacity | Both grant revocations blocked all four buffered responses. Three account limits and both last-slot orders ran. Resident peaks for one and 67 partitions were 555,449 and 566,089 bytes against a 268,435,456-byte limit. |
| Decision count | All 33 submissions matched their own expected actions and counts. Each caller recorded 11 Table appends, zero foreground Catalog appends and zero retry appends. The [SQL charge checks](#sql-account-charges-on-the-sdk-pin--2026-12-30) accounted for the unrelated CREATE separately. |

## SQL account charges on the SDK pin — 2026-12-30

Each ordinary and parameterized SQL history charged 11 Table writes
exactly once, including the recorded duplicate-key rejection. The
[original summaries](#signed-table-recovery-on-the-sdk-pin--2026-12-29)
preserve decisions and WAL counts but omit the numeric usage samples.
Two fresh runs on [the same source](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212)
checked the totals separately.

1. `nix develop .#sql-wire --command zig build test-sql-table-decisions -Doptimize=ReleaseSafe --verbose`
   passed both schedules.
2. The same shell repeated the logged `gateway.py` invocation with its
   seven executable arguments and `sessions-decisions`. An external
   Python profile callback read the [driver's](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/interfaces/sql_sessions/decisions.py)
   completed trace at function return, after owner shutdown. It matched
   the [inspection events](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/storage/local/token_contention_node.zig)
   by account and token to receipt budgets. All 38 ordinary and 39
   parameterized observations matched the expected cumulative usage.

| Observation | Operations | Charged bytes | Pending |
| --- | ---: | ---: | ---: |
| Initial CREATE complete | 1 | 4,608 | 0 |
| After the 11 lost replies, before the control CREATE | 12 | 55,296 | 0 |
| Control settled after restart, throughout retries and conflicts | 13 | 59,904 | 0 |

Each Table binding reserved 4,608 bytes. Retrying the rejected INSERT
after deleting the conflicting key left the usage unchanged. Both runs
matched the original actions, counts, positions, live rows, reply losses
and phase counters. Each fresh installation had its own data-operation
IDs. The focused binaries differed from the original SQL build and
were identical across the two focused runs.

| Focused artifact | SHA-256 |
| --- | --- |
| Node | `b5cb2c2a333bfc4ee844cc87ada3e6449a0c88efe4cc3827572e7e6316d381c4` |
| Gateway | `05619746f1a73e97df1abac233266ab854ca6cf74fcd76766687bf5ee3bb4bba` |
| Numeric observations | `8d03dbadf23f57d00dcad2481fe2a9e1a677e4298b46a964a9573061d54042b1` |

## Table routing and replay on the SDK pin — 2026-12-29

The clean `formal` lane passed 15/15 tasks on
[Transit `5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212).
The first `nix develop --command just ci clean --lane formal --work-root "$work"`
ended with status 143 after 12 tasks, during the write lifecycle model.
Its record is incomplete. A fresh clone ran the entire lane. The review
matched the revision, clean tree, [lock](#installed-sdks-on-the-storage-recovery-build--2026-12-29),
preparation logs and task order to the pinned inventory.
`nix develop --command python3 -B tests/runner/capture.py "$run"`
verified the complete run and its artifacts.

The [write lifecycle driver](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/verification/models/write_lifecycle_model.py)
exhausted 41 finite safety profiles and three conditional progress checks.
All 30 removed-guard controls produced the expected violations. The review
matched the 74 configurations by name and digest, checked the state counts
and read each counterexample from `Init`. See the [repeat](#core-and-installed-sql-on-the-sdk-pin--2026-12-30)
for the retained configurations, traces and replay results.

The Zig adapter replayed nine split routing traces, six other in-memory
histories and six disk histories. The process kills covered the intervals
before append, after durable append and during index rebuild. Separate
replays covered 14 lifecycle, five token and four Table reset cases.
The three [combined routing controls](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/verification/models/WriteRouting.tla)
below ran only in the model. [Storage run I](#table-recovery-and-complete-storage-schedules--2026-12-25)
tested the corresponding behavior on installed owners. Neither check
establishes correspondence for every model transition.

| Control | Installed observation |
| --- | --- |
| `CheckOrder` | All four races returned account 61's IDs 1–17 across three pages and ten pending IDs across two. Account 62 had only ID 1 and no pending work. The two Tables could share a local log position. |
| `CheckReady` | Recovery refused to open with a missing index object, a digest mismatch or missing WAL history. Restoring the evidence recovered the winner. |
| `CheckSerialization` | Both Table/Queue orders and both Table/Table orders yielded one decision each. Only Queue first used the Catalog log. Each retry added zero decisions. |

| Artifact | SHA-256 |
| --- | --- |
| Clean preparation | `4265b6c8948f6e6d9a455ccdc8d1ff2ed6d7b2a7a6c19d332ce2fc68548217ce` |
| Formal task results | `7fd711db0945ed76185bf11a0eefa0ad5a435c0503f556df64babd394dd409b2` |
| Write lifecycle evidence | `2da4596060f01df7d3a53e68d80e5a2d03e900d94f8ed02fa0c93dd87061c4ca` |
| Zig adapter | `60ed35ac4a92a027071ad4552e7dbad915822ea4fb4ca4e84eebddfe6f78a040` |
| Routing replay results | `3287d575bb09931688203a52c9bf29e7642dbd5573c6eda2050d9220c7f6284e` |

## Signed Table recovery on the SDK pin — 2026-12-29

Did the three [Table callers](../../handbook/reference/callers.md#recovering-a-table-write)
recover the original decisions on the source used by the [installed SDKs](#installed-sdks-on-the-storage-recovery-build--2026-12-29)?
All three recovered their 11 outcomes without another Table decision.
The [Transit source](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212)
and [SDK lock](https://github.com/spoke-sh/transit-sdks/blob/0f509bf29f1a9c1d0b4dd7d54720ad347515caaa/flake.lock)
matched the version, definition and lock digests recorded below.

In a clean, detached Transit checkout,
`nix develop --command just contract::direct-table-check` reproduced
the schema and signed fixtures byte for byte. The [Catalog task](../../../tasks/test.just)
in [storage run I](#table-recovery-and-complete-storage-schedules--2026-12-25)
passed 19/19 tests matching `client token`. The [combined INSERT test](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/packages/zig/transit-catalog/src/DirectClientToken.zig)
verified the signature, key digest, fingerprint and restored intent.
Account operation 31 and data operation 12 used partition 9 at
`next_lsn` 11. The client accepted committed and `duplicate_key` results
and rejected changed content, missing receipt fields, inconsistent
positions and incompatible saved definitions. The split binding remained
a separate control.

The [review checkout](https://github.com/spoke-sh/transit/commit/e2b839ef3473ffc3157bd67b814842e70c7521df)
ran the [saved-run verifier](../../../tests/storage/README.md#verify-saved-table-recovery-runs)
with the full Transit revision on I and its matching SQL run. Only the
verifier identity differed from the original report. The 34 storage
and eight SQL tasks included the same 31 Table records, 22 Station cases
and 22 Exchange phases. This review reused the original installations'
captured results. It added no storage or SQL lane execution.

In the [signed schedule](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/storage/tables/token_decisions.py),
the second reply was lost. The driver checked 11 charges, the exact
binding byte total and zero pending work before and after reopen.
The [ordinary and parameterized SQL schedules](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/interfaces/sql_sessions/decisions.py)
each lost 11 replies. All three histories matched the expected actions,
counts, duplicate-key rejection and live row totals. Retrying the DELETE
returned the original counts and left the reinserted value 99 intact.
Each installation ended with three live rows.

| Caller | Account operation IDs | Table `next_lsn` | Submission appends | Recovery appends | Retry appends |
| --- | --- | --- | ---: | ---: | ---: |
| Signed direct | 1–11 | 3–13 | 11 | 0 | 0 |
| Ordinary SQL | 2–12 | 2–12 | 11 | 8 | 0 |
| Parameterized SQL | 2–12 | 2–12 | 11 | 8 | 0 |

Each submission interval had zero foreground Catalog appends. Each SQL
recovery window included control and internal metadata, one unrelated
CREATE settlement and zero background Table settlements. Append counts
do not measure physical syncs or immutable publications.

| Artifact | SHA-256 |
| --- | --- |
| Direct Table schema | `76f461b215b82eefeb51d3a8e307584881e4825bf2143aef79f99af02f1f1a3f` |
| Split binding | `a42c6cc62c3d086a94376f776e57127619a8b1c99c1c4958ad37227d3d139be4` |
| Combined INSERT | `1a03601de602d21addd07e29ceda0c5f68c66f6800c3f037dc005bf72a08df1f` |
| Rechecked I and SQL report | `bfc416a8cd60be65fb318b88704763edf9631daa677e8cdcf2c778d19da8f60d` |

## Installed SDKs on the storage recovery build — 2026-12-29

Both native client builds reopened the original signed operations on
the same source that passed the [storage and SQL schedules](#table-recovery-and-complete-storage-schedules--2026-12-25).
All four installed [SDK](../../handbook/reference/sdks.md) suites passed.
[SDK #8](https://github.com/spoke-sh/transit-sdks/pull/8) pins
[Transit `5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212).
The [SDK candidate](https://github.com/spoke-sh/transit-sdks/commit/4046fd7e6d4761a3153cd77d4af20b911210ad9f),
its test merge `9c6bd45b3cbb0dec8890a12cfa8b3d59046613b8` and
[merged SDK `0f509bf2`](https://github.com/spoke-sh/transit-sdks/commit/0f509bf29f1a9c1d0b4dd7d54720ad347515caaa)
shared Git tree
`3b54ec0bdb5036d4071f1b7e38a9024de9ef176f`. Both repositories used
version `0.0.1` and definition
`c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908`.

**Source and preparation.** After `nix flake update transit`, both
revisions in the [SDK lock](https://github.com/spoke-sh/transit-sdks/blob/4046fd7e6d4761a3153cd77d4af20b911210ad9f/flake.lock)
matched the Transit commit. Hashing its unpacked Git archive with
`nix hash path` reproduced `sha256-dPIFQnGWQCLvWhd4Rjw4q5urban7e91IZL9H73YUI7g=`.
In a fresh checkout without `upstream/` or `SDK_TRANSIT_REVISION`,
`nix develop --command just prepare` fetched that exact clean commit.
Local pnpm warned that the two native Node host binaries were absent
during workspace setup. Preparation and `nix develop --command just ci::checks`
passed, including 100 version and dependency pins, the 16-scenario catalog,
generated contracts and Node validators.

**Signed operations.** The two copies of [`sdk-operations-v1.json`](https://github.com/spoke-sh/transit-sdks/blob/4046fd7e6d4761a3153cd77d4af20b911210ad9f/tests/sdk/sdk-operations-v1.json)
matched byte for byte. In the SDK shell, `zig build test-operation-fixture -Doptimize=ReleaseSafe -Dsdk-examples=false`
passed in `upstream/`. The local run exported, unpacked and imported all
four [native bundles](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/harness/native_artifacts.py)
using `CI_NATIVE_BUNDLE_DIR` for import. With each profile's `libtransit_client.so`,
`python3 -B tests/runner/launch.py tests/sdk/client_abi_growing.py "$library"`
verified exact preparation, export, restore and re-export for
`growing_command` and `growing_query`. Both profiles rejected missing
and foreign definitions independently in the saved envelope and signed body.

| Input | SHA-256 |
| --- | --- |
| SDK lock | `301fc17bfb3b88c14843d405cfe5034823960b28a829e4252134842c2c897efe` |
| Transit lock | `f2a54112f10ddbb20633fdb012197aa091ba647992c4ce58adfea351595fe6e3` |
| Signed fixture | `32e7bf00e57706e9af2b1a38c68f9611a7ccc894d9d7cc30013d65e57c181e0a` |
| Native source | `94f6d9587b6ebe22c5db73381d7c7a906831426ac872460160283cc49da716f9` |

**Installed checks.** All nine jobs in the [PR run](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783)
checked out the test merge and passed. The [workflow](https://github.com/spoke-sh/transit-sdks/blob/4046fd7e6d4761a3153cd77d4af20b911210ad9f/.github/workflows/ci.yml)
built the same four profiles as the local run with Zig
`0.17.0-dev.2267+48abf1a34`, target `x86_64-linux.5.10...7.2-gnu.2.42`
and baseline CPU. Each build used its own archives. The [checks job](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783/job/162799069312)
passed `just ci::checks`. The four [installed recipes](https://github.com/spoke-sh/transit-sdks/blob/4046fd7e6d4761a3153cd77d4af20b911210ad9f/tasks/ci.just)
ran with the hosted bundles and the original deadlines.

| Bundle | Local tar.gz SHA-256 | PR tar.gz SHA-256 |
| --- | --- | --- |
| clients-Debug | `2735fa973fba0b267debfa6296030ea7cbb572009ad19885c582e04cefab4ff3` | `ffb5055af1e322da0d654b8a3dedf4cbd02059821f0b12a50e78c2df9685d56a` |
| clients-ReleaseSafe | `5e99efc4fe39721a8f3d4cc4f3b03ceb88cbe0a5dcc10ad02917261ce465d19d` | `7e93b93b4ec44b8c4ebe83dec34812947401b4fe3cecf1b9faf4a9454aa6217e` |
| authority-Debug | `eb5e5f28957c82837dd22be63c3816fd738a88711dd770ed6b9913dc2c1cdf8f` | `68398cd518c13f9364971bdf58f7ab78691bec66f3abc399069636cee86dfbe9` |
| authority-ReleaseSafe | `fc0c064a6f07c94bb621b34926f5ed61c5a1aa5c6a8909417d3f8e0de04e0802` | `295335db369cb54362b5f41bbb07551fe70cc92205c6bf90939bb19fc4122f02` |

| Installed job | Scope | Phases | Imports | Evidence ZIP SHA-256 |
| --- | --- | ---: | ---: | --- |
| [`just ci::sdks-conformance`](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783/job/162799069298) | Native ABI, logical types, interop, connectors and Zig | 116 | 16 | `427127de828f83be6519f6bec21a6f6d1fe6f42bb3e7eafbba6ceab8c36f5a72` |
| [`just ci::sdks-scripting`](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783/job/162799069306) | Python, Node and Ruby | 146 | 22 | `b09a8971dff011939a9e4cd0ad91cfa3f53299e289298c1fa1613be875601b82` |
| [`just ci::sdks-systems`](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783/job/162799069278) | Rust, Go and C/C++ | 146 | 16 | `7f2debec763fb7f6c16e99502fd73c7a7c1a16739882daece0234887447b73b2` |
| [`just ci::sdks-managed`](https://github.com/spoke-sh/transit-sdks/actions/runs/52606286783/job/162799069299) | Java, .NET and BEAM | 171 | 18 | `379a92099198965679922d6bd0dfbd5a6e8aa9026a1b17ba9c28451619489aad` |

All eight hosted ZIPs matched GitHub's SHA-256 digests. In each build,
the sizes and hashes of all 30 files matched the native manifests. The
four evidence archives identified clean SDK and Transit sources with the
expected locks. All 579 recorded phases completed successfully. Each of
the 72 import records matched its hosted export, including source,
definition, family, compiler, target, profile and every file digest.

These results cover the exercised consumer surfaces on this pair.
The [Table recovery procedure](../../handbook/reference/callers.md#recovering-a-table-write)
relies on separate direct and SQL checks for receipts and reset counts.
The SDK run establishes neither four-caller `TRUNCATE` coverage nor
console latency. It does not qualify other revisions or a release.

## Table recovery and complete storage schedules — 2026-12-25

Can a [caller recover a Table write](../../handbook/reference/callers.md#recovering-a-table-write)
on a build that also passes the complete Station and Exchange schedules?
On [Transit `5b30b916a`](https://github.com/spoke-sh/transit/commit/5b30b916a6a0466658e66dd11ecc94e404c2a212)
one clean storage run and the matching SQL run passed all 42 tasks.
The [independent review](../../../tests/storage/README.md#verify-saved-table-recovery-runs)
accepted this pair and rejected each of the eight incomplete attempts below.

Each invocation of `nix develop --command just ci clean --lane "$lane" --work-root "$work"`
used a fresh checkout on local disk. We ran our lanes sequentially, with
`TRANSIT_STATION_TRANSACTION_CASES` and `TRANSIT_STATION_TRANSACTION_BASELINE`
unset. Other builds and disk tests ran on this host. The [runner lock](../../../tests/runner/README.md#concurrent-local-disk-proofs)
coordinates participating drivers across checkouts. It cannot establish
an idle host or attribute a timeout to another job.

**Original source.** On [`7ba7b8941`](https://github.com/spoke-sh/transit/commit/7ba7b89415272dd81f3b55e43b773d5e17735696),
[attempts A and B](#merged-settings-build-and-table-recovery--2026-12-23)
stopped at Station and Exchange respectively. On December 23–24 UTC
two more storage runs (C and D) each passed 15/34 tasks. Scenario 4 of
[transactional Query](../../../tests/query/execution/query_transactional.py)
exceeded the 180-second subprocess limit both times. The driver removed
its session directories. The last job and its outcome are unknown.
Another checkout ran `local-catalog` during both failures. C recorded
an earlier 89.28 s shared lock wait. In D a separate observer could not
acquire the exclusive lock within 15 s at Query startup.

Between C and D, a separate diagnostic checkout used C's Transit and
Query host binaries with exclusive admission and timing on stderr.
The first timing probe failed to compile. After correction,
`nix develop --command just test::query-transactional` passed both
sessions. In scenario 4, submissions of jobs 401–403 finished by
53.631 s. Terminal observations arrived at 97.512, 114.848 and
133.051 s. Rows arrived by 138.017 s. Open and page access were denied
after revocation and the restored open succeeded at 140.819 s.
This diagnostic cannot settle the original jobs.

**New source.** On December 24–25 UTC, the [updated launcher](https://github.com/spoke-sh/transit/blob/5b30b916a6a0466658e66dd11ecc94e404c2a212/tests/runner/physical_disk.py)
requested exclusive access before the Query, Exchange and Station drivers
started their timers. Both sources use the same task inventory, runtime,
definition `c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908`
and flake lock SHA-256 `f2a54112f10ddbb20633fdb012197aa091ba647992c4ce58adfea351595fe6e3`.
Deadlines, synchronous writes, memory bounds and fixture workloads stayed
fixed.

| Clean lane in execution order | Passed | Observation |
| --- | ---: | --- |
| `storage-query` E | 28/34 | All 22 Station cases and 22 Exchange phases passed. `native-blocks` stopped at initialization with `ObjectProviderFailure`. |
| `interfaces-sql` | 8/8 | Installed SET completion over TLS, both lost-reply schedules, reset and transactions passed. |
| `storage-query` F | 16/34 | Query waited 519.84 s for the lock and passed. Exchange waited 175.12 s and failed in `retention-prepare` with `AuthorityTimeout`. |
| `storage-query` G | 16/34 | Query waited 1,789.13 s and passed. Both Exchange collections completed. Growth exceeded 3,600 s. |
| `storage-query` H | 15/34 | With CPU affinity restricted to 18–23, Query scenario 1 returned `AuthorityUnavailable`. |
| `storage-query` I | 34/34 | On default CPU affinity, Query, Exchange, Station, native blocks and the final catalog task passed in one checkout. |

**Failure boundaries.** A fresh diagnostic initialization with E's
node and the pinned MinIO returned HTTP 507 `XMinioStorageFull` on PUT.
After disk space became available, the unmodified [native block proof](../../../tests/storage/providers/block_native.py)
passed on a fresh installation with that node, including lost reply,
exact retry, restart, corrupt and missing reads and revocation during I/O.
The original failure recorded no provider status.

In F the last recorded [Stream declaration](../../../tests/catalog/exchange_storage.zig)
`log_operation` took 6.809 s at the node. The client had a 5 s request
budget. The proxy reported a broken pipe. HTTP 200 at the node cannot
establish what the caller received or settle the original operation.
On a fresh installation with F's three binaries, exclusive admission and
a timed proxy, all nine `log_operation` calls took 107–267 ms each and
preparation passed. The separate collection mark then exceeded its
1,800 s budget.

In G the [growth driver](../../../tests/storage/exchange_capture.py)
reported all 256 request chunks and 225 attempts to recover from `AuthorityTimeout`
using original identities. Six timeout observations followed chunk 256.
The final growth file was absent. Neither the request seal nor the
response coverage can be inferred from the chunk count. The
[compaction qualification](storage.md#clean-checkout-results-for-the-compaction-tests)
used a different source and cannot complete this schedule.

In H the worker recorded a step receipt, but the helper identified
no completed scenario. Both sessions passed on a new installation
using H's three binaries and the unmodified Query driver with default
CPU affinity. The cause remains unknown. The focused runs and timing
probes contributed no tasks to the passing pair.

**Independent review.** The clean [verifier](https://github.com/spoke-sh/transit/commit/d3f90bd78a427d7f0e15b6f33ff58619e5a7f161)
`d3f90bd78` ran the [saved-run command](../../../tests/storage/README.md#verify-saved-table-recovery-runs)
with `--revision` set to each full tested commit. It paired each storage
attempt separately with its source's complete SQL run. The earlier SQL
artifacts matched the original digests. Reports A–H each exited 1,
identified the failed task and retained all 28 direct and three SQL
records. Among A–D only A had complete Exchange evidence. None completed
Station. E retained both schedules. F and G contributed no Exchange
evidence. H stopped before either task.

The report for I and SQL exited 0. The [31 Table records](../../roadmap/06-streams-queues-and-durable-runtime.md#merged-build-acceptance)
included both actions at all eight WAL interruption points. The retention
decision at 7 and reset at 14 fell between checkpoints 4, 11 and 18.
Ordinary and parameterized SQL each recovered 11 original results. The reset retry
returned the original two matched and two changed rows and preserved
the later row `[3]`.

All 22 Station cases passed in order, including `timers_pool`, `services`
and `server_services`, with the original bindings unchanged. All 22
Exchange phases completed with zero live bytes and a maximum reported
peak of 26,728,768 bytes. The two collections reclaimed 175 and 467
objects. The installed driver verified removal of one expired segment
and retention of both held segments.

Raw logs, retained installations, binaries and reports remain private.
Each report includes preparation, run, task and log digests.
These checks cannot qualify the SDKs, other revisions, the formal or
core lanes or console latency.

| Local artifact | SHA-256 |
| --- | --- |
| A and matching SQL report | `cf020cecf39deaacaab1b5a9e8fbe2298e5c7f22a96fe30683e8b5edbfa0c24e` |
| B and matching SQL report | `575db417cd41bba199eb052bfd30d0c2a9cc69ab75179175e600fd66ca98b29b` |
| C and matching SQL report | `c74e99557113c70f5e44768bda18fb871e91c069aa36ba9d3b412de739f0e384` |
| D and matching SQL report | `f0cb006a720fdf357d40fc8fb61c7f413d105f926c9fffc5d85d432f7e69abdc` |
| E and matching SQL report | `4eb383b7fc52a2fa1237b3f9a1200cdeabd7b703ba750b83465c5f23559ae2b6` |
| F and matching SQL report | `00931a3c1c20bcf58b4e89a0eda19cfb1f36a8a9fe94314847221345e95a52e1` |
| G and matching SQL report | `b21320922d0ca75bcca9a5089e3dc8ade34c4ee70dfeee393676fc3f3f45ba9d` |
| H and matching SQL report | `ff0c051ee83daa9430197a0cf93990be16af024bf2ff3ef38cfebb4e72ca458b` |
| I and matching SQL report | `381d5ff9ae4298e88c7dd5980f755543984b7fc0da6db68acae6f7dfe42af438` |
| Query scenario 4 diagnostic | `6e249bc0e734ad073ec53dff2defc78c8a512a557a64c781ea5dc0d5991275cd` |
| MinIO initialization diagnostic | `3871f977b3e996cb75e509592db4a8c09593878116f01eaf85587123b4bd7c8f` |
| Native block repeat | `099abf259b9ca04a938f5357b0c8d36a35769a4eeec751ba1e4858aed0707530` |
| Exchange retention diagnostic | `b934415851d868d37b73d8234dac2cafcd8842595b751102370d5e1fb805f9f6` |
| G growth stderr | `fd8be9c3cadc483003494e8d53133d8d0e4d55e72482917215660f4aae9d6281` |
| Direct Table log in the passing pair | `549e715dbb76ddf0d08f7d8a3f45679e9a3a31af3e1b0037e56dfa651b5dc724` |
| Exchange log in the passing pair | `b7bc7cecc07c001c77f0aaa8c6db262a4e2a236a29713e392758d715d03c01f3` |
| Station log in the passing pair | `7b7bddb3c2298392ea5c6455c7591a30ac70923f447c6adc115436deab350e14` |
| SQL sessions log in the passing pair | `47e54ecdc9412e30ea25b919e0e0a6f1cbd883f6d8d1209d6cf112a6f1cb140b` |

## Merged settings build and Table recovery — 2026-12-23

Can a [caller recover a Table write](../../handbook/reference/callers.md#recovering-a-table-write)
after losing its reply, including when another write has since repopulated
a cleared Table? All 31 [expected records](../../roadmap/06-streams-queues-and-durable-runtime.md#merged-build-acceptance)
matched on [Transit `7ba7b8941`](https://github.com/spoke-sh/transit/commit/7ba7b89415272dd81f3b55e43b773d5e17735696).
Neither storage run completed. The [SDK lock](https://github.com/spoke-sh/transit-sdks/blob/ac87b2a2047081454de0cd865a1c733d6828f804/flake.lock)
still selected `3aa8d583ca6b619bbf40619f6c4622dac291bf83`.

The clean candidate after [#517](https://github.com/spoke-sh/transit/pull/517)
used definition `c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908`
and flake lock SHA-256 `f2a54112f10ddbb20633fdb012197aa091ba647992c4ce58adfea351595fe6e3`.
From December 22 to 23 UTC, each invocation of
`nix develop --command just ci clean --lane "$lane" --work-root "$work"`
made a fresh checkout on local disk. Runs were sequential. Other work
was visible on the host during parts of the runs. These observations
cannot attribute either failure to host load or establish latency.

| Lane in execution order | Passed | Observation |
| --- | ---: | --- |
| `storage-query` A | 19/34 | Query scenario 4 and Exchange passed. Task 20, `station-transaction`, hit the 180-second subprocess deadline in [`timers_pool`](../../../tests/runtime/station/transactional.py). |
| `interfaces-sql` | 8/8 | [Installed SET completion](../../../tests/interfaces/sql_sessions/native.py) over TLS, session recovery and the transaction task passed. |
| `storage-query` B | 16/34 | Query scenario 4 passed. In task 17, `exchange-storage`, retention passed and [lifecycle setup](../../../tests/storage/exchange_capture.py) returned `AuthorityTimeout` before the 600-second phase limit. Station did not run. |

**Direct recovery.** In each completed `direct-table-service` task, four
contention orders, six capacity and authorization cases and the signed
11-decision history matched. Both INSERT and TRUNCATE covered all eight
WAL interruptions. Only `before` and `partial` lacked a decision at reopen.
Each case ended with one Table decision and zero retry appends. One
retention history per run placed decision 7 and reset 14 among checkpoints
4, 11 and 18. The cleared observations, collection epochs 3 and 5, name
reuse and the 65-entry inventory matched.

**SQL recovery.** Ordinary and parameterized submissions each recovered
11 original outcomes after 11 lost replies, including the duplicate-key
rejection. Each settled one unrelated CREATE with zero foreground Catalog
or retry appends. The [reset schedule](../../../tests/interfaces/sql_sessions/truncate.py)
recorded 13 charges, three stale rejections, denial at publication and
disclosure, one lost reply and recovery of the original two matched and
two changed rows. The retained cuts returned two and zero rows. The new
row `[3]` survived. The stale handle was rejected. Native SQL, PostgreSQL,
MySQL and console checks passed. The reset summary identified all seven
binary roles. The node and gateway matched both SQL decision runs.

**Diagnostics.** Between SQL and run B, the [installed driver](../../../tests/storage/tables/direct_table_service.py)
ran with `TRANSIT_STATION_TRANSACTION_CASES=timers_pool` in
`station-transaction` mode on a fresh installation. It used the same
authority, caller and server binaries from A and the same 180-second
deadline. The selected case passed with `complete=false`. The failed
full run did not identify the last completed timer or pool step.

In B the proxy logged a broken pipe while writing a response. Similar
disconnects occurred during the successful Exchange task in A. The logs
cannot identify which operation timed out or its durable outcome. On a
fresh installation the same driver in `exchange-lifecycle-gc` mode passed
with B's authority, caller and Exchange binaries and unchanged deadlines.
Collection reported 462 reclaimed objects. Physical inspection confirmed
removal of one expired segment and retention of both held segments.
Neither focused check completes a failed task.

**Independent review.** The [saved-run command](../../../tests/storage/README.md#verify-saved-table-recovery-runs)
on clean verifier `c4b8ebf7aff3c218e406b95a3607c97d50b287c1`
used `--revision 7ba7b89415272dd81f3b55e43b773d5e17735696`.
Pairing each storage directory separately with the same SQL directory
returned exit 1 in both cases. Each report lists 20 direct and two SQL
recovery records plus eight direct and one SQL reset records. Omitting
`--revision` rejected both inputs to the first report before accepting any
records. The reports check saved evidence for consistency. They cannot
establish physical WAL history independently, fill gaps on the
[earlier pin](#pinned-table-recovery-runs--2026-12-21) or qualify the
SDKs, formal and core lanes or console latency on this build.

The original task logs, reports and failed installations remain private.
Each report includes the preparation, run metadata, task result and log
digests along with the recorded binary identities.

| Local artifact | SHA-256 |
| --- | --- |
| A direct Table log | `42801beed3af1301793c314d7c082c7d138753146ca970587e1179203394b380` |
| A Station failure | `cffe0406e5ebb24b59c4f937c94bc11ee637ecb0e6213c9ecccf6c8cc5358b85` |
| SQL sessions log | `ac4b147a635e513f940944647eac2838dd3aa3d9cc3fbc45328b6360ed538b47` |
| A and SQL report | `6782e7aa1502edce72f003c3fa5c3f02588b68adac6bd3c6d6e5912125ca9b9e` |
| Isolated Station log | `e76422fc9d1fce44758f5acba27510e691c089f7877430e3629b2feb2e7ec298` |
| B direct Table log | `da8fd1f094ee5480fb709b2a43f9c6d78f152648a5a954ddcb45f868df99ea07` |
| B Exchange failure | `b548b762cd14932b3e325372259163d65ff090bd007ce0eda58a489ed33fd2b4` |
| B and SQL report | `285d15d1f5a908d44b6e81e40bdd575d8628e370e28c109b295e89793be595ef` |
| Isolated Exchange log | `064da0902203656e2f7383204131b50514193f5ead725845c7caa0c90c932d76` |

## Installed settings completion timing — 2026-12-21

The [pinned SQL lane](#pinned-table-recovery-runs--2026-12-21) stopped at
Tab on `SET query.statement_t`. On a separate checkout of
[`259241144`](https://github.com/spoke-sh/transit/commit/259241144d6a16c96e2454c086df07c52ecd29b5),
two sequential ReleaseSafe runs used the same [installed sessions driver](../../../tests/interfaces/sql_sessions/native.py),
TLS client and local disk with fresh installations under `/var/tmp`.
The second run replaced only the configuration host with the
[`56fbc7bc0` change](https://github.com/spoke-sh/transit/commit/56fbc7bc0eab6365ef492a522f1205e7fa8ad875).
The one-second terminal request budget and ten-second display check stayed
fixed. Temporary timing probes measured client requests, the server's
registry walk and each guard and save. The diagnostic builds are separate
from clean qualification.

| Request | Client elapsed (ms) | Registry walk (ms) | Unchanged checks out of 34 | Checkpoint saves |
| --- | ---: | ---: | ---: | ---: |
| Control, earlier direct call | 479.828 | 470.497 | 33 | 34 |
| Control, Tab acquisition | 1,000.209 | 1,169.526 | 34 | 34 |
| Candidate, earlier direct call | 117.888 | 108.788 | 33 | 1 |
| Candidate, Tab acquisition | 105.530 | 95.970 | 34 | 0 |
| Candidate, Tab validation | 101.008 | 92.072 | 34 | 0 |

The control timed out before validation. Its 17 pages spent 1,064.38 ms
in the two save calls per page, including serialization, replacement and
synchronization. The server finished after the terminal stopped waiting.
The candidate synchronized the advance on the earlier call, ran both
checks on every page and displayed the completed setting after 251.319 ms.
The installed sessions driver finished. These are individual observations
of one schedule. They establish neither a latency percentile nor the cause
of the earlier failure on `cc8817bcc`.

The control used `zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- sessions`
in the SQL wire shell. The second run invoked the same Python driver through
the test launcher with the replacement probe. The shared executable SHA-256
was `33ddee78c9acd2b2dd412d46312d45c34674f633de174107898a910b5a51f3a0`.
The two configuration probes were
`0c4334aa00655c37f86af7df27ed4dfd2341096c7b7836a32f5411b4b54e7e56` and
`93954ebfa66fb770cbe8bf24e9ece4d716a2ec09f4176bdcd1ac5367303e2d93`.
The native authority, catalog and SQL ledger binaries matched across runs.
The control's failed installation remains private. The comparison covers
neither Table decision recovery nor the console regression gate.

## Pinned Table recovery runs — 2026-12-21

The [local recovery check](../../../tests/storage/README.md#verify-saved-table-recovery-runs)
examined the [Table receipt](../../handbook/reference/tables.md) evidence
for [Transit `cc8817bcc`](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0),
selected by [SDK `0df844c0`](#installed-sdk-checks-for-table-recovery--2026-12-20).
The tested definition was
`b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7`
and the flake lock SHA-256 was
`f2a54112f10ddbb20633fdb012197aa091ba647992c4ce58adfea351595fe6e3`.
The [earlier formal and core results](#local-table-recovery-qualification--2026-12-20)
remain separate. The [hosted logs](#installed-table-recovery-on-the-pr-test-merge--2026-12-20)
come from another revision.

**Storage and query.** `nix develop --command just ci clean --lane storage-query`
used a persistent work root on local disk. The first 15 of 34 tasks passed.
Growing Station wrote in 174.986 seconds within its 240-second deadline and
passed recovery and resume. The direct Table task recorded all four owner
races, eight interruptions, one retention history, six authorization and
capacity cases and one signed decision history. The 11 decisions matched
the original counts and duplicate-key rejection. Foreground Catalog appends
and retry appends were both zero.

Task 16, `query-transactional`, timed out at 180 seconds in scenario 4.
Its worker reported successful steps, but the helper emitted no progress
before timeout. The last completed job in that run is unknown. The final
18 tasks did not run.

**Isolated query diagnostic.** In a separate checkout of the pin,
`nix develop --command just test::query-transactional` reused the failed
run's server and Query host binaries. The helper printed elapsed times on
standard error after each completed step. Inputs, assertions and deadlines
stayed fixed. The first attempt stopped in scenario 1 with
`AuthorityUnavailable`. A fresh installation passed the isolated task.

| Scenario 4 observation | Seconds from start |
| --- | ---: |
| Jobs 401, 402 and 403 enqueued | 21.896, 40.472, 61.504 |
| Terminal states observed, including one unique pin for the self-join | 130.205, 138.343, 164.592 |
| All three replies verified | 168.439 |
| Result rows verified for each job | 170.090, 172.180, 173.620 |
| Revoked SELECT on the empty join source | 174.914 |
| Result open and page both denied | 175.256, 175.463 |
| Open succeeded after restoring SELECT | 176.237 |

This trace leaves little margin under the helper deadline. It cannot
identify the cause of the earlier timeout or complete the failed lane.

**SQL interfaces.** Two `nix develop --command just ci clean --lane interfaces-sql`
runs stopped with exit 143 during allocation checks and session startup.
A missing Nix derivation also prevented one launch. After rebuilding the
shell, the next clean run passed TLS, allocations and the wire gateway.
The fourth task, `sql-sessions`, stopped at the [interactive SET check](../../../tests/interfaces/sql_sessions/native.py).
Earlier in that installation native assistance had returned
`query.statement_timeout` for `SET query.statement_t` in 838.875 ms. On the
terminal path Tab reported completion unavailable and the expected text
did not appear within ten seconds. The original private installation was
retained. The Table decision task within `sql-sessions` and the last four
lane tasks had no result from this run.

**Isolated SQL checks.** In the second retained checkout,
`just test::sql-sessions` passed interactive completion, then stopped before
the decision checks because Nix could not recreate the SQL shell derivation.
Re-evaluating the pinned shell with the evaluation cache disabled and
repeating the task passed both parts. Ordinary and parameterized SQL each
recovered 11 lost replies, settled one unrelated pending CREATE and
recorded zero foreground Catalog, background Table settlement and retry
appends. `just test::sql-transactions` also passed, including MySQL
transaction status and attachment after gateway replacement. The private
installation for the [prior uncertain MySQL start](#local-table-recovery-qualification--2026-12-20)
was unavailable. Its outcome remains unknown.

On a fresh installation a diagnostic copy of the [SQL proxy](../../../tests/interfaces/sql_sessions/faults.py)
observed the first MySQL `START TRANSACTION` in the transaction fixture.
The signed bind returned the exact original binding and a positive account
operation ID. The outer operation and frozen child BEGIN identities
differed. The subsequent call used the same outer key and the returned
cut named that child. MySQL reported an active transaction and the update,
private read, rollback and public read checks passed. The diagnostic used
the retained binaries and logged comparisons without recording tokens.
It did not replay or resolve the earlier start.

**Independent check.** From clean verifier `cdd8c8cfab9b9d9a9f548410537b6c421ea9c1d4`,
the [saved-run command](../../../tests/storage/README.md#verify-saved-table-recovery-runs)
returned exit 1. It found 15 of 34 successful storage tasks and three
of eight successful SQL tasks. The 20 direct records came from a completed
task. The same case checker matched both SQL records in the isolated log.
They cannot supply the missing records in the clean lane.

**Console.** `nix develop .#ci-experience --command just test console-latency-gate`
ran after the lanes with exclusive proof disk admission and synchronous
durability. A separate Zig build was visible on the host. The budget,
startup and five statement transcript digests matched the completed report.
The gate failed 44 of 70 comparisons. The [previous local run](#local-table-recovery-qualification--2026-12-20)
failed 49. These two observations do not establish a performance trend.

| Observation | Previous local run | This run |
| --- | ---: | ---: |
| Fresh readiness, limit 6,660.726 ms | 23,664.656 ms | 12,115.172 ms |
| Startup comparisons over budget | 4 | 2 |
| Statement classes over budget | 9 | 9 |
| Individual statements over budget | 35 | 33 |
| Cycle PSS growth ratio, limit 1.15 | 1.1732 | 1.1441 |

Warm Table reads took 19 ms against 37.8 ms. Reads requiring refresh
took 291 ms against 99.6 ms and Table writes took 211 ms against 127.2 ms.
No resource comparison failed. Both clean lanes and the latency gate remain
open for [matching-definition qualification](../../roadmap/06-streams-queues-and-durable-runtime.md#matching-definition-qualification).

| Local artifact | SHA-256 |
| --- | --- |
| Storage task results | `d2963575a822681a9c79e7560644bdcfd0a1b3afc38e91920140aa9218784231` |
| Direct Table log | `38cddd4248cf10e67a85fba78ad1d663533dc2d57a7556b0af433e9238a07d61` |
| Direct node | `5c5dd9b9c67e33809ceb93fd3db5e7a247ee606ef2aff26190a9b6ccddd903ab` |
| Direct caller | `0468435cde8646bcaa953c799881a9c8bebdba4f65065a74a26cf150d75fafd5` |
| Query timeout log | `1cd96ccee46f3e90eb7a4b915a4861532391e26d8acc5e50e5e897e8d910a7e6` |
| Isolated query failure log | `766a941f1529aa634fc0c3f8b0cdb5217b265a3641e9fdd10168ed35794c9778` |
| Isolated query repeat log | `84ea076a67371342d4e0b059f8080ad1b780b48c224a56f39a23c933b2c9e715` |
| SQL task results | `35d6a5d854a1e6a959eeeb6958c05e1e8de32bf622981a53dd70e63f4be8d0c8` |
| SQL session failure log | `5a5dff169cda03a096f6fd52334dafbc56037d4dd11575f2ec222992d0646333` |
| Isolated SQL session repeat log | `1bc540e01980b45e5e5d9331e60d20717dffa177fac46a080efec5a14e4d926e` |
| Isolated SQL node | `bb45acb72dd661acdf6eff5018ae36f42bdf50d2ccb61c59e8275d5189aaa9ce` |
| Isolated SQL gateway | `94aa4c9d3398e94a25a2e099fd92c5a5c9937f4daecda73a62bd9ec1c3dfa0c1` |
| Isolated transaction log | `b35980f5ab26f9d1c22ce4320b639518acff0e0898dc2ec532885ecbf8852955` |
| Fresh transaction diagnostic log | `5dddf1e78c47008958208a9f7ad3c459f1d2ec984244a1add990567b04a4d871` |
| Verifier report for the two failed lanes | `b7ecf74bf25853dc348e26f52a7c90c2a0a0240722f44b013c8f27bf6b2102bf` |
| Console budgets | `d3fcbdc583e6e445d9c840aa7e51b91712597242aa28bc13e0b51d7fe8f3db67` |
| Console report with all six transcript digests | `d65eff6e35279355abd288dccfc95f54a5564faffbcdf188fd12691f3d982ef3` |

## Table reset admission and disclosure — 2026-12-20

[Transit #513](https://github.com/spoke-sh/transit/pull/513) merged as
[`3aa8d583c`](https://github.com/spoke-sh/transit/commit/3aa8d583ca6b619bbf40619f6c4622dac291bf83).
Its tree matches `193d5ceb56e2aa7a9f752a0b2d693d53e63ccec9`, including the
read-only diagnostic fix. [SDK #7](https://github.com/spoke-sh/transit-sdks/pull/7)
merged as [`ac87b2a2`](https://github.com/spoke-sh/transit-sdks/commit/ac87b2a2047081454de0cd865a1c733d6828f804).
Its tree matches `ed7899995901a037b8472bc21bbdbca414e89832`. The
[SDK lock](https://github.com/spoke-sh/transit-sdks/blob/ac87b2a2047081454de0cd865a1c733d6828f804/flake.lock)
selects that Transit merge for the [current Table command](../../../contracts/TABLE_DML_V1.md).

**SDK verification.** A clean checkout of `ed789999` ran `just prepare` without
a revision override. VERSION (`0.0.1`), the two signed vectors and the fetched
source hash `sha256-VsbbOs7cCj9GgdcUD+pmQ93qS7p4V/lL5Ql6AKAddp4=` matched.
`just ci::checks` covered generated declarations and Node validators. The
upstream ReleaseSafe operation fixture passed. The SDK ABI caller imported and
exported both vectors and refused foreign definitions using both client builds.
Local archive SHA-256 values were
`bcbfd5c9ab3fd5930653842d880ce03b38ed077dcec311c9bd6ff753555b5f42` (Debug) and
`f493d902589069cd742c82d199bcb8e6597c67620ff2348c56d53f9851abadcc` (ReleaseSafe).

The [SDK qualification workflow](https://github.com/spoke-sh/transit-sdks/actions/runs/50714023451)
used test merge `8bc0887a68c29d01f91859d7b337f92c4c057d61`. All four native
builds and the installed checks passed. The
[conformance](https://github.com/spoke-sh/transit-sdks/actions/runs/50714023451/job/156498397511),
[scripting](https://github.com/spoke-sh/transit-sdks/actions/runs/50714023451/job/156498397549),
[systems](https://github.com/spoke-sh/transit-sdks/actions/runs/50714023451/job/156498397500)
and [managed](https://github.com/spoke-sh/transit-sdks/actions/runs/50714023451/job/156498397546)
jobs passed on the same test merge.
The SDK checks do not exercise the new SQL races.

**Hosted Transit coverage.** The PR test merge
`fd79d9b8d0d787f208a73fcd1faf993105ba48f6` passed the
[SQL lane](https://github.com/spoke-sh/transit/actions/runs/50712798458/job/156487259136),
including the earlier four-caller reset, integrity, history and transactions.
[Core](https://github.com/spoke-sh/transit/actions/runs/50712798458/job/156487259220)
failed both the Python signing check and the Zig native application test.
The independent generator had the current definition but the stored command and
read digests were stale. Regenerating the Station application fixture restored
agreement with both implementations. All 50 Station application tests passed
locally. This changed test data only.

**Installed reset.** The [installed SQL proof](../../../tests/interfaces/sql_sessions/truncate.py)
ran from clean `a7e11e830140e94d7b6f93b0ffbd5e07f891f55b`. The
ReleaseSafe test node built from `985ba3091` adds an observation point inside
the final disclosure check. The Catalog helper built from `8075be7b0` supplies
an independent signed writer. The first run used the frozen Transit merge
for the gateway, query host and console. These test-only helpers were rebuilt
separately. The gateway never bypassed the authority.

| Observed schedule | Result |
| --- | --- |
| Drop one accepted reset reply, insert another row and restart the gateway | Status by token and ID, exact retry and late cancellation agreed on 2 matched and 2 changed. The new row survived. Retained cuts returned two rows and zero rows. |
| Commit an insert or a second reset between staging and publication | Three stale resets, including the empty race, retained `data_changed` on retry. Only the winner advanced the data frontier. The retained predecessor remained readable. |
| Revoke DELETE on an independently owned Table before publication | Access denied, rows and position unchanged, no token decision or charge. SELECT remained available. |
| Revoke DELETE after materialization and before the final policy observation | Submission and both status lookups denied disclosure. Restoring DELETE recovered the original two-row counts without a new decision. |
| Run populated and empty resets through PostgreSQL, MySQL and the console | Command tags, affected rows and matched/changed counts agreed. A stale prepared command could not reset the replacement Table. |

The [decision verifier](../../../tests/interfaces/sql_sessions/reset_decisions.py)
matched 13 charged terminal SQL decisions, including the three stale rejections,
to physical Table records. No corresponding split bind or settlement appeared
in the request stream or Catalog log. Direct competing writes use independent
operation IDs. An initial reader treated the separate rollback journal as
a Table. The corrected reader requires its freeze and abort records and
reconciles every non-native frame against the append trace.
Eight fast controls exercise the verifier. The clean formal lane passed on `a7e11e830`, including
41 lifecycle profiles and 30 negative controls. The focused runs on `8075be7b0` also passed
eight storage and 19 Catalog cases, contract checks, SQL grammar, diagnostic
grammar and wire types.

A second run used the branch ReleaseSafe executable built from `985ba3091`
with the same test helpers. Both runs used the final Python schedules at
`a7e11e830` and returned the same counts. To repeat on the branch, run
`nix develop .#sql-wire --command zig build test-sql-truncate -Doptimize=ReleaseSafe`.
The observations establish local SQL admission and disclosure. They do not
establish provider recovery or latency.

| ReleaseSafe artifact | SHA-256 |
| --- | --- |
| Frozen merge gateway, host and console | `966dc0b5272a5c9f67811a4c7964b0777fde0dcb2a811cc7cbf2b5e114d8eabf` |
| Branch gateway, host and console | `b3108d272eab486a8490cd39fa1a1831e7eebcf8b63d4ce4e1ea2b56ce67dd13` |
| Test node and offline log reader | `97085b8abd8c4502fc9ffd1c6d6d4851f4aca676dc34c15c629b388270d9ad77` |
| Catalog helper | `77052ced155958af1604e7632dfa6f9fe85f51b14c80a209c5fa6e1d7b93ba1f` |
| Gateway provisioning helper | `7ba97a12e633efc2547f8345e2d8c06b5240cff0c208b97809dd2d76fb7064c6` |

**Transaction controls.** Two earlier local attempts at the mixed Queue
lease schedule failed during BEGIN. On `8e003af9f` the caller timed out. On
`193d5ceb5` the connection closed and the node reported a cancelled append
and `WalRecoveryRequired`. The offline reader decoded 663 and 685 Catalog
frames respectively. In each log the last transaction call and transaction
record were still pending. Neither failure established rejection. The original
requests were not resubmitted. A fresh installation of `3aa8d583c` ran
`just test::sql-transactions` under exclusive local proof disk admission.
Both BEGIN calls completed, the expired receipt was rejected and expiry
before commit aborted the transaction. The suite then failed during a later
PostgreSQL BEGIN. The node again reported a cancelled append and required
WAL recovery. The offline reader decoded 826 Catalog frames. The final
transaction call had a non-pending record, which alone does not establish
its result. The local suite failed. No original request was replayed and
the cause remains unresolved.

**Limits.** The [hosted latency gate](https://github.com/spoke-sh/transit/actions/runs/50712798458/job/156487258661)
passed on the Transit test merge. On `3aa8d583c` the local pinned
`ci-experience` gate completed five runs and exceeded 47 of 70 budgets
(report SHA-256 `8228fe93f95578b54174b4a47e1982c943b5155802b1bb93b8f2a6f0e3980ded`).
Other workloads shared the host. Neither result identifies a bottleneck or
qualifies G.3. The [repeatability procedure](../../../tests/performance/README.md)
keeps the first setup CREATE, first Table SELECT, warm reads and first reads
after writes separate. The unloaded four-run comparison and diagnostic trace
remain open. No latency target or durability setting changed.

The [G.1b pair](#local-table-recovery-qualification--2026-12-20) remains separate.
Its clean storage repeat passed local Catalog, direct Table service and direct KV,
then timed out in `query-transactional` scenario 4. The SQL lane and local
latency gate remain unresolved on that definition.

## Single-Table reset on local disk — 2026-12-20

[Transit `8e003af9f`](https://github.com/spoke-sh/transit/commit/8e003af9f0adde2aef1132058a4ec276815ed601)
used definition `c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908`.
These focused G.2 checks have a different definition from the
[earlier recovery pair](#local-table-recovery-qualification--2026-12-20).
They cannot close G.1b.

**Original counts and visibility.** In the SQL wire shell,
`zig build test-sql-wire-gateway -Doptimize=ReleaseSafe -- sessions-truncate`
dropped one commit reply. After an empty reset, a later insert and gateway
replacement, native status by token and operation ID, exact retry and late
cancellation all returned the original two-row result. The new row survived.
Retained snapshots returned two rows before reset and none afterward.
PostgreSQL, MySQL and the console each reported populated and empty counts.
A PostgreSQL statement prepared before an insert removed the inserted row.
After drop and name reuse the same handle failed with SQLSTATE `42501` and
left the replacement row intact.

**Interrupted publication.** `just test::direct-table-service append-interruption`
ran eight insert and eight empty reset schedules. Before append and after a
partial frame, the original request could complete on retry. Recovery found
the existing decision before retry in the six remaining schedules, including
a failed sync and an interrupted rebuild. Each schedule produced a single
Table decision, no Catalog decision and no extra retry append. Failed recovery
sync, corruption and missing acknowledged history each blocked opening.

**Retention.** [Transit `87bf8d362`](https://github.com/spoke-sh/transit/commit/87bf8d362fc3542bed30c668de97f26e5e686cbf)
grouped both retained cuts into the same sweep and repeated collection
after name reuse. The earlier three-sweep schedule amplified the inventory
on each pass. One attempt was interrupted during its second pass. A repeat
finished across a change to the test script and is excluded from this result.
`just test::direct-table-service token-retention` on the revised schedule
recorded checkpoint positions 4, 11 and 18 and a reset at 14. The signed
reset used a direct operation ID. The original insert supplied the account
token under test.
After archive, trim, collection and restart, both the populated and cleared
pins remained readable. Both survived rename, drop, name reuse and a second
sweep. The caller checked receipts for 65 additional Tables across nine
pages. The retry appended no decision. Missing index data, a digest mismatch
and missing WAL history each prevented recovery on a damaged copy.

**Ordering and limits.** `just test::write-lifecycle-model` exhausted 41
finite profiles and detected 30 negative controls. The storage test cleared
1,400 rows with scan budgets of one row and one byte. The Catalog tests
checked conflicting writers, quota, DELETE authorization and receipt
disclosure. These checks cover one local Table. Broader qualification and
the matching SDK checks remain separate.

| Captured artifact | SHA-256 |
| --- | --- |
| Interruption node | `a2fb3d895d0d327f083317e7a38081856eabe5f1a35c0c894a4373d12464cef8` |
| Direct Table caller | `0d2cf7cbfd6cd292ba5955003e34934040214a89c9e7b0fee65652506c6c2e0f` |
| Interruption run log | `34fe7864f7d548a74e2a9e4efb1a018cfa1edc10cde831331e20fe3b821b78ca` |
| Four-caller run log | `efd5dd92fbd0f8d0f4760bc785165147c38360d32e1390c2db53bba81f0c2c61` |
| Model evidence | `ac991eb71e794265acfc9a285a7eac9020f279c6cf9f3591982bdbd6e2603723` |
| Retention run log | `5bf9b0d3ff6fdc5c04b6d739d216e5357da3d74c86bbcd556755822f27a42108` |

## Local Table recovery qualification — 2026-12-20

[Transit `cc8817bcc`](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0)
is the source selected by the [installed SDK checks](#installed-sdk-checks-for-table-recovery--2026-12-20).
The [hosted recovery matrix](#installed-table-recovery-on-the-pr-test-merge--2026-12-20)
ran on a different commit. The local runs below used the exact pin.

For each successful `nix develop --command just ci clean --lane NAME`
run, the [capture verifier](../../../tests/runner/capture.py) checked the
saved task outcomes and log digests. The preparation and lane records
identified clean source, the expected flake lock and every task in the
pinned lane. Neither run omitted diagnostic bytes.

| Lane | Tasks passed | SHA-256 of the run's `results.json` |
| --- | ---: | --- |
| `formal` | 15 | `3c0559d8b7869e372deee9bd3c78c102263fe38c931e6b7a431bdf57a1d38182` |
| `core` | 30 | `9ceae8e6e8d572ecb8b08fe2d39aaac126bb87fdbaebe713b2342db0e2e265aa` |

**Storage and SQL attempts.** Two clean storage runs exceeded the
240-second Growing Station write deadline. The isolated repeat with the
first run's binaries finished the write in 217.905 seconds and passed
recovery and resume. The first SQL run was interrupted. Subsequent runs
stopped on interactive SET completion and an uncertain MySQL transaction
start. The failed installation was retained for inspection. Additional
attempts interrupted before disk admission executed no SQL checks.
The separate `just test server-sql-types` repeat passed 30 checks,
including console, PostgreSQL and MySQL restart, after an interruption
and the loss of a temporary checkout. The [three focused recovery runs](#table-recovery-with-a-matching-definition--2026-12-20)
each recorded the same 11 outcomes and zero retry appends.

**Console latency.** The first local run lost its temporary checkout and
could not complete. A fresh
`nix develop .#ci-experience --command just test console-latency-gate`
completed under exclusive local proof disk admission and failed 49 of 70
comparisons. Four startup, nine statement class, 35 individual statement
and one resource comparison exceeded their limits. Fresh readiness took
23,664.656 ms against 6,660.726 ms. The cycle PSS growth ratio reached
1.1732 against 1.15.

The [hosted console gate](https://github.com/spoke-sh/transit/actions/runs/50674985984/job/156367530150)
passed all 70 comparisons with the same budget digest. Startup and all five
statement transcript hashes matched each report. The local report SHA-256
was `6ed9fcc36a88b13009b6c55bf763d50625737ffee7b6b37ae7bba84de6dad689`.
The different environments and revisions preclude attributing the timing
difference to a particular change. G.3 requires its own matched measurements.

## Installed Table recovery on the PR test merge — 2026-12-20

[Transit #510](https://github.com/spoke-sh/transit/pull/510) ran all five
[Table recovery groups](../../roadmap/06-streams-queues-and-durable-runtime.md#g1b-acceptance)
on GitHub's test merge `a4c78cead23bfe8d56cc7860c706e227cd39f242`.
Its tree matched merge `d009ea725`. Only the roadmap and this history
differed from the [SDK pin](#installed-sdk-checks-for-table-recovery--2026-12-20).
The later [collection changes](https://github.com/spoke-sh/transit/pull/511)
to the retention and WAL test helpers were outside these runs.

The four hosted jobs matched the full [task lists](https://github.com/spoke-sh/transit/blob/cc8817bccb5831254f79da4b1a797e35dbb060d0/tests/runner/suite.json).
The downloaded archives matched GitHub's SHA-256 digests. The
[runner verifier](../../../tests/runner/capture.py) checked the completed
task sequences, exit codes and individual artifact hashes. These are
hosted results. The [gRPC provisioning failure](runtime.md#transactional-grpc-provisioning-repeat--2026-12-20)
kept the overall workflow red.

| Job | Tasks passed | Archive SHA-256 |
| --- | ---: | --- |
| [Formal](https://github.com/spoke-sh/transit/actions/runs/50674985984/job/156367530562) | 15 | `20bf788fa1950ec0a6472638de40e96083fc2f67698662e6ef70e77aab6e69be` |
| [Core](https://github.com/spoke-sh/transit/actions/runs/50674985984/job/156367530538) | 30 | `1ea9f202a62fc4a0419d238eacdd34f0a091c13616059f588561029f57d8f8d4` |
| [Storage and query](https://github.com/spoke-sh/transit/actions/runs/50674985984/job/156367530487) | 34 | `e266b52b17f02a353c3c4a64b02cc09f9bd8296b0770b23e3755826ee8f21e6a` |
| [SQL interfaces](https://github.com/spoke-sh/transit/actions/runs/50674985984/job/156367530556) | 8 | `5326e2eced42685e8d9649f28934002480790c833c649cd684df981729a4a642` |

The untruncated `test::direct-table-service` and `test::sql-sessions`
logs contained 20 direct and two SQL records. Matching the order, fault
point, capacity case and SQL mode individually found no missing or
duplicate cases.

| Group | Observed result |
| --- | --- |
| Competing owners | `aq`, `ab` and `ba` each recorded one Table decision. `qa` recorded one Catalog decision. Each lost one reply, restarted four times and added no decision on retry. Account 61 retained 17 operations and 10 pending entries. Account 62 kept its own history. |
| Process loss | `before` and `partial` found no decision before retry. `written`, `synced`, `temporary`, `replaced`, `returned` and `fail_sync` recovered the original decision. The `returned` case also killed rebuild and rejected corrupt and missing history. |
| Retention | Two sweeps reclaimed 29 and 3,438 objects. The original receipt survived checkpoints, trim, rename, DROP and name reuse. The inventory returned 65 entries in nine pages. Missing index data, altered object bytes and missing WAL history each prevented startup. |
| Authorization and capacity | Separate CONNECT and Table revocations blocked buffered commit, token, ID and history responses. The account case exercised operation, byte and pending limits. Both final-slot orders passed. Startup accounting peaked at 1,993,745 bytes for one partition and 1,989,961 for 67 under an 872,415,232-byte budget. |
| Decision counts | Signed, ordinary SQL and parameterized SQL each matched [all 11 outcomes](#table-decision-counts--2026-12-20). Each recorded 11 submission appends, no foreground Catalog append and no retry append. The SQL control settled one separate pending CREATE per run. |

The three decision records reproduced the [definition refusals and provider observations](#table-recovery-with-a-matching-definition--2026-12-20).
These are single-installation observations. The startup figures measure
accounted memory, and file sync counts measure provider calls.

## Installed SDK checks for Table recovery — 2026-12-20

The [pinned SDK workflow](https://github.com/spoke-sh/transit-sdks/actions/runs/50675002775)
passed all nine jobs. Its test merge `be7cbe348`, [SDK candidate
`0df844c0`](https://github.com/spoke-sh/transit-sdks/commit/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d)
and [merged SDK #6](https://github.com/spoke-sh/transit-sdks/pull/6) shared Git tree
`a31f3887c2eb36b8e8ba2e1ecc672eb59bf26af7`. Every recorded native import
used clean [Transit `cc8817bcc`](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0)
and the [same definition and lock](#table-recovery-with-a-matching-definition--2026-12-20).
A fresh checkout also ran `nix develop --command just prepare` directly
against GitHub with `SDK_TRANSIT_REVISION` unset. The prepared revision,
version, source archive hash and signed fixtures matched.

The [SDK workflow](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/.github/workflows/ci.yml)
built client and authority fixtures in Debug and ReleaseSafe. The
[checks job](https://github.com/spoke-sh/transit-sdks/actions/runs/50675002775/job/156375076452)
passed `just ci::checks`. Each installed job used the verified bundles and
ran its own [SDK recipe](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/tasks/ci.just).

| Installed job | Scope | Completed phases | Native imports |
| --- | --- | ---: | ---: |
| [Conformance](https://github.com/spoke-sh/transit-sdks/actions/runs/50675002775/job/156375076499) | Native ABI, logical types, interop, connectors and Zig | 116 | 16 |
| [Scripting](https://github.com/spoke-sh/transit-sdks/actions/runs/50675002775/job/156375076447) | Python, Node and Ruby | 146 | 22 |
| [Systems](https://github.com/spoke-sh/transit-sdks/actions/runs/50675002775/job/156375076479) | Rust, Go and C | 146 | 16 |
| [Managed](https://github.com/spoke-sh/transit-sdks/actions/runs/50675002775/job/156375076609) | Java, .NET and BEAM | 171 | 18 |

The four evidence archives matched GitHub's SHA-256 digests. All 579
recorded phases completed successfully. The 72 import records shared
source digest `4529b6cb4fa3e01ced8a61361de795b1c09b5971ca7b3cc767187fd9578f34b3`.
File sizes and digests agreed across repeated imports of each fixture
family and build profile.

A separate local scripting run passed. Local conformance reached the
Station query timeout again after both signing vectors passed. The
[isolated native repeat](#table-recovery-with-a-matching-definition--2026-12-20)
passed. The installed results above come from the completed hosted jobs.
Duplicate local jobs cancelled before disk admission contributed no passes.
These checks establish consumer compatibility for the exercised surfaces.
Transit separately tests decision recovery via the signed Table caller
and native SQL.

## Table recovery with a matching definition — 2026-12-20

[Transit `cc8817bcc`](https://github.com/spoke-sh/transit/commit/cc8817bccb5831254f79da4b1a797e35dbb060d0)
and [transit-sdks `0df844c0`](https://github.com/spoke-sh/transit-sdks/commit/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d)
used base version `0.0.1` and the unchanged v1 definition
`b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7`.
The [SDK lock](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/flake.lock)
selected that exact Transit source with NAR hash
`sha256-89mHbj5ShJAiJyrpz+ZS/uraAJo8Cd6+5oAXEtrmpW8=`.

The [independently signed INSERT](../../../tests/catalog/tables/direct_table_contract.py)
round-tripped through the Catalog's saved intent reader. The combined
receipt used account operation 31, data operation 12 and exclusive log
position 11 on partition 9. The separate DROP binding remained a control.
The Catalog tests rejected a changed fingerprint or content digest, missing
receipt fields, inconsistent positions and incompatible saved definitions.

On a fresh installation, the [signed schedule](../../../tests/storage/tables/token_decisions.py)
lost the reply for the second insert. With access revoked, lookup by token
or operation ID, paged history and retry all denied access. After restoration
the original receipt matched the withheld response. Before submission and
again after restart, the [proxy](../../../tests/storage/tables/token_definitions.py)
reproduced the caller's signature and signed eight altered inputs. Omitting
or retiring the definition at the envelope, key, Table reference or row
binding returned HTTP 400 `InvalidRequest` without new provider events.

Four stopped copies lacked a WAL marker or carried the retired definition
in that marker, partition metadata with a recomputed checksum, or the
second insert's complete frame. Each refused readiness with
`IncompatibleDefinition`. The segment hashes after each refusal matched
the corresponding damaged copy. The unchanged installation reopened and
returned all 11 receipts with 11 account charges and no pending writes.

Both [SQL schedules](../../../tests/interfaces/sql_sessions/decisions.py)
rejected four invalid requests before admission and six after gateway
replacement, including status by operation ID. Omissions returned
`MissingField` and retired definitions returned `InvalidJsonShape`, each
without an operation. Each run withheld 11 combined replies. Only the
separate pending CREATE needed settlement. All three installations agreed
on the [11 row outcomes](#table-decision-counts--2026-12-20), including
the original duplicate-key rejection and the delete before reinsertion.
Each recorded one Table decision per token and zero foreground Catalog
appends. The SQL recovery windows include the control and activation work.

| Caller and interval | Appends | File syncs | Immutable puts |
| --- | ---: | ---: | ---: |
| Signed submit | 11 | 1124 | 148 |
| Signed refusal | 0 | 28 | 0 |
| Signed reopen | 0 | 12 | 0 |
| Signed retry | 0 | 0 | 0 |
| SQL submit | 11 | 650 | 148 |
| SQL recovery | 8 | 319 | 27 |
| SQL retry | 0 | 0 | 0 |
| Parameterized SQL submit | 11 | 650 | 148 |
| Parameterized SQL recovery | 8 | 319 | 27 |
| Parameterized SQL retry | 0 | 0 | 0 |

These are observed provider calls under synchronous local durability.
They do not measure physical device flushes or latency.

| Artifact | SHA-256 |
| --- | --- |
| Native schema | `5dbd61f5ae15f7dc4aadf4ccbf90a5fd7f5d4476de3bcc9ab82525197fc21814` |
| Direct Table schema | `fb8b92935e46439a861dcef00cb46b1051f3c855c88ff9696c3cdc397c4b7587` |
| Split binding | `ecced02fd27b9434da3a8be9140028eae59d9b9da8e17156e88d1aa31fc047cb` |
| Combined INSERT | `a1e72935d281a1ca8f9cde7a182a17554b25d7464ad3c31982a2f733c379062c` |
| Native vectors in both repositories | `ad77bbe2e6fd15bb59439c32f06651f020dc6521d6662c6ad90c48c7025c9993` |
| Signed node (ReleaseSafe) | `1e685687adc6bc757788137fcdffc35a657f99b38694f0c2165e51f665589238` |
| Signed caller (ReleaseSafe) | `a0d41b93c4a2e8680f87e1e4d3eabd0adb31c553cf5118c1ee84726658469e43` |
| SQL node (ReleaseSafe) | `bf4c4d0d861225b59eee15ed56f3a6f506007e6f00f05ee4143385d40c0f824a` |
| SQL gateway (ReleaseSafe) | `09e1a6cd1f59dc142f4888f2312fdb7590fdbc3ef626af3e12b1eb254531622f` |
| SDK client (Debug) | `2b1779fedf27d5a16eedb3e896d4b8c53f21d68fe8c0b2f8724059237bae564a` |
| SDK client (ReleaseSafe) | `7f3a9e0d87e3d6539a9e6792c1721f85a6393c99e252f4faf84858cea59d7f9c` |

**Reproduction and limits.** The Transit checks ran in the pinned Nix
shells. `just contract::direct-table-check`, all 18 checks in
`just check contracts`, 18 Catalog tests filtered by `client token`, the
23 [driver tests](../../../tests/storage/tables/test_direct_table_service.py)
and seven ReleaseSafe storage tests passed. The latter used the filters
`single partition autocommit`, `original DML retry` and
`retired Table definition`. The installed runs passed with
`just test::direct-table-service token-decisions` and
`nix develop .#sql-wire --command zig build test-sql-table-decisions -Doptimize=ReleaseSafe`.

The clean `formal` lane passed. The write lifecycle model exhausted 41
safety profiles and three conditional progress checks, and detected 27
negative controls. Its [implementation replay](../../../tests/verification/models/README.md#account-wide-token-routing)
covered nine split counterexamples, six additional memory histories and six
disk histories. The local `write-lifecycle-model/20261220T111401-3092851/evidence.json`
has SHA-256 `5ee599ff294fd11b85c4072afd424eac4cc3157c0451073c1f72025c8d91dd4d`.
These finite checks do not establish correspondence for every transition.

In a fresh SDK worktree, `python3 -B tasks/prepare.py --source` with a local
Transit mirror and `just prepare` selected the clean pinned commit with
`SDK_TRANSIT_REVISION` unset. `just ci::checks` passed, including generated
binding checks and a byte comparison of both repositories' signing vectors.
The [raw ABI check](https://github.com/spoke-sh/transit-sdks/blob/0df844c01267c3b785a6f8e8a07ab8cc1c403b7d/tests/sdk/client_abi_growing.py)
passed against the SDK workflow's exported and unpacked Debug and ReleaseSafe
libraries. The command and query each prepared, exported and reimported
byte for byte. A draft without a definition produced the same signed bytes.
A retired definition failed preparation. Missing or retired definitions
in either the exported envelope or the signed body failed import.

An initial test incorrectly expected an unsigned draft to require the field.
The [native contract](../../../contracts/TRANSIT_V1.md#http-boundary)
allows that default only before signing. An initial SQL control also expected
the wrong error for an omitted definition. The final checks distinguish both
cases. One SDK shell could not fetch the unpublished GitHub revision after
its local store entry disappeared. Restoring the same archive with the
verified NAR hash allowed the checks to continue.

The first installed SDK native run stopped with `AuthorityTimeout` in the
Station query test during storage staging. The failed installation was
retained. A fresh `just bindings::native` run with exclusive access through
the [disk coordinator](../../../tests/runner/physical_disk.py) passed with
unchanged deadlines. It exercised the two raw vectors, Station host recovery,
six bounded query IPC segments, revocation and Table materialization.
The raw command and query vectors do not establish Table support in every
language. Full clean Transit and installed SDK qualification, latency and
[G.1b closure](../../roadmap/06-streams-queues-and-durable-runtime.md#g1b-acceptance)
remain open at this checkpoint.

## Table decision counts — 2026-12-20

Can a caller recover its original counts or rejection after another write
changes the same key? On [`d0612b471`](https://github.com/spoke-sh/transit/commit/d0612b4716421ec933fabb4edff593550d678ed9),
each of three fresh local installations recorded **11 Table decisions for
11 terminal tokens**. Neither the foreground path nor recovery added a
Catalog bind or settlement for these tokens. Exact retries added no decision.

The [signed caller](../../../tests/catalog/tables/direct_token_contention.zig)
used `just test::direct-table-service token-decisions`. The
[SQL schedules](../../../tests/interfaces/sql_sessions/decisions.py) ran with
`nix develop .#sql-wire --command zig build test-sql-table-decisions -Doptimize=ReleaseSafe`.
Both checks used the pinned development environments and synchronous
durability. The [driver](../../../tests/storage/tables/token_decisions.py)
fixed the following expectations before submission.

| Token byte | Action on the same Table | Matched | Changed | Live rows |
| ---: | --- | ---: | ---: | ---: |
| 1 | Insert key 1 with value 10 | 1 | 1 | 1 |
| 2 | Insert key 2 with value 20 | 1 | 1 | 2 |
| 3 | Set key 1 to 11 | 1 | 1 | 2 |
| 4 | Repeat that update with a new token | 1 | 0 | 2 |
| 5 | Set both values to 20 | 2 | 1 | 2 |
| 6 | Update absent key 3 | 0 | 0 | 2 |
| 7 | Delete absent key 3 | 0 | 0 | 2 |
| 8 | Insert duplicate key 1 | `duplicate_key` | — | 2 |
| 9 | Delete key 1 | 1 | 1 | 1 |
| 10 | Insert key 3 with value 33 | 1 | 1 | 2 |
| 11 | Reinsert key 1 with value 99 | 1 | 1 | 3 |

Each token repeats its byte 16 times. The signed run used account operation
IDs 1–11, data operations 751001–751011 and partition 2 positions 3–13
(exclusive ends). Both SQL runs used operation IDs 2–12 and partition 2
positions 2–12. SQL operation 1 created the Table. The signed caller pinned
the empty Table before DML. That snapshot stayed empty while the current rows
changed. Authorization denial before the first signed write and a SQL
syntax error produced no decision. The signed account retained 11 charges
and no pending work through disk reopen.

The first SQL proxy withheld all 11 combined replies per run. The caller
recovered each terminal result and retried the duplicate while key 1 was
absent. The driver killed the gateway after the Catalog bound a separate
CREATE as operation 13. A second proxy observed the replacement scan from zero
through the final pending page and settle that CREATE before client inspection.
Both runs recovered all 13 operations in order, including the original
counts when key 3 now matched. Changed text conflicted. The parameterized
run checked the BIGINT descriptors from `prepare` and rejected a handle
alone with `SqlTokenRequiresText`. It submitted and retried the frozen text
and bound values. Changing only the parameter also conflicted.

### Local log and provider observations

An independent frame walk checked positions and checksums. The
[stopped-node decoder](../../../tests/storage/local/table_decisions.zig)
used the owner types to separate a saved rejection from a plain checkpoint.
Each physical frame matched one observed attempt and returned position.
The table shows successful provider calls in the measured windows.
Setup, the final SQL read and shutdown fall outside the SQL windows.

| Caller and interval | Appends | File syncs | Immutable puts |
| --- | ---: | ---: | ---: |
| Signed submission and immediate retries | 11 | 890 | 148 |
| Signed reopen | 0 | 12 | 0 |
| Signed retry | 0 | 0 | 0 |
| Ordinary SQL submission | 11 | 650 | 148 |
| Ordinary SQL control and recovery | 8 | 319 | 27 |
| Ordinary SQL retry | 0 | 0 | 0 |
| Parameterized SQL submission | 11 | 650 | 148 |
| Parameterized SQL control and recovery | 8 | 319 | 27 |
| Parameterized SQL retry | 0 | 0 | 0 |

The SQL recovery windows include the separate CREATE and gateway activation.
The complete logs included four activation records and one read-cache
record per run under independently derived internal accounts. The counters
measure calls at the provider boundary. The schedules cover one
local fenced Catalog and one DML partition per run. They leave power loss,
distributed authority, matching SDK qualification and latency unmeasured.

The storage package passed six ReleaseSafe tests selected by the
`single partition autocommit` and `original DML retry` filters. All 21
[driver tests](../../../tests/storage/tables/test_direct_table_service.py)
passed, including controls for a missing reply fault, incomplete scan,
duplicate decision, checkpoint substitution and unexpected settlement.
All four installed contention schedules, the 16 Catalog tests selected by
`client token`, `just test sql-wire-contracts` and the clean `formal` lane
passed on this source. The models exercise finite schedules independently
of the installed tests.

Early runs exposed an assumption about scan order after reinsertion,
unclassified SQL metadata, a handle-only submission and a parameter
fixture that overwrote its input. The corrected checks compare unique
key/value pairs, verify the metadata accounts and preserve the
[native admission contract](../../../contracts/SQL_SESSION_V1.md#durable-admission-and-recovery).

The original local logs include each data operation, owner position, result
and source identity. The two pinned shells produced distinct private node
binaries from the same source and definition. SHA-256 values identify the
retained logs and binaries.

| Evidence | Identity |
| --- | --- |
| Current definition | `b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7` |
| `.cache/decisions/d0612b4716-direct.log` | `8f4d1cf29582083c8166eb183ec6fb30292043476307d4d5f250d7855148b0b0` |
| `.cache/decisions/d0612b4716-sql.log` | `28d70d192a0a546a8724e81ec251fd45a3c454c6af3aa3962271cc7f8e1b0764` |
| Private node in the default shell | `1e685687adc6bc757788137fcdffc35a657f99b38694f0c2165e51f665589238` |
| Signed caller | `a995f79e5bbc736936c30dcfca12476f66367ca3303627fddb23d6b0025ede29` |
| Private node in the SQL shell | `bf4c4d0d861225b59eee15ed56f3a6f506007e6f00f05ee4143385d40c0f824a` |
| SQL gateway | `c9f9232a2f2c471693240c6fbbe909f188664ab389c7130b0add4951a3bb1317` |

## Table token authorization and capacity — 2026-12-20

Can a caller recover an accepted insert when the Catalog or its account
is full? Does revocation prevent disclosure after the decision? On
[`301d364b5`](https://github.com/spoke-sh/transit/commit/301d364b5d34968c5b8e5937a24ad9dd0eb98a60),
`just test::direct-table-service token-capacity` passed six signed local
disk schedules in the pinned development shell. The [driver](../../../tests/storage/tables/token_capacity.py)
uses the [current token contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings).
The [private node](../../../tests/storage/local/token_contention_node.zig)
records barriers and counters. Only the fixture supplies these probes.

### Admission and disclosure

- With Catalog `next_lsn` fixed at 15, the Table generation advanced
  from 1 to 2. Two ordinary slots and the control resident observed operation
  5, original data operation 720001, 31,409 reserved bytes and two pending
  entries. A signed transaction inspection selected the control resident.
  The probe read its directory inside the fence.
- Transferring database or Table ownership before execution left the token
  absent. After materialization the same transfers suppressed the signed
  commit response, token and ID reads and history page. Restoring rights
  recovered operation 4 and one inserted row after restart. The pinned
  reads remained empty.
- With three bindings under a four-binding Catalog quota, both Table and
  Queue won in separate runs. Each rival waited at the held fence and
  received `StorageQuota`. Each winner lost its reply. Exact retries returned
  the original receipt while changed fingerprints conflicted. The Queue
  winner needed its own enqueue and settlement.
- Separate accounts exhausted one operation and 4,608 reserved bytes.
  A full two-entry pending list refused a split bind and admitted a terminal
  Table insert. Late cancellation left the receipt and revision unchanged.
  All six transaction reservation counters survived refusal and restart.
  Repeating the same abort released the reservations once. The previously
  refused binding took the freed pending slot. The account retained its
  operation count and byte charges.

### Allocation and progress

The [allocation ledger](../../handbook/internals/storage-runtime.md#local-direct-storage-allocation-ledger)
recorded peak bytes after cold startup, then after forcing a warmed resident
to reconcile on a single lookup of token 4. History and inventory traversals
followed the measurement. The total includes startup and both resident pools.

| Contributing partitions | Ordinary admission at startup | Ordinary residents through lookup | Total through lookup |
| --- | ---: | ---: | ---: |
| 1 | 1,005,521 | 555,441 | 2,434,867 |
| 67 | 1,001,737 | 566,111 | 2,444,747 |
| Configured limit | 536,870,912 | 268,435,456 | 872,415,232 |

In the negative run the fixture held remaining capacity under a 1 MiB
ordinary parent. Catalog recovery returned `OutOfMemory` before readiness.
Reopening the same files at the original budget recovered 70 bindings,
including two pending entries, across 64 recovery slots.

Under a separate 1 MiB request ceiling, the node held 2,257 bytes of
response after dispatch. A partial request received `StorageQuota`. Reserved
transaction inspection completed with 359,555 ordinary bytes still charged.
Ordinary request usage returned to zero after release. The schedule pauses
delivery inside the node. It does not measure socket backpressure, process
RSS, latency or progress under an indefinitely held exclusive lock.

All 16 [direct service evidence tests](../../../tests/storage/tables/test_direct_table_service.py)
passed through the Python test launcher. The new controls reject stale
generations, a missing resident change, incorrect reservations, missing
revocation barriers, lost control progress and excess or leaked memory.

The Catalog package passed all 16 tests selected by
`zig build test -Dtest-filter="client token"` with a fresh local cache.
The native and typed dispatch filters on `test-local-catalog` passed
all three selected tests in ReleaseSafe. The [policy fixture](../../../apps/transit-node/local_catalog_policy_test.zig)
covers denial after buffering a zero-match decision, including its counts.
The installed service passed four contention schedules and eight append
interruptions. The clean `formal` lane also passed on this revision.
Those model checks cover finite schedules independently of the installed
disk runs.

The first development run paired an older caller with a newer driver and
lacked its pending input. A separate debug run exposed a mistaken expectation
about HTTP 503. The signed client reports `AuthorityUnavailable` and retains
the specific rejection. The [caller](../../../tests/catalog/tables/direct_token_contention.zig)
now checks both. The completed local log `.cache/capacity/301d364b5d-token-capacity.log` has
SHA-256 `c0d3004b906f1d1781e70e6dad00c98ec9ecfa3bb3b4dc17d34c6dc757363ecb`.
The node and caller hashes were
`526e04dd56fe554ff0e69f05761675c49e26dfba53cb5c6b5aaaffd5f1e70257` and
`44116448f439f8c2cf207b6f1793d2452a56269bd81d27c43ddcd4d456e8730c` respectively.
These finite schedules leave other terminal decision counts, distributed
writers and deployment qualification open.

## Table receipt retention — 2026-12-19

Can a caller lose its original insert to a different owner after WAL trim,
collection and name reuse? The [signed driver](../../../tests/storage/tables/token_retention.py)
exercises the [direct token contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
on one local disk installation. Its caller saves the request before submission.
The proxy keeps the successful response for comparison. It never hands the
receipt to a replacement caller.

### Recovery and collection components

At [`9acd5a6a5`](https://github.com/spoke-sh/transit/commit/9acd5a6a5a9fd1938459f5ccc77546dde0949d9e),
the following tests ran inside the pinned Nix shell with separate fresh
Zig caches.

- In `packages/zig/transit-catalog`, `zig build test -Dtest-filter="client token"`
  passed 16 tests. Three real decisions contributed four directory roots
  each. The current Table alone reached only the newest four. The
  [complete walk](../../../packages/zig/transit-catalog/src/direct_storage_graph_test.zig)
  also reached the checkpoint and intermediate replay pages until the
  replacement covered all three. With a required receipt page missing,
  Catalog recovery failed. Lookup, full and pending history and a competing
  bind all returned `CatalogRecoveryRequired`. Both log tails stayed fixed.
- `zig build test-local-data-collection -Dlocal-data-collection-filter="client pages"`
  passed the [physical collection test](../../../tests/storage/local/direct_collection.zig).
  This test used a controlled clock and separate one-page trees with synthetic
  values to isolate each retention edge. The first pass reclaimed two
  allocations, including a known unreachable page. After replacement and
  trim the second reclaimed 971 allocations. All eight superseded directory
  pages were gone. The four current pages, three original Table outcomes
  and the zero logical history floor survived cold recovery. An initial
  setup error (`NoStorageCandidate`) was corrected by staging the unreachable
  page inside an explicit storage candidate.

The local logs under `.cache/retention/` were `9acd5a6a5a-catalog-clean.log`
(SHA-256 `8d33bfd10064ac0563f139f47a2b2fa16c12624bdbbf4c15bbbfa8ea15f6bda0`)
and `9acd5a6a5a-collection-clean.log` (SHA-256
`f4527189db5fdba5186a6e09709da974d55cebda997fb291f2018c5f3046f681`).

### Signed service and real reader grace

The `just test::direct-table-service token-retention` run began compiling
during development. The installed run recorded clean `9acd5a6a5` and both
binary hashes matched the subsequent contention and interruption runs built
on that commit. The definition was
`b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7`.
The private node used one resident page and the ordinary archive, trim and
direct collection owners.

A later Catalog bind received account operation ID 5. The missing reply
belonged to operation 4 at partition 2, exclusive position 7. Recovery
first read it beyond the checkpoint at 4. The replacement checkpoint
reached 11 and the persisted trim floor reached 8. Logical history
remained unlimited. Each collection completed its authorized cuts and
real reader grace before deletion.

| Observation | Storage epoch | Retained objects | Reclaimed objects | Reclaimed bytes |
| --- | ---: | ---: | ---: | ---: |
| After checkpoint replacement and trim | 3 | 135 | 18 | 25,267 |
| After rename, DROP and name reuse | 6 | 172 | 3,707 | 6,284,737 |

The retired Table still supplied the highest client generation during the
second sweep. The empty and populated snapshots remained readable. Retrying
the insert preserved the replacement's different row. On separate stopped
copies, removing the owners page from the directory, corrupting the token
page and truncating the final acknowledged frame blocked readiness with
`MissingDataIndexObject`, `ObjectDigestMismatch` and `WalHistoryMissing`
respectively. The original files recovered the exact receipt.

A further 65 Tables brought the total to 67 contributing partitions across
64 recovery slots. After cold startup the caller traversed nine inventory
pages and checked 70 account operations, including two pending bindings.
The original insert still matched and affected one row. The competing
Queue request conflicted and the Queue offset stayed fixed. Exact retries
left the account charges, history and WAL tails unchanged.

The private node SHA-256 was
`1818e02c3b2e867498ed59785099ca7c30bda2fd7c08e1e5fce2dbbfd590efe1`.
The signed caller SHA-256 was
`65ffc5711d31f6e56ef9d8e20f04f4673ef4431a092452d1f25c58cbdb8c5855`.
The local record `.cache/retention/installed1.log` had SHA-256
`94685b6f48be63c705ad7e36d1e85807d3b81643ccee97d4fc683c44f49b7539`.
All four `token-contention` and eight `append-interruption` cases passed
and the clean `formal` lane passed. These checks cover local retention for
a signed insert. They leave live revocation, quota contention, other
terminal decisions, power loss, distributed ownership and latency unqualified.

## Interrupted Table WAL append — 2026-12-19

What can a caller conclude if its Table insert loses the connection inside
the append? At [`54cc334b5`](https://github.com/spoke-sh/transit/commit/54cc334b58b68b8b7bea46de32c641c37b784801),
`nix develop --command just test::direct-table-service append-interruption`
passed eight fresh local disk installations. The [signed caller](../../../tests/catalog/tables/direct_token_contention.zig)
saved three previous operations and staged the insert and a competing Queue
binding. In seven cases the [private node](../../../tests/storage/local/append_interruption.zig)
observed the rival blocked at the directory lock before entering the
[local WAL](../../../contracts/TRANSIT_STORAGE_V1.md#local-wal-persistence).
The parent killed the process at a named I/O boundary and checked the old
prefix, suffix and checksummed metadata before starting a replacement.

| Stop or injected error | New bytes on disk | Exclusive frontier | First successful recovery |
| --- | ---: | ---: | --- |
| Before first byte | 0 | 2 | Verified absence |
| Within the payload | 2,952 | 2 | Truncated and synced only the incomplete tail |
| Complete write before sync, after segment sync, or after temporary metadata sync | 5,824 | 2 | Synced the complete frame before adopting the insert |
| After metadata replacement or after append returned before index publication | 5,824 | 3 | Recovered the original insert |
| Segment sync error with the node still running | 5,824 | 2 | Reopened and synced the complete frame |

In the live error case the disk owner required recovery. Signed lookup,
history and competing admission returned `AuthorityUnavailable`. On separate
copies, a failed recovery sync, a damaged frame and a shortened acknowledged
tail each prevented readiness. Killing a replacement during reconstruction
still left the original receipt recoverable. Successful opens synced the WAL
directory. These observations concern process death with the OS page cache
intact. They establish neither power-loss survival nor multi-node exclusion.

The [driver](../../../tests/storage/tables/append_interruption.py) confirmed
absence before resuming the insert in the first two cases. The other six
recovered the receipt by token before retry. All eight ended with account
operation 4, one new row, an unchanged pinned cut
and Queue offset, the original pending item and one new charge. The rival
conflicted. An exact retry and a further cold restart preserved the receipt
and both log tails. Each installation added one Table decision and zero
Catalog binds or settlements for the insert. All four
[contention orders](#installed-account-token-contention--2026-12-19) also passed.

Both ReleaseSafe executables used definition
`b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7`.
The local record `.cache/append/interrupted1.log` (SHA-256
`51cc80272a94b4370afcc429787a381bfbc7f3b2e66d2203d354dc03c7bc1810`)
contains source and executable hashes, the ordered events, suffix lengths,
frontiers and recovery results. The initial build stopped at a shadowed
Zig name before running any schedule. The corrected build ran all eight.

On [a repeat](https://github.com/spoke-sh/transit/commit/fe75b7157e3d97605c27cee150f436d380fb46ce),
the automatic recovery watcher shut down the listener while the sync error
response was in flight. The client observed `HttpConnectionClosing` and the
test failed. At [`27f46c8e8`](https://github.com/spoke-sh/transit/commit/27f46c8e89613a3b0f8399a9a136cea214ce9f9a)
the private executable held teardown after the watcher identified the
poisoned main WAL. Both the watcher and request had to observe failure
before the driver tested all three refusals. The ordinary node still
reopens automatically and can close an in-flight connection. All eight
cases and four contention orders passed. The live error case passed on
three further fresh installations. The corrected local records were
`.cache/append/27f46c8e89-append-interruption.log` (SHA-256
`c8f732b74496bc30a8b10aab87783b85e92f0ba7bbe86c3f23cad5346e6bce02`) and
`.cache/append/27f46c8e89-sync-repeats.log` (SHA-256
`862383c9d876a7e8c239de22bfeac730174f9f739d372eb998d0b1f8a7e4c746`).

At `54cc334b5` the clean formal lane passed, including 41 finite write-lifecycle profiles,
27 negative controls and the [disk replay](../../../tests/verification/models/write_lifecycle_state.zig)
with stale writer rejection. The first SQL run at that revision failed
during gateway startup because the reply fault used a local name that
shadowed the upstream address. After the [proxy fix](https://github.com/spoke-sh/transit/commit/a6347ec0c707714af53c5b1fb3f7a522cf4434f5),
`just test sql-sessions` passed through the ordinary SQL gateway. The [proxy](../../../tests/interfaces/sql_sessions/faults.py)
withheld successful `commit_table` responses for the selected INSERT and DELETE
tokens. The [second session](../../../tests/interfaces/sql_sessions/native.py)
retried the original DELETE after reinsertion, received the original counts
and found the new row intact. This exercises reply loss at the SQL boundary.
The process kills above used the signed direct service.
The local SQL record `.cache/append/a6347ec0c7-sql-sessions.log` had SHA-256
`0fecd45bfc4bdd6450646fea53312b3400dc57296014071a19e197819bc941e4`.

## Installed account token contention — 2026-12-19

Can a second signed request take a token between the first caller's final
absence check and its append? At
[`29b49f64b`](https://github.com/spoke-sh/transit/commit/29b49f64b8769c917dca33489ab639d053065a74),
`nix develop --command just test::direct-table-service token-contention`
ran the [direct token contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
on a fresh local disk installation per order. The [test executable](../../../tests/storage/local/token_contention_node.zig)
used the node's regular signed HTTP route and local store. It paused a
guarded append, observed the rival's failed attempt to acquire the same
directory lock, then let both requests finish through normal locking.
The rival entered only after publication and received `Conflict`.

The [driver](../../../tests/storage/tables/token_contention.py) checked the
WAL headers and payload digests independently of the append callbacks. Each
case started with one pending and one settled Catalog operation plus a
terminal Table receipt. The driver withheld the successful reply before the
caller saw an ID. Two readers observed the same winner through different
residents. After `SIGKILL`, the [caller](../../../tests/catalog/tables/direct_token_contention.zig)
looked up the saved token first, recovered account operation 4 and compared
the original reference and counts with the live observation. Both the
original request and another preparation of that request returned the same
receipt. Revocation denied disclosure until access was restored.

| First request | Rival | Table decisions | Catalog binds | New decisions on retry |
| --- | --- | ---: | ---: | ---: |
| Insert A | Enqueue | 1 | 0 | 0 |
| Enqueue | Insert A | 0 | 1 | 0 |
| Insert A | Insert B | 1 | 0 | 0 |
| Insert B | Insert A | 1 | 0 | 0 |

Both Tables started at local position 2. A Table win preserved the Catalog
position, changed one row and added no pending entry or settlement. A Queue
win initially created only pending work. Executing the recovered intent
added one Queue entry and settlement added one Catalog record. The previous
Table snapshots stayed empty. After more interleaved writes the first
account had 17 operations across three pages, with 10 pending across two
pages. A second account used the same token independently. Live and reopened
charges matched the submitted budgets. The [checker tests](../../../tests/storage/tables/test_direct_table_service.py)
also rejected missing contention, wrong or extra decisions, lost or duplicate
entries and incorrect account totals.

The clean formal lane passed at the same revision. Earlier Debug trials
hit a node startup stack limit and exposed two fixture mistakes. The
initial check expected the winning row before admission, and the probe
assumed every `bind` held Queue work. The corrected ReleaseSafe test used
the normal stack limit and definition
`b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7`.
The local record `.cache/contention/29b49f64b8/contention.log` (SHA-256
`d0d5afbb7331f252db7aa6b42a9daa24067c625449eff520f392932f5bafb407`) contains
source and executable hashes, events, charges and page cursors. Each Table
win recorded 48 successful file syncs and 11 immutable puts. The Queue bind recorded 30 syncs and five puts.
These counts include work between the pre-race lookup and the first
post-race observation. They measure calls at the file and object interfaces.
Physical device operations, power loss, interruption inside an append,
distributed writers and latency remain outside this result.

## Table decision recovery — 2026-12-19

Can an unobserved Table decision lose its account token to another owner?
At [`6ba08b7f9`](https://github.com/spoke-sh/transit/commit/6ba08b7f9df913e5e1c5fb1f2aa12a5abebeb3da),
`nix develop --command just test::write-lifecycle-model` passed 41 finite
safety profiles, three conditional progress checks and 27 named negative
controls. The [routing adapter](../../../tests/verification/models/README.md#account-wide-token-routing)
replayed nine split counterexamples, six further memory histories and six
disk histories. The local evidence file
`.cache/verification/write-lifecycle-model/20261219T111129-1256490/evidence.json`
had SHA-256 `2cacc0e72e105732a8659257f8b322b8b7c08bc6cbe6efdf1a28d600a3f78206`.

The driver killed separate children before the Table append, after the disk
append returned to the test adapter and during Table log reconstruction.
The starting checkpoint contained a prior terminal Table receipt. The account
also had one pending and one settled Catalog operation. Fresh owners observed
absence before append, rejected the stale writer and recovered operation 4
after append. A competing Queue request conflicted. The original retry left
both log tails unchanged, with four charges and one pending entry.

The same Catalog sources passed all 15 `client token` tests with a fresh Zig
cache. The checks included removing and restoring a required receipt page
after archive, trim, rename, DROP and name reuse. The disk adapter injected
an append refusal and an acknowledgement loss separately. These results
cover [local client receipts](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings).
They do not establish power-loss behavior, installed transport coverage,
distributed writer serialization or latency.

## Account-wide token routing — 2026-12-19

Can two operations win the same account token if a Table records its own
decision while a Queue still goes through Catalog admission? At clean source
[`90b28ee78`](https://github.com/spoke-sh/transit/commit/90b28ee78678fc348731dd10d64faced577d260a),
`nix develop --command just test::write-lifecycle-model` passed all 41 finite
safety profiles, three conditional progress runs and 27 named negative controls
across the write lifecycle, token and [joint routing](../../../tests/verification/models/README.md#account-wide-token-routing)
models. The installed [token contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
retained its separate Catalog acceptance and settlement decisions.

TLC 1.7.4 used one worker, seed 1, fingerprint 0, a 512 MiB heap and a
60-second limit per process. The following totals sum independent searches
of the routing model only. Every search exhausted its queue.

| Decision path | Safety profiles | Generated states | Distinct states | Separate fair Queue run, generated / distinct |
| --- | ---: | ---: | ---: | ---: |
| Split | 8 | 35,999 | 16,900 | 402 / 210 |
| Candidate combined Table | 8 | 41,323 | 14,410 | 786 / 334 |

All 12 routing controls violated their intended invariant. In the candidate,
allowing Queue admission between Table selection and append produced two
winners. Partition-local IDs collided in the account history. Declaring a
missing owner page empty lost a receipt during reconstruction. Those three
controls have no installed equivalent.

The Zig adapter replayed nine split-path counterexamples and six additional
histories, including both Table and Queue winners, against memory-backed
Catalog, Table and Queue owners. It recovered lost binding and data replies,
checked the original counts and final keys after a later insert, and compared
history, token lookup, pending work, account charges and Queue publication.
The earlier ten row and five token counterexamples also replayed.

Raw evidence under
`.cache/verification/write-lifecycle-model/20261219T013229-3450651/` includes
`evidence.json` (SHA-256 `98e4ff7429c88d23a159c9db31b10404c8a218379e327e207e193fcf42f2dbea`),
source and configuration hashes, TLC logs, traces and `routing-replay/`.
The adapter SHA-256 was
`191a4915009446db5c4129bed835310a876f9d797700e5274dd821d3fc0a7a1d`.
Progress assumes eventual availability, authority and weakly fair execution
after interruptions stop. These finite schedules leave physical durability,
nonempty checkpoint recovery, process death, installed SQL, runtime lock
ordering and performance for separate qualification.

## Portable release proof helper — 2026-11-02

This check asks whether Board's private authorization-provisioning driver can
execute after transfer to a runner without the builder's loader or libraries.
The current workflow belongs to the [build guide](../../../build/README.md)
and [pinned toolchain](../../../nix/README.md); the driver is a separate CI
artifact, outside the public runtime archives.

The [release run after PR #350](https://github.com/spoke-sh/transit/actions/runs/41569595235)
failed on both Linux architectures when the existing helper could not start.
A local build at `9d417462cff68cadb10301a5aaa7ed0eaca366a3` reproduced an
`INTERP` entry for `/lib/ld-musl-x86_64.so.1` and shared `libcrypto.so.3` and
`libc.so` dependencies. Selecting a musl target had not prevented shared-library
selection. The earlier interrupted local builds did not establish a pass.

At clean source `5370f232d0580f4d974cbdb1ba20a1169a566005`, the helper requires
static linkage and builds in `release-checks` against pinned static inputs.
Executed x86-64 Linux evidence is:

| Check | Result and scope |
| --- | --- |
| Toolchain and fast checks | `just doctor` and all 66 `just check fast` checks pass |
| Helper ELF inspection | No `INTERP` or `NEEDED`; SHA-256 `f8f4c42c25750441c7294bafcf2f9282098921e560ee6aa294558e5055335124` |
| Negative control | The installed proof's new ELF preflight rejects the previous dynamically linked helper before runtime startup |
| Static runtime | The source-bound Nix release builds and passes its install checks |
| Actual parent schedule | `nix develop .#release-checks --command just test::release .cache/m6-static-release-runtime` passes |
| Release packaging | Checksummed runtime archive, manifest, installer and Helm chart are produced with the same source identity |

The parent schedule executes the terminal/editor, SQL, retained restart and
supervisor-death recovery checks, followed by real Board catalog/SQL role
enrollment, four connection profiles, original definition/history/flush recovery,
retained placement and exact 145-row traversal with read-only and revocation
checks. This is installed execution, not just helper compilation.

The first separate archive-installation schedule, using only `/usr/bin:/bin`
and an explicitly copied helper, passes package identity, startup, terminal,
SQL and restart checks but fails during Board catalog setup with
`SqlOutcomeUnknown`. Its original token remains unresolved: observation through
the same binary after retained restart returns `MissingGatewayOperation`.
Neither observation establishes rejection or completion, and the SQL is not
resubmitted. The private failed installation remains at
`/var/tmp/transit-server-proof-o5470wvt`. This failure does not negate the completed
parent schedule or establish a cause for the uncertain submission.

A second independent archive run uses the identical runtime/helper bytes and
unchanged budgets in a fresh installation. It passes Board role enrollment and
all four connection profiles, then exhausts the existing 32-attempt metadata
declaration schedule. The original `definition-intent-900100.json` remains in
`/var/tmp/transit-server-proof-4_stckum`; an `inspect` of that saved request after
retained restart returns `not_observed`, not completion. The whole archive
schedule remains failed. Its log `m6-static-downloaded-proof-2.log` has SHA-256
`6270f173b51d0b12bdd22061ae175016b64566a8069b4eba024304b3d4062037`.
Neither archive failure establishes a cause or qualifies release publication.

Local raw evidence remains in the worktree's ignored `.cache/`: the successful
parent log `m6-static-release-proof.log` has SHA-256
`72f0bb4ba9299922f72b6e1ae26c0c9b9d6d14db0e22fde8342b6df78e578239`;
the failed archive log `m6-static-downloaded-proof.log` has SHA-256
`47544a6f9ce8be735a1f06d80e40152a8bc230fdc7df6e2203661f20f09feb9e`.
The companion `m6-static-release-runtime-build.log`,
`m6-static-release-package.log`, `m6-static-guard-negative.log`,
`m6-release-fast.log`, `m6-original-observation.log` and
`m6-declaration-observation.log` retain the other observations. These local paths
are not portable artifact links.

ARM64's static shell evaluates successfully but is not executed locally.
The subsequent Homebrew workflow correction selects each matrix architecture;
Homebrew and hosted release qualification remain separate checks. No dependency
pin, runtime policy, test deadline or existing assertion is relaxed. This record
does not qualify every release platform or close Milestone 6's remaining gates.

## Stream and Queue contract and bitmap foundations — 2026-10-29

This slice asks whether neutral append/settlement identities can distinguish
logical offsets, physical acceptance, traversal coverage and live-lease authority,
and whether bounded reusable Roaring containers can reject malformed encodings
without changing their caller's scratch state. The current owners are the
[Stream contract](../../../contracts/STREAM_V1.md),
[Queue contract](../../../contracts/QUEUE_V1.md) and
[bitmap component](../../../packages/zig/transit-bitmap/README.md).

At source `6d4e16c1a9cced2cea2d184dff9018cf6b2ab8e0`, rebased on
`fb8ca1465b5763c7be44a021401403ba5802fa21`, the pinned Nix environment executes:

| Check | Executed result and boundary |
| --- | --- |
| Clean-source fast checks | All 47 checks pass, including package versions, standalone package registration, diagnostic inventory and documentation links |
| Clean-source contract checks | All 18 checks pass, including reflected lifecycle schemas, independent full-width fixtures and missing-definition rejection |
| Queue finite model | 3,093 distinct states exhausted; nine intended guard removals produce the expected invariant violations |
| Bitmap `zig build test -Doptimize=ReleaseSafe` | Passes independent array/run bytes, dense/full containers, membership/set algebra, malformed/noncanonical inputs, alias rejection and a 100,000-operation deterministic mutation corpus |
| Bitmap `zig build check -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSafe` | Compiles the test artifact; this is not ARM64 execution evidence |

The fast and contract checks run inside the isolated clone created by
`just ci clean --lane core`; their completed reports and logs are retained at
`.cache/foundation-rebased/checks/fast.json` and
`.cache/foundation-rebased/checks/contracts.json`. They qualify those completed
subchecks, not an unfinished containing lane. The Queue model runs through
`just ci clean --lane formal`; its driver records the revision, dirty flag,
model/configuration/driver hashes, TLC version and completion. Local cache paths
are not portable artifact links.

The [model's finite scope](../../../tests/verification/models/README.md#finite-queuepartition-lease-and-turn-commit-model)
is three offsets on two keys, two claim generations, time in `0..2` and one
prepared turn/decision. It checks expiry before reassignment, revocation before
commit, original decision recovery, retained history and DLQ payload reachability.
It assumes atomic accepted state; dropping a derived cache models restart without
proving disk recovery, scheduling fairness or correspondence with a Queue owner.

The library supplies one low-16-bit container with fixed 8 KiB mutation scratch,
not a total-cardinality limit or a complete durable directory. Its APIs take no
allocator. These checks do not establish storage throughput, physical durability,
`.tdel`/`.tack` integration, installed Stream/Queue operations or Station migration.
The container codec does not replace an existing stored format. The initial
workspace fast checks exposed missing standalone-package and diagnostic-inventory
registration; those omissions were corrected before the clean-source passes.

## Expanded formal models, Zig trace replay and Lean 4 specifications — 2026-10-28

On development source based on `e124b972c4b8`, the `formal` lane expands to
thirteen tasks, adding four finite TLA+ specifications (`TransactionWorkspace.tla`,
`StorageLifecycle.tla`, `ResidentOwnerCache.tla`, `QueueLeaseTransaction.tla`),
automated Zig negative-control counterexample replay bridges for
`TransactionDecision.tla`, `WriteTokens.tla`, `TransactionWorkspace.tla`,
`StorageLifecycle.tla` and `ResidentOwnerCache.tla`, and three Lean 4 algebraic
specifications (`FuzeCell.lean`, `SchemaProjection.lean`, `CollationOrder.lean`):

| Task | Executed result |
| --- | --- |
| `just test::transaction-decision-model` | 3,227 distinct states exhausted; 6 negative controls detected and replayed against Zig `TransactionDecisionLog` |
| `just test::transaction-workspace-model` | 304 distinct states exhausted; 8 negative controls detected and replayed against Zig `DirectCatalog` and `TablePartition` |
| `just test::write-lifecycle-model` | 25 finite profiles exhausted; 15 negative controls detected and replayed against Zig `TablePartition` (10 lifecycle controls) and `DirectCatalog.admitClientToken` (5 token controls) |
| `just test::storage-lifecycle-model` | 1,200 distinct states exhausted; 6 negative controls detected and replayed against Zig `TablePartition`, `TableMaintenanceState`, `TableStorageRoots` and `TableGarbageCollection` |
| `just test::resident-owner-cache-model` | 149 distinct states exhausted; 5 negative controls detected and replayed against Zig `TablePartition.recoverSince`, `DirectCatalog` workspace isolation and `ReadCache` pin lifecycles |
| `just test::queue-lease-transaction-model` | 21 distinct states exhausted; 5 negative controls detected (Milestone 6 `QueuePartition` forward-design proposal) |
| `just test::sql-rewrites` | 19 named Lean 4 theorems across 4 specifications (`FuzeRewrite.lean`, `FuzeCell.lean`, `SchemaProjection.lean`, `CollationOrder.lean`) checked with zero `sorryAx` or warnings |

These checks establish bounded safety of the finite specifications, algebraic
theorems under their stated premises, and concrete negative-control trace rejection
against the Zig owners. They do not establish unbounded implementation refinement,
concurrent OS scheduling or physical power-loss durability.

## Durable private statements and account reservations — 2026-10-28

The question is whether an admitted private Table statement can recover its
original request, private data and provisional outcome after losing a reply,
while preserving public data, current authorization and aggregate admission
limits. The [Catalog component](../../../packages/zig/transit-catalog/docs/direct-catalog.md)
now owns those records. The [state model](../../handbook/internals/state-model.md#durable-private-table-statements)
explains the transitions and the embedding host's publication-fence obligation.

At merged source
[`e124b972c4b8`](https://github.com/spoke-sh/transit/commit/e124b972c4b847f5034b3197f0cfb45e6a5fd210),
a fresh committed-source clone, without inherited `TRANSIT_*` settings or
workspace build outputs, passes these checks inside the pinned `nix develop`
environment:

| Owner and command | Executed result |
| --- | --- |
| Protocol: `zig build test --summary all` | 74 tests passed |
| Catalog: `zig build test -Dtest-filter=transaction -Dtest-filter=direct graph -Dtest-filter=direct records --summary all` | 22 tests passed |
| Storage: `zig build test -Dtest-filter=transaction --summary all` | 13 tests passed |
| Installed service: `just test::direct-table-service` | 2,134 typed HTTP calls passed |
| `just ci clean --check contracts` | 18 checks passed |
| `just ci clean --check fast` | 46 checks passed |
| `just ci clean --lane formal` | Nine tasks passed |

The Catalog schedules reopen disk-backed WAL/object stores after lost statement
admission and outcome replies, recover the original private row value, and
verify unchanged public rows and WAL tails. A duplicate-key rejection survives
reopen with its consumed sequence; a different request cannot replace it, and
the next sequence can proceed. Current authorization gates repeated outcomes
and private-state reads. Separate schedules reject out-of-order and competing
pending statements. Workspace exhaustion preserves the original pending request
and previous private root rather than inventing rejection or abort.

Nine private Tables and their statement records exceed one directory page and
one resident cache page. The graph marks every private data segment and a
separately pending frozen intent, with at most three child jobs per traversal
step. This is a reachability check using volatile adapters. At ancestor
[`48405c6c20d6`](https://github.com/spoke-sh/transit/commit/48405c6c20d6ecb720e0657b8ab7ca3883a6162b),
the existing physical `zig build test-local-data-collection --summary all`
regression separately passes in a clean clone, reclaiming 25 and 1,026
allocations in its two collection passes. It exercises the changed generic
walker but contains no transaction workspace, so it does not establish physical
collection safety for private transaction data.

Account reservations survive a lost begin reply and disk reopen. All six
dimensions are summed across transactions and login roles before another
coordination partition is allocated. Lowering an admission ceiling does not
hide an already accepted receipt. Persisted usage without explicit reservation
counters rejects instead of defaulting to zero. These checks cover account
admission capacity, not deployment-wide scheduling or physical disk quotas.

At `48405c6c20d6`, a clean-source `just test::direct-table-service` run passes
2,131 typed HTTP calls. The existing Table lifecycle, lost replies, retained
reads, three restarts and current-authorization schedules pass alongside the
new caller checks. Independent proxy assertions verify `400 InvalidRequest`
for all four reserved cut/workspace formats and `503 StorageQuota` for a begin
whose requested reservation exceeds the account ceiling. Original token lookup
then reports no admission. This installed capacity case refuses before reading
the deliberately nonexistent selection; aggregate sums across several accepted
begins are exercised by the component schedules above. The raw service log is
`.cache/m5-48405c6c20d6-service.log`.

The same installed suite passes at merged source `e124b972c4b8` with 2,134 typed
calls, retaining main's added bounded storage observations and response-pressure
schedules. Both disconnect and deadline closure recover the original accepted
operation and release the retained response allowance. The final raw log is
`.cache/m5-e124b972c4b8-service.log`. These existing Table callers exercise the
definition cutover and admission refusals; they do not execute private statements
or establish installed multi-Table transaction support.

A focused omitted-claim control at `48405c6c20d6` removes
`try c.OperationBinding.claimTransactionStatement(self.allocator, self.data_objects, request);`
and executes the lost-admission recovery test. Three imported tests pass; the
target fails at the intended `DataIdentityConflict` assertion because the same
operation autocommits. Restoring the exact source passes all four selected
tests. The original and mutated `DirectCatalog.zig` SHA-256 hashes are
`0141054faab45a9221a5a812affdb895f8493e3faf258234f1d1629138d4f99a` and
`78a64a27d58b16960ca447d82d97f688404fd3e2c3b3cb098835e3c303a81bc6`.
This is a production guard control, not automated TLA+ trace replay or
implementation refinement. The formal lane reruns the existing finite models;
their bounds and assumptions remain unchanged.

The broader local Catalog suite passes 117 tests over the implementation at
[`7280f3bd4f55`](https://github.com/spoke-sh/transit/commit/7280f3bd4f55b4a635b5e82852e3009c723090a3).
Its log is `.cache/m5-catalog-full-reservations.log`. An earlier full-suite
compile exposed an unhandled value edge in an existing walker test; the switch
was completed before this pass. A later strengthened private-row assertion
initially referenced the wrong schema owner and was corrected before
`48405c6c20d6`. Those compiler failures are not negative-control detections or
passed runs. The handbook lint, type checks, site tests and production build
also passed before the merge (`.cache/m5-docs-check.log`).

Raw commands, revisions, per-phase exit codes and timings are retained in
`.cache/m5-clean-workspace-e124b972c4b8.json` and
`.cache/m5-clean-workspace-48405c6c20d6.json`, with per-phase
`.cache/m5-{revision}-{phase}.log` files. Clean contracts, fast and formal
evidence is under `.cache/ci/clean/e124b972c4b8-transit-ci-q7oj00pk/`,
`.cache/ci/clean/e124b972c4b8-transit-ci-z54a3lo6/` and
`.cache/ci/clean/e124b972c4b8-transit-ci-ssv_bf_l/`, respectively. These local
paths are not portable artifact links.

The accepted workspace and reservation records require the regenerated current
definition; prior definitions and missing compatibility fields reject. No
private statement API or SQL transaction caller is installed by this change.
Table preparation, common-decision visibility, commit/abort recovery, savepoints,
cleanup and installed transaction anomaly/failure qualification remain open.
The full native/core suite was not run. Neither disk reopen, the collection
regression nor the formal lane establishes host power-loss behavior, arbitrary
program serializability or a transaction liveness guarantee.

## Catalog-owned common cuts and mutation buffers — 2026-10-28

At source [`673ebae2870c`](https://github.com/spoke-sh/transit/commit/673ebae2870cf6b0cc605f03754dcfd1448cef2d),
the [Catalog component](../../../packages/zig/transit-catalog/docs/direct-catalog.md)
acquires an explicit Table selection under its embedding host's publication
fence. It publishes one source-directory commitment after retaining every
original pin and checking a common writer/policy epoch. Generic progress updates
cannot replace transaction state; generic caller records cannot stage or read
the server-owned acquired-cut format. Logical guards carry interpretation and
conflict frontiers separately from the exact pins' retention obligations.

A clean checkout of that source, with no inherited `TRANSIT_*` environment or
workspace build output, passes the following package selections inside
`nix develop --option eval-cache false`:

| Owner and command | Executed result |
| --- | --- |
| Protocol: `zig build test --summary all` | 72 tests passed |
| Catalog: `zig build test -Dtest-filter=transaction -Dtest-filter=direct records --summary all` | 14 tests passed |
| Storage: `zig build test -Dtest-filter=transaction -Dtest-filter=Table build memory -Dtest-filter=Table no-op receipts -Dtest-filter=Table acceptance recovers -Dtest-filter=flushes large values --summary all` | 18 tests passed |

The Catalog schedules reopen disk-backed WAL/object stores after lost pin and
cut-publication replies across 11 Tables, recover the original pins, reject
intervening logical/definition changes and mixed policy epochs, preserve a
WAL-inclusive cut through physical flush, and recheck current read access after
acquisition. Seventeen acquired sources exercise directory pages beyond one
resident page. Retained-graph traversal verifies those pages' reachability; it
does not execute physical deletion. Other controls reject generic progress
replacement, reserved-record access, caller-supplied catalog-wide selection and
insufficient temporary memory without publishing a partial cut.

At [`97c84aafa6f8`](https://github.com/spoke-sh/transit/commit/97c84aafa6f829815a4f138d68aa53d9e516de3b),
the interrupted-acquisition case constructs an impossible vector: retain A,
change A, then change B before resuming. Old A with new B never existed as one
cut. A fresh committed-source clone passes the 14-test Catalog selection. A
single omitted-guard control removes
`try basis.requireUnchanged(transactionTableGuard(access.view.table.root));`
and runs `zig build test -Dtest-filter='transaction common cut preserves WAL rows' --summary all`.
Three imported tests pass and the targeted test fails at its expected
`TransactionConflict` assertion because acquisition returns a complete two-source
cut. Restoring the exact source passes all four selected tests. This exercises
the model's acquisition obligation against the real owners using volatile
WAL/object adapters; it is a manually constructed counterexample and control,
not automatic TLA+ trace replay or implementation refinement. Source hashes,
commands, exit codes and original diagnostics are retained in
`.cache/m5-acquisition-control-97c84aafa6f8.json` and
`.cache/m5-acquisition-97c84aafa6f8-{baseline,omitted-guard,restored}.log`.

Private workspace schedules now use the 16 MiB admission default. Row and
comparison buffers scale with the proposed rows, and segment output grows from
64 KiB within its existing maximum and build allowance. A small mutation's
measured builder peak is below 1 MiB; a limit just below that measured peak still
refuses the mutation. The existing large-value flush exercises growth beyond a
256 KiB column page. These are bounded allocation checks, not zero-allocation or
throughput claims. Borrowed owners, provider buffers, fixed stacks, caller
results and aggregate concurrent capacity retain separate owners. A local broad
Table run over the buffer implementation committed in
[`fb126cdd4`](https://github.com/spoke-sh/transit/commit/fb126cdd41d952a3c1a409267a0f341e3ce77806)
passes 84 tests; its raw log is `.cache/m5-table-buffer-tests.log`.

Clean-source fast checks pass all 45 checks at `673ebae2870c`. Contract checks
pass all 18 checks and the formal lane passes all nine tasks at its ancestor
[`e1a440f7b437`](https://github.com/spoke-sh/transit/commit/e1a440f7b43797eb549924d7fc8d9915b9c0ac29).
The later change adds the HTTP ownership-refusal mapping and its caller check;
it changes no model or generated contract. The transaction models retain their
finite algorithm bounds and do not establish production refinement.

Raw package commands, source revision, exit codes and timings are in
`.cache/m5-clean-focused-673ebae2870c.json`, with
`.cache/m5-clean-673ebae2870c-{protocol,catalog,storage,service}.log` beside it.
Clean fast evidence is under
`.cache/ci/clean/673ebae2870c-transit-ci-t_ur4k_z/`; contract and formal evidence
are under `.cache/ci/clean/e1a440f7b437-transit-ci-e8sw87zz/` and
`.cache/ci/clean/e1a440f7b437-transit-ci-wb_m00lp/`. These local paths are not
portable artifact links.

Earlier runs exposed oversized fixed buffers and an obsolete test assumption
that a small mutation must allocate over 4 MiB. Those failures were corrected
before the bounded tests above. Regeneration initially encountered a reactive
fixture carrying the previous definition; regenerating fixtures before browser
descriptions resolved it. A clean fast run then detected diagnostic inventory
drift after Zig formatting removed unnecessary enum quotes; the inventory was
regenerated and the clean fast checks rerun. Those failed runs are not counted
as passed.

The first service run at `673ebae2870c` stopped at the new reserved-record check:
the assertion expected the wire name `InvalidRequest`, while the shared typed
client reports that HTTP refusal as `Rejected`. The node's response was already
`400 InvalidRequest`. The corrected caller assertion and an independent proxy
check of the exact HTTP status/body are committed in
[`43e47b244`](https://github.com/spoke-sh/transit/commit/43e47b24484d2dece11fdf149e7b3b8cd6dae4b1).
The failed run's log and per-phase exit codes remain in the paths above; its
three package checks passed, but its service phase did not.

The corrected service schedule passes from a fresh committed-source clone at
`43e47b244`: `nix develop --option eval-cache false --command just test::direct-table-service`
executes 2,126 typed HTTP calls, including the reserved-format refusal, existing
Table CRUD/DDL, lost replies, retained WAL/segment reads, three node restarts and
current authorization changes. This exercises the existing Table callers across
the definition cutover; it is not an installed transaction-acquisition proof.
The successful command, source and exit code are recorded in
`.cache/m5-clean-focused-43e47b24484d.json`; raw output is
`.cache/m5-clean-43e47b24484d-service.log`.

This qualifies acquisition and private evaluation components, not an installed
transaction service. The host still supplies the publication fence. Durable
executing workspaces, aggregate quotas, participant preparation, common-decision
visibility, cleanup, SQL/session callers and installed transaction anomaly and
failure schedules remain open. The full native/core suite was not run for this
change. Neither these component tests nor the formal lane establish power-loss
behavior or end-to-end serializable transactions.

## Local Table transaction algorithm model — 2026-10-28

At source [`c232888e9a66`](https://github.com/spoke-sh/transit/commit/c232888e9a66a28b664a9eb3beaa1edbc7f27f13),
`nix develop --command just ci clean --lane formal` passes all eight tasks from
committed source. The new
[Table transaction model](../../../tests/verification/models/README.md#finite-local-table-transaction-model)
exhausts five finite configurations with two transactions and two Tables:

| Statement program | Distinct states exhausted |
| --- | ---: |
| Write skew | 18,706 |
| Two-Table publication with a read-only observer | 22,315 |
| Savepoint rollback | 25,114 |
| Private read-your-writes | 19,850 |
| Competing preparations | 36,378 |

Each configuration includes interrupted incremental pin acquisition and
definition changes. All seven independent missing-obligation controls produce
their named invariant violation: serializability, retained read dependencies,
atomic visibility, exclusive predecessor barriers, current definitions,
read-your-writes and common-cut acquisition. The latter admits stale partial pins
after acquisition loses its fence and detects a vector that never existed as a
common data/definition cut. The original decision model separately exhausts
3,227 states and detects its six existing negative controls.

The locked TLC uses one worker, fingerprint/seed `0`/`1`, a 512 MiB heap and a
60-second limit per configuration. There is no depth cutoff or fairness claim;
blocked and terminal states are permitted. The runner rejects incomplete
exploration, malformed traces, wrong invariant failures and tool errors. An
earlier local edit failed parsing; it was corrected before this committed-source
run and is not counted as passed.

Source hashes, actual configurations, commands, logs, state counts and explicit
counterexamples are retained locally under
`.cache/ci/clean/c232888e9a66-transit-ci-79wt_k1g/verification/` and by the formal
CI artifact. The clean timing/completion record is in the same directory's
`formal.json`. These local paths are not portable artifact links. Task-ownership,
CI-selection and invariant checks also pass; the documentation checker validates
7,522 local links across 663 files at this source.

This checks the selected finite algorithm, with atomic fenced journal decisions
assumed from the separate decision model. It adds no production trace replay,
implementation refinement, physical recovery experiment, retained-graph or
resource qualification, constraint proof or installed transaction support.
Arbitrary programs and transaction/Table cardinalities remain outside these
finite configurations.

## Transaction admission and private Table evaluation — 2026-10-28

At source [`6b6672b9881f`](https://github.com/spoke-sh/transit/commit/6b6672b9881f90f7477e20f8c28315f195bc826e),
Catalog token admission reserves an exclusive coordination partition with the
original begin descriptor. `TableWorkspace` evaluates private row and predicate
DML over a retained Table pin without accepting a public Table WAL record.
These are separate component capabilities: the Catalog does not yet own or
recover an executing workspace.

Focused `zig build test -Dtest-filter=transaction --summary all` runs inside
`nix develop` pass seven Catalog tests and thirteen storage tests. The Catalog
schedules cover a lost accepted reply, disk reopen, competing token proposals,
exclusive partition allocation, quota and malformed-selection refusals, current
CONNECT denial, and traversal of 73 selection descriptors with one cached page.
That traversal verifies retained index pages; it does not run physical deletion.

The workspace schedules exercise private insert/predicate-update visibility,
rollback without reusing consumed statement identities, disk object reopen,
read-only refusal, revoked or released-pin reads, and unchanged public roots and
WAL tails. The caller explicitly retains the workspace descriptor across reopen;
there is no durable workspace-state owner in this profile. A 64 MiB evaluator
allowance meters initialization, retained caches and mutation builders through
destruction. Separate controls refuse initialization at 4 KiB, a statement at
1 MiB, and a statement under a 4 KiB Table build cap; parent allocation failure
remains distinct. Borrowed owners, provider buffers, stack capacity, caller
results and aggregate concurrent transactions are outside this leaf budget.

Clean-source `just ci clean --check contracts` passes all 18 checks, including
regenerated schemas, bindings and independent signing fixtures. Clean-source
`just ci clean --lane formal` passes all seven tasks; the unchanged transaction
decision model exhausts 3,227 states and detects all six negative controls.
These selections are not the full integration suite.

At descendant [`2f91d795f`](https://github.com/spoke-sh/transit/commit/2f91d795f69ab49aa9a1ce02c67eafb292a5e4a3),
`just test::direct-table-service` passes 2,125 typed HTTP calls across CRUD/DDL,
lost replies, retained reads, current authorization changes and three restarts.
This checks the existing autocommit and snapshot callers through the definition
cutover; it is not an installed transaction caller proof. The source also maps
invalid transaction selection requests to `InvalidRequest`. Documentation checks
pass 7,514 local links, TypeScript validation, nine site tests and the site build.
The additional local logs are `.cache/m5-final-direct-service.log` and
`.cache/m5-final-docs.log`.

Raw records are retained locally under
`.cache/ci/clean/6b6672b9881f-transit-ci-wb75pc7s/` (contracts),
`.cache/ci/clean/6b6672b9881f-transit-ci-be6t_428/` (formal),
`.cache/m5-final-catalog-transactions.log` and
`.cache/m5-final-storage-transactions.log`. Each clean record identifies its
committed source, commands and completion. These local paths are not portable
artifact links. An earlier core attempt at `0f6cd9940747` detected an application
signing fixture that had not been regenerated; that run was stopped after the
failure and is not counted as passed. The corrected fixture is included in
the source and contract checks above. Its failed log remains at
`.cache/m5-admission-clean-core.log`.

No common-cut acquisition, durable workspace retention/settlement, participant
preparation, common Table visibility, serializable execution, SQL transaction,
savepoint/cursor interface, installed transaction caller or process-death proof
follows from these component checks. The
[component guide](../../../packages/zig/transit-storage/docs/transaction-decisions.md)
and [token contract](../../../contracts/DIRECT_TABLE_V1.md#durable-client-token-bindings)
state the implemented boundaries and required host integration.

## Transaction decision components — 2026-10-28

At source [`de13724093d5`](https://github.com/spoke-sh/transit/commit/de13724093d5535914b53759ecdae43d01882554),
the storage library supplies immutable paged participant directories and a
fenced journal for one frozen original transaction attempt and one decision.
The [integration contract](../../../packages/zig/transit-storage/docs/transaction-decisions.md)
defines their actual boundary and the remaining catalog/Table obligations.

`nix develop --command just ci clean --lane formal` passes all seven tasks from
committed source without inherited workspace build outputs. The
[decision model](../../../tests/verification/models/README.md#finite-transaction-decision-model)
exhausts 3,227 distinct states from 22,394 generated states with one attempt,
two written participants and two coordinator epochs. All six independent
missing-obligation controls produce their named invariant violations and complete
recognized counterexamples. The locked tools are TLA+ 1.7.4/TLC 2.19 with one
worker, seed `1`, fingerprint `0`, a 512 MiB heap and a 60-second limit per run.
There is no depth cutoff, fairness assumption or liveness claim.

`nix develop --command just ci clean --check contracts` passes all 18 generated
contract and independent fixture checks at the same source. Focused component
checks pass 71 protocol tests and ten storage tests selected by `transaction`.
The complete storage package run passes 149 tests. The latter began before the
fixed-scratch decoder change; the focused ten-test run exercises that change.
These runs cover exact retry, disk reopen, complete preparation membership,
pre/post-append errors, current authorization callbacks, fencing and memory
refusal. They do not include installed transaction callers.

Raw clean records are retained locally under
`.cache/ci/clean/de13724093d5-transit-ci-736nqa89/` (formal) and
`.cache/ci/clean/de13724093d5-transit-ci-7uafacge/` (contracts). The formal record
includes source/configuration hashes, exact commands, completion and
counterexamples under `verification/transaction-decision-model/`. These local
paths are not portable links; the formal CI artifact retains that directory.
The decision model SHA-256 is
`47a34b71e4cfd11d9117eb93d639a0d12f171a695e1519ceac5388d60c879487`.

The model assumes atomic conditional log append and truthful participant
verification while the host holds all required guards. Its operation-boundary
mapping is reviewed, without automatic Zig trace replay or a refinement proof.
Component tests supply verification callbacks rather than actual Table prepare
owners. No consistent-cut acquisition, common Table visibility, serializability,
SQL transaction, retained-graph integration, process-death or power-loss result
follows from these checks.

An earlier clean core attempt crashes in the local catalog authorization test;
the same failure reproduces at original base `87a10e4f2`. The dependency
[`2c7fbab25`](https://github.com/spoke-sh/transit/commit/2c7fbab25b35481cdd97f41ff35db822cf3ae89e)
moves retained test responses out of nested stack frames. The formal/contract
results above do not qualify the complete core lane or that test's runtime.

## SQL result progress and session models — 2026-10-27

At source [`50a83f2c2130`](https://github.com/spoke-sh/transit/commit/50a83f2c21301cdd915aa2c7e0ae2d937e95c626),
finite SQL result exploration checks truthful completion, consumption/release
independence and current server disclosure rights. The
[model guide](../../../tests/verification/models/README.md#finite-sql-result-models)
defines the abstractions and reproduction commands; the
[public account](../../handbook/internals/query-engine.md#finite-result-transition-models)
explains their relationship to the logical result and session contracts.

Both runs use the locked TLA+ 1.7.4 distribution, TLC 2.19, one worker,
seed `1`, fingerprint `0`, a 512 MiB Java heap and a 60-second limit per process
on Linux x86_64. The replay binary uses Zig `0.17.0-dev.2267+48abf1a34`.
No depth cutoff, fairness assumption or liveness property is used.

| Row bound | Progress states | Progress edges replayed against Zig | Session states | Outcome |
| --- | --- | --- | --- | --- |
| 2, ordinary formal lane | 1,919 | 74,381 | 9,886 | Both graphs exhausted; all seven guard controls detected |
| 3, focused expanded run | 4,001 | 190,812 | 27,888 | Both graphs exhausted; all seven guard controls detected |

The two-row run executes through
`nix develop --command just ci clean --lane formal` against committed source
without inherited workspace build outputs. All six formal tasks pass, including
the existing Console model after extraction of shared TLC parsing/replay helpers.
`nix develop --command just ci clean --check fast` also passes all 40 checks.
The expanded command is
`nix develop .#ci-formal --command just test::statement-result-model --rows 3`;
its record identifies the same clean committed source.

Five progress guard counterexamples replay against the real `Progress` owner
and match the safe model while differing from the violating model. Two session
guard counterexamples check the abstract protocol only. The removed disclosure
guard exposes a cached zero-row terminal reply after revocation; the removed
repeat guard exposes duplicate row occurrences despite locally plausible counts.
Runner controls reject failed tools, unfinished exploration and malformed evidence.

Raw records are retained under the worktree's
`.cache/ci/clean/50a83f2c2130-transit-ci-icdam_ch/`, including
`verification/statement-result-model/20261027T204333-2294714/evidence.json`,
and `.cache/verification/statement-result-model/20261027T204353-2302003/`.
The clean fast-check record is
`.cache/ci/clean/50a83f2c2130-transit-ci-v_b3b_ov/`.
These local paths are not portable artifacts. The formal CI task retains the
same source/configuration hashes, commands, graph, logs and counterexamples under
its `statement-result-model` artifact directory. The progress model SHA-256 is
`b28016393b81f5aef704d1f5b699c12d829afa51d870f4983db3c35045b5c809`;
the session model SHA-256 is
`ed2c26714fb84e3929e48b79433791a50331ee0435606bd673350e3c70e4fe47`.

Supporting worktree checks pass: `just test::sql-wire-contracts` runs the six
SQL/result/client/adapter package suites and independent wire fixtures;
`just transit-docs::check` passes source checks, types, nine tests and the
production site build. Task ownership, CI runner controls, links and whitespace
also pass. These selected checks do not constitute full integration qualification;
installed `test::sql-sessions`, other clean lanes and the four-row model profile
were not run for this change.

The session model has no native adapter/server replay. It starts after successful
initial execution and abstracts authorization into an atomic disclosure predicate.
The result models establish neither arbitrary Zig histories nor SQL computation,
codec correctness, scratch ownership, physical transport/storage, uncertain
write settlement, cancellation-versus-publication decisions or transactions.

## Shared direct preview repository check — 2026-10-24

`nix develop -c just check` passes on frozen source `1af0494e7`, including
contracts, independent fixtures, the disk-backed unit suite, CLI diagnostics,
console history, frontend checks and the documentation tests/build. Later host
inspection, administration, dependency and resource changes have their own scoped
evidence below and require the final combined and clean-checkout gates. This run
is not `just ci-clean` or installed-placement qualification.

## Installed lifecycle qualification checkpoint — 2026-10-26

[Retained task records](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-qualification-2026-10-26/report.json)
distinguish completed checks from partial lanes. Local clean `check-core` passes
at `9ab5fb64a` in 1,877.37 seconds. Full `just check` subsequently passes in the
same committed checkout. Eighteen core tasks pass before `test::station` fails
its captured-query completion deadline; the containing lane does not pass.

Clean bindings-2 at `90b0fc45e` completes all five owning tasks: Go (297.17
seconds), C/C++ (2,732.99), Java (756.83), .NET (666.85) and BEAM (1,753.81).
The BEAM task includes Erlang and Elixir. The retained task inventory, completion
metadata and compressed log identify that earlier revision and definition;
this is not final-source qualification after the later cutover and fixes.

Hosted run `40274455146` executes merge revision `7afcbcc7f`, including main's
count-range changes. Both launcher tasks pass. Eight experience tasks pass,
including Board/docs checks, observability, server logging, direct Table SQL,
direct fault recovery and database/native session lifetimes. `server-sql` then
fails on a capacity refusal with empty stdout during its Unicode read; later
experience tasks do not run. Its fixed Unicode/NULL observations now use the
existing 30-second capacity-refusal window, alongside the two fixed COUNT
queries. No mutation, denial, partial result or generic error uses this path.
The four unfinished core/growth/SDK lanes were cancelled when superseded by
run `40278906228`; they are not complete passes.

The [local diagnostic record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/installed-sql-diagnostics-2026-10-26/report.json)
retains the separate cancelled-append/restart failure. Its console was killed
by the fixture after 180 seconds, before the client's existing 270-second
accepted-operation settlement budget. The fixture now allows 300 seconds and
preserves the original SQL exception if cleanup finds an already-joined worker.
The following rerun executes those fixture and diagnostic changes.

The clean experience rerun at `e3dd9e68a` passes its first five tasks, including
server logging's native-attempt assertion. Installed direct SQL then passes
Table DDL and namespace checks, abrupt restart, retained operation inspection,
and deliberate Table deletion. After the next restart, the final CREATE for
name reuse returns `SqlOutcomeUnknown`; no SQL resubmission follows. The retained
manager log records native unavailability, replacement and exhaustion of the
three-restart budget while reconciling an original activation grant. This is a
failed 855.99-second task, not successful original-CREATE recovery or completion
of the experience lane.

The later public observation of that retained installation finds original
CREATE 751 still `uploading`, with no outcome or visible Table. No SQL is
resubmitted. This is incomplete intent publication, not accepted execution or a
recovered successful CREATE. The [retained observation](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/installed-sql-diagnostics-2026-10-26/final-create-observation.json)
and controller identify the exact binary hashes and operations inspected.

A fresh diagnostic installation using the same `e3dd9e68a` binaries passes the
complete unchanged direct Table schedule in 205.84 seconds, including final
name reuse. A native exec wrapper captures stderr; it changes the configured
artifact path/hash for that fixture, but executes the same binary and PID.
The heavy repository unit stage has finished before this run; this is not a
matched load comparison or an explanation of the earlier failure. Successful
fixture cleanup removes its native stderr file. The retained controller,
binary hashes and final task log establish the observed pass. The normal hosted
direct Table task also passes at the same Git tree, without that wrapper.

After the Station task correction, full `just check` passes in 1,573.24 seconds.
Its controller starts at `31b48b73e` with the task patch; the task/documentation
commit `2f5018ad2` lands during the unit stage without changing runtime sources.
The subsequent committed-HEAD clean launcher lane at `2f5018ad2` passes both
tasks: build smoke in 48.54 seconds and local launchers in 442.23 seconds.
The [validation record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-qualification-2026-10-26/post-168-validation.json)
and separate launcher metadata retain those source boundaries. These are
completed checks; the remaining combined lanes are still separate gates.

## Installed lifecycle follow-up and Station CI dependency — 2026-10-26

The [retained records](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-post168-2026-10-26/report.json)
include a further full `just check` pass after the database-client correction.
Committed-checkout experience at `0582556e3` passes nine tasks, then fails an
UPDATE in local SQL authentication. Public signed inspection after restarting
that same installation finds original operation 194 still `uploading` and
dispatch-ineligible, with no terminal outcome. SQL is not resubmitted. This is
incomplete publication, not accepted execution or successful UPDATE recovery.

A fresh diagnostic using the same binaries and explicit exec wrappers loses a
CREATE connection after `native.append` reports `Canceled` and the WAL requires
recovery. The retained native/gateway stderr identifies that sequence, but not
the cancelled I/O stage or its environmental cause. A subsequent full diagnostic
passes local authentication and accepted-owner bootstrap recovery with a node
rebuilt to label WAL I/O failures; none occurs. Its patch and changed binary
hash are retained. Neither diagnostic is an installed-adjacency qualification;
no diagnostic instrumentation or recovery-gate change ships in the runtime.

Hosted run `40285606874`, at merge revision `c19beb45e`, passes the first twelve
experience tasks, including the complete source-bundle SQL schedule (636.39
seconds) and Board query recovery. Its final Station launcher task fails at
import because the experience shell lacks PyArrow. The shell now supplies
PyArrow 23.0.0 from the existing locked nixpkgs input. At `0a0f46ec5` plus that
shell/documentation patch, `nix develop .#ci-experience --command just
launchers::local::test-station` passes registry/call/Arrow exchange, worker
recovery and upgrades, Board provenance, and persistent stop/start. Injected
read refusals cause one courier replacement in 30.381 seconds and query completion
in 16.581 seconds, within the unchanged separate 60-second deadlines. Doctor,
Nix formatting and imports pass; compiler/package pins and lockfiles are unchanged.

Hosted bindings-2 also completes all five Go/C/C++/Java/.NET/BEAM tasks at
`e4b4955cb` (4,226.22 seconds) and `289e42b40` (2,726.58 seconds). Both use the
current shared definition; BEAM includes Erlang and Elixir. Their exact task
inventories and metadata are retained. These completed SDK lanes and focused
Station pass do not complete the failed experience lanes or the remaining
combined qualification.

## Installed lifecycle qualification after CI prerequisites — 2026-10-26

The same [evidence bundle](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/catalog-prefix-2026-10-26/report.json)
retains completed hosted core at `c19beb45e`: all 28 tasks in 3,537.72 seconds
under the revised outer cap. Bindings-1 at `e4b4955cb` completes all seventeen
tasks in 6,951.89 seconds with the current shared definition. Together with the
separately recorded bindings-2 pass at that revision, all SDK tasks complete.
These source-attributed passes predate the catalog-prefix implementation.

At committed `14c7175e3`, full `just check` passes in 249.15 seconds. Clean
experience passes seven tasks, then its lifetime fixture's initial INSERT
reports `SqlOutcomeUnknown`. Public signed status after restarting that same
installation finds original operation 98 `uploading`, dispatch-ineligible and
without a terminal outcome. SQL is not resubmitted. A same-binary diagnostic
with explicit exec wrappers passes all lifetime phases in 168.26 seconds; the
normal owning task then passes in the corrected CI shell without wrappers.
Neither establishes the failed clean run's cause or turns it into a pass.

Hosted run `40293594898`, merge revision `b22d9a03b`, completes all thirteen
experience tasks in 2,327.25 seconds, including installed SQL authentication,
lifetime/recovery, Board queries and the Station launcher. The subsequent
Chromium schedule passes four of five tests, then rejects the query JavaScript
asset at **913,584 bytes** against the unchanged **900,000-byte** bound. Its
trace and page context remain in artifact `12639750899`; task metadata and the
job log are retained here. The combined experience/browser job has failed and
does not establish final qualification.

## SQL branch integration of seeded simulations

The SQL branch rebases onto `a53d6262` (merged PR #33), preserving the expanded
resource, shared Session/courier, component and external fault suites. The
consolidated query and protocol owners remain in use. All 75 rebased commits
retain their author dates and use matching committer dates. Conflict resolution
preserves both task/invariant inventories and roadmap scope; Session and courier
production files match main exactly.

On development source based on `9140972c`, pinned Zig
`0.17.0-dev.2267+48abf1a34` and the bindings shell:

- Full `just check` passes, including unit tests, generated contracts, CLI
  diagnostics, frontend checks and the documentation build. Final direct checks
  pass 4581 links across 480 files and 56 invariants/53 bounds/13 SDK scenarios.
- `just test::domain-simulation --seeds 8` passes **40 package schedules with
  identical replay in 13.302 s**. The new catalog domain runs 512 requests over
  eight seeds: 128 fresh Tables and 128 conflicts of each kind. Every round
  injects a point/page failure and compares committed state with an independent
  accepted-request ledger; seeded choices also cover revocation, discarded
  proposals and replacement after lost replies. Each seed ends with 115 keys,
  sixteen created Tables and all 64 original receipts. Sorted bounded pages and
  changed-cut rejection are checked throughout.
- The catalog test binary SHA-256 is
  `8d69a473d37ba62b800965f8f0f372c11b58f20aab3ff522c421062fecc53a05`;
  runner SHA-256 is
  `2b157b687d1c9f12e87efc56f7277e7b0605e802099da974846d694a3c361a06`.
  `.cache/verification/domain-simulation.json` records all five binary hashes,
  source/dirty status and per-seed trace hashes; its adjacent directory retains
  original and replay events/logs.

Logs are `/tmp/transit-sql-pr33-full-check.log` and
`/tmp/transit-sql-pr33-domain.log`. These private-turn stores model atomic
publication; they do not qualify physical journal faults, native catalog growth,
signed transports or installed SDKs. Compiling catalog policy/receipt mutants
are registered for the committed-source checker; registration alone is not a
passed mutation proof. Separate execution results follow their completed runs.

Committed `08fd00a6` also passes `just test::domain-simulation-mutations`.
All seven compiling mutants are detected by executed assertions, including the
new current-create-policy bypass (2.420 s) and overwritten receipt position
(2.375 s). The baseline and original five component defects pass their expected
checks; build failures are not counted. Evidence is
`.cache/verification/domain-simulation-mutations/evidence.json` with per-mutant
traces/logs, and `/tmp/transit-sql-pr33-domain-mutations.log`.

The rebased resource run (`just test::resource-simulation --seeds 4`) passes
**402 traces / 7804 events with identical replay in 216.661 s**. The shared-client
run (`just test::scheduler-simulation --seeds 8 --steps 96`) passes **12 traces /
1410 events in 37.499 s**. Both began on development source based on `9140972c`;
reports retain exact binary/oracle hashes and configuration. Logs are
`/tmp/transit-sql-pr33-simulations.log`. Resource faults use the atomic in-memory
journal premise; the scheduler uses signed in-process transport. Neither result
expands the documented physical-durability or host-cancellation evidence.

Python, TypeScript, Rust and Ruby packages are rebuilt against the rebased
libraries before `just test::catalog --sdk python --sdk node --sdk rust --sdk ruby`.
The combined installed schedule passes in **48.876 s**, including **25.066 s**
installation: **2157 reads, 51 accepted turn responses, ten lost caller receipts
and three lost owner receipts**. Original receipts, current catalog/native denial
and replacement after lost admission pass for all selected callers. Bounds remain
four mutations, 133-byte values and eight resident pages; twelve Tables do not
establish native catalog growth. This report binds `08fd00a6` with dirty status
(the resumed C/C++ source is uncommitted and not selected). Artifact hashes and
execution output are retained in `/tmp/transit-sql-pr33-sdk-native.json` and
`/tmp/transit-sql-pr33-sdk-native.log`.

Rebuilt native SHA-256 values:

| Artifact     | SHA-256                                                            |
| ------------ | ------------------------------------------------------------------ |
| `node`       | `6f27157343edbf4311ceaeba4444566c9ce91a761ce2f6b647a2e0667d393e8c` |
| `proof`      | `03074b53ddcb92a57e63a00f2e2b53093fc61efaf5b8cdca4ae3214f1464340f` |
| `host`       | `64fd1efeeb6cee7a182271439cb429fa2fc4c68d31e8a68c2e82b74bb70faa72` |
| `port`       | `67db289ec20b1e2dc94ebe918694f17be34d5c33dc1e219e8bc72a723f284643` |
| `library.so` | `85411c09a7e8bc832050fead3fc93c5eb54eeb37966f847ff6f2f7792dc9780c` |
| `cli`        | `ec1ee54bcf1e41a345b7a52e4398fbcfa012adc530240af943677aefc2d76351` |

Committed-HEAD `just ci-clean --lane core` passes **all 22 tasks at `08fd00a6`
in 744.86 s**, including the added resource, shared-client, catalog/component and
external fault suites. It installs locked frontend dependencies and runs from a
fresh clone without inherited build outputs. Completion and per-task timing are
in `.cache/ci/clean/08fd00a6d234-transit-ci-9cznago1/`; the log is
`/tmp/transit-sql-pr33-ci-clean.log`. This qualifies the expanded core lane and
separately recorded focused schedules, not a full clean suite or the resumed
uncommitted C/C++ implementation. Existing incomplete proof runs remain recorded.

## Interrupted CI evidence — 2026-10-01

Hosted launcher job `110201098691` reaches its 30-minute execution cap after
`test::build` passes in 592.32 seconds, while `launchers::local::test` is active.
The original runner writes results only in `finally`; cancellation leaves no
CI JSON for artifact upload. Shell preparation alone takes 623 seconds.
The [interruption record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-ci-interruption-2026-10-01.json)
retains the job phases, timeout annotation and log hash.

The corrected runner atomically checkpoints each completed task and the current
attempt before/after execution. Its actual entry point retains one passed task
and the interrupted second task under both SIGTERM and SIGKILL, never running
the third. A subsequent complete run records all three successes. The original
runner fails this control because the checkpoint is absent. Existing definite
failure propagation and aggregate-gate checks pass. A cancelled task receives no
invented exit status or duration; metadata remains incomplete at its checkpoint.

CI also saves the rooted Nix shell before long checks and uploads the separate
Station readiness record. Cache keys, cold-mode exclusion, job execution caps,
proof deadlines and provider guards remain unchanged. Workflow ordering requires
hosted validation; these controls do not qualify a complete lane or cost budget.

## Qualification checkpoint — 2026-10-01

At frozen committed `88fc1d0d`, clean experience and browser (archived)
pass all seven tasks in each lane. Full `just check` passes in 228.407 seconds;
experience takes 521.652 seconds and browser takes 2,580.391 seconds, including
clean setup. The original Station reply arrives in **59.7616 seconds** under its
unchanged 60-second cap, before cleanup restarts the courier. This narrow pass
does not diagnose earlier progress failures. The browser lane includes complete
HTTP/RPC crash-recovery proofs, reactive transport, live-view verification and
lifecycle checks. Core, growth, launchers and bindings at this revision remain
unrun; earlier source results do not fill those gaps.

The completed continuation run (archived)
`36809340716` records **61 ordinary passes, one failure, two interrupted tasks
and ten unrun tasks** out of 74 at synthetic merge `7e0d6a69`. The separate browser
tier has one pass, one failure and five unrun tasks. The failures are the upload
marker comparison and cleared-result redisplay corrected below; launchers reaches
its job cap and the next push cancels bindings during its C SDK task. Completed
bindings tasks come from retained job logs because no final artifact is uploaded.
This incomplete run takes **76m40s** feedback and **223m21s** aggregate job time,
restoring **4,947,520,314 bytes** with mixed/missing cache hits. It does not qualify
a cost budget.

The next ordinary and discovery runs (archived)
at `88fc1d0d` are refused before any job executes. GitHub reports an account
payment/spending restriction. Both runs contain zero test results; neither
supplies passing or failing proof evidence.

The [cost-inventory control](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-ci-cost-inventory-2026-10-01.json)
exposes a reporting error: a synthetic successful core-only run with known warm
caches meets the old collector's full-suite budget check. The corrected collector
requires exactly one job for each ordinary inventory lane and reports missing or
duplicate lanes as inconclusive while retaining measured timings and cache bytes.
Controls cover each missing lane, duplicates, full warm/cold selections, skipped
jobs, incomplete timestamps and missing cache evidence. The CI runner checks pass.
These synthetic checks do not supply hosted cost samples or change any budget.

The completed hosted record (archived)
for run `36803044000` retains **53 passed, two failed and thirteen unrun** ordinary
tasks out of 68 at synthetic merge `03ab0209`. Its tree matches merged `9fdf1d02`.
Core, launchers and ordinary experience complete; bindings stops at the optional
Node Arrow installation, and growth stops at the HTTP example's upload-marker
comparison after nineteen passing tasks. The separate browser tier fails its
first task and leaves six unrun. The corrections below retain those failures.

This failed, partially cached run takes **70m02s** from creation through final
gating, **196m22s** aggregate job time and restores **12,257,714,802 bytes**.
All job logs are available. Its cache profile is neither warm nor explicit cold;
it does not qualify a budget. The numeric budgets retain their earlier 33-task
calibration and do not certify the expanded inventory.

The [local checkpoint](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m37-local-progress-2026-10-01.json)
keeps clean experience's seven passes at `5c76d03e` separate from its later core
failure after nineteen passes. Clean experience at `31f071d0` passes six tasks,
then misses the original 60-second Station Arrow-reply window following the
courier readiness fault. The original reply later exists without resubmission,
after the fault fixture restores the original endpoint and restarts the courier
during cleanup. This observation does not prove completion without that
intervention. The owned
installation is then stopped and its disk state retained. Current evidence does
not establish the cause of that progress delay. The local Station proof writes
`.cache/m9/station-local-readiness.json` after its timed schedule and cleanup,
including replacement timing, reply time, whether it passed before cleanup, and
whether cleanup restarted the courier. Writing this evidence does not extend
the 60-second reply deadline.

A focused disk-backed query run at clean `5c76d03e` passes, with delivery taking
84.552 seconds under its unchanged 180-second cap. Nineteen matching request
coordinates from the earlier failed tail have identical cache-miss counts and
negligible authority-lock waits, but longer engine/provider work. These two
source/host observations narrow the investigation; they do not establish cause
or erase the earlier timeout.

The complete Node SDK task also passes under `CI=true GITHUB_ACTIONS=true` on the
development source with the installation correction, including Station, HTTP,
gRPC, mutation and catalog schedules. It is a focused development run; edits and
commits during that run prevent treating it as committed-source clean evidence.
The remaining clean, hosted/browser and expanded cost gates stay open.

## Expanded fault-verification qualification — 2026-09-30

The local experiment record (archived)
binds the source revisions, dirty development runs, compiler/binary/runner hashes,
counts, fault coverage, negative controls and elapsed times. The last implementation
revision is `b0462904`; subsequent ledger changes contain documentation/evidence.
Passing profiles below retain their actual source identity. They do not combine
into a complete ordinary-suite pass.

| Executed profile             | Result and scope                                                                                                                                                                                |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Repository checks            | `just check` passed at committed `fb912908`, including units/contracts, ownership inventory, frontend checks and the public Docusaurus build                                                    |
| Expanded resource simulation | At committed `5b267061`, 204 traces / 3,958 events replayed identically in 111.250 s; staging/read/publication/trim faults and independent atomicity/view checks                                |
| Clean ordinary simulations   | At `e92087ff`, 14 authority traces / 749 events, six resource traces / 112 events, eight Session/courier traces / 542 events and eight component package schedules passed with identical replay |
| Compiling mutations          | At committed `5b267061`, all nine new resource, scheduler and component mutants were detected by executed contract checks; build failures/timeouts did not count                                |
| External supervisor          | At `f7d0361f`, seed 19 / twelve rounds passed in a fresh checkout in 19.588 s; the later clean core run also passed four rounds, with requested faults observed and cleanup joined              |
| Installed SDKs               | Python/Node package builds and independent installed consumers passed in 30.343 s total; signed histories, cancellation/disposal and exactly two admissions retained                            |
| Application/provider fixture | Lost provisioning, rotation, migration and activation replies plus runtime upgrade passed in 28.531 s total                                                                                     |
| Query lifetimes              | Durable lifecycle, durable expiry and interactive Table cancellation/current denial passed in 385.887 s total                                                                                   |
| Browser/reactive lifecycle   | The real TLS/browser owner passed refresh replacement, pause, revocation, stream loss/resume, pagehide/expiry and reset/resnapshot in 169.381 s total                                           |

`just ci-clean --lane core` passed all 22 tasks at `e92087ff` in 1,186.95 s.
`just ci-clean --lane experience` passed all seven tasks at `b0462904` in
443.77 s, including the real local Station launcher and clean Node dependency
build. The clean launchers lane passed both tasks at `4df41ba5` (57.56 s for
artifact builds and 283.36 s for local lifecycle, replacement and cleanup).
These are distinct committed revisions; only this final evidence update follows
the last launcher qualification.

Repository-wide qualification remains incomplete:

- At `5b267061`, 27 tasks passed before the publication expiry assertion failed;
  37 tasks were unrun. The clock-bound fixture correction subsequently passed
  the complete publication proof in the `fb912908` clean run.
- At `fb912908`, 37 tasks passed before HTTP cancellation follow-up admission
  failed; 27 tasks were unrun. The corrected fixture chooses its finite
  reconciliation window before initial acceptance and checks that every follow-up
  preserves it; production deadlines are unchanged. The corrected complete HTTP
  proof passed at `b0462904` in 492.21 s excluding compilation: sixteen remote
  sends, eight applications, two cancellations and 1,153 cold objects.
- The parallel `e92087ff` growth lane passed three tasks, then exceeded the
  existing 180-second query delivery deadline. No deadline was relaxed.
- The `e92087ff` bindings lane passed native bindings and the full installed
  Python/Node SDK tasks, then its Rust Station consumer terminated with SIGSEGV
  in `decode-block`. Eleven later tasks were unrun. A focused full Rust
  Station/HTTP rerun and 32 additional fresh malformed-input blocking cases
  passed with the same implementation; the original crash remains unexplained.

The earlier clean Node check failed because it checked Station before emitting
its client's package exports. The corrected dependency ordering passed the
complete clean experience lane above. None of these corrections relabels a
failed or incomplete run as successful.

The installed/service/browser runs are separate selected local profiles, with their
original revision/dirty flags retained in the record. They do not certify other
hosts or Kubernetes placement. Vortex checks quiescent public correspondence,
not arbitrary concurrent-read linearizability; process SIGKILL is not power loss.
Simulation assumes atomic journal append and does not qualify physical page GC.
Component schedules replay seeds with pinned binaries; only the JSON-trace profiles
provide edited-trace replay and bounded minimization.

Hosted run [36678421267](https://github.com/spoke-sh/transit/actions/runs/36678421267)
produced no test execution: GitHub refused job startup because of account
payments/spending limits. The local observations do not requalify hosted feedback,
aggregate runner time or cache budgets. Hosted ordinary/discovery runs and cost
measurement remain tracked by [issue #26](https://github.com/spoke-sh/transit/issues/26).

## Component simulation

At dirty source based on `d3562a07`, `just test::domain-simulation --seeds 8`
passed 32 package schedules, each replayed identically, in 9.586 seconds with
pinned Zig `0.17.0-dev.2267+48abf1a34`. Five domains cover concurrent Document
assignments and dependencies, checkpoint discard/final floors, Exchange closure
and replay holds, query refresh ownership/source cuts, and provider activation.
These are real component operations over private-turn stores. They do not qualify
physical storage, application installation, transport or remote dispatch. See the
[harness guide](../../../tests/verification/simulation/domains/README.md) for exact bounds,
artifacts, seed replay and separate mutation qualification.

At committed `a59e0d9c`, all five real-code mutations were detected by executed
contract assertions (1.245–1.508 seconds each). Trace logging is enabled only by
the component runner; ordinary package tests execute the same assertions quietly.
The two-seed replay after that logging change passed in 2.377 seconds.

## Shared-client scheduling simulation

The shared Session/courier driver runs production preparation, frozen retry,
activation checks and courier selection against controlled signed transport.
Its [guide](../../../tests/verification/simulation/scheduler/README.md) defines
faults, invariants and limits. At dirty source based on `b6626cae`, the ordinary
run passed four saved and four generated schedules: eight traces / 542 events,
each replayed identically, in 15.876 seconds. The finite case exercised recorded
permits through settlement, expiry maintenance, trim/recovery, clock rollback and
untrusted time. The standalone client package tests and `just test::callers`
also passed, including real counter/byte-log programs, automatic courier delivery,
exact retries, stale activation and disk recovery. The proxy printed a broken-pipe
diagnostic during its interruption scenario; the complete caller task exited zero.
These are shared-host development observations, not hosted cost or OS scheduling
qualification. Compiler/binary/oracle identities are retained in the artifacts.

The shared-client ABI proof passed at `982b85b0`. At `d3562a07`, both compiling
shared-client mutants were detected: discarded courier uncertainty (2.646 seconds)
and omitted Session activation validation (1.739 seconds). The earlier checker
missed uncertainty created and lost within the first courier step; the corrected
oracle explicitly requires that submission's digest to remain pending. Its full
eight-trace / 542-event run passed in 16.730 seconds before mutation qualification.

## Resource publication simulation

The resource profile adds numbered page staging/read faults, a two-page cache,
resource/input/output correspondence, captured view roots and checkpoint/trim
recovery. The [harness guide](../../../tests/verification/simulation/resources/README.md)
owns commands and model limits. On the shared Linux host with pinned Zig
`0.17.0-dev.2267+48abf1a34`, the first development sweep based on `38ac8781`
passed 99 traces / 1,923 events, each replayed identically, in 53.290 seconds.
After adding the saved corpus, `just test::resource-simulation-smoke` passed
six traces / 112 events in 3.409 seconds. Both were dirty development runs;
metadata records binary/oracle identity. At committed `b6626cae`, both actual
core mutants were detected: omitted resource writes in 2.128 seconds and omitted
input progress in 2.079 seconds, including bounded minimization. These in-memory observations do not
establish actual WAL durability, physical page reclamation, full CI completion
or hosted cost. Compiling core mutation qualification is a separate command.

## Authority and delivery simulation

The multi-process simulator executes real signed authority/outbox transitions for
two producer PIDs and one destination, with eight delayed-decision slots and an
atomic in-memory journal. Its independent oracle checks every operation outcome,
ownership/sequence/lifecycle projection, output and destination-input provenance.
Cold recovery must match the live engine without writing pages; the live engine
and cache persist until an explicit restart. The
[harness guide](../../../tests/verification/simulation/storage/README.md) owns
commands, fault assumptions, bounded progress and artifact formats.

The initial development run of `just test::simulation` passed six saved cases and
eight generated 48-step schedules: 14 traces, 749 events, each replayed identically,
in 18.287 seconds on the shared Linux development host. The healthy suffixes add
events beyond the requested random steps. These are test execution timings, not
throughput or deployed latency measurements. The run used the pinned Zig
`0.17.0-dev.2267+48abf1a34`; evidence records the binary hash and dirty source status.

Initial driver bring-up exposed an optional-slot assignment that became populated
before failed preparation completed. The minimized two-event schedule is retained
in `failed-preparation.json`; preparation now finishes before assigning the slot.
This was a harness defect, not a discovered Transit protocol defect.

At committed source `76ad31e3`, `just test::simulation-mutations` passed its
unmodified baseline and detected both compiling real-core mutants. Omitting the
route-order guard minimized to seven events; corrupting delivered output provenance
minimized to five. Mutation executions took 9.626 and 6.235 seconds respectively,
including minimization. Artifacts are in `.cache/verification/simulation-mutations/`.

The expanded development run, `just test::simulation --seeds 64 --steps 128`,
passed 70 traces and 10,535 events with identical replay in 246.809 seconds.
It ran alongside repository checks on the shared host; its metadata identifies
dirty source based on `6f629aaa`, the unchanged driver later committed in
`76ad31e3`, and the oracle hash. `just check` passed formatting, package/unit and
contract checks, verification ownership, frontend checks and the Docusaurus
production build. These runs do not establish clean-checkout qualification or
new hosted CI costs.

After adding runner negative controls, the ordinary simulation passed the same
14 traces / 749 events in 18.884 seconds and rejected both deliberately undrained
work and incomplete output. The unchanged authority/resource property suite also
passed its 40 traces / 1,687 steps in 14.345 seconds. These development runs were
based on `76ad31e3` with the recorded runner/documentation changes.

The profile does not execute application handlers, resource mutations, an
automatic worker/courier scheduler, clocks, HTTP or real disk. Its progress check
restores permissions and explicitly schedules finite eligible work with available
storage. It does not prove scheduler fairness or general liveness. The complete
external real-binary program remains tracked by
[issue #26](https://github.com/spoke-sh/transit/issues/26).

## Test ownership

This directory owns conformance harnesses, fault injection, test-only executors,
and proof results. Application examples live under [examples](../../../examples/README.md);
tests launch those real binaries rather than a separate implementation of their
logic. The [conformance design](../../handbook/reference/verification.md) owns the required adversarial
scenarios. Results below describe the recorded bounded milestone profiles, not
a claim that all commands are rerun on every documentation change.

## Running checks

`just check` includes `tests/reference_launcher_state.py`: isolated launcher
regressions cover missing infrastructure, replaced clusters/namespaces, original
identity recovery, interrupted namespace creation and explicit local cleanup
after cluster deletion. Docker failure cannot count as absence. These mocked
boundary checks supplement the real reference launcher proof; they do not claim
Kubernetes recovery or isolation by themselves.
The 2026-09-26 local repair also exercised fresh counter provisioning and a real
reference stop/start cycle: state remained 12, realm/PID/namespace/Actor stayed
fixed, and ownership advanced from generation 4 to 7 with a different worker.
That focused recovery check did not rerun the full reference isolation corpus.

M7 evidence is recorded in [the state proof](runtime.md#m7-state-resources). The ordinary
suite includes the public state API and real resource-backed Zig caller.

M9 proofs include `just test::arrow` (independent PyArrow validation
of Fuze IPC, including nulls, empty results and wide integers) and
`just test::client-abi` (a generated C header, real authority calls, canonical
signatures, receipt loss, fresh-host retry, revocation and malformed input).
The [Fuze integration notes](../../../packages/zig/transit-fuze/docs/integration.md) and
[client binding guide](../../../packages/zig/transit-client/docs/bindings.md) record
their limits. `just test::station` launches the real Zig Station ledger/requester
and courier, proving private state/call commits, lost receipts, fresh ownership,
worker plus store recovery, authenticated replies, scoped registry/supervision,
timers, poison-input blocking and opted-in lifetime expiry/reclamation.
The [M9 evidence](catalog.md#m9-station-bindings-and-tables) below distinguishes native
language qualification from reference worker qualification.

M11 extends `just test::client-abi` with the explicit growing raw-client boundary.
Its [shared fixtures](../../../tests/fixtures/native/sdk-operations-v1.json) pin v3 canonical bytes,
signatures and full-width IDs. The real disk proof checks principal 65,536,
node/provider restart, opaque retry in a fresh process, lost/malformed accepted
replies and revoked reads/receipt recovery. Allocation enumeration covers both
mutation profiles. `just check` and the complete `just bindings::test` matrix
passed after this extension.
The same raw-client task now also runs the independent
[client port](../../../apps/transit-client-host/README.md), including metadata identity,
profile/command classification, malformed canonical recovery and seedless retry
from a fresh process. Its executable imports no Station implementation. The raw
port and `station_codec_host.py` also verify explicit shutdown acknowledgements
and successful exit while stdin remains open. Station covers local-codec, raw,
legacy and query-enabled growing handles. Native cleanup precedes the response;
this lifecycle acknowledgement does not replace mutation receipts.

`just bindings::test` also runs the [growing Station ABI proof](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/station_growing_abi.py)
against disk-backed Ursula. It checks every mutation's preparation/dispatch gate,
41 Table rows through bounded pages, retained sources, stale scopes/cursors,
poisoned reads, explicit stop behavior, revocation, native port parity and exact
retry from a fresh process after caller/node/store loss. Native allocation-failure
enumeration preserves accepted receipts until the host can receive them. Both
`just check` and the complete existing language matrix pass with this boundary.
The companion [query ABI proof](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/station_query_abi.py) uses the native query
profile's bounded 64-page cache. It captures and delivers 41 rows in six IPC
segments, retries lost staging receipts, restarts workers/node/provider after a
seal, checks complete source metadata and decodes owned IPC with PyArrow after
native disposal. Port parity, disabled query access, stale scope and revocation
are covered by the shared `query-abi` scenario. Public language adapters have separate qualification below.

`just bindings::python-test` builds Python wheels, installs only `transit-client`
and `transit-native-client` into an isolated consumer outside the source tree,
and exercises the public raw API against disk Ursula. It covers typed bounds,
copied mutable payloads, canonical classification, a dropped accepted receipt,
seedless retry in another process, host allocation failure after a receipt,
revoked historical retry, one-operation admission and responsive async close
after await cancellation. Strict typing covers the public client and native
artifact resolvers. A second isolated consumer installs Station and the example
package, then exercises the typed runner against a real disk node. It covers
persistence and confirmation failures for permit/open/commit, post-acceptance
host allocation, escaped/wrong-thread turns, strict ingress with stop/block
policies, a poisoned read caught by a handler, responsive cancellation during
an accepted commit, and exact seedless retry after killing the host and restarting
node/provider. Installed counter CLI roles preserve a full u64 reply across a
fresh requester activation. Table/query handlers prove 41 rows/six pages, retained
point reads after mutation, six original IPC segments after disposal, current
access revocation during a result read and process expiry. The optional PyArrow
23 adapter uses the pinned Nix consumer after the independent clean core install.
The shared `public-runner-lifecycle` scenario records comparable observations for
all targets. Qualification is Linux x86_64 with Nix-linked native wheels.

`just bindings::node-sdk-test` builds the independent Node client/native tarballs,
checks the strict public API and installs them outside the checkout using ordinary
package-manager overrides for unpublished local artifacts. No Station package or
manual native loader path is present. Python and Node run the same
[raw-client schedule](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/sdk_raw_client.py): copied input/export buffers, native
classification, a lost accepted response, seedless host restart, failed host
response parsing/allocation, current revocation, bounded overlap and responsive
close after a local await/abort. A second clean consumer installs Station and the
executable counter/query examples. Python and Node share the
[runner authority schedule](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/sdk_station_runner.py), including every mutation's
persistence/confirmation hooks, dropped accepted commits, exact seedless recovery
after host/node/store restart, stale/revoked/expired callers, poisoned reads,
41-row retained Tables and six original IPC segments. Node additionally checks
dropped, overlapping, escaped and foreign-context turn calls, callback reentry,
and responsive stop/join during an accepted commit. Its runner unit proof injects
a retained confirmation after host allocation failure; raw port-response failures
and native allocation enumeration retain their separate real boundary proofs.
The optional Apache Arrow JavaScript 21.2 adapter is installed only after the core
proof and preserves int64/null values after disposal and mutation of input copies.
The consumer selects the root manifest's pnpm version through `vp env exec` and
uses normal package-cache fallback; a different filesystem may have its own cache.
Strict checks compile both public examples. Linux x86_64/Nix-linked tarballs are
qualified.

`nix develop .#bindings --command just bindings::rust-sdk-test` builds the
independent raw Rust client and matching native crate. The external consumer
builds with the lockfile and ordinary Cargo patches for unpublished artifacts,
then deletes extracted crates and build outputs before running its installed
executable. The embedded library loads without a Cargo-cache or loader path.
It runs the same raw authority schedule, plus compile-fail checks for overlapping
mutable use, shared handles and use after consuming close. Its initial API is
blocking: `blocking-owner-disposal` abandons an application's receive, keeps
native work owned through explicit close, joins responsively and recovers the
same receipt. It does not claim an async executor adapter.

The Rust Station consumer installs five crates and builds core and optional
Arrow variants using the SDK lock. Registry versions/checksums remain unchanged;
the core dependency tree excludes Arrow. After deleting extracted sources and
builds, it runs `sdk_station_runner.py`, including both installed counter CLI
roles. Compiler rejection covers overlapping turn helpers, `Send`/lifetime escape
and a boolean passed to the u64 codec. The real schedule covers persistence errors
and panics at permit/open/commit gates, handler errors and panics under stop/block
policies, retained confirmation receipts, responsive stop/join during an accepted
commit, caught poisoned reads, exact seedless retry after disk/host restart,
fencing, retirement and revoked result access. Retained Tables span six pages;
six owned IPC streams preserve i64 extremes/nulls and complete source metadata.
The optional Arrow Rust 59 adapter decodes after runner disposal and its batches
survive mutating the SDK bytes; independent PyArrow verifies the same streams.
Rust does not inject an allocator failure into its own FFI wrapper; native retained
confirmation behavior is also covered by the shared ABI/Python proof.

`nix develop .#bindings --command just bindings::ruby-sdk-test` builds and installs
separate Ruby 3.4.9 client/native gems outside the checkout. Its raw schedule
qualifies owned binary strings, full principal bounds, native canonical kind
classification, lost receipts, seedless recovery and revoked historical retries.
Killing the controller thread during an accepted send leaves native work owned;
concurrent work rejects, close joins responsively and retains the known receipt.
Missing/incompatible host overrides and oversized, invalid-UTF-8, malformed-status
and truncated port replies fail with read/uncertainty distinctions. The client
has no Station dependency. Interrupted block acquisition waits for startup and
then joins both the Ruby worker and native child. The bindings CI lane includes
these public proofs.

The Ruby Station consumer installs five gems and invokes both documented counter
CLI roles. It runs the shared `sdk_station_runner.py` schedule with full-width
codec fixtures, all persistence/confirmation gates, reentrant-call rejection,
normal and non-StandardError handler failures under stop/block policy, expired
helpers and cross-thread/fiber access. Killing a waiting caller retains owned
native work through responsive close, including an accepted commit. Exact retry
survives host/node/disk loss without a seed, and fresh owners resume durable calls.
Poisoned reads, retirement, stale ownership and revoked result access retain their
meaning. Retained Tables span six pages, and original IPC buffers survive runner
close and mutation of returned copies. Independent PyArrow decodes all six
segments, including i64 extremes and nulls. Ruby has no selected native Arrow
adapter; the optional-adapter step is explicitly disabled for it, while the full
IPC/metadata/independent-consumer proof runs. Codec reentry is rejected, and a
caught state decoder failure aborts without committing or blocking the head even
under `block_input`.

`just bindings::c-sdk-test` builds versioned C SDK/native archives and C++ headers,
installs them into external prefixes and compiles separate C11 and C++17 callers
with standard pkg-config discovery. Consumers use installed rpaths and adjacent
native discovery without a library-path environment variable or Station library.
Both run the shared raw-client schedule: owned input/export bytes, metadata and
canonical-kind checks, lost accepted receipts, seedless recovery, revoked retry
and responsive joining of an owned blocking task after its controller stops
waiting. C also checks overlap/closed rejection; C++ checks move-only types and
distinct process/resource references. Missing libraries, incompatible native
versions and C SDK version mismatches fail explicitly. The implementation owns
one admitted job and an 8 MiB worker stack. Asynchronous POSIX thread cancellation
is not supported; the controller's local wait is the cancellation boundary.
This qualifies raw clients on pinned Zig/Linux x86_64 with the Nix runtime closure.

The same task installs C/C++ Station SDKs and the actual counter CLI/application
artifacts. A shared C++ conformance controller selects the direct C runner with
compiled C11 callbacks, then the public C++ runner with typed C++ handlers. Both
execute the full `sdk_station_runner.py` schedule: golden codec names/bytes and
u64/i64 extremes, persistence/confirmation failures for each mutation purpose,
callback reentry, exceptions and malformed input under stop/block policy, retained
scope rejection, responsive stop/join through an accepted commit, poisoned reads,
fencing/retirement/current access, and exact seedless recovery after host/node/disk
loss. Six-page Tables exercise retained point/page reads after mutation. Six
original IPC segments survive runner destruction and mutation of copies before
independent PyArrow decoding; no optional C/C++ Arrow adapter is selected. Installed
counter roles run as their actual C11/C++17 binaries. Compile failures reject copied
C++ runners and a boolean passed to a typed u64 state key. Native-version overrides
reject before codec/frame use. Allocation enumeration remains the shared native
proof; this C/C++ consumer does not inject a host allocator failure.

`nix develop .#bindings -c just bindings::java-sdk-test` builds independent Java
client/native JARs with POM dependency manifests and installs only those JARs plus
pinned Gson into an external consumer. Strict Java 21 compilation precedes the
shared raw authority schedule. The proof covers typed bounds, copied buffers,
native metadata, lost accepted responses, exact seedless recovery and revoked
retry. Cancelling both dispatch and a close-future view preserves owned work;
joined cleanup retains the accepted receipt while the controller remains
responsive. Missing/mismatched native JARs, ABI-version overrides, malformed
status, duplicate JSON members, invalid UTF-8, oversized lines and partial output
are rejected. No Station JAR is installed in the raw proof.
The Java artifacts require the Nix runtime closure; Maven resolution/publication,
portable Linux artifacts and JVM allocation-failure injection are not qualified.

The same task installs Java Station/native/example JARs and strictly compiles a
consumer outside the checkout. Its shared runner proof covers all mutation hooks,
exceptions and `Error` callbacks, reentrant/wrong-thread/expired scope rejection,
stop/cancel/join with retained commitment, malformed ingress, caught poisoned
reads, stale ownership, expiry, revoked access and exact recovery after host,
node and disk-provider restart. Both actual counter CLI roles run; full u64 values
survive restart. Typed compile failures reject boolean values for u64 KV keys and
int64 Tables. Six-page retained Tables and six owned IPC segments remain valid
after disposal and are independently decoded with PyArrow; no optional Java Arrow
adapter is selected. ABI/native-artifact and mismatched public-client versions
reject before handler work. Status validation uses each generated ABI's range,
including Station's stale/not-ready/budget statuses. Full-width values are exact
`BigInteger`/`long`, with no floating-point conversion at the public boundary.

`nix develop .#bindings -c just bindings::dotnet-sdk-test` packs independent
`Transit.Client` and `Transit.Native.Client` NuGet artifacts, restores them from
an isolated local feed into an external .NET 8 consumer, and deletes build source
and package caches before execution. No Station package is installed. The shared
raw schedule checks typed bounds, copied payload/export bytes, native metadata,
lost accepted responses, exact seedless recovery and revoked retry. Cancelled
dispatch/close awaits preserve owned native work and the accepted receipt while
the caller stays responsive. Missing artifacts, ABI mismatches and closed handles
reject explicitly; credential-read errors omit private paths. Native calls and
destruction use one owned 8 MiB thread. Portable Linux packages, NuGet.org
publication and CLR allocation-failure injection are not qualified.

The same task independently restores Station/native/example NuGet packages,
compiles typed consumers with warnings as errors, rejects mismatched state/Table
value types, and runs the shared runner schedule. Every mutation persistence and
confirmation hook fails once without rerunning the handler. Both handler failure
policies, expired/wrong-thread/reentrant scopes, poisoned reads, fencing, expiry,
revocation, cancellation/stop/join and exact seedless disk recovery are covered.
`async void` handlers and persistence hooks reject before activation work. The
installed counter executable resumes a durable requester; Table/query handlers
verify bounded pages, retained revisions, nullable signed extremes and complete
provenance. Six owned original IPC segments survive disposal and are decoded by
independent PyArrow; no optional .NET Arrow adapter is selected. Generated-schema
checks reject absent nullable fields, invalid cursors, fractions and oversized
exponents. Native package/ABI checks precede use; SDKs require exact 0.2.0 peers.

`nix develop .#bindings -c just bindings::beam-sdk-test` builds standard OTP
applications with separate Erlang core, Elixir wrapper and native dependencies.
External consumers install only these raw packages through `ERL_LIBS`; the Erlang
consumer compiles with warnings as errors and no Elixir/Station dependency.
Both languages pass the shared typed/raw schedule: native classification, exact
seedless retry, rejected non-send/noncanonical material, caller/task death during
accepted I/O, responsive joined cleanup with retained receipts, and revoked
retry. The admission proof distinguishes a dead unpublished reservation from an
active worker-owned job. Supervisor start/handle/close and parent termination
join native cleanup. Missing artifacts, native/package/SDK version mismatches,
malformed/duplicate/fractional/oversized/partial/invalid-UTF-8 responses and closed
handles reject. Boundaries use generated schemas and binary JSON keys. Native
shutdown acknowledgement precedes successful child exit; no cancellation is
inferred from local task death. Rebar/Mix registry resolution, Hex publication,
portable artifacts and BEAM allocation-failure injection are not qualified.
The public Station schedule also installs independent Station/native/example
applications and runs both language APIs through the shared authority schedule.
A common Erlang test controller drives adapters using the public Erlang records
and Elixir structs/behaviours; both real language counter CLIs run from installed
artifacts. It covers full-width codecs, all three mutation gates, retained
confirmation, callback throw/exit failures, scoped owner/reentry checks, sticky
read failures, caller kill/stop/join, exact seedless disk recovery, stale/revoked/
expired authority, retained Tables and six owned IPC segments after close.
Original segments are independently decoded with PyArrow; no BEAM Arrow adapter
is selected. Sources are removed after consumer compilation. The builder derives
application metadata from each `.app.src` or Mix manifest.

### Public SDK interoperability

`nix develop .#bindings -c just bindings::sdk-interop` builds all public artifacts,
installs clean external consumers and runs ten counter/query pairs. Every target
is both service and requester in this ring:

`Python → Node/TypeScript → Rust → Ruby → C → C++ → Java → .NET → Erlang → Elixir → Python`.

Each counter path uses the installed documented CLI and a direct authority base
URL with a trailing slash. Fault proxies also preserve the original HTTP request
target, so they cannot mask an incorrectly joined route. The requester exits after
recording its call, reacquires ownership and resumes through a recorded reply of
`18446744073709551615`. Table/query paths use the same public proof adapters around
installed example handlers, restart the requester, and expose original complete
IPC after closing both runners. Independent PyArrow checks three rows containing
null, `i64::MIN`, `i64::MAX` and `9007199254740993`, plus source/destination,
resource and byte-count metadata. The ring does not select optional host Arrow
adapters; those remain in the separate six-segment per-SDK schedules. It covers
ten edges, not all 100 ordered pairs, and does not repeat each fault for each pair.
`public-language-ring` in the [SDK catalog](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/sdk.json) owns the exact
observations. M9's separate low-level matrix remains executable and passed again.

All artifacts below are version 0.2.0 on Linux x86_64 with their pinned Nix native
closure; the [runtime table](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/bindings/README.md#build-and-verification) owns exact
compiler/runtime versions.

| Public target      | Installed artifact                                                        | Optional host Arrow adapter |
| ------------------ | ------------------------------------------------------------------------- | --------------------------- |
| Python             | Separate client/Station/native wheels and examples wheel                  | PyArrow 23                  |
| Node.js/TypeScript | Separate public/native npm tarballs and examples package                  | Arrow JavaScript 21.2       |
| Rust               | Versioned crates with separate embedded-native crates and examples        | Arrow Rust 59               |
| Ruby               | Separate client/Station/native gems and examples gem                      | None                        |
| C/C++              | Independent pkg-config prefixes, headers/libraries and C11/C++17 binaries | None                        |
| Java               | Independent client/Station/native/example JARs and POM manifests          | None                        |
| .NET               | Independent client/Station/native/example NuGet packages                  | None                        |
| Erlang/Elixir      | Separate compiled OTP core/wrapper/native/example applications            | None                        |

Public registry publication, Java Maven resolution, BEAM Hex/Rebar/Mix registry
resolution, portable native distributions and foreign Substrate workers are
not qualified. Package guides document current low-level escape hatches and
migration. These tests do not qualify arbitrary callback honesty or I/O isolation.

The [2026-09-26 local record](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m11-sdk-2026-09-26.json) measured
**3m58.7s** for clean consumer installation and the complete ring,
including 56.8s of installation/consumer compilation.
The authority ran on one CPU; provisioning used the same five-second deadline
as the authority and SDK defaults. The record includes per-pair timing, machine scope,
SDK source revision and proof-source hashes. It excludes artifact builds, other
SDK failure suites, setup and cache transfer, so it is not a full CI measurement.
The `bindings` lane now owns the per-SDK tasks and this public ring. M10's hosted
budgets remain unchanged; their old passing samples do not qualify M11's larger
inventory. New hosted cost measurement and runner optimization remain deferred.

### Local and clean verification

Enter `nix develop` and run `just transit-board::install` at the repository root. `just ci` runs the ordinary local
suite. Capacity and reference proofs have extra prerequisites and are separate.

`just check` includes Board contract/validator drift and frontend formatting,
lint, types and unit tests, even for changes made only to shared Zig types or
frontend Markdown. Regenerate deliberately with `just transit-board::generate`;
use `just fmt` to fix formatting.

Before pushing committed work, run `just ci-clean`. It refuses uncommitted source
changes, clones the exact HEAD into a temporary directory, installs the locked
frontend dependencies, and runs the same core/growth/experience/launchers/bindings
task inventory as hosted CI. It inherits the
Nix store and global compiler caches, but no checkout build outputs, launcher
state, dotenv file or `node_modules`. Successful runs remove the temporary clone;
timing/completion evidence survives under `.cache/ci/clean/`;
failed runs retain it for diagnosis and print its location. The local launcher proof must use its
selected artifacts; a binary left in the developer's `zig-out` cannot mask an
undeclared dependency. Compose explicitly builds a native caller for its
host-side stale-credential check. The browser proof remains a separate
`just transit-board::browser` step, as it is in hosted CI; neither command
qualifies the separate reference or physical-capacity profiles.

`just ci-clean --lane NAME` qualifies one inventory lane in its own fresh clone
with the pinned binding toolchain. Independent invocations may run concurrently
without sharing checkout outputs. A passing lane is partial evidence: the ordinary
clean gate requires completed metadata and every expected task for core, growth,
experience, launchers and bindings at the **same committed revision**. Retain all
five reports; do not combine different revisions or count an interrupted lane.
This changes neither hosted lane allocation nor the M10 feedback/cost budgets.

Use `just ci::complete` or `just ci-clean --complete` to include Chromium in the
same invocation after `just transit-board::browser-install`. `just test::unit`
only runs library/protocol tests; `just test::build` separately compiles the
application and probe entry points formerly hidden in that unit target. Core CI
runs both and retains standalone package checks.

| Evidence                                                                                                      | What it proves                                                                                                                                                                                                                                                                                                             |
| ------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `just check`, `just test::packages`                                                                           | Independent package composition; signed requests/current grants; one conditional successor; ordered input, invalid proposals and blocked failures; runtime fencing; bounded clocks, settlement, closure and outboxes; shared valid/invalid JSON traces and bounded view encoding                                           |
| `just test::callers`, `just contract::check`                                                                  | Runnable counter and byte-log examples use the same generic node; opaque bytes, state revisions, atomic outputs, denied effects, lost commit responses, ownership replacement and restart recovery; generated schema matches public types                                                                                  |
| `just test::storage`                                                                                          | Disk WAL SIGKILL/restart; competing authorities, lost receipts and revoked grants; 100 inputs beyond the 16-record window; checkpoint/trim with pending effect/outbox/control evidence; live authority catch-up; immutable payload deletion after a lost receipt; native long-poll/offset continuation                     |
| `just test::state`                                                                                            | Signed KV/association reads, current independent grants, immutable read views, exact retry, two Zig caller activations, disk recovery, and clock-independent opted-in background reclamation                                                                                                                               |
| `just test::service`                                                                                          | Real signed ingress/read revocation/key renewal, request deadlines and paused-worker fencing; Python/Zig wire vectors; actual-clock background expiry/trim; synthetic external I/O with paused dispatch, late results, unknown closure and no replay sends; background payload deletion preserving default-retention bytes |
| `just test::capacity`                                                                                         | Real ENOSPC on an owned ext4 image; release of preallocated control space; closed admissions, preserved/drained backlog, revocation/expiry/closure/checkpoint and restart; completed maintenance issues no further storage mutations                                                                                       |
| `just test::deployments`                                                                                      | Rendered/linted Transit Helm chart; explicit bootstrap, existing credential references, retained/reused PVCs, private services and network policies; unsupported values fail before deployment                                                                                                                             |
| `just launchers::reference::infra-up`, `just launchers::reference::images`, `just launchers::reference::test` | Real provider setup; controller crash after creation; backlog wakeup, killed worker and fresh activation; Ursula/authority pod restart; opted-in expiry; blocked overflow stops replacement; gVisor egress/credential bypass denials                                                                                       |
| `just test::runtime-upgrade`, `just launchers::reference::test-launcher`                                      | Fenced same-PID workload changes, provider response loss, complete persistent reference startup, isolated service updates and state-preserving stop/start                                                                                                                                                                  |

The capacity proof uses a finite allocation and a measured physical reserve;
online expansion and arbitrary write amplification are not promised. Retention
policies are immutable in M1. Checkpoint/trim requires quiescent or explicitly
cancelled mailboxes; pending effect/outbox metadata survives in the checkpoint.
Payload deletion is limited to closed standalone bytes with explicit opt-in and
an unlimited-lifetime owner. Unsupported finite body/dependency contracts fail
before admission. Full compaction, live dependency graphs and backup import
remain later work.

The trusted Linux time source reports synchronization/error bounds; acceptance
uses a validated sample at the compared journal tail, not physical append time.
An authorized external send may occur after closure; its result cannot reopen
Transit. Ursula cursors are cache tokens separate from read positions. The client
model is fixed and continuation verified; the server documentation mismatch is
tracked in [Ursula #317](https://github.com/tonbo-io/ursula/issues/317). This profile
uses verified record positions/offsets and never reuses physical names.
A rolled-back whole-store backup is not an authorized live restore.

Hosted CI runs `just ci::core`, `just ci::experience` and `just ci::bindings`
in parallel, then `just ci::browser` in the experience lane. Locally, `just ci`
loads the pinned bindings tools, runs all three sequentially and records timings
in `.cache/ci/`. The
[toolchain guide](../../../nix/README.md#ci-lanes) explains cache ownership and the
smaller experience shell. A weekly/on-demand dedicated runner workflow exposes the
reference and physical-capacity proofs. Local runs supply the current runtime
evidence. A passing hosted end-to-end timing and native validation on the other M0
platforms still require their own runners/runs.

Integration tests use Nix-provided Python, temporary directories, and loopback
ports with their own disk Ursula; they never use an existing deployment.
Toolchain smoke checks verify binary execution and first-use Vite+ setup, not
cluster conformance. See the [command reference](../../../tasks/README.md) for all tasks.

On Linux, `just test::service` limits the harness and its child processes to one
available CPU. This exercises deadline cancellation without spare async workers,
including slow ingress, stalled protocol responses and maintenance storage I/O.
The affinity change is confined to the test process tree; compilation and the
parent shell retain their existing CPU allocation.

The Station ABI portion of `just bindings::native` / `just bindings::test` also
runs on one CPU on Linux, restoring affinity before the remaining language
matrix. It exercises back-to-back exact raw-client retries and Station polling
with bounded native pools. Client unit tests inject unavailable concurrency at
either scheduling slot: transient contention recovers, persistent contention
hits the original deadline, and transport failure is never retried. Those
deterministic tests run in `just test::unit` and therefore `just check`.

The synthetic effect harness sets `NO_COLOR=1` for captured child logs so exact
error checks work under interactive and forced-color builds too. Its rejection
checks also verify the durable effect state, mailbox counts, and remote sends.

## Extending the proof

The M1 mechanisms above now have concrete implementations and adversarial
results. Extending them to general behaviors, connectors or another storage/
runtime profile requires preserving these contracts and adding its own evidence.
A failed proof requires revising the owning design, not relabeling a weaker
implementation as conformant. The client cursor-model bug and separate upstream
documentation mismatch are recorded in the [backend README](https://github.com/spoke-sh/transit/blob/424cc32e88a1b7d85a160195887fd7a7b0199756/packages/zig/transit-backend-ursula/docs/upstream.md#client-integration-surface). The corrected
client proof verifies offset-plus-cursor and record-plus-cursor continuation;
Transit's journal reads use record positions.

## Recording new evidence

Record tested pins, topology, failure boundary, authoritative operation point,
input schedule, and durable outcomes. A workflow definition is not evidence of
a remote run. The [reference runbook](../../../deploy/reference/README.md) records its
runner requirements and owned-resource cleanup. Keep synthetic endpoints, test
keys, transcripts, and private proof files out of Git.

Benchmarks record compiler/tool versions, hardware, dataset, concurrency,
durability settings, and p50/p95/p99 latency together with throughput and memory.
A failed proof requires revising the owning design, not weakening its label.

## M10 verification and scale foundations

The [2026-09-25 growth evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m10-scale-2026-09-25.json)
records **14 passing samples**: two each at 64/256/1,024 rows with one resident
page, 256 rows with 16 pages, eight retained views, and two public-service offered
loads. All use real Ursula WAL plus pinned MinIO on the checkout's ext4 filesystem,
on a shared Linux x86_64 Threadripper 3960X host (48 logical CPUs, about 121 GiB
RAM), Zig `0.17.0-dev.2267+48abf1a34` and Ursula 0.5.1. Each sample records actual
binary hashes, revision/dirty state and timing boundaries. Six cases ran through
`just test::scale`; the added eight-view case ran twice separately before joining
the executable matrix. These are shared-host observations, not production SLOs.

| Rows / cache pages / retained views | Write plus verification, seconds | Turn p99, ms | Full recovery verification, seconds | Maximum authority-driver RSS, KiB |
| ----------------------------------- | -------------------------------: | -----------: | ----------------------------------: | --------------------------------: |
| 64 / 1 / 1                          |                      54.86–57.31 |      952–978 |                           4.21–4.58 |                            12,596 |
| 256 / 1 / 1                         |                    109.01–113.49 |    984–1,013 |                         14.33–15.19 |                            12,596 |
| 1,024 / 1 / 1                       |                    366.91–366.94 |  1,166–1,315 |                         61.64–62.37 |                            12,660 |
| 256 / 16 / 1                        |                      85.31–86.17 |      825–839 |                         11.77–12.05 |                            12,720 |
| 256 / 16 / 8                        |                      91.08–92.72 |    780–1,792 |                         15.66–15.89 |                            12,744 |

The one-page cache remains **8,532 bytes** while retained application values grow
from 16 to 256 KiB, alongside 70 PIDs, 21 principals, six resources and 69
associations. The eight-view driver also checks every retained association after
restart; its timing difference is not solely view-count cost. At 1,024 rows,
engine opening took 1.04–1.06s on first recovery; checkpoint publication took
107–109ms, separately from full verification. Recovery/trim created zero pages.
Ursula peaked around 95 MiB and MinIO around 327 MiB. Write/setup/verification
made 289,558 page requests and attempted 45.09 MB of immutable page payloads,
retaining about 47 MB in cold files. These costs expose substantial index/history
and request amplification despite the fixed authority cache.

Each offered-load run scheduled 48 independent signed requests, then verified
exact retries, control revocation, every drained row and restart digests. With
16-byte uniform updates, one generator worker and 100ms offer intervals, p99 was
3.28–3.42s and control latency 208–238ms. With 256-byte updates, 90% hot-key
selection, four workers and 1ms intervals, p99 was 9.11–9.73s and control latency
805–880ms. All requests were admitted; accepted backlog survived provider/node
loss. Generator queueing is included in latency and was substantial; these
finite bursts do not establish service capacity. Both load cases and all
four authority phases retain process/provider metrics and correctness evidence.
A preceding setup attempt timed out during severe host I/O contention and remains
inconclusive; it is not included in the passing sample count. Two repeats do not
establish stable performance-regression tolerances or cold-run tail guarantees.

`just test::arrow` also qualifies Fuze's incremental engine independently of
Station persistence. Python checks the typed plan fingerprint and 143-byte
progress format; PyArrow decodes variable-sized segments across 70 rows. The
text result totals 16,008 bytes in seven complete IPC segments. Global limits,
count/sum, nulls and exact integers agree across boundaries. Package/root unit
tests additionally reject changed basis/plan/order, signed intermediate overflow,
insufficient workspace/output and cancellation without publishing progress.
This does not qualify durable large-result staging, delivery or recovery; those
remain integration gates in the [incremental contract](https://github.com/spoke-sh/transit/blob/c5ac253365ba7dfa136cc4dadf99ba0c21570af1/contracts/FUZE_STREAM_V1.md).

`just test::query` (also part of `test::growing-service`) separately
qualifies durable **capture**. Real Zig callers retain a 41-row Table, stage
221-byte fragments, and recover through disk Ursula/node/caller replacement
first during staging, then after the first seal. The first recovery uses one
resident backend page; the remaining capture defaults to 64. Use
`just test::query --finish-pages 1` to retain one page throughout both
recoveries. The proxy loses an accepted staging reply and a seal reply; exact
retry returns the original receipt without rerunning a handler. Each recovered
segment is decoded by independent PyArrow, and Python checks the ordered digest
chain: 41 rows, 9,984 bytes in six segments. The source is released with the final
seal and rejects later reads. The requester's wait is still waiting: capture is
not delivery or acknowledgement. In-memory tests add 70-row private capture,
changed staging, duplicate/future/forged continuation, policy revocation, sticky
read failure, explicit closure and corrupt/missing fragments.

Growing result **delivery** now has both in-memory and real disk/service
qualification. `query_growing_test.zig` drives two independent in-memory
`Store` fixtures as separate producer and receiver peers exchanging real
`QueryDelivery.dispatch` frames through an explicit message queue, matching
the wire protocol rather than calling capture and delivery in the same
process. One run publishes and independently decodes 41 rows across six
segments end to end, closing exactly once before acknowledgement despite a
duplicated fragment redelivery, a forged reply source, and a closed wait
staying closed against a late corrupted resend. A second, focused test rejects
out-of-order/conflicting/premature evidence (`UnorderedResultFragment`,
`ConflictingResultFragment`, `ConflictingResultIdentity`, `IncompleteResult`,
`InvalidArrowResult`) without ever closing the receiver's wait, and checks
cancellation mid-dispatch. `Inspect.segment`
(`packages/zig/transit-fuze/src/Inspect.zig`) independently validates every
received Arrow segment — bounded allocation, schema/row/cell bounds, UTF-8 and
nullability — before its fingerprint enters the chain; it is exercised
separately in `inspect_test.zig`.

`just test::query` now adds `publish` and `deliver` phases to its
existing real disk Ursula/node proof, driving two separate `GenServer.Growing`
instances (sender and receiver) that each explicitly configure
`.query = .{ .workspace, .cancellation }` — the growing GenServer still
rejects these frames by default; nothing wires this in a production host yet.
The proxy loses an accepted publish reply and a receive reply in addition to
the existing stage/seal faults; exact retry recovers all four without
rerunning a handler or reopening released source rows. It also cancels the
sender mid-submit while an authority outcome is uncertain and confirms the
uncertain mutation is retained, not discarded. Independent PyArrow decodes
every segment the receiver durably stored and diffs it byte-for-byte against
the sender's own captured segment, and Python checks the received manifest's
basis/plan/chain/schema against the sender's. One run: 41 rows/9,984 bytes in
six segments; publish took 3.99s and deliver 69.36s on this one-CPU Debug
sample, on top of the existing 8.30s/10.24s/18.14s write/seal/recover. Six
segments against a two-segment credit window means the sender genuinely blocks
and resumes under real cross-process delay here, not just in the in-memory
proof below; these are finite shared-host proof timings, not service SLOs.

Receiver-issued credit (`GQG1`, [`contracts/STATION_QUERY_V1.md`](../../../contracts/STATION_QUERY_V1.md#flow-control))
is implemented, not just designed: the sender will not start a segment more
than `credit_window` (2) ordinals past the last credit it has observed, the
destination grants credit only for segments it has itself durably sealed, and
a regressing or forged grant is rejected rather than tolerated.
`query_growing_test.zig` qualifies this in-memory — a forged-peer grant is
rejected, a regressing grant errors, a repeated or post-completion grant is
inert, and the two-sided delivery proof asserts exactly one grant per sealed
segment (six, for six segments). [`Delivery.tla`](../../../tests/verification/models/Delivery.tla)
checks the same shape abstractly via `just test::model-delivery`; it is not
yet wired to a Zig trace replay the way `test::model` is for `Authority.tla`.
`just test::query --finish-pages 1` retains one resident page through
the seal/recover phases instead of the 64-page default measured above; the
first recovery (after staging, before any seal) always uses one page and no
faults or assertions are removed either way. These are finite shared-host
proof timings, not service SLOs or hosted Nix/CI budgets.

The [verification guide](../../../tests/verification/README.md) owns the versioned inventory,
bound audit and generated transition harness. `just test::properties` checks the
real Zig authority against an independent mailbox/fencing/retry projection,
including replay after every step and bounded failure minimization. The initial
21-trace corpus/generation run passed 826 boundaries in 8.46 seconds on this host.
That measures the harness, not service throughput or exhaustive exploration.
The captured-view extension passed 39 saved/generated traces with 1,682
boundaries in 18.91 seconds on this host. It additionally compares atomic KV/input
publication, view release/expiry, clock rollback/uncertainty and current resource
rights. These finite in-memory schedules preserve the real disk and host checks.
The larger run passed 263 traces / 33,250 boundaries in 475.97 seconds. At
`ea62354`, all four compiling guard mutants were detected, with minimized
counterexamples retained by the mutation task.

The [shared SDK scenario contract](https://github.com/spoke-sh/transit/blob/f769f960618e53ce10ab3f1c016dc9f489b237e3/tests/sdk/sdk.json) now has executable
owners for admission/commit/reply distinctions, same-principal multi-handle
contention, host-loss retry, durable continuation, decode failure, local await
cancellation/disposal and response allocation after commitment.
`just test::client-abi` passed its disk-backed contention and boundary checks;
`just bindings::test` passed the shared host cases and continuation observations
through every existing language pair. Malformed framework input becomes durably
blocked without being consumed. Public M11 SDKs must reuse these scenarios
through their own interfaces; the current matrix qualifies low-level bindings.

M10 is qualified within the [recorded limits](../../../tests/verification/README.md).
CI separates library unit tests from
application/probe builds, avoid duplicate feature-push/PR runs, and select
runtime checks conservatively. Standalone package manifests are compile-checked
with `test::packages-build`; root unit tests own their shared runtime suites, and
`test::compute` separately owns the upstream compute tests. Focused
`test::packages` remains a complete standalone run. `tests/ci_runner.py` exercises actual Git rename/
delete selection, missing revisions, failure propagation and all combinations
of aggregate-gate results. Unknown/shared changes remain full; only foundational
prose-only PRs omit runtime lanes. Main, release tags and merge queues run full.

`just ci::complete` includes Chromium, and `just ci-clean --complete` uses that
inventory on committed HEAD. Each lane records required tasks, completion and
revision beside task timings; successful clean runs preserve these outside the
disposable checkout. Hosted CI budgets and growing-state qualification have
separate measured evidence below; local timings do not qualify massive scale.

The initial M10 model also passed 30,140 states with a four-transition journal
bound and replayed all four removed-guard counterexamples against Zig. The first
CI optimization commit (`b9dd595`) passed `just ci-clean --complete`, including
all language bindings and five Chromium checks; timing and completion metadata
survive under `.cache/ci/clean/b9dd595faade-transit-ci-7c3pzmzd/`.

`just test::pages` qualifies the immutable page primitive with disk-backed Ursula,
cold bounded caches, old roots, unpublished staging and root-only checkpoint/trim.
`just test::pages-cold` separately exercises the pinned S3-compatible cold tier
with owned Docker MinIO and measures both provider processes. The ordinary WAL
fixture disables that tier; it cannot establish bounded provider memory.
The [adapter guide](https://github.com/spoke-sh/transit/blob/424cc32e88a1b7d85a160195887fd7a7b0199756/packages/zig/transit-backend-ursula/docs/pages.md) describes
measurement fields and their limits. The launcher-default v2 authority retains
bounded catalogs; the explicit v3 authority uses these paged roots. Unit checks also compare randomly ordered updates
and deletion against an independent map and preserve old roots after lost staging
acknowledgements.

The initial [growing authority tests](../../../packages/zig/transit-core/docs/growing.md)
also cross the legacy process/principal catalogs and retain historical receipts
in immutable pages. They qualify the implemented control transitions against an
injected conditional journal, including lost acknowledgements and stale prepared
roots. State checks also publish rows, input progress and outputs together,
reject staged partial proposals and fence expired required dependencies. Signed
read checks cover bounded current/captured pages, current permissions, stale
ownership/cuts, expiry and hidden association filtering. These engine checks
use injected storage; delivery/settlement also have injected-storage checks.
Station integration has separate service evidence below. Launcher defaults
continue to use v2; each explicitly configured growing capability has its own
proof owner.

An explicit control reserve now has injected-storage evidence too
(`GROWTH-11`, [growing capacity](../../../packages/zig/transit-core/docs/authority.md#finite-admission-and-control-capacity)):
past a configured ceiling, sends/spawns/grants/new resources/views/associations
and turns that would emit a new output or effect are refused before
acknowledgement, while ownership reassignment, revocation, retry, termination,
delivery, effect observation/closure, an opted-in checkpoint and output-free
turns keep draining and closing existing work through an explicit reserve band
— until even that is exhausted and every command is refused. A restarted
engine recovers the identical ceiling and reserve state. The signed
`capabilities` query now returns `admission_ceiling` and `control_reserve`
alongside every response's own `position`, checked at three points in the
same test (before, at the ceiling, and past the exhausted reserve) so a
caller can compute remaining headroom directly rather than discovering it by
provoking `AdmissionClosed`/`ControlCapacity`. This qualifies the admission
mechanism and its observability. The additional
[physical-capacity and service/Station proofs](#growing-physical-capacity)
qualify the finite deployment profile separately.

`just test::growing` runs the growing core against real Ursula and a single-page
Transit cache. It crosses legacy process/principal/resource/row bounds, stages
private candidates, rejects stale publication after revocation, injects failure
before append and response loss after real acceptance, and verifies retained
views/receipts/progress/outboxes across SIGKILL. Opted-in root checkpoint/trim
retains all that state and rejects an uncommitted retention intent. It finally
removes page storage in its disposable fixture to prove recovery fails closed.
The [adapter guide](https://github.com/spoke-sh/transit/blob/424cc32e88a1b7d85a160195887fd7a7b0199756/packages/zig/transit-backend-ursula/docs/growing.md) owns
measurement details and compatibility limits. This is authority/provider
qualification, not node/client/Station support or a scale SLO.

`just test::growing-service` runs an independent Zig caller using only
`transit-client` against the real v3 node, with disk Ursula on one CPU. It uses a
wide principal, six resources and 64 rows, reading individual captured keys and
bounded current pages. A malformed receipt after acceptance survives caller/node/
provider restart as the exact same signed request and receipt; current revocation
then denies both reads and that historical retry. The response validator also
rejects mixed realm/revision, page holes and invalid continuations while accepting
empty filtered catalog pages. No launcher, Station or foreign ABI changes profile
implicitly. Existing v2 ingress and observability proofs cover the shared loop.
The caller also inspects blocked metadata, uses a PID-scoped administrator to
retry the exact failed input and consumes it only after fresh ownership. Core
tests additionally race retry with revocation, recover a lost retry receipt,
reject stale repeated-failure generations, and preserve dependency expiry,
process deadlines and permanent retirement.

The [retained-version proof](../../../contracts/READ_VERSIONS_V1.md) adds an atomic
pre-write 60-row snapshot to the lost-reply turn. It reads current and retained
state after caller/node/provider restart, fences the old activation and explicitly
declares/releases the version from a replacement. Core checks cover missing
snapshot pages, filtered discovery, source expiry, release and grant changes
between reading and publication. The separate provider proof retains these roots
across actual checkpoint/trim/recovery; it preserves immutable page storage.

The task also runs two real [growing Station callers](../../../tests/runtime/application/growing_station.zig),
retaining 41 typed Table rows and completed calls without reclamation. A proxy
enforces point reads during handlers, corrupts a captured read and loses an
accepted turn reply. A swallowed read failure cannot publish its private work;
the accepted turn retries byte-for-byte without rerunning the handler. After
caller/node/provider restart, fresh ownership fences a prepared old turn and
recovers the unconsumed call without rerunning committed initialization. The
proof uses a bounded 64-page cache for exchange, one resident backend page
after restart, and explicit public-client delivery. It
does not qualify background courier, registries, supervision, runtime bindings
or foreign APIs. Separate query and quota proofs below own those
implemented capabilities.
After restart, the writer also reads all 41 Table rows in six typed pages before
committing its completion count. Continuations cannot change view, resource,
Table or schema; unit cases cover extreme keys, a neighboring Table, caught scan
failure and exclusion of private writes. This is paged state access, not yet
large-result capture or whole-query execution.

Run just this scenario with `just test::growing-station`. It also retains the
earlier 40-row source, commits one scan page plus a self-continuation, and loses
caller/node/provider again. A replacement continues from durable progress across
new handler views, finishes the same source in six pages total, and releases it
with the final count. Retained reads automatically become proposal dependencies.
This is an application-managed scan; it does not implement the Arrow result gate.

The caller now drives M11's separate `prepare`/`dispatchPending` methods. It
checks that repeated preparation preserves frozen work, discard rejects a pending
mutation, and successful dispatch exposes the same input identity and a positive
receipt. Native units cover permit/view/turn preparation with no usable I/O
client, stop without a failure marker and read poisoning under stop policy.
`just test::unit`, this disk recovery proof and the legacy `just test::station`
service/recovery/lifetime proofs passed after the change. Foreign persistence
callbacks and public SDK runner qualification are still separate work.

The same service task runs growing maintenance on one CPU with owned proxy
faults: kill after an accepted snapshot loses its reply, then restart from the
recorded trim intent; loss of an accepted immutable-page reply before root
publication; timeout after accepted physical trim; current maintenance
revocation and later regrant; node/provider/worker restart. Terminal-source work
is disposed without delivering to the destination, independent state and an
unresolved authorized attempt survive, and retained output bytes stay readable.
Core checks separately cover clock loss/uncertainty, bounded finite scan passes
under continuing admission, current control authorization and revalidation of
stale scan suggestions. These are not sweep-latency or full-store guarantees.

### Growing physical capacity

`just test::growing-capacity` uses the same owned Docker/ext4 fixture as the
legacy capacity proof, with the real v3 authority and disk Ursula. The declared
profile has 96 admission positions and a 96-position control reserve. One decoded
page (8,532 bytes) serves 40 retained 256-byte rows, retained receipts, accepted
backlog, a finite process and an unresolved authorized effect. Applications have
not opted into row/result reclamation; root-history trimming is explicitly enabled.

The 2 GiB filesystem preallocates a 1 GiB reserve. Filling the remainder triggers
real ENOSPC and Ursula's WAL pressure gate. A control publication then fails while
the authority stays at position 96 and all data and permissions remain intact.
Only the reserve file is released; the filler remains throughout control work
and restart. Revocation, opted-in expiry, effect closure, complete backlog drain
and root checkpoint/trim finish at position 154. SIGKILL/restart preserves every
row, exact historical receipt, retirement and closure. Repeated maintenance and
verification issue only GET/HEAD requests and stage no pages.

One local Debug run took 29.43 s for setup, 0.95 s under pressure, 31.55 s for
control/drain/checkpoint and 1.42 s for recovery/verification. Control work added
1,310,720 allocated WAL bytes while using 58 of the 96 reserved positions. These
are one finite workload's measurements, not a worst-case allocation formula,
production reserve recommendation or host-power-loss proof. The node does not
provision physical headroom automatically. Evidence is written to
`.cache/growing-capacity-evidence.json`; the legacy task retains its own artifact.
The dedicated reference workflow runs both proofs and preserves their metadata.

`just test::growing-quota`, also included in `test::growing-service`, uses the real
node and Station on one CPU with one resident page, a 24-position ceiling and four
control positions. A previously captured output-free handler turn commits after
admission closes. Opening a view for the next input is refused, and the host
retains its exact signed proposal. Caller/node/provider replacement preserves
15 admitted inputs, one consumption and zero cancellations. The same request
still receives `AdmissionClosed`; authorized revocations exhaust the reserve,
after which a new control operation receives `ControlCapacity`. Current rights
still govern retry disclosure. Reads confirm the same retained data and backlog.

## M23 and M24 final clean qualification

The final implementation and proof harnesses at **`21089bb654f0`** pass all
**59 ordinary CI tasks** through `just ci-clean --lane NAME`, with one fresh
checkout per lane. Every completion report names that same full revision;
expected task lists, task order, unique coverage and zero exit codes were checked
against its committed `suite.json`. All five invocations exited successfully.
The [retained report](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/m23-m24-clean-2026-09-28.json) includes
task timings, machine information and the original local evidence directories.

| Lane       | Tasks | Local lane task time |
| ---------- | ----: | -------------------: |
| Core       |    17 |             385.38 s |
| Growth     |    18 |           1,970.07 s |
| Experience |     6 |             341.32 s |
| Launchers  |     2 |             312.88 s |
| Bindings   |    16 |           3,943.77 s |

Lanes ran concurrently on one local machine, with tasks sequential within each
lane. Times exclude clone/dependency installation; their 6,953.42-second sum is
aggregate local lane time, not PR feedback or a hosted runner-minute measurement.
The bindings lane includes every installed SDK, the ten-language public ring,
model checks, SQL qualification and RPC fault recovery. The ordinary gate does
not include the complete browser tier: M23 application/placement/browser and
M24 Table/KV/Document terminal/TLS/server/capacity proofs are recorded separately
above. No new hosted warm/cold budget, platform or production-scale claim follows.

The first isolated experience attempt at `3717c50` exposed an implicit evidence
directory dependency in `board_query.py`. The proof now creates its own parent
directory before writing the real wire fixture. The other four attempts were
interrupted so all final lanes could run the corrected revision; no processes
remained from those interrupted checkouts. They do not count as passing evidence.
The corrected full C/C++ SDK task also passed separately, and a pinned Ruff
`F823` scan of `tests/` found no further unbound-local fixture errors. Earlier
failed clean runs remain incomplete and are not included in the final report.

## Combined repository check after direct-owner retirement — 2026-10-24

`nix develop --command just check` completes after the independent Unified
fixtures were regenerated for the shared definition. The run includes core
units and contract/diagnostic checks, 96 CLI artifact/file cases, 193
server/console cases, console history, frontend formatting/types/unit tests and
the handbook production build. The earlier fixture-mismatch run remains a
failure. This is working-tree repository validation, not clean-checkout evidence
or a pass for the separately running resource-growth/reference schedules.

## Direct Follow reference qualification checkpoints — 2026-10-25

The direct-owner reference browser schedule remains unqualified at this
checkpoint. Placement now selects an explicit IPv4 Docker bridge, retries the
same signed native bytes within its existing ten-second recovery budget, and
recreates only its own failed port-forward on the same local port. Transient
non-JSON readiness replies remain within the existing readiness deadline.
Failure diagnostics retain bounded current/previous direct-node logs before
owned namespace cleanup. These fixture changes establish no runtime guarantee
on their own.

Earlier attempts exposed opaque intermediary 503 responses and an exhausted
native CAS reprepare response; the client and worker fixes have separate focused
evidence above. Attempt 9 kept both workers alive but exceeded the 120-second
browser handshake while preparing 19 sequential rows. The row-setup handshake
now allows the aggregate of the existing ten-second admission and 30-second
outcome budgets per row. Individual operation deadlines and browser result,
recovery, denial and memory assertions are unchanged. This is a finite correctness
schedule; increasing its aggregate setup budget is not performance evidence.

## Lifecycle qualification failures and phase diagnostics — 2026-10-25

The 139-resource named KV/Document schedule remains unqualified at this
checkpoint. An early setup attempted to reuse an owned writer and failed;
each later resource now has its own native writer. A one-page native-cache
attempt was interrupted, and a subsequent setup exceeded its 1,800-second
aggregate deadline. With the installed eight-page native cache, a further run
exceeded 3,600 seconds. Its last saved declaration targeted resource 139, but
the last periodic completion marker was 129. Neither that marker nor the saved
declaration proves all resources initialized or recovered. The direct catalog
still uses its 16-page cache with eight-entry leaves.

The setup helper also performed a complete directory/value readback before
returning. Setup and readback now have separate explicit phases: 3,600 seconds
for provisioning and per-resource typed reads, then 900 seconds each for the
complete readback before and after node SIGKILL/restart. The same original
receipt, saved bytes, all 139 values and bounded directory assertions remain.
Phase markers identify completed setup and each sixteen verified readback values.
No successful full schedule or latency target follows from this fixture change.

Reference Follow attempt 11 failed its first application mutation while an
owned clean-checkout run was also performing disk-heavy unit work. That clean
run was interrupted before any lane completed; neither run passed. Attempt 12
ran without that clean-checkout process and still exceeded the initial query's
180-second result deadline. This rules out treating the simultaneous clean run
as an established explanation for every placement failure.

Attempt 13 completed and fully verified the original 20-row query, recovered
the same result after physical service replacement, and prepared all eight
finite Follow captures. It then exceeded the unchanged 180-second refreshed
result deadline. The last observed refresh was admitted; workers continued
consuming inputs and the browser retained a frozen uncertain control through
capacity refusals. The run's counter visibility and physical recovery observations
were 15,140 ms and 57,888 ms respectively. These are partial observations from a
failed schedule, not a qualified reference deployment or performance comparison.

The browser now records bounded query and refresh phase changes. On failure it
also makes one bounded public status read for the selected finite query, without
activating, replacing or cancelling it. The next reference run retains the
existing deadlines, result identity/coverage, recovery and denial assertions.

## Clean-checkout packaging and maintenance repairs — 2026-10-25

The full working-tree `just check` passes after the direct-owner and Follow
changes, including contracts, diagnostics, Zig units, frontend checks and the
handbook build. A second full check also passes during packaging repair. These
checks do not replace the ordinary clean-checkout suite.

The clean run at `6aad68b1a` passed its first 14 core tasks, then failed
`bindings::runtime-boundary`: the Nix frontend-store hash still described the
workspace before the handbook moved out of `apps/`. Updating that fixed-output
hash exposed an obsolete `transit serve --help` install check. The current CLI
provides `server` and `console`; the obsolete assertion is removed, with both
supported command checks retained. No dependency version, lockfile or CLI alias
changes. An intervening packaging attempt was interrupted and is not a pass.

After the repair in `1db162d60`, `bindings::runtime-boundary` passes against the
actual Nix runtime and SQL gateway packages, checking their SDK-free source
boundary and installed executables. `just doctor` and the `transit-local` Nix
bundle build also pass. The bundle build does not establish server startup. The
subsequent clean core run at `81691d09d` passes this boundary again.

That core run later stops at `test::service`. Maintenance emitted three bounded
`MaintenanceTimeout` events, but the fixture searched for JSON fields while
standalone services used their text default. `c9935bc2c` explicitly selects JSON
and info logging for the fixture's children. Its original two-timeout assertion,
two-second operation deadline and eight-second observation window are unchanged.
The complete `test::service` then passes signed ingress, current/revoked reads,
fencing, expiry, checkpoint/trim, stalled storage, synthetic I/O, payload deletion
and disk recovery. The maintenance fixture separately passes with the parent
environment set to `LOG_FORMAT=text LOG_LEVEL=off`, demonstrating that its own
logging selection is effective. Applying that suppression to the entire service
suite first failed an unrelated log assertion before maintenance ran; that attempt
is not qualification of the fix.

The failed clean runs retain their incomplete reports and checkouts. Neither is
a completed core lane. The other isolated lanes continue qualifying the recorded
revision; complete ordinary qualification still requires all six lane reports at
one committed revision.

## Isolated lifecycle qualification after parallel-run failures — 2026-10-25

The clean growth lane at `46d42df84` passes its first ten tasks, including growing
service recovery and the local catalog. Direct Table provisioning and writes then
pass, but its aggregate `recover` subprocess exceeds the existing 180-second
deadline. `45b1c1209` adds progress messages after the seven recovery stages;
it changes no runtime behavior, deadline, cache, operation count or assertion.
The complete focused `just test::direct-table-service` passes with 1,418 typed
calls, a 64 KiB point row, actual `.tseg` bulk publication, full CRUD/DDL and
namespace evolution, retained reads/history, original receipts, current denial,
three restarts and explicit pin closure. Every original phase deadline remains
in force. The earlier timeout remains failed evidence.

Two overlapping `test::server-direct-tables` attempts report `SqlOutcomeUnknown`
during DDL with the query worker paused. Their supervisor logs record repeated
incomplete health observations and authority timeouts; one restarts the node and
joins the paused worker. After the remaining parallel clean jobs are interrupted
and joined, the same task passes alone with unchanged runtime behavior and
budgets. It covers direct CRUD/DDL and namespace lifecycle while the worker is
stopped, inert preparation, stale schema rejection, RESTRICT, conditional
outcomes, abrupt restart, deliberate default-Table deletion and name reuse.
The isolated result qualifies this schedule, not behavior under arbitrary
competing I/O or a latency target. The parallel failures are not relabeled as
successful recovery tests.

The server logging proof also passes alone after making its initial-readiness
assertion precise: before the first `accepting` observation, `unavailable` must
carry a reported cause. After confirmed readiness, loss of a health observation
can itself establish `unavailable`. Final confirmed readiness, cleared error,
current admission-pressure reporting and gateway replacement checks remain.

The launcher clean lane completes both tasks at `f2b7f6116`. The other interrupted
lanes do not complete; their partial reports include a 1,879.33-second Python SDK
pass at `46d42df84`. This collection spans revisions and does not establish
ordinary-suite completion. Final qualification runs the entire ordinary inventory
sequentially from one committed clean checkout; CPU headroom alone did not
establish independent disk latency for the earlier parallel schedules.

## Clean lifecycle growth budget failure — 2026-10-25

The complete sequential `just ci-clean` attempt at
`1d534f9523dfc574f8dfb514a61b8d9f2dff61f4` passes all 28 core tasks and the
first 19 growth tasks. The direct Table service passes 1,418 typed calls,
actual `.tseg` publication and every original recovery-phase deadline in
329.66 seconds. The catalog task then fails after 3,861.84 seconds: its named
resource initialization subprocess exceeds the 3,600-second aggregate budget.
The ordinary suite is incomplete; its later tasks do not run. Reports remain
in `/var/tmp/transit-ci-fjvml5gc/src/.cache/ci/`, with the retained command log
at `/var/tmp/transit-lifecycle-clean-ci-3.log`.

The last periodic completion marker verifies 129 initialized resources. A later
inspection observes the saved declaration for resource 134 and advancing native
receipts; it does not establish that declaration's completion or any later
resource. Full directory/value readback and SIGKILL/restart do not run. No
individual request timeout or failed value assertion is reported before the
aggregate timeout. This failed run does not replace the earlier complete
139-resource pass or qualify this source revision's full schedule.

A live process observation at resource 113 records about 31 minutes of node CPU
time and roughly 335 GB in `/proc/<pid>/io`'s `rchar`, while `read_bytes` is about
1 MB. `rchar` includes reads served from cache; it is not physical disk traffic.
This single observation identifies substantial repeated cached-read work, not a
controlled throughput benchmark or a complete bottleneck diagnosis. The growing
metadata cost remains part of the open performance qualification.

The fixture now gives provisioning and per-resource typed readback a 5,400-second
aggregate setup budget. Both complete before/after-replacement readbacks keep
their 900-second budgets. Each caller request retains its 30-second cap; the
eight native resident pages, sixteen direct pages, 139 initialized resources,
original receipts, saved bytes and every value assertion are unchanged. No
runtime or cache change is made. Extending this correctness observation budget
does not establish a pass or meet the failed one-hour setup window. Fresh
committed-source ordinary qualification remains required.

## Clean SDK schema projection failure and repair — 2026-10-25

At `ccf5387f35006a23f5459d0b3d959c134d9da917`, the isolated clean experience
lane completes all 13 tasks in 1,374.77 seconds. The bindings lane's first
attempt fails during Nix shell setup, before any task executes, because a
cached shell derivation is missing. Reevaluating that shell with the Nix
evaluation cache disabled restores it; the normal shell then opens. No pinned
dependency, compiler or lockfile changes.

The fresh bindings retry passes native contracts and the full Python, Node,
Rust and Ruby schedules, then fails in `bindings::sdk-interop` while installing
the Elixir consumer. Its existing handler schema round-trip assertion exposes
an adapter bug: the catalog converter matches a four-element logical-element
tuple, while the shared Erlang record contains three elements. Nested list
descriptors therefore retain an Erlang tuple instead of the public Elixir
`Logical.Element` struct. The interoperability exchange does not run after this
installation failure, and the lane is incomplete.

The unchanged installed-artifact logical proof reproduces the failure with
the failed checkout's artifacts. Correcting the tuple match makes
`just bindings::logical-beam` pass after rebuilding independent OTP artifacts.
The existing schema test now checks nested list, array, map and structure
round trips as well as saved Table mutations. Elixir format checks pass.
The correction changes host value projection, not the shared wire definition,
storage formats or runtime authority. The full interoperability schedule and
remaining clean qualification are still required.

## Native Linux CI library and loader selection — 2026-10-25

Hosted run [40241628332](https://github.com/spoke-sh/transit/actions/runs/40241628332)
at `c4c5e75359dc211f1dfebb32e065e1a05d305326` fails the core CLI diagnostic
task because Nix shared libraries require glibc symbols absent from the host
Ubuntu libc. Experience and launchers separately fail to find OpenSSL while
linking. The local core lane also fails Station: its original attempt exhausts
the authority-availability retry during resource association, and an unchanged
retry later exhausts the query-upload wait after SELECT revocation. Neither
Station attempt passes; the loader findings do not establish their causes.

The default and CI shells now supply explicit OpenSSL/libc build dependencies
and the native Linux Zig launcher selects the matching Nix ELF interpreter.
An offline OpenSSL consumer reproduces a second defect with that explicit path:
the pinned build runner passes a dangling slice from a temporary target query,
emitting an empty or corrupted loader argument and crashing compilation.
The version-asserted helper patch copies those argument bytes into its arena.
The upstream compiler executable remains byte-identical, and no lockfile input
or library version changes. Nix cache keys include the helper patches.

With the correction, `nix flake check` passes on Linux x86_64. Its offline proof
builds and runs the OpenSSL consumer through both direct compilation and the
build runner, verifies their exact Nix interpreter paths, and verifies explicit
caller loader overrides without executing those deliberately non-runnable
artifacts. Other configured systems are not executed by this check.
`nix develop .#ci-experience --command just test::cli-diagnostics` passes all
96 helper and 193 CLI cases. `nix develop --command just doctor`, workflow lint
and documentation link checks pass. Complete committed-source and hosted lanes
remain separate qualification gates.

## Local WAL model and recovery barriers — 2026-10-26

Source basis: WAL traversal commit `0eea3cc1`, rebased onto main `b65546ff`,
followed by the recovery barriers and finite model in this change. Run
`nix develop --command just test::wal-model`. The locked TLC 2.19 exhausts
**201,771 distinct states**, with an empty queue, at two LSNs and two values of
each epoch. One worker, fingerprint/seed `0`/`1`, a 512 MiB heap and a 60-second
per-configuration timeout are used. Six independent removed obligations produce
their required invariant violation and complete explicit counterexample:

| Removed obligation | Detected invariant |
| --- | --- |
| Append file sync | `PublishedHistory` |
| Writer/policy epoch admission | `AppendFenced` |
| Floor publication before deletion | `DeletionAuthorized` |
| Repeated-floor physical cleanup | `TrimComplete` |
| Recovered complete-frame sync | `PublishedHistory` |
| Recovered directory sync | `PublishedHistory` |

The [model guide](../../../tests/verification/models/README.md#finite-local-wal-model) defines
assumptions, state abstraction and exclusions. The runner retains source hashes,
configurations, logs, counterexamples and completion evidence under
`.cache/verification/wal-model/`; parser/tool errors, timeout or incomplete
exploration cannot pass. The ordinary bindings lane owns the task. This is a
finite safety result, not a Zig refinement proof, liveness theorem or experiment
on actual host power loss. Counterexamples are not automatically replayed into
production code.

The initial model reproduced a missing recovery barrier: complete unacknowledged
bytes survive process death in the OS cache; recovery adopts them; a subsequent
fence publishes a frontier whose supporting file has never been synced. The
focused disk regression fails against the preceding implementation because open
returns successfully without reaching the required segment sync. The fixed
owner syncs segments containing complete frames beyond the saved frontier before
adopting them. A related directory barrier stabilizes visible segment names and
metadata, including a trim-floor rename whose previous directory sync failed.
It runs once after all partitions have been validated and before open returns.

`nix develop --command just test::storage-io-faults` passes **7/7 tests**:
the existing 37 write/sync error schedules plus four recovery-barrier schedules
(same file/rollover, recovered-file/directory sync errors), an observed trim-floor
rename/directory-error schedule, and the import test. The original recovery
regression passes **2/2 tests** after the fix. Payloads, next LSNs, successful
successor publication, removed prefix files and retained frames are checked on
real disk. These injected errors establish ordering and error propagation;
they do not suppress the host's background writeback or simulate device loss.
`nix develop --command just test::local-storage-faults` also passes all **42**
process-death schedules after both barriers. SIGKILL retains the OS page cache.
The broader filtered disk WAL/recovery suite passes **14/14 tests**, including
all-partition startup, direct segment traversal, cancellation, full trim, bounded
descriptors and recovery beyond 64 MiB. Diagnostic inventory/mappings, the
verification catalog, documentation links, Zig formatting and whitespace checks
pass.

The earlier PR qualification still has unresolved failures: the hosted bindings
lane exceeds a public-query deadline, and hosted and local clean growth runs
exceed the direct Table lifecycle proof's 180-second subprocess budget. The
local clean experience run has a separate authority/restart-budget failure.
These are not passes, not attributed to the model, and not fixed by increasing
fixture budgets here. Full checks and committed-source clean lanes on the final
PR revision remain separate gates.

## Physical reactive qualification — 2026-10-26

The clean browser lane at `717f55793` passes embedded Board (378.52 seconds),
query-browser (316.13), HTTP browser/worker (1,111.86) and gRPC browser/worker
(731.58). It then fails `test::reactive-browser` after 285.32 seconds including
compilation: the original serving operation remains `service_admitted` at the
fixture's 10-second completion deadline. Capacity refusals and slow native
calls are recorded. The two remaining reactive-view tasks do not execute.
The containing clean run fails after 2,854.08 seconds; four completed tasks do
not establish a complete browser lane.

A diagnostic uses the exact compiled binaries and unchanged fixture with full
failure-state retention and timed public observations. On `/var/tmp` (ext4), it
reproduces the failure in 84.02 seconds. Its 68 native setup commands take 51.96
seconds collectively; the original operation is not replaced. A control with
those same binaries and fixture on `/tmp` (tmpfs) passes the complete protocol
and browser trace in 23.30 seconds. That control establishes protocol behavior
and process replacement on the stated filesystem, not physical durability.
Earlier focused invocations did not record mount provenance; the current Nix
shell's default temporary parent resolves to tmpfs, so their shorter timings
must not be treated as physical-storage qualification.

Reusing one frozen signed status request removes repeated credential preparation
while preserving the gateway's current authorization checks, but the physical
control still fails the same completion assertion. That experimental source
change is removed. The [source-attributed evidence](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-reactive-physical-2026-10-26/report.json)
retains all controls, binary hashes, patches and full telemetry logs. Private
fixture state stays outside Git. The original clean fixture deleted its own
temporary state on failure; later diagnostic fixtures retain theirs. Runtime
and protocol deadlines are unchanged. Physical reactive qualification and its
cause remain open; no successful control relabels the failed run as passed.

## Cache-conditioning retries and incomplete clean lane — 2026-10-26

The ingestion matrix at `1330787a3` stops after **231 of 384 samples** because
the cold-cache observation finds resident fixture pages. That run is failed and
has no complete percentile result. The revised driver records whole-fixture
observations after each conditioning sweep and retries mismatching files at
most three times. Every timed sample still requires the exact requested
residency state; exhaustion reports the mismatches and fails. The ingestion
driver also freezes and verifies its executable before running the matrix.

Nine harness tests pass, including transient conditioning and bounded permanent
failure. With the aligned-buffer probe built at `040959617`, the revised driver
passes the **12-sample ingestion smoke** and **24-sample read/checkpoint smoke**.
All values, accepted positions, original receipts, retained cuts, allocation
accounting and fresh-process readback checks pass. These small runs validate the
driver, not the pending full ingestion percentiles or beyond-memory growth.

The committed-HEAD clean core lane at `d80f5c1ed` finishes `check-core`, including
the full unit suite, and the subsequent simulations, package builds, Zig SDK,
Nix packages, compute and client ABI checks. It then fails in `test::station`:
the query-upload capture proof times out waiting for Station domain work.
The complete clean lane therefore fails. This older revision does not establish
clean-lane qualification for the later aligned-buffer implementation.

## Final lifecycle qualification and remaining checks — 2026-10-26

Merged PR #170 (`4434047222851efa5e26cf661d66158df88c0171`) has the same Git
tree, `90ce763836c21c92023a02019228375f976072ec`, as tested source
`a048b154f081d80dbbf2b57f70e3fb787d546ca1`. Its runtime change separates private
immutable-object I/O from the native journal mutex. It changes no wire/ABI or
stored definition, actor workflow, runtime deadline or test assertion. The
[paused-sync and negative-control evidence](storage.md#private-object-io-and-native-progress--2026-10-26)
establishes the shared backend's scoped concurrency behavior.

`nix develop --option eval-cache false --command just check` passes at that
source in 2,070.32 seconds after the locked Board dependency installation. It
includes contracts, diagnostic mappings, the full unit stage, CLI checks,
frontend checks and the handbook build. The earlier check fails on generated
diagnostic inventory counts; its original result remains in the bundle, and
the corrected inventory is committed before the passing run.

The committed-HEAD `just ci-clean --lane experience` run on ext4 **fails** in
445.13 seconds. Board checks, docs checks, Node binding checks and observability
pass; `test::server-logging` fails after 237.78 seconds including its build.
The no-argument node exits 1 with empty stdout but emits `service.starting` and
`telemetry.loss` (`dropped: 1`) without the expected `service.failed` event.
Argument validation returns `ExpectedConfigAndMode` before configuration reading
or storage opening. The exact telemetry-loss cause is not established.
[#171](https://github.com/spoke-sh/transit/issues/171) tracks this observability
failure. The original lane's later eight tasks do not run, and its recorded
result remains failed.

The remaining eight owning tasks run separately from the preserved isolated
checkout: seven pass and the Station launcher bootstrap fails. Fixtures,
assertions and deadlines are unchanged. The controller runs
each ordinary `just` task in the pinned bindings shell with that checkout's
physical scratch directory. It does not reuse outputs from the main checkout,
alter the CI inventory or overwrite the failed lane's records. This is focused
installed qualification, not a completed `ci-clean` lane.

| Task | Seconds, including task build | Outcome |
| --- | ---: | --- |
| `test::server-direct-tables` | 177.88 | Pass |
| `test::server-direct-faults` | 81.67 | Pass |
| `test::server-sql-lifetimes` | 76.66 | Pass |
| `test::server-sql` | 142.12 | Pass |
| `test::server-sql-local` | 458.99 | Pass |
| `transit-board::test` | 30.99 | Pass |
| `transit-board::query-test` | 328.51 | Pass |
| `launchers::local::test-station` | 38.47 | Fail |

Total focused-run time is 1335.31 seconds. The seven passes
establish their installed lifecycle, original-operation recovery, current access
and result behavior. They do not establish every filesystem, provider,
concurrent-writer or application latency profile.

The Station bootstrap's original native sequence 10 encounters cancellation
during append near the request's two-second work budget; the exact I/O stage is
not established. The owner then refuses with `WalRecoveryRequired`. The launcher
keeps the original request and retries the same temporary owner until its existing
20-second wait expires. Its long-lived service manager has not yet started.
[#173](https://github.com/spoke-sh/transit/issues/173) owns bootstrap-owner
replacement/recovery in the installed-runtime cutover.

A separate diagnostic reopens the original directory with the same binary and
configuration. Signed reads report position 11/principal sequence 10. The existing
exact-retry helper recovers the saved original request's receipt at position 10;
a second signed read still reports position 11/sequence 10. There is no new
acceptance, new operation identity, SQL resubmission or continued provisioning.
This proves recovery of that original receipt, not the complete Station launcher
schedule. The WAL recovery refusal, authority checks and runtime deadlines remain
unchanged.

The separate hosted run
[40344710693](https://github.com/spoke-sh/transit/actions/runs/40344710693) tests
merge `3db30c84a0d01a0b32d8129e38feacb18769025e`. Its tree
`2fe496883aeb40d81d5caa119587c024df8e2e94` equals PR #169 head
`ce26cccb93a52f95a33f77aeaaba628860ce2b2e` and merged `17b73b4f2`; it predates
the mutex correction. Core passes 28/28 (4,291.74 seconds), launchers 2/2
(927.79), bindings-1 17/17 (6,830.81), bindings-2 5/5 (4,252.89), and experience
13/13 (2,604.74), including SQL lifetimes in 61.53 seconds. These exact-source
passes do not identify the cause of an earlier missing-stderr SQL timeout.

That hosted job's later browser stage is **failed**: embedded Board passes,
then query-browser fails a five-second visibility assertion after **Resume
without rerunning**. The error snapshot still shows **Checking current query
evidence** with the original query reference; it does not establish a terminal
runtime failure. The later five browser tasks do not run. Separately, the
[physical reactive failures](#physical-reactive-qualification--2026-10-26)
and the 17.917-second original-operation diagnostic remain unchanged. No browser
pass, isolated Table latency improvement or complete combined-suite pass is
inferred from the successful installed tasks. Those broader browser failures remain
with #124; startup logging and bootstrap recovery remain with #171 and #173.

The [evidence bundle](https://github.com/spoke-sh/transit/blob/a610ecd5dcff22f2d0177b61b905a8e985252c13/tests/verification/results/lifecycle-final-qualification-2026-10-26/report.json)
retains exact commands, sources, task outcomes, compressed logs and hashes,
including the failed clean lane and hosted artifacts. Private configurations,
credentials and durable uncertain-outcome fixtures remain outside Git. Earlier
DELETE/CREATE/UPDATE/INSERT observations retain their original attribution; no
SQL was resubmitted to replace those uncertain outcomes.

The documentation base also includes subsequently merged PR #172
(`ceb109a03f4e0c9495b5a34721b09e683f0b94fc`), which extends Table execution and
storage maintenance and changes the current-v1 definition. The runs above retain
their earlier source and definition attribution. They do not qualify that later
implementation or establish cross-definition compatibility; current storage
integration and qualification remain separate.

## Test ownership and development workflow — 2026-10-27

This qualification asks whether contributors can find and execute the required
checks with less repeated preparation, without losing installed-language,
physical-disk, recovery, protocol or browser coverage. It evaluates test ownership,
build inputs, artifact reuse, check selection and scheduling. It does not qualify
a new storage engine or change the application's accepted-operation semantics.

The [implementation plan](../development-workflow.md),
[file dispositions](../../../tests/runner/development-workflow-migration.json) and
[ownership audit](../development-workflow-audit.md) retain the delivery
and migration details. Current commands and limits belong to the
[runner](../../../tests/runner/README.md), [task guide](../../../tasks/README.md)
and [toolchain guide](../../../nix/README.md).

### Comparison basis and method

The original inventory at `a610ecd5dcff22f2d0177b61b905a8e985252c13` contains
1,405 test files and 103 ordinary tasks. The migration preserves 670 original
files with their domain owners and archives 735 generated observations at their
original source/hash. Only README.md and AGENTS.md remain at the root. All 103
ordinary tasks still run exactly once; seven browser tasks remain an explicit
continuation. The 14 original SDK scenario identities remain, with one additional
registry entry for the collation repair also present in the comparison source.

The successful comparison source is `40e70d2029acf2478cd7c185b57adc2dbdae49d7`.
Obtaining that baseline required correcting existing collation fixtures, HTTP
body-read cancellation and terminal logging. The same semantic repairs are in
the candidate. Production application/package and SDK implementation sources
match between that comparison and candidate `93503e966`; differences in those
owners are documentation, diagnostic reference paths and test source imports.
Build/test registration and preparation are the changes under evaluation.
This is not a claim of identical compiled binaries across different source paths.

[Comparison run 40441691526](https://github.com/spoke-sh/transit/actions/runs/40441691526)
passes all ordinary and browser checks. It takes 98.1 elapsed minutes and 400.4
aggregate runner minutes. Its Nix cache reuse is partial, which prevents treating
the entire elapsed difference from a warm candidate as a pure code speedup.
Task/build phases and controlled local experiments provide narrower comparisons.
Additional runner controls increase fast-check coverage from 29 to 39 groups;
the ordinary scenario inventory is preserved, not every internal instruction.

Hosted candidate records identify four logical CPUs and fresh checkouts without
workspace object files. The comparison selects the same hosted runner class but
predates the added resource snapshots; exact physical-host matching is not
established. All samples use the pinned toolchain, with Debug and ReleaseSafe
as distinct inputs. The three warm manual dispatches start together on
independent hosted workers and share one branch's immutable dependency caches.
The seven-job ceiling applies to each workflow, not the combined calibration
campaign. Hosted timestamps and the date of this account use UTC.
Warm means each configured GitHub cache restores its matching key. Formal uses
upstream Nix substitutes in both modes and restores only the Zig dependency cache.
The explicit cache-miss mode disables GitHub restores/saves while retaining Nix
binary substitutes. Neither mode means an empty upstream cache.

All three successful warm runs use `93503e966` and the current ordinary/browser
inventory hash `774c79bc32565ed2c797e1e8bc8e6770ef5bc1119c9c53e60c63627cf1b1e86b`
(103 ordinary tasks, eight lanes, seven browser tasks). The comparison uses
`8645c92b17ea210bf0e99f80922d7b6c6bea4c8bb75aeb4996d184e3ae786c45`
with the same task inventory in seven lanes.

| Successful sample | Full feedback, minutes | Aggregate runner minutes | First completed lane, seconds | GitHub restored GiB |
| --- | ---: | ---: | ---: | ---: |
| [Comparison](https://github.com/spoke-sh/transit/actions/runs/40441691526), partial reuse | 98.1 | 400.4 | 338 | 13.39 |
| [Warm 1](https://github.com/spoke-sh/transit/actions/runs/40455488048) | 75.2 | 363.3 | 226 | 22.01 |
| [Warm 2](https://github.com/spoke-sh/transit/actions/runs/40455490500) | 82.0 | 416.1 | 205 | 22.01 |
| [Warm 3](https://github.com/spoke-sh/transit/actions/runs/40455492918) | 74.7 | 375.0 | 230 | 22.01 |
| [Cold](https://github.com/spoke-sh/transit/actions/runs/40465924045) | 85.7 | 463.5 | 226 | 0 |

The successful cold source is `ab715025057a5949c76014a396f6f3f83a038278`, with the
same task/lane/browser identity. It adds the browser transport-fault assertion,
provider-listener controls and cost-reporting corrections described below.
All ordinary jobs, the browser continuation and the aggregate required gate pass.
Later changes to the public explanation, reporting thresholds and this account
retain those implementation-source boundaries.

The warm median is 75.2 minutes of full feedback and 375.0 runner-minutes.
Elapsed feedback is 16.5–23.9% shorter than the comparison, but that comparison's
partial cache reuse prevents attributing the whole difference to code changes.
Aggregate cost spans 9.3% below to 3.9% above the comparison; these observations
do not establish a consistent aggregate saving. The 20–30-minute full target
remains unmet. The fast target is met by the scoped local measurement below;
the 5–15-minute focused-PR target has no matched hosted sample yet.

Warm regression reporting uses 100 minutes of full feedback, 500 runner-minutes
and 27 GiB restored. Each is the largest successful warm observation plus 20%
headroom, rounded up to five minutes or one GiB. The same method applied to the
successful cold observation gives 105 minutes, 560 runner-minutes and zero GitHub
restored bytes. One cold sample does not establish cold variance. These are initial regression
thresholds, not achieved improvement targets or statistically established tails.
The three samples do not establish long-term variance. The cost command reports
budget violations; correctness CI does not fail solely for exceeding a cost
budget. Future comparisons must retain this scenario inventory or recalibrate it
explicitly; moving work to another lane cannot inherit these thresholds silently.
Calibration reports retain their original `budget_met: false` because
the only active budget when they were collected described the historical 33-task
suite. Publishing a new budget does not rewrite those observations.

Queue/selection time is included in required feedback. Aggregate runner cost sums
job wall time, not a billable price. The first completed lane is a scoped result,
not the first assertion or complete qualification. Resource observations retain
initial and final snapshots (or the latest
task boundary on failure): child CPU/block I/O are cumulative; largest child RSS is
not the sum of concurrent memory; free disk/available memory are not interval
minima. Host I/O pressure can include unrelated host work.

In the retained first warm sample, largest-child RSS spans 0.90–3.44 GiB and
final workspace free space spans 75.3–89.2 GiB. These boundary observations do
not show aggregate peak RAM or minimum free disk. Together with the controlled
package experiment they support retaining two compilation workers and the
seven-job workflow ceiling, not adding more concurrency to live disk schedules.

### Controlled preparation changes and retained boundaries

At clean `8333fdfcd`, fresh local workspaces restricted to CPUs 0–3 compile all
34 package manifests. One worker takes 293.8 seconds and two take 153.1 seconds
inside the package runner. Child CPU totals are 426.9 and 422.1 seconds; largest
child RSS is 544,280 and 544,396 KiB. Dependency caches are retained.
This single sequential pair supports a two-worker default for package compilation; it does not isolate
cache-order effects or establish cold variance or aggregate peak RAM.
Package tests remain sequential.

The full C/C++ installed aggregate and both Document schedules pass after lazy
peer preparation. Six private installations previously compiled 24 peers; they
now compile ten. Local installation/peer phases fall from 140.9 to 91.9 seconds.
That is a preparation observation under concurrent host work, not a whole-lane
speedup. Matching immutable native artifacts and separate optimization-profile
packages remain mandatory. No independent scenario shares mutable state.

The ten-language interoperability ring passes with automatic installation and
pair phases. Its ordered durable history remains one schedule; splitting the
ring would change its recovery claim. Keep private installations for unrelated
grants, quotas, snapshots and destructive recovery. The documentation experiment
measures 64.5 seconds after clearing generated state and 10.8 with it retained;
keep clean production checks because correct invalidation of references/search
and generated specifications has not been established for retained state.

Executed task time, excluding hosted setup/cache transfer, retains the slower
observations alongside the improvements:

| Scope, minutes | Comparison | Warm 1 | Warm 2 | Warm 3 |
| --- | ---: | ---: | ---: | ---: |
| First SDK lane | 72.8 | 69.7 | 77.2 | 49.0 |
| Second SDK lane | 51.3 | 59.9 | 64.0 | 62.0 |
| C/C++ aggregate | 26.8 | 30.5 | 33.2 | 31.7 |
| Interoperability ring | 20.4 | 18.4 | 19.7 | 12.9 |

C/C++ and its enclosing SDK lane are slower in all three warm observations
despite fewer peer compilations. The other SDK lane varies in both directions.
These runs do not establish a consistent whole-SDK execution speedup. In the
first warm sample, core is 58.9 versus 60.6 minutes, its core aggregate 23.3
versus 22.1, and package compilation 3.1 versus 5.6. Live schedules still dominate.
The comparison's first SDK lane takes 72.8 minutes and core 60.6, so splitting
C/C++ alone would not shorten that measured critical path. Preserve those
schedules and leave residual execution costs with their runtime/storage owners.

The Actions `Prepare development shell` step takes 18 seconds in each comparison
SDK job and 16–19 seconds across the six warm candidate SDK jobs. These SDK jobs
already have matching restored Nix archives in the comparison; its partial cache
classification comes from other lanes. Shell entry therefore shows no material
speedup in this matched-cache subset. In the final cold source, those two shell
steps take 493 and 524 seconds (8.2 and 8.7 minutes). Cache restoration,
hosted-tool reclamation,
locked package installation and checks are separate costs. The retained
[shell step observations](../../../tests/evidence/development-workflow-2026-10-27/sdk-shell-steps.json)
are explicit API-field extracts with their endpoints and original timestamps.

Splitting the former 39-task growth lane uses existing task boundaries. The
successful comparison spends 40.3 minutes in the first 20 tasks and 44.4 in the
remaining 19. The candidate has separate growth and interfaces lanes while
retaining the seven-job ceiling. The new job repeats preparation, so elapsed
time and aggregate cost must be assessed together. With roughly 400 runner
minutes and seven workers, unchanged work alone implies a lower bound near
57 minutes; a 20–30-minute full-suite target requires substantially less work.

The cache-capacity investigation finds a configured 10 GB repository limit.
One generation of core/bindings/experience/formal archives totals approximately
10.5 GiB before the Zig cache, while temporary branches duplicate archives.
Formal's Nix tools take about 31 seconds to obtain from upstream substitutes in
the observed run. Removing its 1.1 GiB archive and unrelated hosted-SDK cleanup
reduces pressure; independent manual dispatches can share one branch's caches.
No quota, runner class or dependency pin is changed. Old keys and unrelated
branches can still evict entries; a reuse request alone never establishes warmth.

### Selection, failures and scope limits

Only reviewed Authority/WAL/Console/Delivery inputs and the Go SDK dependency
graph select narrower ordinary coverage. Generated Go declarations also select
binding-generation drift checks. Shared contracts, fixtures, build/runner policy,
other SDKs and unknown paths remain full; both rename endpoints contribute.
Main, release, merge-group and manual qualification remain full. Foreign/missing
source identity, omitted/duplicated tasks and unsupported selection formats reject
before any child command starts.

The selected tasks are compared with successful full-run observations. Actual
local execution through the selection-aware runner at `27b8d5a97` passes four
formal tasks in 40.5 seconds and the installed Go task in 29.0 seconds. These
manually supplied representative inputs use warm workspace artifacts; they do
not measure a hosted focused PR.
Clean fast qualification at `49546a3f4` passes all 39 groups in
28.6 seconds of recorded check execution. Clean-clone/development-shell setup
is outside that sum; this is a local measurement, not hosted full feedback.

Earlier failed and cancelled runs retain their outcomes. The migration exposed
a missing maintained-query Python launch root, obsolete interactive-task arguments
and a CI selection variable leaking into strict application configuration. Each
has an owning regression control and real execution evidence. A stale connection
after deliberate authority replacement now retries only the identical expiry
read once; persistent transport failure and disclosed results still fail.

The terminal-diagnostic correction in `8333fdfcd` closes the mechanism described
by [#171](https://github.com/spoke-sh/transit/issues/171). Ordinary telemetry's
try-lock could discard the sole service failure while the writer popped its
queue. A separate bounded terminal slot preserves that event, and the writer
marks an in-flight write before releasing the queue lock so shutdown cannot
mistake it for a drained sink. Debug/ReleaseSafe controls exercise contention,
filtering and oversized records; the full logging schedule and blocked/closed
pipe tests pass. The correction retains the 200 ms flush attempt and does not
promise delivery through a blocked sink or abrupt termination. It is present in
both comparison and candidate, and is not an actor/data-plane optimization.

The relational browser assertion previously inspected the first HTTP attempt,
which may be a documented pre-dispatch 429 refusal. At `28ad2c80e` the browser
schedule injects one such refusal, requires byte-identical close requests within
the existing three-retry bound, then verifies the successful final response and
settled UI. The real disk-backed browser schedule passes (504 public requests),
as do Board contracts, strict frontend checks and 102 frontend tests, including
persistent-refusal exhaustion. Production code and deadlines are unchanged.
The warm timing samples retain their earlier source; this added transport
fault control is not relabelled as executed in those runs. The final cold source
includes the control.

The replacement cold attempt at `722ae22df`,
[40459344495](https://github.com/spoke-sh/transit/actions/runs/40459344495), fails
when Ursula exits with `Address already in use` during Rust's deliberate store
restart. All seven other lanes, including the corrected browser continuation,
pass; the enclosing run remains failed. The hosted log does not identify the socket owner.
The pinned provider binds admin first; the fixture selected a public port but left admin ephemeral,
allowing the admin listener to take that public port. `ab7150250` allocates two
distinct ports together and preserves the configuration across restart. Three
child-process controls reproduce the permitted collision, verify stable restart
identity and reject another owner's occupied endpoint without retries. This
removes a demonstrated self-collision mechanism; it does not retrospectively
prove which process held the hosted socket. Ports remain discovery results,
not reservations against other processes.
The complete installed Rust SDK task passes locally from clean committed
`ab7150250`: raw client, Station disk/host recovery, public queries, HTTP/gRPC
effects and the direct catalog schedule (80 public requests). All 39 fast groups
also pass through committed-source clean qualification.

The cost reporter at `722ae22df` distinguishes emitted cache-policy observations
from GitHub's echoed shell command. Actual hosted-log and negative controls verify
that missing or conflicting declarations cannot establish a warm-cache result.
At `a6828e255`, the reporter also compares requested and restored keys directly: the
pinned cache action uses the same restored-key message for exact and prefix hits.
Missing key declarations, mismatches and conflicting policies cannot qualify a
warm budget. These reporting corrections do not change the measured workload.

The successful full samples execute the preserved installed SDK, local/Ursula,
application runtime, catalog/query and interface schedules, including all seven
browser tasks. Their pass conclusions do not resolve the historical failures
above or the separate failed manual profiles below.

The external SDK and query profiles pass locally at `87ce7b164` and `c78be2f79`.
Hosted application, discovery and reactive profiles pass in runs
[40441787577](https://github.com/spoke-sh/transit/actions/runs/40441787577),
[40441786385](https://github.com/spoke-sh/transit/actions/runs/40441786385) and
[40445518654](https://github.com/spoke-sh/transit/actions/runs/40445518654).
These are separate profiles, not ordinary cost samples. Reference-provider
infrastructure remains unavailable and unqualified.

Actual migrated vector (`04d37829a`), typed-pipeline and frozen-file (`7af0cd9ba`)
workloads pass 80, 320 and 324 samples; all four page-layout variants and the
default console-latency and growing-load (`3acdc1b04`) drivers execute.
The mutation driver is corrected to inspect the
current completion envelope and, in a dirty working tree based on `cf71149c9`,
verifies 17 default samples before a write returns `SqlOutcomeUnknown`; a wide profile verifies five before the same class
of failure. The generic installed-server task also exposes bootstrap/confirmation
timeouts already observed during runtime qualification. Those complete schedules
remain failed, their private installations remain available, and no operation is
resubmitted to replace an uncertain original outcome. Similar symptoms do not
prove that the causes tracked in [#124](https://github.com/spoke-sh/transit/issues/124)
and [#173](https://github.com/spoke-sh/transit/issues/173) are identical. No data-path deadline or
actor/storage implementation is changed to turn these observations into passes.

The [selected automatic records](../../../tests/evidence/development-workflow-2026-10-27/README.md)
retain the cost samples, controlled package comparison, fast result, selected
SDK/task/resource observations and final affected scopes beyond ordinary artifact
retention. Their [checksums](../../../tests/evidence/development-workflow-2026-10-27/SHA256SUMS.txt)
verify retained bytes, not execution. Raw routine logs stay in CI and ignored
runner output. The [active budgets](../../../tests/runner/ci-budgets.json) cite
this calibration and preserve the older 33-task limits through their immutable
historical source; those old limits never qualify this expanded suite.

## Former verification guide narratives

The [former guide at its recorded source](https://github.com/spoke-sh/transit/blob/b4a3411e7246f1a10709c1089eaf06a0a0cad867/tests/verification/README.md)
preserves the earlier CI/clean-run cost discussion, SDK qualification stages,
model/guard observations, offered-load account and codec/tool limits. Those
statements describe their stated revisions and inventories; they do not qualify
the reorganized suite. Current execution, automatic result retention and scope
navigation are owned by the [runner](../../../tests/runner/README.md) and
[verification index](../../../tests/verification/README.md). Reusable deterministic
methods now live beside their [scenario owners](../../../tests/verification/simulation/README.md).

## Durable SQL write lifecycle models — 2026-10-28

At [`68fc4d6817f2`](https://github.com/spoke-sh/transit/commit/68fc4d6817f2),
`nix develop .#ci-formal --command just ci clean --lane formal` passed all eight
formal tasks from a clean clone. The new write-lifecycle task exhausted twenty
row-lifecycle safety profiles and five separate token profiles, detected fifteen
intended removed-guard counterexamples, and replayed ten lifecycle schedules
against the real Zig Table owner. A separate fair UPDATE profile checked
conditional settlement and terminal observation.

| Configuration family | Distinct states per configuration |
| --- | ---: |
| Separate acceptance, ordinary/no-op/empty | 3,373 |
| Separate acceptance, invalid INSERT/UPDATE | 3,105 |
| Candidate combined acceptance, ordinary/no-op/empty | 1,737 |
| Candidate combined acceptance, invalid INSERT/UPDATE | 1,509 |
| Token equality/conflict/different Table | 64 |
| Separate accounts or tokens | 92 |
| Fair UPDATE | 3,373 |

The locked TLA+ 1.7.4/TLC 2.19 runs used one worker, seed 1, fingerprint 0, a
512 MiB heap and a 60-second per-process bound, with no depth cutoff. The clean
runner retained source/configuration/binary identities, exact commands, logs,
counterexamples and independent replay projections under
`.cache/ci/clean/68fc4d6817f2-transit-ci-03hn1p6l/verification/write-lifecycle-model/`.
The clean completion record is the sibling `formal.json`; hosted CI retains the
same model artifacts through its configured artifact upload.

This final run includes the stronger atomic-visibility invariant: an independent
row inserted before freezing must participate in the statement; only a row
inserted after commit may remain outside its successor. The preceding rebased
clean run at `67c44d32a0b7` also passed and remains under
`.cache/ci/clean/67c44d32a0b7-transit-ci-_zv631p5/`. Both follow the rebase onto
merged transaction admission and private workspace support (`ee5c31c80`).
The earlier clean run at pre-rebase
`eaaf5ac72aceadc410f08f641d5fdd85ba217781` passed the same profiles/counts;
its separate artifacts remain under
`.cache/ci/clean/eaaf5ac72ace-transit-ci-5dvs0sa4/`. The disk-reopen command below
also passes after the rebase. These runs do not qualify the new transaction API.

At `2650bccce`, clean core passes its 41 fast checks, all 18 contract checks and
the completed independent wire fixtures. The broader native/storage stress
phase is deliberately interrupted to finish the focused console/session and
latency qualification; the core lane remains **incomplete**. Its clean checkout
and partial reports remain in `/var/tmp/transit-ci-pwc5pi7_`, with the invoking
log at `.cache/write-lifecycle/clean-core.log`. These selected results do not
establish full core or release qualification.

The separate storage-package command
`nix develop .#ci-formal --command zig build test -Dtest-filter='original DML retry'`
passed the new disk-reopen cases for INSERT, UPDATE and DELETE. Each loses its
completion reply, accepts a later INSERT, checkpoints, reopens, retries the
original intent and requests cancellation after the existing commit. Independent
row/count expectations and an older retained snapshot remain intact. This is
real disk reopen, not process-death injection or power loss.

The [model guide](../../../tests/verification/models/README.md#finite-sql-write-lifecycle-models)
defines the finite bounds and fairness assumptions. TRUNCATE and combined
Catalog/Table acceptance remain modeled proposals; token-model counterexamples
have no automatic Catalog replay. Selected Table replay uses memory providers
and explicit reconstruction after uncertain append. These checks establish no
universal refinement, arbitrary-size execution, quota consistency, installed
SQL performance or physical power-loss theorem. INSERT latency targets remain
open in [#211](https://github.com/spoke-sh/transit/issues/211).
