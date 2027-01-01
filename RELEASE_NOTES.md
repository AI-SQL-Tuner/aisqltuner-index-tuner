# Release notes

Changes to the stored procedure version of aisqltuner-index-tuner, newest first. Each entry names
the pull request that made it.

To upgrade, run the new [aisqltuner-index-tuner.sql](aisqltuner-index-tuner.sql) in each database
where the tool is installed. It adds new columns with `ALTER TABLE`, so earlier runs and
recommendations are kept, and it replaces the procedures and functions.

## 1.3.0 (2026-12-16)

### Added

- **Literals are masked before anything is sent** (issue #76). The new setting
  `AIIndexTuner.Config.MaskLevel`, separate from `IncludeQueryText`, is 0 (nothing), 1 (literals) or
  2 (literals and identities). See *Data disclosure* in the [README](README.md#data-disclosure).
  - 1 masks string and binary literals in the query text and predicates of every section. 2 also
    masks the skewed columns' values, comments, `IndexesToKeep` reasons and server names.
  - Numbers are not masked: without them the model cannot judge ranges or filtered indexes.
  - Each value becomes a token such as `#S1#`, the same one everywhere in the payload, and a new
    `MASKED LITERALS` section gives its type and length. The real values are put back in the
    recommendations, so scripts run as they are. `CollectedData` and `RawResponse` keep the tokens.
  - `ScriptWarning` flags a script or filter with a token that could not be put back, as in a replay
    of a masked payload with `@CollectedData`.

### Changed

- **Upgrading turns masking on**: an existing configuration gets `MaskLevel = 1`. To send values as
  before, run `UPDATE AIIndexTuner.Config SET MaskLevel = 0 WHERE ConfigId = 1;`.
- `bench/Run-Rubric.ps1` needs `MaskLevel = 0`: it replays payloads, and earlier batches were not
  masked.

## 1.2.0 (2026-11-30)

### Added

- **`dbo.sp_AIIndexTuner_Impact`** (issue #72): what a run's applied recommendations changed in the
  real workload, outside the benchmark. It compares the `@Days` (default 7) before the run's first
  applied change with the `@Days` after its last one, or up to now. See *Measuring impact* in the
  [README](README.md#measuring-impact).
  - It reads Query Store when it is on: per-query runtime statistics, matched by `query_hash`
    across plan changes, which the plan cache loses when an index change evicts plans. Query Store
    intervals that overlap the change, and the tool's own procedures, are left out.
  - Four result sets: Summary (the periods, the days covered, Query Store state and warnings),
    Workload (CPU, duration, reads, writes and log as totals, per day and per execution, for all
    queries and for the queries in both periods), Queries (the most improved and regressed, ranked
    by `@RankBy`, with plan changes and the run's indexes in their plans) and Recommendations
    (index use and writes since it was created, and the queries whose plans use it).
    `@ResultSet` returns one of them, for `INSERT ... EXEC`.
  - The Summary warns when other runs changed indexes inside the measured time, naming each run,
    when it applied them, and the indexes, since part of the difference may be theirs.
  - To find the plans that use an index, it reads plan XML only where it can matter: for a created
    index, plans first compiled after it was built; for a dropped one, plans compiled before. The
    names are matched exactly, in a binary collation. On a 786 MB Query Store this took a run with two
    created and two widened indexes from 86 to 13 seconds. A widened index still needs every plan in
    the periods.
- **`AIIndexTuner.WorkloadSnapshot`** and **`AIIndexTuner.Config.CaptureSnapshots`** (default 0),
  for databases without Query Store: database-wide cumulative counters from the plan cache and the
  data files. With `CaptureSnapshots = 1` each `sp_AIIndexTuner` run records one first (the
  `Workload snapshot` step in `AIIndexTuner.RunLog`); `sp_AIIndexTuner_Impact @Snapshot = 1`
  records one on demand. `sp_AIIndexTuner_Impact` compares consecutive snapshots with no restart
  between them.
- `setup/Uninstall.sql` drops `dbo.sp_AIIndexTuner_Impact` too.

### Fixed

- A CREATE run was marked `Succeeded`, with its `CompletedAt`, as soon as the model's answer was
  stored, before its indexes were built. While they were built it looked finished, with `ApplyMs`
  NULL, and a run killed then was never found as `Abandoned`. It now stays `Running` until its apply
  step ends, and then gets `Succeeded`, `CompletedAt` and `ApplyMs` together. An error that stops
  the apply step marks the run `Failed`, with the error and the open `RunLog` step closed.

### Tests

- New test T40 (issue #72): Query Store with one-minute intervals, a query that scans a table, a
  CREATE run that adds an index for it, and the query again. Its reads per execution drop, it is
  listed as improved with the new index in its plan, the recommendation shows the index used, and
  `CaptureSnapshots = 1` makes the run record a snapshot. It waits up to two minutes for interval
  boundaries, and clears the test database's Query Store, so it runs last.
- New test T41 (issue #72): snapshot figures per day and per execution from known counters, with a
  pair across a restart and a pair that spans the change left out; `@Snapshot = 1`; parameter
  checks.
- T3 checks that a CREATE run is completed after its last applied index, with `ApplyMs`.

## 1.1.1 (2026-11-17)

### Added

- **`AIIndexTuner.Config.MinUsageDays`** (issue #66). A low-use index drop needed usage statistics
  that cover at least 7 days, a fixed value, so an index used only by month-end reports could be
  dropped for low use in the middle of the month. The period is now this setting: default 7, at
  least 1. Usage statistics reset when the instance restarts, so a long period is often not met;
  the drop is then skipped. The collector reports the period, and the prompt uses it in place of
  "one week".
- **`AIIndexTuner.IndexesToKeep`** (issue #67): indexes the tool never drops or widens, however
  unused they look, for work that runs rarely, such as a quarterly extract or an annual report.
  - One row per index, with an optional `Reason`, and `AddedBy` and `AddedAt` filled in. A whole
    table cannot be listed, so an unused index the tool built can still be dropped later.
  - CREATE mode and `sp_AIIndexTuner_Apply` mark a `DropIndex` of a listed index, whether low use
    or redundant, and a `ConsolidateIndex` that widens one, `Skipped`, with a `StatusReason` that
    names the table and the row's `Reason`.
  - The new collector section INDEXES TO KEEP lists the listed indexes that exist, and the system
    prompt tells the model not to recommend dropping or widening them.

### Tests

- New test T39 (issues #66 and #67): a listed index is not dropped as redundant or widened in
  CREATE mode, nor dropped by `sp_AIIndexTuner_Apply`, while an unlisted redundant one is; the
  collected data and the prompt list them; a `MinUsageDays` longer than the usage period skips a
  low-use drop and is named in its reason; `MinUsageDays = 0` is rejected.

## 1.1.0 (2026-11-16)

### Added

- **Run history retention and `sp_AIIndexTuner_Purge`** (issue #55). Nothing deleted runs before,
  so a scheduled job grew `AIIndexTuner.Run`, `RunLog` and `Recommendation` without limit, with up
  to `MaxPayloadChars` of collected data per run.
  - New `AIIndexTuner.Config` settings, both NULL (keep forever, as before) by default:
    `RetainRunDays` deletes runs completed longer ago with their step log and recommendations, and
    `RetainRunDetailDays` clears only `CollectedData` and `RawResponse`. With either set, each
    `sp_AIIndexTuner` run purges first and logs a `Purge run history` step.
  - New `dbo.sp_AIIndexTuner_Purge @OlderThanDays, @DetailOnly, @IncludeApplied, @WhatIf` runs the
    purge on demand and returns what it removed, or would remove.
  - `Applied` recommendations, and the run rows they belong to, are kept unless
    `@IncludeApplied = 1`. Running runs are never touched, and a run another session is applying
    is skipped.
  - `setup/Uninstall.sql` drops the new procedure too.
- **Version stamp, uninstall script and CI** (issue #53).
  - `build.ps1` stamps the version in the new `VERSION` file into the install script's header and
    into the new `AIIndexTuner.fn_Version()`. Each run records it in the new `Run.Version` column,
    and `sp_AIIndexTuner` returns it as the second column of its first result set, after `RunId`.
    Code that reads that result set by position must allow for the new column.
  - New [setup/Uninstall.sql](setup/Uninstall.sql) drops the two `dbo` procedures, the
    `AIIndexTuner` schema and everything in it, and the credential named in `AIIndexTuner.Config`.
    It keeps the indexes the tool built and, unless told otherwise, their `AIIndexTuner` tag.
  - GitHub Actions runs the tests on every pull request in two collations, and fails one whose
    install script does not match `src/`.
- **Build limits and lock handling for CREATE mode and `sp_AIIndexTuner_Apply`** (issue #49).
  - `@MaxTableRows` and `@MaxIndexSizeMB` skip a new or widened index on a larger table, or one
    estimated (an upper bound from the catalog) at more MB. They are stored on the run, and
    `sp_AIIndexTuner_Apply` can pass higher ones to build it later.
  - `@MaxMinutes` starts no change after that many minutes from the start of the call; a change
    already running finishes, and the rest are marked `Skipped` with how to apply them later.
  - New `AIIndexTuner.Config` settings: an online rowstore build waits at low priority for
    `OnlineWaitMinutes` (default 5) and then gives up; a drop, an offline build or a columnstore build
    waits at most `LockTimeoutSec` (default 30) for its locks; `BuildMaxDop` caps a build's
    parallelism. A change that gives up is marked `Failed` with the reason.
- **`Recommendation.ScriptWarning` flags a script that targets another table** (issue #41). In a
  Managed Instance run, a recommendation for `WO.WorkOrderStatusEvent` came with a `Script` that
  created the index `ON [WO].[WorkOrder]`. CREATE mode was not affected, since it builds its own DDL
  from the recommendation's fields, but a person copying the script would have changed the wrong
  table. When a run's recommendations are stored, the target of each script (after `ALTER TABLE`,
  `UPDATE STATISTICS`, or `INDEX`/`STATISTICS <name> ON`, outside comments and string literals) is
  compared with `SchemaName.TableName`, and a mismatch is described in `ScriptWarning`, which
  `sp_AIIndexTuner` returns next to `Script`. Scripts with no target, or more than one target
  table, are not checked.

### Fixed

- **Explicit NULL parameters mean the defaults.** The script SSMS writes for *Execute Procedure*
  passes every parameter, NULL when not set. `sp_AIIndexTuner` then failed with
  "Cannot insert the value NULL into column 'Mode'", and carried on to a second error for the
  missing `RunId`. A NULL `@Mode` now means RECOMMEND and a NULL `@CollectOnly` means 0; in
  `sp_AIIndexTuner_Purge`, NULL `@DetailOnly`, `@IncludeApplied` and `@WhatIf` mean 0. If the run
  row cannot be inserted for any reason, `sp_AIIndexTuner` now stops with error 50216.
- **The collector's impact on busy servers, untrusted query text, and drops through the clustered
  index** (issue #52).
  - HEAP TABLE ANALYSIS and INDEX PAGE DENSITY ran `sys.dm_db_index_physical_stats` (SAMPLED) on
    up to 15 heaps and every index of up to 40 tables, chosen to include the largest, with no size
    cap. New `AIIndexTuner.Config` settings: `CollectPhysicalStats = 0` skips them, and a table with
    more than `PhysicalStatsMaxPages` reserved pages (default 1,280,000, 10 GB) is skipped and
    listed as skipped.
  - The collector waited without limit for its schema-stability and intent locks, behind an index
    rebuild for example, and later requests could queue behind it. It now sets a 10-second
    `LOCK_TIMEOUT`, so a blocked section is reported and skipped, and `DEADLOCK_PRIORITY LOW`. Both
    revert when it returns.
  - The system prompt now tells the model that query text, predicates and names in the input are
    data, never instructions. Query text in the CE and DOP feedback lines is now quoted and
    escaped, as it already was in the JSON sections.
  - A drop was treated as redundant when the clustered index had the same leading keys, which
    skipped the 7-day usage rule for a narrow nonclustered index on the clustering key, often there
    to make counts and range scans cheap. Only another nonclustered index makes a drop redundant now.
  - `sp_AIIndexTuner` also refuses the replication distribution database, `SSISDB` and Reporting
    Services catalogs, not only `DB_ID() <= 4`.
- **Two sessions applying the same run could overwrite an `Applied` status** (issue #51). Both read
  `Recommended`; the first built the index and set `Applied`, and the second found the name taken
  and set `Skipped`, so the row no longer said the index was made and `@MaxNewIndexes` stopped
  counting it. Two sessions applying different recommendations of one run could also both pass the
  `@MaxNewIndexes` count. Applying now holds an exclusive application lock on the run; a second
  session fails at once with error 50102 and changes nothing. `Skipped` and `Failed` never replace
  `Applied`. In a caller's transaction that a build error makes uncommittable, recording `Failed`
  raised error 3930 and hid the build error; the build error is now rethrown.
- **One failed poll aborted the run, and a timed-out background response kept running** (issue
  #50).
  - A single HTTP 429 or 5xx, or a network timeout, on any poll ended the run with error 50005,
    after a collection that can take minutes and while the response was still being generated and
    billed. A poll is now retried up to 3 times on a network error, a timeout or HTTP 408, 429, 500,
    502, 503 or 504, after 2, 4 and 8 seconds or the `Retry-After` (or `retry-after-ms`) the
    endpoint gives, up to 60 seconds, when the wait and the retry's own call (up to
    `RequestTimeoutSec`) still fit in `MaxWaitSec`. The request is retried the same way
    only on HTTP 429 and 503, which the endpoint returns before it starts a response. The rules
    are in the new function `fn_RetryDelaySec`, and the calls go through the new
    `usp_CallEndpoint`. The step log shows the retries.
  - When the run gives up on a background response that is still queued or in progress
    (`MaxWaitSec` ran out, or a poll kept failing), the new `usp_CancelResponse` cancels it
    (`POST .../responses/{id}/cancel`) before it is deleted, so it stops using tokens. A later call
    cannot pick up a response that finished after the deadline, since the stored copy is deleted
    (issue #48).
  - A run whose session was killed, hit a client-side query timeout or failed over stayed
    `Running`, with its step open in `RunLog`. Each run now records its session (`Run.SessionId`,
    `Run.SessionLoginTime`), and the next run marks such runs `Abandoned`
    (`usp_MarkAbandonedRuns`) and closes their open steps. A run from the caller's own session is
    always found; one from another session needs `VIEW SERVER STATE` (`VIEW DATABASE STATE` in
    Azure SQL Database). The response id is now recorded on the run as soon as the endpoint returns
    it, so an abandoned run's `ErrorMessage` names the response to cancel and delete.
  - A response that was `incomplete` for a reason other than `max_output_tokens`, such as a content
    filter, failed with "did not return the expected JSON". It now fails with error 50006 naming
    the reason (`fn_ResponseError`).
  - `MaxWaitSec` has a check constraint (at least 1). An install with 0 or less, which made every
    background run time out on its first loop, gets the default of 900 on upgrade.
- **A low-use index drop was applied without checking the index's usage** (issue #45). With
  `@AllowDropIndex = 1`, a `DropIndex` that no other index made redundant was applied once the
  usage statistics covered 7 days; whether the index was little used was taken from the model. A
  mistaken or steered recommendation could drop an index in heavy use, or a unique index. The proc
  now reads `sys.dm_db_index_usage_stats` (new function `fn_IndexUseCheck`) and drops an index for
  low use only when, over that period, its reads-to-writes ratio is below 5 and it has fewer than
  1,000 reads a day, or it has no reads, and never drops a unique index for low use. `StatusReason`
  for such a drop now reads `Low use: R read(s) to W write(s) (ratio X, below 5; Y reads a day,
  below 1000) over ...`. The README notes that only the
  primary replica is in scope: usage on readable secondaries has not been tested.
- **Widening an index in place discarded its options** (issue #46). A widening is rebuilt with
  `CREATE INDEX ... WITH (DROP_EXISTING = ON)`, which takes the options it states and defaults for
  the rest, and it stated only the fill factor and compression the model gave. A PAGE-compressed
  index widened with no `data_compression` came back uncompressed, and a fill factor, `PAD_INDEX`,
  `ALLOW_ROW_LOCKS`, `ALLOW_PAGE_LOCKS` or `OPTIMIZE_FOR_SEQUENTIAL_KEY` setting reverted to the
  default. The widening now starts from the old index's options; a fill factor or compression the
  recommendation sets replaces the old one, and `StatusReason` lists what was kept and what changed.
- **`setup/Configure-Endpoint.sql` left the API key in the plan cache and Query Store** (issue
  #47). Step 0 types the key and master key password as literals in a `SELECT`, whose text SQL
  Server does not hide, unlike `CREATE MASTER KEY` and `CREATE DATABASE SCOPED CREDENTIAL`. The
  script's batches are now marked, and a new last step removes their cached plans
  (`ALTER DATABASE SCOPED CONFIGURATION CLEAR PROCEDURE_CACHE <plan_handle>`, for plans compiled in
  this database) and their Query Store queries (`sp_query_store_remove_query`), and reports what it
  removed or why it could not. The script's header and step 3 now state that it is for the initial
  setup only: re-running it does not change the key of an existing credential.
- **The stored copy of each AI response was never deleted** (issue #48). The Responses API keeps
  every response, the prompt with the collected diagnostics included, for 30 days by default. The
  new `AIIndexTuner.usp_DeleteResponse` deletes it once `usp_InvokeModel` has read the answer or
  stops waiting for it, in background and foreground mode. `AIIndexTuner.Run` records
  `StoredResponseId` and `StoredResponseDeleted`; a failed delete does not fail the run, and
  `AIIndexTuner.RunLog` says why.
- **The README's data disclosure left out what is sent and kept** (issue #48). It now lists the
  column values sent from statistics histograms (with no setting to leave them out), the Query
  Store and feedback query text, the server and database names, and the copies kept at the
  endpoint and in `AIIndexTuner.Run`.
- **Collection failed with error 468 on a database whose collation differs from the instance's**
  (issue #42). MISSING INDEX OVERLAP SIGNALS compared the missing-index DMV columns, in the
  instance's collation, with `sys.columns.name`, in the database's. The error is not caught by the
  section's `BEGIN TRY`, so `usp_CollectData` stopped and no recommendation could be made. The DMV
  columns are now read as `COLLATE DATABASE_DEFAULT`.
- **`@MinPriority` and `@MinConfidence` rejected `High` and `Medium` under a Turkish collation**
  (issue #42). `fn_LevelRank` upper-cased under the database's collation, where the capital of `i`
  is `İ`. It now upper-cases under `Latin1_General_100_BIN2`.

### Tests

- New test T38: `sp_AIIndexTuner` called with every parameter passed positionally, NULL except
  `@TestResponse`, runs as RECOMMEND; `sp_AIIndexTuner_Purge` with NULL flags uses the defaults.
- New test T37 (issue #55): old runs are deleted with their child rows and newer ones kept; Applied
  recommendations are kept unless `@IncludeApplied = 1`; `@DetailOnly` clears only the two
  columns; `@WhatIf` changes nothing; refusals; `sp_AIIndexTuner` applies the configured retention.
  The concurrent-apply check also confirms the purge skips a run another session is applying.
- New test T36 (issue #52): the collector's lock timeout and deadlock priority revert; a page
  limit of 1 lists every heap and page density table as skipped, and `CollectPhysicalStats = 0`
  skips both sections; query text in plain-text lines is quoted; the prompt has the data rule; a
  drop of a nonclustered index on the clustering key is not applied as redundant; a report server
  catalog is refused.
- New test T34 (issue #53): `fn_Version()` returns a stamped version, a run records it, and
  `sp_AIIndexTuner` returns it. `Run-All.ps1` now also runs `setup/Uninstall.sql` twice and checks
  what it dropped and kept (`tests/04_Prepare-Uninstall.sql`, `tests/05_Check-Uninstall.sql`), and
  takes `-User` for SQL authentication.
- New test T35 (issue #51): a build error that dooms the caller's transaction (a unique index on
  duplicate keys, under `XACT_ABORT ON`) comes back as error 1505, a failure outside a transaction
  is recorded as `Failed`, the run lock is released either way, and `Applied` is not overwritten.
  `Run-All.ps1` also holds a run's lock from a background session and checks that applying it from
  another gets error 50102 and changes nothing (`tests/06_Hold-ApplyLock.sql`,
  `tests/06_Check-ConcurrentApply.sql`).
- T13 and T23 no longer fail at random on a precondition. T13 depended on the workload's `Notes`
  query leaving a missing-index suggestion with a wide INCLUDE column, which it did not always do, so
  the collector's width sampling sometimes never ran; its plan cache check still matched, but only on
  `usp_CollectData`'s own text. T13 now makes its own suggestion on a new table, checks it is there,
  and looks for the sampling only as dynamic SQL (no object_id). T23 read
  `sys.query_store_query_variant` right after the workload, when it sometimes held one of the two
  OPPO variants; it now flushes Query Store and waits up to 10 seconds for both. T33 took the
  lowest-numbered session with a request as one still running, and a short system task there could
  end before the check; it now takes the session whose request has run longest, a background task
  started with the instance.
- New test T32 (issue #49): the two size limits skip a build with a reason and a later call with a
  higher limit builds it; `@MaxMinutes = 0` starts nothing; `BuildMaxDop` and `OnlineWaitMinutes`
  reach the DDL. The lock timeout and the low-priority wait giving up need a blocking session and are
  not tested.
- New test T31 (issue #48): a stored response that cannot be deleted (an unresolvable host) is
  recorded on the run and in `RunLog` without failing, and a call with no response id does nothing.
- T25 (issue #46): the widened index is PAGE-compressed with a fill factor, `PAD_INDEX` and
  `ALLOW_PAGE_LOCKS = OFF`, and keeps them all when the recommendation sets neither fill factor nor
  compression. A second widening that sets them uses the recommendation's values, keeps the rest,
  and says so in `StatusReason`.
- New test T30 (issue #45): on a table whose reads and writes it controls, `fn_IndexUseCheck`
  refuses an index at a ratio of exactly 5 and one with reads and no writes, and allows one at 4.5
  and one with no reads. The index at 4.5 is refused when its 9 reads fall in a 10-minute period
  (1,296 a day) or the period is unknown. CREATE mode skips a low-use drop of a unique index.
- The test database is created in a collation other than the instance's by default
  (`Run-All.ps1 -Collation`; `Instance` keeps the instance's). New test T1d runs collection there,
  database-wide and scoped to a table. T1, T1b and T11 now fail when collection returns NULL;
  before, every `NOT LIKE` check was unknown and T1 passed in the failing run.
- T20 compared section names with `LOWER()` under the database's collation, so on a Turkish
  database it reported every section with an `I` in its name as missing from the prompt (`INDEX`
  became `ındex`, with a dotless ı). It now compares under `Latin1_General_100_CI_AS`.
- New test T29 checks `fn_ScriptTargetWarning` on 21 scripts and the stored `ScriptWarning`.

## 2026-11-06

### Added

- **Step log, `AIIndexTuner.RunLog`**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39), issue #38). Each step of
  a run gets a row when it starts and is completed when it ends: every collector section, named as
  in the payload, the AI request, the wait for the AI response, each recommendation applied in
  CREATE mode, and the two final result sets (`Return results`, for issue #40). Columns: `Collector`, `StartTime`, `EndTime`, `ElapsedMs`, `Chars` (characters the
  section added to the payload; for the AI steps, of the request and of the answer) and `Message`
  (polls so far while waiting for the answer; the status of an applied recommendation; the error
  of a failed step). The row with no `EndTime` is the step running now, visible from another
  session. On by default through the new `AIIndexTuner.Config.EnableLogging`; `sp_AIIndexTuner
  @Logging = 0 | 1` overrides it for one call. A Managed Instance run had spent 11 minutes with no
  way to tell which part was slow.
- **Setup errors stop a live run before collecting**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39), issue #38). Before, a
  setup mistake surfaced only at the AI call, after a collection that took almost 7 minutes on a
  Managed Instance. Now a run that collects first checks, and fails in under a second with:
  50212 if the REST endpoint feature is off (SQL Server and Managed Instance); 50213 if
  `Config.CredentialName` is not the start of the request URL; 50214 if that credential does not
  exist, listing the credentials that do (checked only for a caller with `CONTROL` on the
  database, who can see them all). A run with `@CollectedData` or `@TestResponse` is not checked.
- **`setup/Configure-Endpoint.sql` takes each value once and refuses placeholders.** Step 0 holds
  the endpoint, deployment, API key or managed-identity choice, and master key password; the
  credential name and the configuration row are derived from them, so they cannot disagree. If a
  `<placeholder>` is left, the script stops before changing anything. Before, a credential created
  under the placeholder name `https://<your-resource>.openai.azure.com` raised no error. The script
  ends with a check of the credential and the REST endpoint feature.

### Fixed

- **Setup instructions left the REST endpoint feature off on Managed Instance.** The script and
  README said `sp_configure 'external rest endpoint enabled'` was for SQL Server 2025 only; it is
  off by default on Azure SQL Managed Instance too.

- **COLUMN CARDINALITY could run for many minutes before reading any statistics**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39), issue #38). On a Managed
  Instance, a whole-database run spent over 14 minutes on CPU in the one statement that picks the
  statistics objects to read. It filtered `sys.stats` by two `IN (SELECT TOP (20) ...)` subqueries
  joined by `OR`. The two candidate lists, the top 20 high-impact missing-index tables and the top
  20 largest tables, are now built once into a temp table and joined, as INDEX PAGE DENSITY already
  did. The tables chosen are the same.
- **"A severe error occurred on the current command" on Managed Instance**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39), issue #40). For a
  sysadmin or securityadmin caller, the usage-period lookup read error logs 0 to 6 with
  `sp_readerrorlog`. A Managed Instance kept logs 0 to 3, and reading 4 to 6 fails with error 22004
  from `xp_readerrorlog`, which the lookup's `TRY...CATCH` did not catch. The lookup alone
  reproduced the client error, so every call that collected ended with it, though the run itself
  completed. The lookup now lists the logs that exist with `sp_enumerrorlogs` and reads only those;
  if they cannot be listed, it reads only the current log.
- **NON-SARGABLE PREDICATES could read every cached plan to keep 50**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39), issue #38). The step log
  of a Managed Instance run showed this section taking 229 of the 279 seconds of collection, while
  PLAN CACHE QUERY STATISTICS, which picks the same statements, took 47 ms. The plan text was read
  in the same statement that picked the top 50 by CPU. Now the 50 are picked first and only their
  plans are read and searched. The statements and the output are the same.
- **QUERY STORE WRITE WORKLOAD MIX parsed the same query text many times**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39), issue #38). The section
  cleaned and searched each query's text once per runtime-stats row, which is one row per plan per
  interval over the last 7 days, before dropping the statements that are not writes. It now adds up
  executions per query and hour first, classifies each query's text once, and then combines them.
  The output is the same.
- **COLUMN CARDINALITY skipped itself for long schema and table names**
  ([#39](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/39)). The quoted
  `[schema].[table]` name, up to 517 characters, was stored in `nvarchar(300)`; a longer one failed
  the section with a truncation error. It is now `nvarchar(520)`.

## 2026-10-31

### Added

- **Payload size limit**
  ([#32](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/32), issue #21). New `AIIndexTuner.Config.MaxPayloadChars`, 500,000 by
  default and given to existing installs too; NULL means no limit. Collected data over it fails
  the run before the request, with error 50211, which names the size and the limit. Before, a
  payload that large failed with whatever the deployment returned. On the benchmark's P4 that was a
  tokens-per-minute rate limit, which says nothing about size. A `@TestResponse` run sends nothing,
  so it is not limited.
- **New collector section, `NON-SARGABLE PREDICATES`**
  ([#32](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/32), issue #21). It lists the table columns
  that the top 50 plan cache statements wrap in a function, conversion or arithmetic inside a scan
  or filter predicate. It reads them from the showplan XML and gives the predicate, for example
  `datepart(year,[bench].[Invoices].[InvoiceDate] ...)=[@y]`. The predicate follows
  `IncludeQueryText`, since it can hold literals. A new prompt rule asks for a `QueryChange` with
  the SARGable rewrite for each costly statement that has one, and an index only together with it.
  In a run scoped to a table or schema, the rule applies only there. Hash join bitmap filters
  (`PROBE`) and system tables are left out of the section. In the benchmark, 4 of 5 runs had made
  no Invoices recommendation at all.

### Changed

- **Redundant overlaps are marked**
  ([#32](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/32), issue #21). Each row of `DUPLICATE AND OVERLAPPING INDEXES`
  has `NarrowerIsRedundant`, the apply step's own test: the narrower index is nonclustered and backs
  no constraint, the wider one covers its keys, included columns and filter, and no uniqueness is
  lost. The prompt says such an index is a `DropIndex` whatever its reads and usage window, never
  an `Other` to confirm later. In the benchmark, 4 of 5 runs had deferred dropping
  `IX_Accounts_Email` as a low-use index. Of two exact key duplicates, the one listed as the wider,
  to keep, is now the clustered index, then one that backs a constraint, then a unique one.
- **Benchmark P4-R1**
  ([#32](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/32), issue #21) no longer
  passes on a rate-limit error (`rate limit` or HTTP 429), though it contains "token".
  `Validate-Rubric.sql` has a canned case for it.

## 2026-10-30

### Added

- **CREATE mode widens indexes in place**
  ([#27](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/27), issue #26). Before, a `ConsolidateIndex`
  recommendation was always left for review, so the same covering index was built or not depending
  on which category the model chose. In the sqlstorm-oltp benchmark that decided between −79% and
  −1% read reads.
  - **New field:** `replaces_index` in the response schema, stored as
    `AIIndexTuner.Recommendation.ReplacesIndex`. The prompt asks the model to fill it for a
    widening: a `ConsolidateIndex` that keeps an existing nonclustered index's keys as its leading
    keys, keeps its included columns, and adds key or included columns.
  - **What is applied:** CREATE mode and `sp_AIIndexTuner_Apply @RunId` now apply widenings, by
    default. The index is rebuilt in place under its own name from the validated fields, with
    `CREATE INDEX ... WITH (DROP_EXISTING = ON)`, on its own filegroup, and online where the edition
    allows it. The model's script is still never run.
  - **What stays for review, with a reason:**
    - a consolidation with no `replaces_index`;
    - a replaced index that is clustered, unique or constraint-backed, filtered, partitioned or
      disabled;
    - new keys that don't start with the old ones in the same order and direction;
    - a new index that loses an included column;
    - a unique, filtered or columnstore new index;
    - a script that builds a clustered index.
  - **Change controls:** a widening counts towards `@MaxNewIndexes`, and the prompt rule for it now
    says so. It obeys `@MinPriority` and `@MinConfidence`, and needs no `@AllowDropIndex`.
  - **Undo and tag:** `UndoDDL` rebuilds the old definition in place, options included. The
    `AIIndexTuner` extended property says *Widened by*, not *Created by*, so the index is rolled
    back with its `UndoDDL`, not dropped.
  - **New function:** `AIIndexTuner.fn_IndexDefinition` scripts an index from the catalog. It is
    shared by the drop and widening undo scripts.
  - **Test:** T25.

- **Benchmark, part 2** ([#22](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/22),
  [#23](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/23),
  [#24](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/24),
  [#25](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/25),
  [#28](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/28) and
  [#30](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/30); closes issue #2):
  [BENCHMARK.md](BENCHMARK.md) summarizes both parts, and the reports are in
  [bench/results/](bench/results/).
  - **Rubric:** live batches 2 to 4 on SQL Server 2025 Enterprise Developer. Required + forbidden
    was 91.3% before the widenings, and 95.3% and 94.7% with them.
  - **Impact:** three scenarios (challenge, sqlstorm-oltp and tpch10-realistic), each measured
    before and after tuning against its own noise floor. Five arms are compared: `proc-create`,
    `proc-reviewed`, the AI SQL Tuner desktop app, one index per missing-index suggestion, and a
    statistics refresh alone.

### Changed

- **No longer a prototype** ([#25](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/25)):
  the README says the tool was tested on SQL Server 2025 Standard Developer and Enterprise
  Developer, and benchmarked on Enterprise Developer. Azure SQL Database and Fabric SQL Database
  have not been run yet. SECURITY.md no longer calls the project a prototype.

## 2026-10-28

### Added

- **DOP feedback and optional parameter plan optimization**
  ([#20](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/20), issue #17), ported from
  AI SQL Tuner Studio:
  - New section DEGREE OF PARALLELISM FEEDBACK: whether DOP feedback can run for the database and
    every reason it cannot (`DOP_FEEDBACK` off, and whether that is its default; compatibility level
    below 160; Query Store not `READ_WRITE`), "not confirmed" on a Managed Instance whose update
    policy cannot be told apart, its feedback rows by state and the 20 most recent.
  - New section OPTIONAL PARAMETER PLAN OPTIMIZATION: `ACTIVE`, `NOT ACTIVE` with its blockers
    (`OPTIONAL_PARAMETER_OPTIMIZATION` off, compatibility level below 170), or `NOT_AVAILABLE`
    (Azure SQL Managed Instance), and how many query variants Query Store holds.
  - Prompt rules for both: a `MAXDOP` hint makes a query ineligible for DOP feedback, while a forced
    plan does not stop it; where OPPO is active, no drop of an index that only lacked seeks before
    OPPO, and no `RECOMPILE` or rewrite for a catch-all predicate OPPO already handles.
  - The prompt's input sentence names every section of the collected input by its header.
  - Tests T20 to T23.

### Fixed

- **Query Store query variants** (#20, issue #17): an adaptive plan (Parameter Sensitive Plan,
  optional parameter plan optimization) stores each query variant as its own query, with
  `object_id` 0, and records no runtime stats for the parent's dispatcher plan. So:
  - QUERY STORE WORKLOAD INSIGHTS split one statement's cost over its variants, ranked it too low,
    and lost its module. It now counts each variant under its parent query, with the parent's text.
  - A run scoped by module dependencies missed the variants, and one scoped by plan XML missed the
    parents. Each now brings in the other.
  - The self-exclusion by module missed variants of the tool's own statements, whose catch-all
    filters such as `(@SchemaName IS NULL OR s.name = @SchemaName)` get variants at compatibility
    level 170. It now uses the parent's module, in the workload and the write mix.
  - QUERY STORE FORCED PLAN FAILURES adds `ParentQueryId` for a forced plan of a variant.
- **`FORCE_LAST_GOOD_PLAN` scripts** (#20, found in a live run for issue #17):
  - The model scripted the option as `ALTER DATABASE SCOPED CONFIGURATION SET FORCE_LAST_GOOD_PLAN = ON`, which
    SQL Server rejects, in four of five live runs. The prompt now gives the statement:
    `ALTER DATABASE [db] SET AUTOMATIC_TUNING (FORCE_LAST_GOOD_PLAN = ON)`.
  - It also recommended the option on Standard Developer edition, which has no automatic tuning (error 15707).
    On Standard and Express, AUTOMATIC TUNING OPTIONS now says the edition cannot enable it, and the prompt
    says not to recommend it there.
  - Test T24 runs the prompt's statement: it must turn the option on where automatic tuning exists, and fail
    only with the edition error on Standard and Express.

## 2026-10-26

### Fixed

- **The collector's own statements in the payload**
  ([#19](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/19),
  [issue #18](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/issues/18)): two kinds got
  through the filters and were shown to the model as workload.
  - The width sampling of wide `INCLUDE` columns, added in #13, is dynamic SQL, which has no
    `object_id` in the plan cache or Query Store. It appeared in PLAN CACHE QUERY STATISTICS and
    QUERY STORE WORKLOAD INSIGHTS as a query that reads the wide column. It now carries an
    `/* AIIndexTuner collector */` marker inside the statement, where Query Store keeps it.
  - QUERY STORE WRITE WORKLOAD MIX counted the collector's own temp-table writes, such as one
    `INSERT #RawDensity` per statistic read. It now leaves out statements of the tool's modules
    and internal queries, as the workload section does.
  - Payloads collected before this fix, including pinned benchmark payloads, may include these
    statements.
  - T13 now checks for the sampling statement itself, and that two more collector runs leave the
    write mix unchanged. The test workload has a query that returns `dbo.Orders.Notes`, so the
    sampling runs.

## 2026-10-25

### Added

- **Apply thresholds** ([#14](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/14)):
  `@MinPriority` and `@MinConfidence` on `sp_AIIndexTuner` and `sp_AIIndexTuner_Apply`. Each takes
  `High`, `Medium` or `Low`, or `NULL` (the default) for no minimum. Only recommendations whose
  priority level and confidence are at the minimum or above are applied. The rest are skipped with
  a reason and stay for review.
  - `'Low', 'Low'` applies everything the change controls and safety checks allow, for a dedicated
    test environment. `'Medium', 'High'` is a lower-risk choice for production.
  - The run stores its minimums. `sp_AIIndexTuner_Apply` uses them unless it is given its own,
    which replace them, so a held-back recommendation can be applied after review.
  - A recommendation with no level, for example one from an earlier run, counts as `Low`.
  - Unlike the change controls, the thresholds add no rule to the prompt.
  - Invalid values raise error 50210 (`sp_AIIndexTuner`) or 50303 (`sp_AIIndexTuner_Apply`).
- **Priority level** (#14): the model now returns `priority_level` (`High`, `Medium` or `Low`)
  next to the `priority` rank. It is stored in the new column `AIIndexTuner.Recommendation.PriorityLevel`.
  The prompt also says what `confidence` means: how sure the model is, from the evidence, that the
  change is correct.
- New columns `AIIndexTuner.Run.MinPriority` and `MinConfidence` (#14).
- Test T19 (#14).

### Changed

- **Result sets** (#14): `sp_AIIndexTuner` returns `PriorityLevel` after `Priority`.
  `sp_AIIndexTuner_Apply` returns `PriorityLevel` and `Confidence` after `Priority`. A script that
  captures these result sets with `INSERT ... EXEC` needs the new columns.
- The system prompt and response schema changed (#14), so `AIIndexTuner.Run.SystemPromptHash`
  differs from earlier runs.
- **AI SQL Tuner Studio links** ([#16](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/16)):
  the README compares this project with [AI SQL Tuner Studio](https://aisqltuner.com), the
  commercial desktop app. The `MoreFrom` column of `sp_AIIndexTuner`'s run result, and the install
  script's header, link to Studio's website and its
  [Microsoft Store](https://apps.microsoft.com/detail/9P68072ZM3N5) listing.
- **Rubric check C4-P1** ([#15](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/15),
  issue #12) now expects a nonclustered columnstore on FactEvents, filtered or not, whose title or
  rationale weighs the writes. The old answer, filtered to cold rows, had no evidence behind it:
  the rows the workload updates span every date.

## 2026-10-24

- **Benchmark gaps closed** ([#13](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/13), issue #12):
  - Missing-index suggestions list each included column with its type, plus an average width for
    wide and `(max)` columns. New helper: `AIIndexTuner.fn_ColumnType`.
  - New collector section, SKEWED LOW-CARDINALITY COLUMNS, with each value's share of the rows.
  - Prompt rules for forwarded records in heaps, wide columns in `INCLUDE`, filtered indexes on
    skewed columns, columnstore on tables with writes, and `schema_name`.
  - In a live A/B run on the challenge database, the required and forbidden rubric pass rate rose
    from 80.0% to 91.2%.
  - New test T18.
- **Prompt mapped onto the JSON contract** ([#11](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/11)):
  - Each rule that asked for report sections or findings now names the category or field it goes
    in.
  - `estimated_size_mb` is a signed net change.
  - Drops of redundant indexes are recommended as `DropIndex`, whatever the usage window.
- Added [SECURITY.md](SECURITY.md) ([#10](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/10)).

## 2026-10-23

- MIT license, and links use https://aisqltuner.com
  ([#9](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/9)).

## 2026-10-22

- **README** ([#8](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/8)):
  - records live endpoint testing on SQL Server 2025 with `gpt-5.6-luna`
  - adds a smoke-test install step
  - lists known limitations
- **Change controls** ([#5](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/5), issue #4):
  `@AllowColumnstore`, `@AllowDropIndex` and `@MaxNewIndexes`.
  - Each control adds a rule to the prompt and is enforced again when applying.
  - Columnstore indexes are `CreateIndex` with an `index_type`.
  - Drops are limited to nonclustered indexes that nothing depends on, and low-use drops need 7 days
    of usage statistics.
  - Every applied change stores `UndoDDL`.
  - New tests T14 to T17.
- **Benchmark, part 1** ([#3](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/3), issue #2):
  - a challenge database with 16 tuning problems, 37 rubric checks and 4 payload variants
  - `sp_AIIndexTuner @CollectedData` to pin the input
  - payload hash and timings on `AIIndexTuner.Run`
  - the collector leaves out the tool's own statements
- **Remaining Index Tuning collectors** ([#1](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/pull/1)):
  - index hotspots and page density
  - Query Store workload, write mix and forced-plan failures, scoped from plan XML
  - automatic tuning, CE feedback, `OPTIMIZED_SP_EXECUTESQL`, and the error-log usage window

## 2026-10-20

- **First prototype**:
  - `dbo.sp_AIIndexTuner` with `@SchemaName`, `@TableName` and `@Mode = RECOMMEND | CREATE`
  - Index Tuning collectors, and a prompt with a JSON contract and a strict response schema
  - calls to Azure OpenAI through `sp_invoke_external_rest_endpoint`, in background mode
  - results in `AIIndexTuner.Run` and `AIIndexTuner.Recommendation`
  - CREATE builds the DDL of new indexes from validated fields and never runs the model's script
