# aisqltuner-index-tuner

AI-assisted index tuning that runs entirely inside SQL Server. One stored procedure collects the
index diagnostics for a database, sends them to **your own Azure OpenAI deployment**, stores the
recommendations in a table, and can create the new indexes it is able to verify.

## Quick start

You need SQL Server 2025 (or a [supported Azure or Fabric database](#requirements)) and an Azure
OpenAI deployment. Try it on a test database first.

1. Download [aisqltuner-index-tuner.sql](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/releases/latest/download/aisqltuner-index-tuner.sql)
   from the [latest release](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/releases/latest)
   and run it in the database you want to tune.
2. Optional: see exactly what would be sent to the model. This makes no AI call and needs no endpoint:

   ```sql
   EXEC dbo.sp_AIIndexTuner @CollectOnly = 1;
   ```

3. Download [Configure-Endpoint.sql](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/releases/latest/download/Configure-Endpoint.sql),
   fill in step 0 (endpoint, deployment and key) and run it in the same database. On SQL Server 2025
   and Azure SQL Managed Instance, also run its step 1.
4. Get recommendations. This creates and drops no indexes:

   ```sql
   EXEC dbo.sp_AIIndexTuner;
   ```

The payload includes query text and some column values. String and binary literals in the query text
are masked by default. Numbers are not, and nor are column values that do not also appear as one of
those literals: see [Data disclosure](#data-disclosure).
[Install](#install) has the details, and how to uninstall.

### What you get

One row per recommendation, most important first, with its priority, confidence, rationale, a script
to review and a size estimate. These titles are from [benchmark](BENCHMARK.md) runs with `gpt-6.2-sol`:

- *Use one surname-first index for the three CustomerContacts searches*
- *Drop IX_Accounts_AccountNumber and keep the unique constraint*

Applying all of its advice cut the data read by queries by 79–93% across the three benchmark
workloads, with `gpt-5.6-luna`. Your results will depend on your workload.

## Usage

```sql
EXEC dbo.sp_AIIndexTuner;                                        -- recommend only (the default)
EXEC dbo.sp_AIIndexTuner @SchemaName = N'Sales', @TableName = N'Orders';
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE';                       -- also create verified new indexes
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @AllowColumnstore = 0, @AllowDropIndex = 1, @MaxNewIndexes = 3;
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @MinPriority = 'Medium', @MinConfidence = 'High';   -- apply only the surest
```

Free and open source from [AI SQL Tuner](https://aisqltuner.com). The idea comes from Brent
Ozar's post [I'm Probably Not Supposed to Show You Microsoft's Auto-Indexing Tool](https://www.brentozar.com/archive/2026/10/im-probably-not-supposed-to-show-you-microsofts-auto-indexing-tool),
about Microsoft's 2006 `AutoIndex.sql` prototype: a modern version, with AI doing the analysis.

> **aisqltuner-index-tuner is the open-source index tuning engine.** Looking for query tuning,
> deadlock analysis, server health checks, code review, a GUI with HTML reports, or support for
> SQL Server 2022 or earlier? See [AI SQL Tuner Studio](https://aisqltuner.com), also available
> from the [Microsoft Store](https://apps.microsoft.com/detail/9P68072ZM3N5).
> [How they compare](#compared-with-ai-sql-tuner-studio).

> **Status.** The collectors, prompt, storage and apply logic are tested against SQL Server 2025
> with canned model answers. The live path has been run end to end against Azure OpenAI
> `gpt-5.6-luna` on SQL Server 2025 Standard Developer and Enterprise Developer editions:
> collection, the background-mode call, storage, the change controls and CREATE mode, including
> `ONLINE = ON` index builds on Enterprise. On Enterprise it has also been benchmarked for whether
> its recommendations are right and what applying them gains. See [Testing](#testing) and
> [Benchmark](#benchmark). Not yet run: Azure SQL Database and Fabric SQL Database.

## Requirements

- SQL Server 2025, Azure SQL Database, Azure SQL Managed Instance with the SQL Server 2025 or
  Always-up-to-date update policy, or Fabric SQL Database. These are the platforms with
  `sp_invoke_external_rest_endpoint`.
- An Azure OpenAI (or Microsoft Foundry) resource with a deployed OpenAI model, and its API key or
  a managed identity with the *Cognitive Services OpenAI User* role. Only OpenAI models are
  supported for now.
- To collect: `VIEW SERVER STATE` (or `VIEW SERVER PERFORMANCE STATE`), `VIEW DATABASE STATE` and
  `VIEW DEFINITION`. To call the model: `EXECUTE ANY EXTERNAL ENDPOINT`. To create indexes:
  `ALTER` on the tables.
- A user database. `sp_AIIndexTuner` refuses the system databases and databases that a SQL Server
  feature owns: the replication distribution database, `SSISDB` and Reporting Services catalogs.

## Compared with AI SQL Tuner Studio

[AI SQL Tuner Studio](https://aisqltuner.com) is AI SQL Tuner's commercial Windows desktop app,
available from the [Microsoft Store](https://apps.microsoft.com/detail/9P68072ZM3N5) or as a direct
download. This project ports Studio's Index Tuning goal to T-SQL, so it runs inside SQL Server and
can apply what it finds.

| | aisqltuner-index-tuner (open source) | AI SQL Tuner Studio |
|---|---|---|
| Index tuning | Yes | Yes |
| Query tuning, deadlock analysis, blocking and locking, server health, code review | No | Yes |
| Interface | T-SQL stored procedures; results in tables | Windows desktop app with HTML reports |
| AI assistants (MCP) | No | Yes: an [MCP server](https://aisqltuner.com/sql-server-mcp-server/) in every edition, for Copilot in SSMS 22, Visual Studio and VS Code, Claude Desktop and Claude Code |
| Runs on | The database server, as stored procedures | Windows 10 or 11 (Microsoft Store or direct download), Windows Server (direct download) |
| SQL Server | SQL Server 2025 only | SQL Server, including 2022 and earlier |
| Azure and Fabric | Azure SQL Database; Azure SQL Managed Instance with the SQL Server 2025 or Always-up-to-date update policy; Fabric SQL Database | Azure SQL Database; Azure SQL Managed Instance with any update policy; Fabric SQL Database |
| AI endpoint | Required: your own Azure OpenAI or Microsoft Foundry deployment | Optional: hosted models are included, and paid editions can bring their own Azure OpenAI endpoint |
| Applies recommendations | Yes: creates verified new indexes and, when allowed, drops indexes, within the [change controls](#change-controls) and [apply thresholds](#apply-thresholds) | No: the report gives ready-to-run scripts for you to review and run |
| Can run on a schedule | Yes: from a SQL Server Agent job or any other scheduler | No |
| Price | Free, [MIT license](LICENSE) | Free Edition and paid editions; see [aisqltuner.com](https://aisqltuner.com) |

## Install

1. Run `aisqltuner-index-tuner.sql` from the [latest release](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/releases/latest)
   in the user database you want to tune. (The [copy on `main`](aisqltuner-index-tuner.sql) is the
   next version, in development.) It creates the `AIIndexTuner` schema with its tables and procedures, plus
   `dbo.sp_AIIndexTuner`, `dbo.sp_AIIndexTuner_Apply`, `dbo.sp_AIIndexTuner_Purge` and `dbo.sp_AIIndexTuner_Impact`. Install it in each database you tune,
   because the endpoint credential is a database scoped credential.
2. Fill in step 0 of [setup/Configure-Endpoint.sql](setup/Configure-Endpoint.sql) and run the
   whole script. It creates the database master key and the credential, named from the endpoint
   you entered, and writes the configuration row; it stops before changing anything if a
   `<placeholder>` is left. On SQL Server 2025 and Azure SQL Managed Instance, also run its step 1,
   which enables the REST endpoint feature and needs `ALTER SETTINGS`. To keep a filled-in copy with your key, save it as
   `setup/Configure-Endpoint-DEV.sql`, which `.gitignore` excludes.
   - The script is for the initial setup only. An existing credential with the endpoint's name is
     kept as it is, so re-running the script with a new key does not change the key; use
     `ALTER DATABASE SCOPED CREDENTIAL` for that (step 3 shows how).
   - Step 0 holds the API key and master key password as literals, which the plan cache and Query
     Store could keep. Its last step removes those copies and returns what it removed
     (`SetupTextPlanCache`, `SetupTextQueryStore`). It needs `VIEW SERVER STATE`,
     `ALTER ANY DATABASE SCOPED CONFIGURATION` and `ALTER` on the database; a part it cannot do
     reads `NOT DONE` with the reason. It cannot reach a copy captured by an Extended Events
     session, a trace or an audit, so run it where nothing is capturing statement text.
3. Smoke test: `EXEC dbo.sp_AIIndexTuner;`, then check that the latest `AIIndexTuner.Run` row has
   `Status = 'Succeeded'`. If it failed, `ErrorMessage` names the part to look at: the HTTP status,
   the credential, or polling. A run whose session was killed, hit a client-side query timeout or
   failed over cannot mark itself `Failed`; the next run marks it `Abandoned` and closes its open
   step in `AIIndexTuner.RunLog`. It finds those runs from the session id and login time recorded
   on each run (`SessionId`, `SessionLoginTime`). A run from your own session is always found;
   finding one from another session needs `VIEW SERVER STATE` (`VIEW DATABASE STATE` in Azure
   SQL Database).

To see which build a database has, run `SELECT AIIndexTuner.fn_Version();`. The version is also
in the header of [aisqltuner-index-tuner.sql](aisqltuner-index-tuner.sql), on each
`AIIndexTuner.Run` row (`Version`), and in the first result set of `sp_AIIndexTuner`. Include it
when you report a problem.

### Uninstall

Run [setup/Uninstall.sql](setup/Uninstall.sql) in the database. It drops `dbo.sp_AIIndexTuner`,
`dbo.sp_AIIndexTuner_Apply`, `dbo.sp_AIIndexTuner_Purge`, `dbo.sp_AIIndexTuner_Impact`, the `AIIndexTuner` schema with everything in it (including all runs
and recommendations) and the database scoped credential named in `AIIndexTuner.Config`. Indexes the
tool created or widened are kept; set `RemoveIndexTags = 1` in its step 0 to also remove their
`AIIndexTuner` extended property, or `DropCredential = 0` to keep the credential. It leaves the
database master key and the server settings from `Configure-Endpoint.sql` step 1 alone. To remove
an index the tool created, run its `UndoDDL` from `AIIndexTuner.Recommendation` first.

## What it does

1. **Collects** the Index Tuning diagnostics, ported from AI SQL Tuner's IndexTuning goal:
   - server and edition info, and the period the usage statistics cover (server start, create
     date, restore history and the error log's "Starting up database" message)
   - missing indexes, plus their overlap with existing indexes. Each suggestion's included columns
     are listed with their types, and wide or `(max)` columns with an average width sampled from up
     to 1,000 rows, so a suggestion that would copy a large column into an index can be spotted
   - index usage, duplicate and left-prefix overlapping indexes, operational hotspots and page
     density. Each overlap says whether the narrower index is redundant: the wider index covers
     its keys, included columns and filter, and no uniqueness is lost, so it can be dropped
     whatever the usage window
   - the indexes listed in `AIIndexTuner.IndexesToKeep`, which the model is told never to drop or
     widen, and the minimum usage period for a low-use drop (`MinUsageDays`)
   - the top 25 plan cache statements by CPU for this database
   - non-SARGable predicates: table columns that the plans of the top 50 plan cache statements
     wrap in a function, conversion or arithmetic, such as `YEAR(InvoiceDate)` or
     `CONVERT_IMPLICIT`, read from the showplan XML, so the model can recommend the rewrite
   - Query Store: the top 50 queries by total duration over 7 days (with parameter sensitivity),
     the write workload mix, and forced plan failures. Each query variant of an adaptive plan
     (Parameter Sensitive Plan or optional parameter plan optimization) is counted under its parent
     query, with the parent's text
   - automatic tuning (`FORCE_LAST_GOOD_PLAN`), cardinality estimation feedback, degree of
     parallelism (DOP) feedback, and whether optional parameter plan optimization (OPPO) is active
   - heaps, constraints, untrusted constraints, column cardinality, large tables, statistics
     settings and `OPTIMIZED_SP_EXECUTESQL`
   - skewed low-cardinality columns, with each value's share of the rows from the statistics
     histogram (for example `Closed: 99.50%, Open: 0.50%`), so the model can suggest a filtered
     index even when SQL Server suggests none

   The `@SchemaName` and `@TableName` filters apply to every object-level section. For the Query
   Store sections they are resolved once into the set of queries whose plans reference the object,
   confirmed from the plan XML. If that fails, they fall back to a plan-text match, then to module
   dependencies. The section says which one it used.
2. **Asks the model** with AI SQL Tuner's Index Tuning prompt. The prompt asks for a JSON object
   instead of an HTML report, and the response schema enforces that shape. A poll of a background
   response that fails with a network error, a timeout or HTTP 408, 429, 500, 502, 503 or 504 is
   retried up to 3 times (after 2, 4 and 8 seconds, or the `Retry-After` the endpoint gives, up to
   60), when the wait and the retry's own call (up to `RequestTimeoutSec`) fit in `MaxWaitSec`; the request itself is retried the same way, but only on HTTP 429 and
   503, so a retry never starts a second, billed response. When the run gives up on a response
   that is still running (`MaxWaitSec` ran out, or a poll kept failing), it cancels the response
   before deleting it, so it stops using tokens. An incomplete response names its reason, such as
   `content_filter`.
3. **Stores** a row in `AIIndexTuner.Run` and one row per recommendation in
   `AIIndexTuner.Recommendation`:
   - category (`CreateIndex`, `DropIndex`, `ConsolidateIndex`, `RebuildIndex`, `Constraint`,
     `Statistics`, `Setting`, `QueryChange` or `Other`)
   - for a new index, its type (`NONCLUSTERED`, `NONCLUSTERED COLUMNSTORE` or
     `CLUSTERED COLUMNSTORE`)
   - for a consolidation that widens an existing index, the index it replaces (`ReplacesIndex`)
   - table, keys, includes, compression and fill factor
   - priority: `Priority` ranks the recommendations (1 is the most important), and
     `PriorityLevel` is `High`, `Medium` or `Low`
   - estimated storage change in MB (negative for storage a drop reclaims), confidence (`High`,
     `Medium` or `Low`) and rationale
   - the model's script
4. **Applies** (with `@Mode = 'CREATE'`, or later with `sp_AIIndexTuner_Apply`):
   - new nonclustered rowstore indexes
   - widenings: a `ConsolidateIndex` that keeps an existing nonclustered index's keys as its leading
     keys and its included columns, and adds columns. It is rebuilt in place under its own name with
     `DROP_EXISTING = ON` (see [Apply-mode safety](#apply-mode-safety))
   - new columnstore indexes, when `@AllowColumnstore = 1`
   - index drops, when `@AllowDropIndex = 1`

   Everything else stays for you to review. The [apply thresholds](#apply-thresholds) can hold back
   recommendations with a low priority level or confidence too.

### Change controls

These parameters limit what the model may recommend and what the proc may change. Each one adds a
rule to the prompt **and** is enforced again when applying, so a model that ignores the rule still
cannot make the change.

| Parameter | `NULL` (default) | `1` | `0` |
|---|---|---|---|
| `@AllowColumnstore` | Columnstore indexes may be recommended, but are not created | Also created | Not recommended or created |
| `@AllowDropIndex` | Index drops may be recommended, but are not run | Also run | Not recommended or run |

`@MaxNewIndexes` (default `NULL`, no limit) asks for at most that many new or widened indexes, and
creates or widens at most that many, in priority order. `0` asks for none.

A run's settings are stored in `AIIndexTuner.Run`. A recommend-only (`NULL`) change can be applied
after review by passing the setting to `sp_AIIndexTuner_Apply`. A `0` cannot be overridden later:

```sql
EXEC dbo.sp_AIIndexTuner_Apply @RecommendationId = 43, @AllowDropIndex = 1;
EXEC dbo.sp_AIIndexTuner_Apply @RunId = 7, @AllowColumnstore = 1, @AllowDropIndex = 1, @MaxNewIndexes = 2;
```

### Build limits

These parameters, on `sp_AIIndexTuner` and `sp_AIIndexTuner_Apply`, limit when and how large a
change CREATE mode and `sp_AIIndexTuner_Apply` make. `NULL` (the default) is no limit. The prompt
is unchanged.

| Parameter | Effect |
|---|---|
| `@MaxTableRows` | Skips a new or widened index on a table with more rows than this |
| `@MaxIndexSizeMB` | Skips a new or widened index estimated at more MB than this. The estimate is an upper bound from the catalog: the table's rows times the declared width of the index's columns (key, included, and the clustered key or RID), with a variable-length column at its declared maximum and a `(max)` column at 8,000 bytes. A real index is usually smaller |
| `@MaxMinutes` | Starts no change after this many minutes from the start of the call; a change already running finishes. The ones not started are marked `Skipped` with how to apply them later. `0` starts none. Collection and the AI call are not limited by it |

The size limits are stored on the run, and a value passed to `sp_AIIndexTuner_Apply` replaces the
run's, so an index held back can be built later, in a maintenance window:

```sql
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @MaxIndexSizeMB = 1024, @MaxMinutes = 60;
EXEC dbo.sp_AIIndexTuner_Apply @RecommendationId = 42, @MaxIndexSizeMB = 20480;   -- later, in the window
```

How builds and drops wait for locks, and how many CPUs a build uses, are set in
`AIIndexTuner.Config` (see [Configuration](#configuration)): `LockTimeoutSec`, `OnlineWaitMinutes`
and `BuildMaxDop`. Whether a build can run online depends on the edition (see *What it adds* under
[Apply-mode safety](#apply-mode-safety)); an offline build blocks writes to the table while it runs.

### Apply thresholds

`@MinPriority` and `@MinConfidence` set the lowest priority level and confidence a recommendation
can have and still be applied. Each takes `High`, `Medium` or `Low`; `NULL` (the default) means no
minimum. A recommendation is applied only if both its levels are at the minimum or above, and it
must also pass the change controls and safety checks. The rest are skipped with a reason and
stay for you to review. A recommendation the model gave no level counts as `Low`. Both levels
are the model's own estimates, so a threshold lowers the risk but does not replace review.

The levels vary between runs, as the answers do (see [Known limitations](#known-limitations)),
so two CREATE runs on the same database can apply different sets. In five live runs of
`gpt-5.6-luna` on the benchmark database, with the same input:
- the model never gave `Low` confidence, so `@MinConfidence = 'Medium'` held nothing back and only
  `'High'` did
- with `Medium` / `High`, new indexes on some tables were applied in every run, others in none, and
  a few in some runs but not others

| Environment | `@MinPriority` | `@MinConfidence` | Applied |
|---|---|---|---|
| Dedicated test environment | `Low` | `Low` | Everything the change controls and safety checks allow |
| Production | `Medium` | `High` | High- and medium-priority changes the model is highly confident in. Review the rest by hand |

```sql
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @MinPriority = 'Low', @MinConfidence = 'Low';      -- test environment
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @MinPriority = 'Medium', @MinConfidence = 'High';  -- production
```

They differ from the change controls in two ways:

- **The prompt does not change.** The model still makes every recommendation, and the thresholds
  only decide which of them are applied.
- **A threshold can be lowered after review.** The run stores its minimums (`MinPriority` and
  `MinConfidence` in `AIIndexTuner.Run`), and `sp_AIIndexTuner_Apply` uses them unless you pass
  your own, which replace them:

```sql
EXEC dbo.sp_AIIndexTuner_Apply @RunId = 7;                                        -- the run's minimums
EXEC dbo.sp_AIIndexTuner_Apply @RecommendationId = 44, @MinConfidence = 'Low';    -- one you reviewed
EXEC dbo.sp_AIIndexTuner_Apply @RunId = 7, @MinPriority = 'Low', @MinConfidence = 'Low';
```

### Apply-mode safety

- **The model's script is never executed.** Plan cache text goes into the prompt, so a crafted
  query could try to steer what the model writes. The system prompt tells the model to treat
  query text, predicates and names in the input as data, never as instructions, and query text
  reaches it only as quoted strings; but that only makes steering harder, so the proc builds the
  `CREATE INDEX`,
  `CREATE INDEX ... WITH (DROP_EXISTING = ON)` or `DROP INDEX` itself:
  - It uses only the structured fields.
  - It checks every table and column against the catalog.
  - It quotes every name with `QUOTENAME`.
  - It allows only known option values.
- **One session at a time applies a run's recommendations.** CREATE mode and
  `sp_AIIndexTuner_Apply` take an exclusive application lock on the run. A second session that
  tries to apply the same run (a manual apply while an Agent job is still building, say) fails at
  once with error 50102 and changes nothing; apply again when the first is done. A recommendation
  already `Applied` is never marked `Skipped` or `Failed` afterwards. Inside your own transaction,
  a build error that makes the transaction uncommittable comes back to you as itself, and the
  recommendation is left as it was.
- **Recommendations it skips, each with a reason:**
  - an existing index already has the same leading keys and covers the includes, which also makes
    reruns safe
  - an unknown table or column
  - an index name that is already in use
  - a filtered index (the predicate is free text)
  - a change the run's change controls do not allow, or a new index past `@MaxNewIndexes`
  - a priority level or confidence below `@MinPriority` or `@MinConfidence`
  - a second columnstore index on a table, or a clustered columnstore index on a table that has a
    clustered rowstore index (converting it would replace that index and any primary key on it)
- **Drops it refuses, each with a reason:**
  - clustered indexes, and indexes that enforce a primary key or unique constraint
  - indexes a foreign key references
  - indexes named by an index hint in a module, a plan guide or a Query Store hint
  - indexes a forced Query Store plan uses, since the plan would fail with `NO_INDEX`
  - indexes listed in `AIIndexTuner.IndexesToKeep` (see [Indexes to keep](#indexes-to-keep)),
    whether the drop is for low use or because another index covers them
  - low-use drops before the usage statistics cover `MinUsageDays` days (7 by default; see
    [Configuration](#configuration)). An index that another index makes
    redundant can be dropped at any time. Redundant here means another nonclustered index has the
    same leading keys, covers its includes and filter, and keeps any uniqueness. The clustered index
    does not count: a narrow nonclustered index on the clustering key makes counts and range scans
    cheaper, so dropping one is a low-use decision. On SQL Server, a low-use drop
    also needs the error log to confirm the period, which takes securityadmin or sysadmin and doesn't
    work inside `INSERT ... EXEC`. On Azure SQL Database a failover can reset the statistics without
    a trace, so the period is counted from the times it can see. The statistics reset when the
    instance restarts, so a long `MinUsageDays`, such as 35 to cover a monthly cycle, is often not
    met on a server restarted for patching: the drop is then skipped, which is the safe outcome.
  - low-use drops of an index whose reads-to-writes ratio in that period is 5 or more, or that
    has 1,000 or more reads a day, from `sys.dm_db_index_usage_stats` (reads are user seeks, scans
    and lookups; writes are user updates, counted per statement). The reads-a-day rule keeps a
    heavily read index on a write-heavy table from going on its ratio alone. An index with no reads
    is low use; one with reads and no writes is not. The model's word that an index is little used
    is not enough, and `StatusReason` gives the reads, the writes, the ratio, the reads a day and
    the period for a drop it makes. Only the primary replica is in scope: usage on
    readable secondaries is not counted there and has not been tested, so check it yourself before
    allowing drops on an availability group with readable secondaries.
  - low-use drops of a unique index, since it decides which rows the table accepts. A unique index
    is dropped only when another unique index with the same keys makes it redundant.
- **Widenings it refuses, each with a reason:**
  - a replaced index listed in `AIIndexTuner.IndexesToKeep`
  - a consolidation that doesn't name the index it replaces (`replaces_index`), such as a merge of
    two indexes or a new clustered index
  - a replaced index that is clustered, unique or backs a constraint, filtered, partitioned or
    disabled
  - new keys that don't start with the replaced index's keys, in the same order and direction
  - a new index that leaves out a column the replaced index includes
  - a unique, filtered or columnstore new index, or a script that builds a clustered index
- **How it widens:** in place, under the replaced index's name, with `DROP_EXISTING = ON` on the
  same filegroup. The old index keeps serving queries until the new one is built, and hints and plan
  guides that name it keep working. A widening counts towards `@MaxNewIndexes` but needs no
  `@AllowDropIndex`, because the old index's keys and columns all survive. It also keeps the old
  index's options: fill factor, data compression, `PAD_INDEX`, `ALLOW_ROW_LOCKS`,
  `ALLOW_PAGE_LOCKS` and `OPTIMIZE_FOR_SEQUENTIAL_KEY`. A fill factor or compression the
  recommendation sets replaces the old one, and `StatusReason` lists what was kept and what changed.
- **What it adds:** `ONLINE = ON` where the edition supports it (Enterprise, Azure SQL Database,
  Managed Instance). An online rowstore build waits at low priority for its locks for
  `OnlineWaitMinutes` (default 5), then gives up rather than block the workload
  (`WAIT_AT_LOW_PRIORITY ... ABORT_AFTER_WAIT = SELF`). A drop, an offline build and a columnstore
  build wait at most `LockTimeoutSec` (default 30) for their locks. `MAXDOP = BuildMaxDop` when set.
  A change that gives up is marked `Failed` with the reason and can be applied again.
- **Tagging:** each index it creates gets the extended property `AIIndexTuner`, naming the run and
  the recommendation. A widened index existed before, so its tag says *Widened by*: roll it back with
  its `UndoDDL`, not by dropping it.
- **Undo:** each applied recommendation stores `UndoDDL`:
  - for a created index, the `DROP INDEX`
  - for a dropped index, the `CREATE INDEX` that restores it from the catalog: keys, includes,
    filter, options, compression and filegroup or partition scheme
  - for a widened index, the same definition with `DROP_EXISTING = ON`, which rebuilds the old
    index in place

```sql
-- Review, then apply one recommendation or a whole run
SELECT * FROM AIIndexTuner.Recommendation WHERE RunId = 7 ORDER BY Priority;
SELECT * FROM AIIndexTuner.Recommendation WHERE RunId = 7 AND StatusReason LIKE N'%below the minimum%';   -- held back by a threshold
EXEC dbo.sp_AIIndexTuner_Apply @RecommendationId = 42;
EXEC dbo.sp_AIIndexTuner_Apply @RunId = 7;

-- Indexes this tool created
SELECT OBJECT_SCHEMA_NAME(i.object_id) AS SchemaName, OBJECT_NAME(i.object_id) AS TableName, i.name, ep.value
FROM sys.indexes AS i
JOIN sys.extended_properties AS ep ON ep.class = 7 AND ep.major_id = i.object_id AND ep.minor_id = i.index_id
WHERE ep.name = N'AIIndexTuner';
```

## Configuration

`AIIndexTuner.Config` (one row):

| Column | Default | Meaning |
|---|---|---|
| `Endpoint` | | Root endpoint, e.g. `https://my-resource.openai.azure.com/` |
| `Deployment` | | Azure OpenAI deployment name |
| `CredentialName` | | Database scoped credential; its name must be a prefix of `<endpoint>/openai/v1/responses` |
| `ReasoningEffort` | `medium` | `low`, `medium` or `high` (not sent to GPT-4 / GPT-3.5 deployments) |
| `MaxOutputTokens` | 32000 | |
| `RequestTimeoutSec` | 230 | Per HTTP call; 230 is the `sp_invoke_external_rest_endpoint` maximum |
| `UseBackgroundMode` | 1 | Send the request with `"background": true` and poll it, so a long reasoning run is not cut off at 230 seconds |
| `MaxWaitSec` / `PollIntervalSec` | 900 / 5 | Polling limits in background mode; `MaxWaitSec` must be at least 1 |
| `UseStructuredOutput` | 1 | Schema-constrained JSON; set 0 for a model that rejects it |
| `IncludeQueryText` | 1 | 0 leaves query text and predicates out of the prompt |
| `MaskLevel` | 1 | What is masked before anything is sent: 0 nothing, 1 literals, 2 literals and identities. See [Data disclosure](#data-disclosure) |
| `KeepRunDetail` | 1 | Keep the collected data and raw response on each run |
| `MaxPayloadChars` | 500000 | The largest collected payload sent to the model, in characters (NULL = no limit). A larger one fails before the request with an error that names its size; narrow the scope or raise the limit |
| `EnableLogging` | 1 | Log each step of a run to `AIIndexTuner.RunLog`; `sp_AIIndexTuner @Logging` overrides it for one call |
| `LockTimeoutSec` | 30 | The longest a drop, an offline build or a columnstore build waits for its locks before it fails (NULL = no limit) |
| `OnlineWaitMinutes` | 5 | How long an online rowstore build waits at low priority for its locks before it gives up (NULL = wait at normal priority, without limit) |
| `BuildMaxDop` | NULL | `MAXDOP` for every index build (NULL = the server's setting) |
| `CollectPhysicalStats` | 1 | 0 skips `sys.dm_db_index_physical_stats` in HEAP TABLE ANALYSIS and INDEX PAGE DENSITY, which read pages of each table |
| `PhysicalStatsMaxPages` | 1280000 | Those two sections skip a table with more reserved pages (10 GB by default) and list it as skipped (NULL = no limit) |
| `RetainRunDays` | NULL | Delete runs completed more than this many days ago, with their step log and recommendations, except Applied recommendations (NULL = keep forever). See [Run history retention](#run-history-retention) |
| `RetainRunDetailDays` | NULL | Clear `CollectedData` and `RawResponse` of runs completed more than this many days ago, keeping the rest of the run (NULL = keep them forever) |
| `MinUsageDays` | 7 | A low-use index drop needs usage statistics that cover at least this many days (at least 1). Set it past the longest cycle an index serves, such as 35 for month-end reports; the statistics reset when the instance restarts, so a long period is often not met and the drop is skipped. For quarterly or annual work, list the index in [Indexes to keep](#indexes-to-keep) |
| `CaptureSnapshots` | 0 | 1 = each `sp_AIIndexTuner` run first records the database's cumulative workload counters in `AIIndexTuner.WorkloadSnapshot`, for [measuring impact](#measuring-impact) without Query Store |

### Choosing a model and effort

- **Default: `gpt-5.6-luna` at `medium`.** It passed 99.3% of the benchmark's required and forbidden
  checks and 88.6% of the preferred ones, for about $0.02 per whole-database run of the benchmark database.
- **Premium: `gpt-6.2-sol` at `low`.** It passed every required and forbidden check in every run, at
  about the same time and output tokens as `gpt-5.6-luna` at `medium`, but at about 9 times the cost
  (about $0.14 per run at Global Standard list prices).
  It scored a little lower on preferred checks (85.7%). `medium` and `high` scored exactly the same
  as `low` and only took longer, so `low` is enough. `gpt-6.2-sol` is not offered in every region
  (it was not deployable in East US 2 when tested; East US and South Central US work).

See [Benchmark](BENCHMARK.md#part-1-is-the-advice-right) for the runs.

### Indexes to keep

Some indexes are needed only by work that runs rarely, such as a quarterly extract or an annual
report, and look unused the rest of the time. List them in `AIIndexTuner.IndexesToKeep`, and the
tool never drops or widens them, however unused they look, in CREATE mode or with
`sp_AIIndexTuner_Apply`. Such a recommendation is marked `Skipped`, with a `StatusReason` that names
the table and the row's `Reason`. The collector also lists them for the model, which is told not to
recommend dropping or widening them.

```sql
INSERT AIIndexTuner.IndexesToKeep (SchemaName, TableName, IndexName, Reason)
VALUES (N'Sales', N'Invoice', N'IX_Invoice_FiscalQuarter', N'Quarterly finance extract');

SELECT * FROM AIIndexTuner.IndexesToKeep;                     -- AddedBy and AddedAt are filled in
DELETE AIIndexTuner.IndexesToKeep WHERE IndexName = N'IX_Invoice_FiscalQuarter';   -- allow it again
```

Each row names one index; a whole table cannot be listed, so an index the tool built that nothing
uses can still be dropped later. A row naming an index that does not exist is ignored. A kept index
can still be the one that makes another index redundant.

### Step log

With logging on, each step of a run is written to `AIIndexTuner.RunLog` when it starts and again
when it ends: every collector section (named as in the payload), the AI request, the wait for the
AI response, each recommendation applied in CREATE mode, and the return of the two result sets
(`Return results`). `Chars` is the number of characters
a section added to the payload; for the AI steps, the length of the request and of the answer.
Each write commits on its own, so from another session you can see where a running call is: the
row with no `EndTime` is the step running now, and the AI response row's `Message` shows the polls
so far. A caller that wraps the call in its own transaction hides the rows until it commits.

```sql
SELECT l.Collector, l.StartTime, l.EndTime,
       ISNULL(l.ElapsedMs, DATEDIFF(MILLISECOND, l.StartTime, SYSDATETIME())) AS ElapsedMs,
       l.Chars, l.Message
FROM AIIndexTuner.RunLog AS l
WHERE l.RunId = (SELECT MAX(RunId) FROM AIIndexTuner.Run)
ORDER BY l.RunLogId;
```

`@CollectOnly = 1` creates no run, so its rows have a NULL `RunId`.

### Run history retention

Runs, their step log and their recommendations are kept until something deletes them. Set a
retention in `AIIndexTuner.Config`, and each `sp_AIIndexTuner` run purges older history before it
starts, so a scheduled CREATE-mode job stays bounded without a second job step. The purge is the
`Purge run history` step in `AIIndexTuner.RunLog`, whose `Message` gives the counts. It never fails
the run, and it is not run when `sp_AIIndexTuner` is called inside a transaction.

```sql
UPDATE AIIndexTuner.Config SET RetainRunDays = 90, RetainRunDetailDays = 14 WHERE ConfigId = 1;
```

- `RetainRunDays`: a run completed more than that many days ago is deleted, with its
  `AIIndexTuner.RunLog` rows and its recommendations. A run with `Applied` recommendations keeps its
  row and those recommendations, with their `AppliedDDL` and `UndoDDL`, the record of what changed
  in the schema and how to reverse it; its other recommendations, its step log and its detail go.
  Step log rows of `@CollectOnly` calls older than that are deleted too.
- `RetainRunDetailDays`: a newer run completed more than that many days ago keeps everything but
  `CollectedData` and `RawResponse`, the two large columns, which hold query text and histogram
  values (see [Data disclosure](#data-disclosure)).

A run still `Running` is never touched, and a run another session is applying (it holds the run's
apply lock) is skipped until the next purge. `sp_AIIndexTuner_Purge` runs the same purge on demand,
and returns one row per run with what it removed:

```sql
EXEC dbo.sp_AIIndexTuner_Purge @WhatIf = 1;                           -- what the configured retention would remove
EXEC dbo.sp_AIIndexTuner_Purge;                                       -- apply the configured retention
EXEC dbo.sp_AIIndexTuner_Purge @OlderThanDays = 90;                   -- runs completed over 90 days ago
EXEC dbo.sp_AIIndexTuner_Purge @OlderThanDays = 7, @DetailOnly = 1;   -- only their CollectedData and RawResponse
EXEC dbo.sp_AIIndexTuner_Purge @OlderThanDays = 365, @IncludeApplied = 1;   -- Applied recommendations too
```

`@OlderThanDays` replaces the configured retention for that call (0 means every completed run).
Each run is purged in its own transaction, so run it outside a transaction, except with
`@WhatIf = 1`.

### Measuring impact

`sp_AIIndexTuner_Impact` shows what a run's applied recommendations changed in the real workload,
outside the [benchmark](#benchmark). It compares the days before the run's first applied change
with the days after its last one. That works for a database whose workload is broadly the same
from day to day.

```sql
EXEC dbo.sp_AIIndexTuner_Impact;                          -- the latest run that applied something, 7 days each side
EXEC dbo.sp_AIIndexTuner_Impact @RunId = 42, @Days = 14;  -- another run, two weeks each side
EXEC dbo.sp_AIIndexTuner_Impact @RankBy = 'Reads';        -- rank queries by the change in logical reads
EXEC dbo.sp_AIIndexTuner_Impact @ResultSet = 'Workload';  -- one result set only, for INSERT ... EXEC
```

It reads **Query Store** when it is on. Query Store keeps runtime statistics per query and per
time interval, across plan changes, so the same query can be compared before and after. The plan
cache can't do that: creating or dropping an index evicts the plans on its table, and
`sys.dm_exec_query_stats` loses their counters with them. Query Store intervals that overlap the
change are left out of both periods, and so are the tool's own procedures.

It returns four result sets:

| Result set | What it shows |
|---|---|
| Summary | The periods compared and the days each covers, the Query Store state and settings, and warnings that affect how far to trust the figures: little time since the change, periods of different length, Query Store read-only or near its size limit, data older than its retention, a capture mode other than `ALL`, index changes by other runs inside the measured time |
| Workload | CPU, duration, logical and physical reads, writes and log, as totals, per day and per execution, before and after, with the change in percent. With Query Store, once for all queries and once for only the queries that ran in both periods, the like-for-like comparison |
| Queries | The `@Top` most improved and most regressed queries that ran in both periods, ranked by `@RankBy` (`CPU`, `Reads` or `Duration`): the change per execution times the executions per day after the change. Each row says whether its plan changed and which of the run's indexes its plans use, before or after |
| Recommendations | Each applied recommendation: whether the index exists, its seeks, scans, lookups and updates since it was created, its leaf writes and page allocations, the queries whose plans used it before and after, and their cost per execution before and after. A note flags an index nobody reads and queries that got more expensive |

How to read it:

- Per-execution figures don't depend on how much the workload ran, and per-day figures show the
  total load. A per-execution drop with a per-day rise means the workload grew.
- Compare whole weeks (`@Days = 7`, `14` or `28`) for a workload with a weekly cycle, and wait
  until the after period is as long as the before period. Until then, per-day figures are scaled
  from fewer days and the summary says so.
- The write side counts: a new index makes inserts, updates and deletes on its table cost more,
  which shows as logical writes and log in the workload, and as leaf writes on the recommendation.
- Usage and operational statistics reset when the instance restarts, so the index columns of the
  Recommendations result set cover only the time since then (`UsageSince`).

**Without Query Store**, it compares workload snapshots: database-wide cumulative counters from the
plan cache (`sys.dm_exec_query_stats`) and the data files (`sys.dm_io_virtual_file_stats`), kept in
`AIIndexTuner.WorkloadSnapshot`. Set `CaptureSnapshots = 1` in `AIIndexTuner.Config` and each
`sp_AIIndexTuner` run records one before it changes anything. Or record one daily from a job:

```sql
EXEC dbo.sp_AIIndexTuner_Impact @Snapshot = 1;
```

Only the difference between consecutive snapshots with no restart between them is used, and pairs
that span the change are left out. The data file figures are reliable. The query figures lose the
counters of evicted plans, so treat them as approximate. Snapshots give no per-query or
per-index workload detail. `@Source = 'Snapshots'` uses them even when Query Store is on.

It changes nothing (except `@Snapshot = 1`). It needs `VIEW DATABASE STATE` for Query Store and
`VIEW SERVER STATE` for index usage and snapshots (`VIEW DATABASE STATE` in Azure SQL Database).
`AppliedAt` is local server time and Query Store keeps UTC. They are converted with the server's
offset now, so a change applied before a daylight saving switch is placed an hour off.

## Data disclosure

The collected diagnostics go to the Azure OpenAI endpoint you configure, and to nothing else.
To see exactly what would be sent, run `EXEC dbo.sp_AIIndexTuner @CollectOnly = 1;`.

**What is sent.** The payload includes:

- the server name (`@@SERVERNAME`; masked at `MaskLevel = 2`), database name, edition, version and product level, and the
  times the usage statistics start from (server start, database creation, latest restore and
  the error log's "Starting up database" message)
- object, index, column, constraint and statistics names, with column types
- row counts, sizes, usage and operational counters, page density and fragmentation, and the
  average width of wide columns (sampled with `DATALENGTH`; the values themselves are not sent)
- **column values**: for each skewed low-cardinality column (up to 20), each value in its
  statistics histogram (up to 10 per column, the first 60 characters of each) with its share of
  the rows, for example `Closed: 99.50%, Open: 0.50%`. These are table data, not metadata, so a
  column such as a status, country or customer tier sends its actual values, unless the value is
  also a masked literal in a collected query. `MaskLevel = 2` masks all of them except numbers and
  `NULL`. Scope the run with `@SchemaName` and `@TableName` to limit which tables are read.
- the indexes in `AIIndexTuner.IndexesToKeep`, with the `Reason` you gave (left out at
  `MaskLevel = 2`)
- up to 600 characters of each of the top plan cache statements
- up to 400 characters of each non-SARGable predicate, from the plan
- up to 600 characters of each Query Store query in the workload and forced plan failure
  sections, and up to 200 characters of each query in the cardinality estimation and degree of
  parallelism feedback sections

**Masking.** Statement text and predicates can contain literal values, so by default they are
replaced by tokens before the payload leaves the database. `AIIndexTuner.Config.MaskLevel` sets
what is masked:

| `MaskLevel` | Masked |
|---|---|
| 0 | Nothing |
| 1, literals (default) | String and binary literals in query text and predicates, and quoted values in comments. A skewed column's value is masked when it is also one of those literals |
| 2, literals and identities | Also every string, date and binary value of the skewed columns, all comments, the `IndexesToKeep` reasons, and server names: this server's and its linked servers' |

```sql
UPDATE AIIndexTuner.Config SET MaskLevel = 2 WHERE ConfigId = 1;
```

- `State = 'Open'` is sent as `State = '#S1#'`, and a server name as `<host1>`. One value has the
  same token everywhere in the payload, so the model can still match a query to the rare value it
  filters on and recommend a filtered index. The payload ends with each token's type and length,
  and for a date its layout, but not its content.
- The real values are put back in the recommendations, so `Script` and `FilterPredicate` run as they
  are. `Run.CollectedData` and `Run.RawResponse` keep the tokens. A script with a token that could
  not be put back gets a `ScriptWarning`.
- **Not masked at any level**: numbers, which the model needs to judge ranges and filtered indexes
  (so an account number stored as a number is sent), a `%` at either end of a string, and database,
  schema, table, column, index and other object names, even if a name holds personal data. At level
  1, the words of a comment outside quotes are sent too.

`IncludeQueryText` is a separate setting: 0 leaves out all of the query text and predicates above.
It does not affect the column values, which `MaskLevel = 2` masks either way.

**Copies kept after the run.**

- At the endpoint: the Responses API stores each response, the prompt (the payload above)
  included, for 30 days by default, and background mode (`UseBackgroundMode = 1`, the default)
  requires it. Once the run has read the answer, or stops waiting for it,
  `AIIndexTuner.usp_DeleteResponse` deletes the stored response. `AIIndexTuner.Run` records the
  response id (`StoredResponseId`) and whether the delete succeeded (`StoredResponseDeleted`); when
  it is 0, `AIIndexTuner.RunLog` says why, and you can delete it yourself with
  `DELETE <endpoint>/openai/v1/responses/<StoredResponseId>`. The id is recorded as soon as the
  endpoint returns it, so a run that is `Abandoned` while it waits still names its response, and
  its `ErrorMessage` says how to cancel and delete it. What Azure keeps for abuse monitoring
  is set on the Azure OpenAI resource, not by this tool.
- In the database: with `KeepRunDetail = 1` (the default), `AIIndexTuner.Run` keeps the full
  payload (`CollectedData`) and the raw response (`RawResponse`) of every run, and
  `AIIndexTuner.Recommendation` keeps the model's rationale and scripts. They are kept until
  deleted: set `RetainRunDetailDays` to clear the payload and raw response after that many days,
  and `RetainRunDays` to delete whole runs (see [Run history retention](#run-history-retention)),
  or set `KeepRunDetail = 0` to stop keeping the payload and raw response at all.
  `sp_AIIndexTuner_Purge` deletes old history on demand.

## Known limitations

- **Claude:** Claude deployments are not supported yet.
- **No timeouts:** T-SQL has no per-statement timeout, so a collector section cannot be cut off
  the way the desktop app's are. Work is bounded instead: by row caps, including the 20,000-plan
  cap on Query Store scope resolution; by `PhysicalStatsMaxPages` for the two sections that read
  pages; and by a 10-second lock timeout, so a section blocked behind an index rebuild or other
  schema change is skipped rather than waiting, and queueing others behind it. The collector also
  runs at `DEADLOCK_PRIORITY LOW`. Each section runs in its own `TRY...CATCH`, so a failed section
  is reported and skipped.
- **Error log:** reading it needs `securityadmin` or `sysadmin`. Without that, the usage window
  says which resets it could not see.
- **`INSERT ... EXEC`:** wrapping `sp_AIIndexTuner` in `INSERT ... EXEC` breaks two parts,
  because SQL Server cannot nest the proc's own `INSERT ... EXEC` calls:
  - the column cardinality section (`DBCC SHOW_STATISTICS`) is skipped
  - the error-log search (`sp_readerrorlog`) fails, so the usage window reports the error log as
    unreadable

  For the same reason, `sp_AIIndexTuner_Apply` inside `INSERT ... EXEC` refuses low-use drops,
  because it cannot confirm the usage period.
- **Model scripts are checked only for their target table:** the `Script` column is the model's own
  T-SQL, kept for review and never executed. Live runs show it can be invalid: one suggested
  `ALTER DATABASE SCOPED CONFIGURATION SET AUTOMATIC_TUNING`, which should be
  `ALTER DATABASE ... SET AUTOMATIC_TUNING`, and one created an index `ON [WO].[WorkOrder]` for a
  recommendation on `WO.WorkOrderStatusEvent`. `ScriptWarning` flags a script whose one target
  table (after `ALTER TABLE`, `UPDATE STATISTICS`, or `INDEX`/`STATISTICS <name> ON`) is not the
  recommendation's `SchemaName.TableName`. A script with no target or several is not checked, and
  nothing else about it is. Test a script before running it yourself.
- **Answers vary between runs:** the same input can come back with different categories. For
  example, a deferred drop came back under `Other` in one run and `DropIndex` in another, before the
  prompt reserved `DropIndex` for drops to make now. The change controls and apply-mode checks are
  what make CREATE safe, not the prompt alone.
- **No verification or rollback:** the tool does not measure impact after creating an index or
  roll back regressions. Each applied change does store `UndoDDL` to reverse it by hand.

## Testing

```powershell
.\tests\Run-All.ps1                               # localhost, Windows authentication
.\tests\Run-All.ps1 -Database AIIndexTunerTest2   # another test database
.\tests\Run-All.ps1 -Collation Turkish_100_CI_AS  # a test database in that collation
.\tests\Run-All.ps1 -User sa                      # SQL authentication; password from $env:SQLCMDPASSWORD
```

The test runner:

1. rebuilds the install script
2. recreates the test database (`AIIndexTunerTest` by default), with Query Store capturing every
   query, in a collation other than the instance's unless `-Collation` names one (`Instance` for
   the instance's), so collation conflicts between DMVs and catalog views show up:
   - 300,000 orders with no supporting index
   - a duplicate index, an untrusted foreign key and a heap

   It stops if that database has a database scoped credential, because recreating it would delete
   your endpoint setup. Use `-Database` for another database, or `-Force`.
3. installs the tool and runs a workload, including a forced plan whose index is then dropped
   (a `NO_INDEX` forced-plan failure)
4. runs [tests/03_Run-Tests.sql](tests/03_Run-Tests.sql)
5. runs [setup/Uninstall.sql](setup/Uninstall.sql) twice and checks what it removed and kept

[GitHub Actions](.github/workflows/ci.yml) runs the same on every pull request, on SQL Server 2025
in a container, once with a test database collated differently from the instance and once with
`Turkish_100_CI_AS`. It also fails a pull request whose `aisqltuner-index-tuner.sql` does not match
what `build.ps1` makes from `src/`.

The tests use `@TestResponse` canned model answers, so they need no AI endpoint. They cover:

- collection of every section, scoping, and Query Store scope resolution from plan XML
- RECOMMEND storing results without changing the schema
- CREATE applying only the indexes that pass validation, including attempted SQL injection in index
  and table names
- change controls: their prompt rules, their enforcement when the model ignores them, columnstore
  creation, the drop safety checks, `UndoDDL` restoring each change, and applying recommend-only
  changes after review
- widenings: an index rebuilt in place under its own name and restored by its `UndoDDL`, every case
  that stays for review, and a widening counting towards `@MaxNewIndexes`
- apply thresholds: `@MinPriority` and `@MinConfidence` holding back lower recommendations, a
  recommendation with no level counting as `Low`, and applying held-back ones after review
- idempotent reruns
- fenced and broken JSON
- parameter validation
- the request body
- reading an answer longer than 4,000 characters
- supplied diagnostics (`@CollectedData`)
- leaving the tool's own statements out of the collected data, including its dynamic SQL and its
  temp-table writes
- measuring impact: Query Store before and after a CREATE run (a query that scanned now seeks the
  new index; about two minutes, waiting for one-minute interval boundaries), and the snapshot
  arithmetic, with a restart and the change left out

### Live tests

These need a configured endpoint (see [Install](#install)). Run them in a database that has the
endpoint set up, not in one `Run-All.ps1` recreates:

```sql
EXEC dbo.sp_AIIndexTuner;                                                       -- default run
EXEC dbo.sp_AIIndexTuner @AllowColumnstore = 0, @AllowDropIndex = 0, @MaxNewIndexes = 1;   -- does the model follow the rules?
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @AllowDropIndex = 0, @MaxNewIndexes = 2;      -- end to end, with changes
EXEC dbo.sp_AIIndexTuner @Mode = 'CREATE', @MinPriority = 'Medium', @MinConfidence = 'High';  -- apply thresholds
SELECT TOP (5) RunId, Status, InputTokens, OutputTokens, ModelMs, PollCount, AllowColumnstore, AllowDropIndex, MaxNewIndexes,
       MinPriority, MinConfidence, ErrorMessage
FROM AIIndexTuner.Run ORDER BY RunId DESC;
```

Results on SQL Server 2025 Standard Developer with `gpt-5.6-luna`, medium effort, in
`AIIndexTunerTest` (a 72,000-character payload) and the benchmark database (scoped to one table):

| Check | Result |
|---|---|
| Call and storage | Every run succeeded in background mode: 17–28 s, 2–5 polls, 10,000–27,000 input and 1,300–3,700 output tokens |
| `index_type` | Filled correctly on every new-index recommendation |
| Change controls | With columnstore and drops disallowed and `@MaxNewIndexes = 1`, the model recommended no columnstore index, no drop and one new index |
| CREATE mode | Created the one index that passed validation, with the model's fill factor and compression, and stored its `UndoDDL`. Other categories stayed for review. |
| Usage window | On a few hours of usage data, the model deferred unused indexes rather than dropping them, and filed them under `Other` |

The [benchmark](#benchmark) repeated the live path on SQL Server 2025 Enterprise Developer, where
CREATE mode built its indexes with `ONLINE = ON`.

## Benchmark

**[BENCHMARK.md](BENCHMARK.md) summarizes the method and every result, including the total execution time impact.**

[bench/](bench/) checks whether the recommendations are right ([issue #2](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/issues/2), part 1) and what applying them gains (part 2). It builds 16 known tuning problems into a `bench` schema, including:
- low-cardinality and skewed filters
- 10M and 5M-row fact tables where columnstore belongs
- a write-heavy queue
- overlapping suggestions, key order and `nvarchar(max)` in INCLUDE
- non-SARGable predicates, duplicate indexes, a heap and an untrusted foreign key
- a forced-plan failure, table scope and a short usage window

It runs `sp_AIIndexTuner` against them and scores every run with 37 rubric checks. Four edited-input variants test:
- a long usage window
- prompt injection in query text
- a Standard-edition server
- a payload of over 550,000 characters

```powershell
.\bench\Run-Rubric.ps1 -Server localhost -Mode Validate -Scale 0.1 -Reps 60   # canned answers, no endpoint
.\bench\Run-Rubric.ps1 -Server VMEnt -Mode Live                                # gpt-5.6-luna, medium, 5 iterations
```

[bench/CASES.md](bench/CASES.md) explains each case and why its expected answer is right. [bench/PREREQUISITES.md](bench/PREREQUISITES.md) lists what a live run needs.

**Impact** (part 2): each trial starts from a reverted snapshot of the database, runs a workload, tunes, applies and measures again. Three scenarios:
- **challenge:** the 16-query workload over the challenge database's cases;
- **sqlstorm-oltp:** a Stack Overflow-shaped OLTP workload of 4,000 short reads and 480 committed writes per pass;
- **tpch10-realistic:** six TPC-H-derived reports and two refresh writes on a 10 GB database, with triggers that maintain summary tables.

All three ran on SQL Server 2025 Enterprise Developer, with `gpt-5.6-luna` at `medium` effort and 5 trials per arm. Mean changes, as read logical reads / read CPU / net index space:

| Arm | challenge | sqlstorm-oltp | tpch10-realistic |
|---|---|---|---|
| `@Mode = 'CREATE'`: the proc applies its validated indexes on its own | −79% / −66% / 328 MB | −32% / −34% / 26 MB | −86% / −23% / 6.4 GB |
| Every recommendation reviewed and applied | −93% / −81% / 206 MB | −79% / −54% / 37 MB | −86% / −17% / 5.2 GB |
| For comparison: the AI SQL Tuner desktop app's IndexTuning goal, every script applied | −83% / −74% / 465 MB | −78% / −53% / 34 MB | −85% / −13% / 3.6 GB |
| The desktop app rerun after its script fixes (AI-SQL-Tuner/aisqltuner#253, AI-SQL-Tuner/aisqltuner#254) | | | −86% / −23% / 5.3 GB |
| Baseline: one index per missing-index DMV suggestion, as suggested | −90% / −72% / 2,075 MB | −1% / −19% / 13 MB | −86% / −23% / 5.8 GB |
| Control: a full-scan statistics refresh, and no index | −0.3% / 0% / none | +0.3% / −2% / none | −59% / −13% / none |

**No query returned different results.**

**What CREATE mode leaves on the table:**
- **challenge:** most of the gap between the two proc rows comes from the filtered and columnstore indexes, which CREATE mode leaves for review.
- **sqlstorm-oltp:** in 3 of 5 runs, the model filed the two covering indexes that matter as replacements of existing indexes (*ConsolidateIndex*). CREATE mode didn't apply that category then. In the other 2 runs it filed them as new indexes, and CREATE mode got the full −79%. CREATE mode now widens such indexes in place ([issue #26](https://github.com/AI-SQL-Tuner/aisqltuner-index-tuner/issues/26)). In a rerun of 5 CREATE-mode trials, it built both indexes every time, for −78.8% reads and −60.3% read CPU, the same as applying every recommendation.

**The DMV baseline swings from strong to useless.** On the challenge scenario it nearly matches the reviewed advice on reads, at ten times the index space. On sqlstorm-oltp it suggested a single index, and reads barely moved. On tpch10-realistic, every arm built the DMV's four indexes, so all of them landed within a point and a half on reads.

**tpch10-realistic:**
- **The writes got cheaper.** The refresh writes cost about 80% less CPU after tuning. A trigger on `orders` recounts each customer's orders, and the new `orders (o_custkey, o_orderdate)` index turns its scan into a seek.
- **Compression cost CPU.** Runs that page- or row-compressed the new indexes used a third of the space. But one report query's CPU rose by up to 113%, which cancelled the read CPU gain in two runs.
- **Statistics alone did a lot.** A full-scan statistics refresh got two-thirds of the read reduction with no index. On the other two scenarios it changed nothing.

Reports: [challenge](bench/results/impact-20261028-VMEnt-SQL25-challenge.md), [sqlstorm-oltp](bench/results/impact-20261030-VMEnt-SQL25-sqlstorm-oltp.md), [tpch10-realistic](bench/results/impact-20261030-VMEnt-SQL25-tpch10-realistic.md).

`sp_AIIndexTuner @CollectedData = N'…'` runs the model on supplied diagnostics instead of collecting them, for example a run's `AIIndexTuner.Run.CollectedData`. The benchmark uses it so that every iteration answers the same input. A masked payload keeps its tokens: the values are not stored, so they cannot be put back in a replayed run's scripts, which get a `ScriptWarning`. `AIIndexTuner.Run` records the payload's SHA-256, collection and model time, apply time, and the number of background polls.

## Release notes

See [RELEASE_NOTES.md](RELEASE_NOTES.md) for what changed in each release and how to upgrade an
existing install.

## Repository layout

| Path | |
|---|---|
| `src/` | Source, one object or group per file, in install order |
| `aisqltuner-index-tuner.sql` | Single-file install script, generated by `build.ps1` from `src/` |
| `setup/Configure-Endpoint.sql` | Credential and configuration template |
| `setup/Uninstall.sql` | Removes the tool from a database |
| `VERSION` | The version `build.ps1` stamps into the install script |
| `.github/workflows/ci.yml` | CI: install script up to date, tests in two collations |
| `tests/` | Test database, workload, tests and runner |
| `bench/` | Benchmark: challenge database, workload, rubric, runner, cases, prerequisites and results |
| `diagrams/` | [Architecture](diagrams/architecture.svg), [data flow](diagrams/data-flow.svg), [data model](diagrams/data-model.svg) and [recommendation types](diagrams/recommendation-types.svg) diagrams, as SVG and PNG |
| `RELEASE_NOTES.md` | Changes by release, and how to upgrade |

## License

[MIT](LICENSE). Copyright (c) 2026 AI SQL Tuner LLC.

The software is provided as is, without warranty. It can create and drop indexes, so review
recommendations and test in a non-production database first.
