SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
/*
    aisqltuner-index-tuner: schema, configuration and result tables.

    Install in the user database you want to tune. The proc calls your AI endpoint through a
    DATABASE SCOPED CREDENTIAL, and credentials are per database, so everything lives here.
*/
SET NOCOUNT ON;
GO

IF SCHEMA_ID(N'AIIndexTuner') IS NULL
    EXEC (N'CREATE SCHEMA AIIndexTuner AUTHORIZATION dbo;');
GO

/* One row: which endpoint, deployment and credential to use, and how. */
IF OBJECT_ID(N'AIIndexTuner.Config', N'U') IS NULL
BEGIN
    CREATE TABLE AIIndexTuner.Config
    (
        ConfigId            tinyint         NOT NULL CONSTRAINT PK_AIIndexTuner_Config PRIMARY KEY
                                                     CONSTRAINT CK_AIIndexTuner_Config_Single CHECK (ConfigId = 1),
        -- Root endpoint of your Azure OpenAI / Microsoft Foundry resource, e.g.
        -- https://my-resource.openai.azure.com/ or https://my-resource.cognitiveservices.azure.com/
        -- Do not append /openai, /models or /anthropic/v1/messages; the proc builds the path.
        Endpoint            nvarchar(400)   NOT NULL,
        -- Azure OpenAI deployment name, called through the Responses API. Only OpenAI models are
        -- supported for now.
        Deployment          nvarchar(128)   NOT NULL,
        -- DATABASE SCOPED CREDENTIAL whose name is a prefix of the request URL.
        CredentialName      sysname         NOT NULL,
        ReasoningEffort     varchar(10)     NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Effort DEFAULT ('medium')
                                                     CONSTRAINT CK_AIIndexTuner_Config_Effort CHECK (ReasoningEffort IN ('low', 'medium', 'high')),
        MaxOutputTokens     int             NOT NULL CONSTRAINT DF_AIIndexTuner_Config_MaxTokens DEFAULT (32000),
        -- sp_invoke_external_rest_endpoint caps a single call at 230 seconds.
        RequestTimeoutSec   smallint        NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Timeout DEFAULT (230)
                                                     CONSTRAINT CK_AIIndexTuner_Config_Timeout CHECK (RequestTimeoutSec BETWEEN 1 AND 230),
        -- Run the response in background mode and poll for it, so a long reasoning run is not
        -- cut off by the 230 second limit.
        UseBackgroundMode   bit             NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Background DEFAULT (1),
        MaxWaitSec          int             NOT NULL CONSTRAINT DF_AIIndexTuner_Config_MaxWait DEFAULT (900),
        PollIntervalSec     tinyint         NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Poll DEFAULT (5)
                                                     CONSTRAINT CK_AIIndexTuner_Config_Poll CHECK (PollIntervalSec BETWEEN 1 AND 59),
        -- Ask the model for schema-constrained JSON. Turn off for models that reject it.
        UseStructuredOutput bit             NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Structured DEFAULT (1),
        -- 0 leaves query text and predicates out of the prompt. MaskLevel, added below, masks the values in them.
        IncludeQueryText    bit             NOT NULL CONSTRAINT DF_AIIndexTuner_Config_QueryText DEFAULT (1),
        -- Keep the collected data and the raw model response on each run, for troubleshooting.
        KeepRunDetail       bit             NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Keep DEFAULT (1)
    );
END;
GO

IF OBJECT_ID(N'AIIndexTuner.Run', N'U') IS NULL
BEGIN
    CREATE TABLE AIIndexTuner.Run
    (
        RunId               int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_AIIndexTuner_Run PRIMARY KEY,
        StartedAt           datetime2(0)    NOT NULL CONSTRAINT DF_AIIndexTuner_Run_Started DEFAULT (SYSDATETIME()),
        CompletedAt         datetime2(0)    NULL,
        StartedBy           sysname         NOT NULL CONSTRAINT DF_AIIndexTuner_Run_StartedBy DEFAULT (ORIGINAL_LOGIN()),
        Mode                varchar(10)     NOT NULL,
        SchemaName          sysname         NULL,
        TableName           sysname         NULL,
        Endpoint            nvarchar(400)   NULL,
        Deployment          nvarchar(128)   NULL,
        ApiShape            varchar(20)     NULL,   -- OpenAIResponses | Test
        ReasoningEffort     varchar(10)     NULL,
        SystemPromptHash    char(64)        NULL,
        CollectedChars      int             NULL,
        ModelUsed           nvarchar(128)   NULL,
        InputTokens         int             NULL,
        OutputTokens        int             NULL,
        Truncated           bit             NULL,
        Status              varchar(20)     NOT NULL CONSTRAINT DF_AIIndexTuner_Run_Status DEFAULT ('Running'),
        ErrorMessage        nvarchar(4000)  NULL,
        Summary             nvarchar(max)   NULL,
        CollectedData       nvarchar(max)   NULL,
        RawResponse         nvarchar(max)   NULL
    );
END;
GO

/* Columns added after the first release. ALTER, so an existing install keeps its runs. */
IF COL_LENGTH(N'AIIndexTuner.Run', N'PayloadSupplied') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        PayloadSupplied bit      NOT NULL CONSTRAINT DF_AIIndexTuner_Run_PayloadSupplied DEFAULT (0),  -- @CollectedData was passed in
        PayloadHash     char(64) NULL,   -- SHA-256 of the collected data, so runs with the same input can be identified
        CollectMs       int      NULL,
        ModelMs         int      NULL,
        ApplyMs         int      NULL,
        PollCount       int      NULL;   -- background-mode polls of the AI response
GO

/* Change controls (sp_AIIndexTuner @AllowColumnstore, @AllowDropIndex, @MaxNewIndexes). For the two
   bits: NULL = may be recommended, never applied unless sp_AIIndexTuner_Apply is told to;
   1 = may be recommended and applied; 0 = not recommended and never applied. */
IF COL_LENGTH(N'AIIndexTuner.Run', N'AllowColumnstore') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        AllowColumnstore bit NULL,
        AllowDropIndex   bit NULL,
        MaxNewIndexes    int NULL;   -- at most this many new indexes are recommended and created
GO

/* The largest collected payload sent to the model, in characters; NULL = no limit. A larger one fails
   before the request with an error that names its size, rather than with whatever the deployment
   returns: a context-length error, or a tokens-per-minute rate limit that says nothing about size.
   500,000 characters is roughly 125,000 to 170,000 tokens. WITH VALUES gives existing installs the
   default too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'MaxPayloadChars') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        MaxPayloadChars int NULL CONSTRAINT DF_AIIndexTuner_Config_MaxPayload DEFAULT (500000) WITH VALUES
                                 CONSTRAINT CK_AIIndexTuner_Config_MaxPayload CHECK (MaxPayloadChars > 0);
GO

/* Apply thresholds (sp_AIIndexTuner @MinPriority, @MinConfidence): High, Medium or Low. Only a
   recommendation whose priority level and confidence are at that level or above is applied; the
   rest stay for review. NULL = no minimum. Unlike the change controls, they do not change the prompt. */
IF COL_LENGTH(N'AIIndexTuner.Run', N'MinPriority') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        MinPriority   varchar(10) NULL,
        MinConfidence varchar(10) NULL;
GO

/* The response the endpoint stored for the run (issue #48). The Responses API keeps a response for
   30 days by default, prompt and answer included; usp_InvokeModel deletes it once the run is done
   with it. StoredResponseDeleted: 1 = deleted, 0 = the delete failed (AIIndexTuner.RunLog says why;
   delete it yourself with DELETE <endpoint>/openai/v1/responses/<StoredResponseId>), NULL = no
   response was stored (a test response, or the request failed before the endpoint created one), or,
   with StoredResponseId set, the run has not finished with it yet (or was abandoned before it did;
   issue #50: the id is recorded as soon as the endpoint returns it). */
IF COL_LENGTH(N'AIIndexTuner.Run', N'StoredResponseId') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        StoredResponseId      nvarchar(200) NULL,
        StoredResponseDeleted bit           NULL;
GO

/* The session that ran the run (issue #50): a killed session, a client-side query timeout or a failover
   skips the CATCH block that marks a run Failed, and the row stayed Running. Each new run marks such
   runs Abandoned (AIIndexTuner.usp_MarkAbandonedRuns); the login time tells a reused session id apart. */
IF COL_LENGTH(N'AIIndexTuner.Run', N'SessionId') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        SessionId        smallint NULL,
        SessionLoginTime datetime NULL;
GO

/* MaxWaitSec of 0 or less made every background run time out on its first loop (issue #50). An
   install with such a value gets the default before the check is added. */
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_AIIndexTuner_Config_MaxWait' AND parent_object_id = OBJECT_ID(N'AIIndexTuner.Config'))
BEGIN
    UPDATE AIIndexTuner.Config SET MaxWaitSec = 900 WHERE MaxWaitSec < 1;
    ALTER TABLE AIIndexTuner.Config ADD CONSTRAINT CK_AIIndexTuner_Config_MaxWait CHECK (MaxWaitSec >= 1);
END;
GO

/* Size limits for builds (issue #49): sp_AIIndexTuner @MaxTableRows, @MaxIndexSizeMB. NULL = no limit. */
IF COL_LENGTH(N'AIIndexTuner.Run', N'MaxTableRows') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        MaxTableRows   bigint NULL,
        MaxIndexSizeMB int    NULL;
GO

/* How CREATE mode and sp_AIIndexTuner_Apply wait for locks and use CPUs (issue #49). NULL turns each off.
   LockTimeoutSec: the longest a drop, an offline build or a columnstore build waits for its locks before
   it fails (SET LOCK_TIMEOUT). OnlineWaitMinutes: an online rowstore build waits this long at low priority
   for its brief S and Sch-M locks, then gives up (WAIT_AT_LOW_PRIORITY ... ABORT_AFTER_WAIT = SELF).
   BuildMaxDop: MAXDOP for every build; NULL leaves the server's setting. WITH VALUES gives existing installs
   the defaults too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'LockTimeoutSec') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        LockTimeoutSec    int     NULL CONSTRAINT DF_AIIndexTuner_Config_LockTimeout DEFAULT (30) WITH VALUES
                                       CONSTRAINT CK_AIIndexTuner_Config_LockTimeout CHECK (LockTimeoutSec BETWEEN 1 AND 3600),
        OnlineWaitMinutes int     NULL CONSTRAINT DF_AIIndexTuner_Config_OnlineWait DEFAULT (5) WITH VALUES
                                       CONSTRAINT CK_AIIndexTuner_Config_OnlineWait CHECK (OnlineWaitMinutes BETWEEN 1 AND 1440),
        BuildMaxDop       tinyint NULL CONSTRAINT CK_AIIndexTuner_Config_MaxDop CHECK (BuildMaxDop BETWEEN 1 AND 64);
GO

/* The two collector sections that read pages, HEAP TABLE ANALYSIS and INDEX PAGE DENSITY, run
   sys.dm_db_index_physical_stats (SAMPLED) per table (issue #52). CollectPhysicalStats = 0 skips both.
   PhysicalStatsMaxPages: a table with more reserved pages is skipped and listed as skipped (NULL = no
   limit; the default, 1,280,000 pages, is 10 GB). WITH VALUES gives existing installs the defaults too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'CollectPhysicalStats') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        CollectPhysicalStats  bit    NOT NULL CONSTRAINT DF_AIIndexTuner_Config_PhysStats DEFAULT (1) WITH VALUES,
        PhysicalStatsMaxPages bigint NULL     CONSTRAINT DF_AIIndexTuner_Config_PhysStatsMax DEFAULT (1280000) WITH VALUES
                                              CONSTRAINT CK_AIIndexTuner_Config_PhysStatsMax CHECK (PhysicalStatsMaxPages >= 1);
GO

/* Run history retention (issue #55), in days; NULL = keep forever, as before. RetainRunDays: runs
   completed longer ago are deleted with their RunLog rows and recommendations, except a run's Applied
   recommendations, the record of what changed and how to undo it. RetainRunDetailDays: runs completed
   longer ago lose only CollectedData and RawResponse, the large columns that hold query text and
   histogram values. With either set, each sp_AIIndexTuner run purges first; sp_AIIndexTuner_Purge
   does it on demand. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'RetainRunDays') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        RetainRunDays       int NULL CONSTRAINT CK_AIIndexTuner_Config_RetainRuns CHECK (RetainRunDays >= 1),
        RetainRunDetailDays int NULL CONSTRAINT CK_AIIndexTuner_Config_RetainDetail CHECK (RetainRunDetailDays >= 1);
GO

/* MinUsageDays (issue #66): a low-use index drop needs usage statistics that cover at least this many
   days. Set it past the longest cycle an index serves, such as 35 for month-end reports. The statistics
   reset when the instance restarts, so a long period is often not met; the drop is then skipped. WITH
   VALUES gives existing installs the default too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'MinUsageDays') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        MinUsageDays int NOT NULL CONSTRAINT DF_AIIndexTuner_Config_MinUsageDays DEFAULT (7) WITH VALUES
                                  CONSTRAINT CK_AIIndexTuner_Config_MinUsageDays CHECK (MinUsageDays >= 1);
GO

/* Indexes the tool never drops or widens (issue #67), however unused they look: those that only a
   rarely run workload needs, such as a quarterly extract or an annual report. One row per index; a
   whole table cannot be listed, so an index the tool built and nothing uses can still be dropped. A
   row naming an index that does not exist is ignored. The collector lists them for the model. */
IF OBJECT_ID(N'AIIndexTuner.IndexesToKeep', N'U') IS NULL
    CREATE TABLE AIIndexTuner.IndexesToKeep
    (
        SchemaName sysname       NOT NULL,
        TableName  sysname       NOT NULL,
        IndexName  sysname       NOT NULL,
        Reason     nvarchar(400) NULL,
        AddedBy    sysname       NOT NULL CONSTRAINT DF_AIIndexTuner_IndexesToKeep_AddedBy DEFAULT (ORIGINAL_LOGIN()),
        AddedAt    datetime2(0)  NOT NULL CONSTRAINT DF_AIIndexTuner_IndexesToKeep_AddedAt DEFAULT (SYSDATETIME()),
        CONSTRAINT PK_AIIndexTuner_IndexesToKeep PRIMARY KEY (SchemaName, TableName, IndexName)
    );
GO

/* Workload snapshots (issue #72): database-wide cumulative counters, for sp_AIIndexTuner_Impact on a
   database without Query Store. CaptureSnapshots = 1 makes each sp_AIIndexTuner run record one first;
   sp_AIIndexTuner_Impact @Snapshot = 1 records one on demand, for example from a daily job. Off by
   default: a snapshot reads the whole plan cache. WITH VALUES gives existing installs the default too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'CaptureSnapshots') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        CaptureSnapshots bit NOT NULL CONSTRAINT DF_AIIndexTuner_Config_CaptureSnapshots DEFAULT (0) WITH VALUES;
GO

/* One row per snapshot. The counters are cumulative since the instance started (ServerStartTime) or the
   database came online, so only the difference between two snapshots with no restart between them means
   anything. The query counters sum sys.dm_exec_query_stats for this database: a plan evicted from the
   cache, which an index change causes for the plans on its table, takes its counters with it, so they
   undercount. The I/O counters (sys.dm_io_virtual_file_stats) do not lose anything that way. A counter
   that could not be read is NULL, and Note says why. RunId: the sp_AIIndexTuner run that took it, NULL
   when taken on demand; no foreign key, so purging runs keeps the snapshots. */
IF OBJECT_ID(N'AIIndexTuner.WorkloadSnapshot', N'U') IS NULL
    CREATE TABLE AIIndexTuner.WorkloadSnapshot
    (
        SnapshotId       int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_AIIndexTuner_WorkloadSnapshot PRIMARY KEY,
        CapturedAt       datetime2(0)   NOT NULL CONSTRAINT DF_AIIndexTuner_WorkloadSnapshot_CapturedAt DEFAULT (SYSDATETIME()),
        RunId            int            NULL,
        ServerStartTime  datetime2(0)   NULL,
        Executions       bigint         NULL,
        CpuMs            bigint         NULL,
        DurationMs       bigint         NULL,
        LogicalReads     bigint         NULL,
        LogicalWrites    bigint         NULL,
        PhysicalReads    bigint         NULL,
        DataBytesRead    bigint         NULL,
        DataBytesWritten bigint         NULL,
        IoStallMs        bigint         NULL,
        Note             nvarchar(1000) NULL
    );
GO

/* What is masked in the collected data before it is sent (issue #76), apart from IncludeQueryText:
   0 = nothing; 1 = literals: string and binary literals in query text and predicates; 2 = literals and
   identities: also statistics histogram values, comments and server names. Numbers are not masked.
   WITH VALUES gives existing installs the default too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'MaskLevel') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        MaskLevel tinyint NOT NULL CONSTRAINT DF_AIIndexTuner_Config_MaskLevel DEFAULT (1) WITH VALUES
                                   CONSTRAINT CK_AIIndexTuner_Config_MaskLevel CHECK (MaskLevel IN (0, 1, 2));
GO

/* Step logging (issue #38): sp_AIIndexTuner @Logging, NULL = this default. On by default, since a
   run writes only about 30 small rows. WITH VALUES gives existing installs the default too. */
IF COL_LENGTH(N'AIIndexTuner.Config', N'EnableLogging') IS NULL
    ALTER TABLE AIIndexTuner.Config ADD
        EnableLogging bit NOT NULL CONSTRAINT DF_AIIndexTuner_Config_Logging DEFAULT (1) WITH VALUES;
GO

/* One row per step of a run: each collector section, the AI request and the wait for its answer,
   and each recommendation applied. A row is written when its step starts and completed when it
   ends, each in its own autocommit statement, so another session can see the step running now:
   the row with EndTime NULL. RunId is NULL for @CollectOnly = 1, which creates no run. */
IF OBJECT_ID(N'AIIndexTuner.RunLog', N'U') IS NULL
BEGIN
    CREATE TABLE AIIndexTuner.RunLog
    (
        RunLogId    int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_AIIndexTuner_RunLog PRIMARY KEY,
        RunId       int             NULL CONSTRAINT FK_AIIndexTuner_RunLog_Run REFERENCES AIIndexTuner.Run (RunId),
        Collector   nvarchar(128)   NOT NULL,   -- the section name as in the payload, or AI request, AI response, Apply ...
        StartTime   datetime2(3)    NOT NULL,
        EndTime     datetime2(3)    NULL,       -- NULL while the step runs
        ElapsedMs   int             NULL,
        Chars       int             NULL,       -- characters the section added to the payload; for the AI steps, of the request and of the answer
        Message     nvarchar(4000)  NULL        -- AI response: polls and status so far; a failed step: the error
    );

    CREATE INDEX IX_AIIndexTuner_RunLog_Run ON AIIndexTuner.RunLog (RunId, RunLogId);
END;
GO

IF OBJECT_ID(N'AIIndexTuner.Recommendation', N'U') IS NULL
BEGIN
    CREATE TABLE AIIndexTuner.Recommendation
    (
        RecommendationId    int IDENTITY(1, 1) NOT NULL CONSTRAINT PK_AIIndexTuner_Recommendation PRIMARY KEY,
        RunId               int             NOT NULL CONSTRAINT FK_AIIndexTuner_Recommendation_Run
                                                     REFERENCES AIIndexTuner.Run (RunId),
        Priority            int             NULL,
        Category            varchar(30)     NOT NULL,
        Title               nvarchar(400)   NULL,
        SchemaName          sysname         NULL,
        TableName           sysname         NULL,
        IndexName           sysname         NULL,
        KeyColumns          nvarchar(max)   NULL,   -- JSON array of {column, descending}
        IncludeColumns      nvarchar(max)   NULL,   -- JSON array of column names
        FilterPredicate     nvarchar(4000)  NULL,
        IsUnique            bit             NULL,
        [FillFactor]        tinyint         NULL,
        DataCompression     varchar(10)     NULL,
        EstimatedSizeMB     decimal(18, 2)  NULL,
        Confidence          varchar(10)     NULL,
        Rationale           nvarchar(max)   NULL,
        BenefitingQueries   nvarchar(max)   NULL,   -- JSON array
        Script              nvarchar(max)   NULL,   -- the model's script: for review only, never executed
        Status              varchar(20)     NOT NULL CONSTRAINT DF_AIIndexTuner_Recommendation_Status DEFAULT ('Recommended'),
        StatusReason        nvarchar(4000)  NULL,
        AppliedDDL          nvarchar(max)   NULL,   -- the DDL the proc built and ran
        AppliedAt           datetime2(0)    NULL,
        AppliedBy           sysname         NULL
    );

    CREATE INDEX IX_AIIndexTuner_Recommendation_Run ON AIIndexTuner.Recommendation (RunId, Priority);
END;
GO

IF COL_LENGTH(N'AIIndexTuner.Recommendation', N'IndexType') IS NULL
    ALTER TABLE AIIndexTuner.Recommendation ADD
        IndexType varchar(30)   NULL,   -- CreateIndex: NONCLUSTERED, NONCLUSTERED COLUMNSTORE or CLUSTERED COLUMNSTORE
        UndoDDL   nvarchar(max) NULL;   -- reverses AppliedDDL: the DROP for a created index, the CREATE for a dropped one
GO

IF COL_LENGTH(N'AIIndexTuner.Recommendation', N'PriorityLevel') IS NULL
    ALTER TABLE AIIndexTuner.Recommendation ADD
        PriorityLevel varchar(10) NULL;   -- High, Medium or Low; Priority is the rank within the run (1 = most important)
GO

IF COL_LENGTH(N'AIIndexTuner.Recommendation', N'ReplacesIndex') IS NULL
    ALTER TABLE AIIndexTuner.Recommendation ADD
        ReplacesIndex sysname NULL;   -- ConsolidateIndex: the existing nonclustered index a widening rebuilds, under its own name
GO

IF COL_LENGTH(N'AIIndexTuner.Recommendation', N'ScriptWarning') IS NULL
    ALTER TABLE AIIndexTuner.Recommendation ADD
        ScriptWarning nvarchar(4000) NULL;   -- set when Script targets another table than SchemaName.TableName (issue #41)
GO

IF COL_LENGTH(N'AIIndexTuner.Run', N'Version') IS NULL
    ALTER TABLE AIIndexTuner.Run ADD
        Version varchar(32) NULL;   -- AIIndexTuner.fn_Version() of the build that made the run (issue #53)
GO

/* The version of the installed build (issue #53). build.ps1 replaces the placeholder with the
   contents of VERSION; installing from src/ directly returns the placeholder. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_Version()
RETURNS varchar(32)
AS
BEGIN
    RETURN '__AIINDEXTUNER_VERSION__';
END;
GO

/* ===== Helpers ===== */

/* Ends the open step, if any, and starts @Step, if given; @Step NULL only ends. Chars is the growth
   of @Data (or @Chars when no @Data) over the step, so contiguous steps add up to the payload length.
   The caller keeps @LogId and @CharsAtStart between calls. Does nothing when @Logging is not 1. */
CREATE OR ALTER PROCEDURE AIIndexTuner.usp_LogStep
    @Logging      bit,
    @RunId        int,
    @Step         nvarchar(128),
    @Data         nvarchar(max) = NULL,
    @Chars        int = NULL,
    @LogId        int = NULL OUTPUT,
    @CharsAtStart int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    IF ISNULL(@Logging, 0) = 0 RETURN;

    DECLARE @Now datetime2(3) = SYSDATETIME(), @Len int = COALESCE(LEN(@Data), @Chars);

    IF @LogId IS NOT NULL
        UPDATE AIIndexTuner.RunLog
        SET EndTime = @Now, ElapsedMs = DATEDIFF(MILLISECOND, StartTime, @Now), Chars = @Len - @CharsAtStart
        WHERE RunLogId = @LogId;
    SET @LogId = NULL;

    IF @Step IS NOT NULL
    BEGIN
        INSERT AIIndexTuner.RunLog (RunId, Collector, StartTime) VALUES (@RunId, @Step, @Now);
        SELECT @LogId = SCOPE_IDENTITY(), @CharsAtStart = @Len;
    END;
END;
GO

/* Records one row in AIIndexTuner.WorkloadSnapshot (issue #72). Needs VIEW SERVER STATE (VIEW DATABASE
   STATE in Azure SQL Database); a counter it cannot read is left NULL and the reason kept in Note. */
CREATE OR ALTER PROCEDURE AIIndexTuner.usp_CaptureSnapshot
    @RunId      int = NULL,
    @SnapshotId int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Start datetime2(0), @Execs bigint, @CpuMs bigint, @DurMs bigint, @Reads bigint, @Writes bigint, @Phys bigint,
            @BytesRead bigint, @BytesWritten bigint, @StallMs bigint, @Note nvarchar(1000) = N'';

    BEGIN TRY
        SELECT @Start = sqlserver_start_time FROM sys.dm_os_sys_info;
    END TRY
    BEGIN CATCH
        SET @Note += LEFT(N'Server start time: ' + ERROR_MESSAGE(), 300) + N' ';
    END CATCH;

    BEGIN TRY
        SELECT @Execs = ISNULL(SUM(qs.execution_count), 0),
               @CpuMs = ISNULL(SUM(qs.total_worker_time), 0) / 1000,
               @DurMs = ISNULL(SUM(qs.total_elapsed_time), 0) / 1000,
               @Reads = ISNULL(SUM(qs.total_logical_reads), 0),
               @Writes = ISNULL(SUM(qs.total_logical_writes), 0),
               @Phys = ISNULL(SUM(qs.total_physical_reads), 0)
        FROM sys.dm_exec_query_stats AS qs
        CROSS APPLY (SELECT CAST(pa.value AS int) AS dbid FROM sys.dm_exec_plan_attributes(qs.plan_handle) AS pa WHERE pa.attribute = N'dbid') AS pdb
        WHERE pdb.dbid = DB_ID();
    END TRY
    BEGIN CATCH
        SELECT @Execs = NULL, @CpuMs = NULL, @DurMs = NULL, @Reads = NULL, @Writes = NULL, @Phys = NULL;
        SET @Note += LEFT(N'Query stats: ' + ERROR_MESSAGE(), 300) + N' ';
    END CATCH;

    BEGIN TRY
        SELECT @BytesRead = SUM(num_of_bytes_read), @BytesWritten = SUM(num_of_bytes_written), @StallMs = SUM(io_stall)
        FROM sys.dm_io_virtual_file_stats(DB_ID(), NULL);
    END TRY
    BEGIN CATCH
        SET @Note += LEFT(N'File stats: ' + ERROR_MESSAGE(), 300);
    END CATCH;

    INSERT AIIndexTuner.WorkloadSnapshot (RunId, ServerStartTime, Executions, CpuMs, DurationMs, LogicalReads, LogicalWrites, PhysicalReads,
                                          DataBytesRead, DataBytesWritten, IoStallMs, Note)
    VALUES (@RunId, @Start, @Execs, @CpuMs, @DurMs, @Reads, @Writes, @Phys, @BytesRead, @BytesWritten, @StallMs, NULLIF(RTRIM(@Note), N''));
    SET @SnapshotId = SCOPE_IDENTITY();
END;
GO

/* A High, Medium or Low level as a number to compare: 3, 2 or 1. NULL for anything else.
   Upper-cased under a fixed collation: under a Turkish database collation the capital of i is İ,
   so UPPER('medium') would not be MEDIUM. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_LevelRank(@Level varchar(10))
RETURNS tinyint
AS
BEGIN
    RETURN CASE UPPER(LTRIM(RTRIM(@Level)) COLLATE Latin1_General_100_BIN2) WHEN 'HIGH' THEN 3 WHEN 'MEDIUM' THEN 2 WHEN 'LOW' THEN 1 END;
END;
GO

/* Issue #41: a warning when the model's Script targets a different table than the recommendation's
   SchemaName and TableName, NULL otherwise. Script is never run by this tool, but a person may copy
   it, and a script that names another table either fails or changes the wrong table.
   The targets are the objects after ALTER TABLE, UPDATE STATISTICS, and INDEX or STATISTICS
   <name> ON (CREATE / DROP [IF EXISTS] / ALTER INDEX, CREATE STATISTICS), read from a token scan
   that skips comments and string literals. A script with no target (sp_query_store_unforce_plan,
   ALTER DATABASE) or with more than one distinct target table is left unchecked. A one-part name
   is compared by table only. Keywords are upper-cased under a fixed collation (see fn_LevelRank);
   names are compared under the database's collation, as SQL Server resolves them. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_ScriptTargetWarning(@Script nvarchar(max), @SchemaName sysname, @TableName sysname)
RETURNS nvarchar(4000)
AS
BEGIN
    IF @Script IS NULL OR NULLIF(@TableName, N'') IS NULL RETURN NULL;

    DECLARE @Tokens TABLE (Pos int IDENTITY(1, 1) PRIMARY KEY, Raw nvarchar(4000) NOT NULL, Up nvarchar(4000) NOT NULL);
    DECLARE @n bigint = DATALENGTH(@Script) / 2, @i bigint = 1, @j bigint, @c nchar(1), @Close nchar(1),
            @Delims nvarchar(40) = N' .,;()[]"''=+-*/<>!%&|^~' + NCHAR(9) + NCHAR(10) + NCHAR(13);

    -- 1. Tokens: words, delimited identifiers ([x], "x") and single punctuation characters.
    WHILE @i <= @n
    BEGIN
        SET @c = SUBSTRING(@Script, @i, 1);
        IF CHARINDEX(@c COLLATE Latin1_General_100_BIN2, N' ' + NCHAR(9) + NCHAR(10) + NCHAR(13)) > 0
            SET @i += 1;
        ELSE IF @c = N'-' COLLATE Latin1_General_100_BIN2 AND SUBSTRING(@Script, @i + 1, 1) = N'-' COLLATE Latin1_General_100_BIN2
        BEGIN
            SET @j = CHARINDEX(NCHAR(10) COLLATE Latin1_General_100_BIN2, @Script, @i);
            SET @i = CASE WHEN @j = 0 THEN @n + 1 ELSE @j + 1 END;
        END
        ELSE IF @c = N'/' COLLATE Latin1_General_100_BIN2 AND SUBSTRING(@Script, @i + 1, 1) = N'*' COLLATE Latin1_General_100_BIN2
        BEGIN
            SET @j = CHARINDEX(N'*/' COLLATE Latin1_General_100_BIN2, @Script, @i + 2);
            SET @i = CASE WHEN @j = 0 THEN @n + 1 ELSE @j + 2 END;
        END
        ELSE IF CHARINDEX(@c COLLATE Latin1_General_100_BIN2, N'''["') > 0
        BEGIN
            -- A string literal (skipped) or a delimited identifier (kept). A doubled closing character
            -- is part of it. An unterminated one runs to the end of the script.
            SET @Close = CASE WHEN @c = N'[' COLLATE Latin1_General_100_BIN2 THEN N']' ELSE @c END;
            SET @j = @i + 1;
            WHILE 1 = 1
            BEGIN
                SET @j = CHARINDEX(@Close COLLATE Latin1_General_100_BIN2, @Script, @j);
                IF @j = 0 OR SUBSTRING(@Script, @j + 1, 1) <> @Close COLLATE Latin1_General_100_BIN2 BREAK;
                SET @j += 2;
            END;
            IF @j = 0 SET @j = @n;
            IF @c <> N'''' COLLATE Latin1_General_100_BIN2
                INSERT @Tokens (Raw, Up) VALUES (LEFT(SUBSTRING(@Script, @i, @j - @i + 1), 4000), N'');
            SET @i = @j + 1;
        END
        ELSE IF CHARINDEX(@c COLLATE Latin1_General_100_BIN2, @Delims) > 0
        BEGIN
            INSERT @Tokens (Raw, Up) VALUES (@c, @c);
            SET @i += 1;
        END
        ELSE
        BEGIN
            SET @j = @i;
            WHILE @j < @n AND CHARINDEX(SUBSTRING(@Script, @j + 1, 1) COLLATE Latin1_General_100_BIN2, @Delims) = 0
                SET @j += 1;
            INSERT @Tokens (Raw, Up)
            SELECT w, UPPER(w COLLATE Latin1_General_100_BIN2) FROM (SELECT LEFT(SUBSTRING(@Script, @i, @j - @i + 1), 4000) AS w) AS x;
            SET @i = @j + 1;
        END;
    END;

    -- 2. Where each target name starts.
    DECLARE @Starts TABLE (Pos int PRIMARY KEY);
    INSERT @Starts (Pos)
    SELECT b.Pos + 1
    FROM @Tokens AS a INNER JOIN @Tokens AS b ON b.Pos = a.Pos + 1
    WHERE (a.Up = N'ALTER' AND b.Up = N'TABLE') OR (a.Up = N'UPDATE' AND b.Up = N'STATISTICS')
    UNION
    SELECT nm.Pos + 2
    FROM @Tokens AS k
    CROSS APPLY (SELECT CASE WHEN EXISTS (SELECT 1 FROM @Tokens AS f INNER JOIN @Tokens AS e ON e.Pos = f.Pos + 1
                                          WHERE f.Pos = k.Pos + 1 AND f.Up = N'IF' AND e.Up = N'EXISTS')
                             THEN k.Pos + 3 ELSE k.Pos + 1 END AS Pos) AS nm
    INNER JOIN @Tokens AS o ON o.Pos = nm.Pos + 1 AND o.Up = N'ON'
    WHERE k.Up IN (N'INDEX', N'STATISTICS');

    -- 3. The names, joined across '.' and parsed with PARSENAME (up to four parts; "db..t" has no schema).
    DECLARE @Targets TABLE (SchemaName sysname NULL, TableName sysname NOT NULL);
    DECLARE @p int = (SELECT MIN(Pos) FROM @Starts), @q int, @Name nvarchar(4000), @Next nvarchar(4000);
    WHILE @p IS NOT NULL
    BEGIN
        SELECT @Name = Raw, @q = @p FROM @Tokens WHERE Pos = @p;
        IF @@ROWCOUNT = 0 SET @Name = NULL;
        WHILE @Name IS NOT NULL AND EXISTS (SELECT 1 FROM @Tokens WHERE Pos = @q + 1 AND Raw = N'.' COLLATE Latin1_General_100_BIN2)
        BEGIN
            SET @Next = (SELECT Raw FROM @Tokens WHERE Pos = @q + 2);
            IF @Next IS NULL BREAK;
            IF @Next = N'.' COLLATE Latin1_General_100_BIN2
                SELECT @Name += N'.', @q += 1;
            ELSE
                SELECT @Name += N'.' + @Next, @q += 2;
        END;
        -- A name, not punctuation, a temporary table or a table variable; PARSENAME takes at most 128 characters.
        IF @Name IS NOT NULL AND LEN(@Name) <= 128
           AND (CHARINDEX(LEFT(@Name, 1) COLLATE Latin1_General_100_BIN2, N'["') > 0
                OR CHARINDEX(LEFT(@Name, 1) COLLATE Latin1_General_100_BIN2, @Delims + N'#@') = 0)
           AND PARSENAME(@Name, 1) IS NOT NULL
           AND LEFT(PARSENAME(@Name, 1), 1) NOT IN (N'#', N'@')
            INSERT @Targets (SchemaName, TableName) VALUES (PARSENAME(@Name, 2), PARSENAME(@Name, 1));
        SET @p = (SELECT MIN(Pos) FROM @Starts WHERE Pos > @p);
    END;

    -- 4. One target table, compared with the recommendation's.
    IF NOT EXISTS (SELECT 1 FROM @Targets)
       OR (SELECT COUNT(DISTINCT TableName) FROM @Targets) > 1
       OR (SELECT COUNT(DISTINCT SchemaName) FROM @Targets) > 1
        RETURN NULL;
    DECLARE @TargetSchema sysname = (SELECT MAX(SchemaName) FROM @Targets), @TargetTable sysname = (SELECT MAX(TableName) FROM @Targets);
    IF @TargetTable = @TableName AND (@TargetSchema IS NULL OR NULLIF(@SchemaName, N'') IS NULL OR @TargetSchema = @SchemaName)
        RETURN NULL;
    RETURN LEFT(CONCAT(N'The script targets ', QUOTENAME(@TargetSchema) + N'.', QUOTENAME(@TargetTable),
                       N', not ', QUOTENAME(NULLIF(@SchemaName, N'')) + N'.', QUOTENAME(@TableName),
                       N', the table this recommendation names. Correct it before running it by hand. CREATE mode and sp_AIIndexTuner_Apply build their own DDL from the recommendation''s fields and never run the script.'), 4000);
END;
GO

/* Uptime in the largest sensible unit: "3.2 days", "5.5 hours" or "40 minutes" (as FormatUptime in the desktop collector). */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_FormatUptime(@Minutes int)
RETURNS nvarchar(40)
AS
BEGIN
    SET @Minutes = CASE WHEN @Minutes < 0 THEN 0 ELSE @Minutes END;
    RETURN CASE
        WHEN @Minutes >= 2 * 24 * 60 THEN CONCAT(CAST(ROUND(@Minutes / 1440.0, 1) AS decimal(10, 1)), N' days')
        WHEN @Minutes >= 120 THEN CONCAT(CAST(ROUND(@Minutes / 60.0, 1) AS decimal(10, 1)), N' hours')
        WHEN @Minutes = 1 THEN N'1 minute'
        ELSE CONCAT(@Minutes, N' minutes')
    END;
END;
GO

/* Query text on one line: CR/LF to spaces, runs of spaces collapsed, trimmed, cut to @MaxChars (as CleanAndTruncate). */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_CleanText(@Text nvarchar(max), @MaxChars int)
RETURNS nvarchar(max)
AS
BEGIN
    IF @Text IS NULL RETURN NULL;
    SET @Text = REPLACE(REPLACE(REPLACE(@Text, NCHAR(13), N' '), NCHAR(10), N' '), NCHAR(9), N' ');
    WHILE CHARINDEX(N'  ', @Text) > 0
        SET @Text = REPLACE(@Text, N'  ', N' ');
    SET @Text = LTRIM(RTRIM(@Text));
    RETURN CASE WHEN LEN(@Text) > @MaxChars THEN LEFT(@Text, @MaxChars) + N'...' ELSE @Text END;
END;
GO

/* Text with each server name in @Hosts, a JSON array of {"name", "token"}, replaced by its token, such
   as <host2> for a linked server in a four-part name. Whole names only, in any case. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_MaskHosts(@Text nvarchar(max), @Hosts nvarchar(max))
RETURNS nvarchar(max)
AS
BEGIN
    DECLARE @Name nvarchar(4000), @Token nvarchar(30), @NameLen int, @Found int, @Around nvarchar(2);
    -- Longest first, so SQL01\PROD is replaced before SQL01.
    DECLARE host_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT UPPER(name COLLATE Latin1_General_100_BIN2), token
        FROM OPENJSON(@Hosts) WITH (name nvarchar(4000), token nvarchar(30))
        ORDER BY LEN(name) DESC, name;
    OPEN host_cur;
    FETCH NEXT FROM host_cur INTO @Name, @Token;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @NameLen = DATALENGTH(@Name) / 2;
        SET @Found = CHARINDEX(@Name COLLATE Latin1_General_100_BIN2, UPPER(@Text COLLATE Latin1_General_100_BIN2));
        WHILE @Found > 0 AND @NameLen > 0
        BEGIN
            SET @Around = SUBSTRING((N' ' + @Text) COLLATE Latin1_General_100_BIN2, @Found, 1)
                        + SUBSTRING((@Text + N' ') COLLATE Latin1_General_100_BIN2, @Found + @NameLen, 1);
            -- Not part of a longer name, and not a token already there.
            IF @Around COLLATE Latin1_General_100_BIN2 NOT LIKE N'%[A-Za-z0-9_@#$]%' AND @Around COLLATE Latin1_General_100_BIN2 <> N'<>'
            BEGIN
                SET @Text = STUFF(@Text COLLATE Latin1_General_100_BIN2, @Found, @NameLen, @Token);
                SET @Found += DATALENGTH(@Token) / 2;
            END;
            ELSE
                SET @Found += 1;
            SET @Found = CHARINDEX(@Name COLLATE Latin1_General_100_BIN2, UPPER(@Text COLLATE Latin1_General_100_BIN2), @Found);
        END;
        FETCH NEXT FROM host_cur INTO @Name, @Token;
    END;
    CLOSE host_cur;
    DEALLOCATE host_cur;
    RETURN @Text;
END;
GO

/* T-SQL text split into what is sent and the literals to mask (issue #76), in order of seq:
     T  text to send: code, the quotes and N prefix of a string, its leading and trailing %, numbers
     S  the content of a string literal, its quotes still doubled
     B  a binary literal, 0x included
   Numbers are text: without them the model cannot judge a range or recommend a filtered index.
   @RemoveComments = 1 leaves comments out (MaskLevel 2). Otherwise they are kept, and quoted values in
   them are S rows too; @InComment = 1 is for the function's own call on a comment, where an apostrophe
   after a letter (don't) starts nothing.
   @QuotedIdentifier = 1 says the text ran with QUOTED_IDENTIFIER ON. Otherwise "x" may be a string, so it
   is taken as one. A literal cut off by a size limit runs to the end. Split the text before cleaning it:
   fn_CleanText removes the line breaks that end -- comments. Positions are counted under a binary
   collation, whatever the database's. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_SplitLiterals(@Text nvarchar(max), @QuotedIdentifier bit, @RemoveComments bit, @InComment bit)
RETURNS @Parts TABLE (seq int IDENTITY(1, 1) PRIMARY KEY, kind char(1) NOT NULL, part nvarchar(max) NOT NULL)
AS
BEGIN
    DECLARE @Len int = DATALENGTH(@Text) / 2, @Pos int = 1, @Next int, @End int, @Found int, @Depth int, @Closed bit, @Close nchar(1),
            @Out nvarchar(max) = N'', @Pair nvarchar(2), @Char nchar(1), @Before nvarchar(2), @Body nvarchar(max), @Lead bit, @Trail bit,
            -- The characters that can start a literal, a quoted identifier or a comment.
            @Starts nvarchar(20) = CASE WHEN @InComment = 1 THEN N'%[''0]%' ELSE N'%[-''"[/0]%' END;

    WHILE @Pos <= @Len
    BEGIN
        SET @Next = PATINDEX(@Starts, SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @Len) COLLATE Latin1_General_100_BIN2);
        IF @Next = 0
        BEGIN
            SET @Out += SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @Len);
            BREAK;
        END;
        SET @Out += SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @Next - 1);
        SET @Pos += @Next - 1;
        SET @Pair = SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, 2);
        SET @Char = SUBSTRING(@Pair COLLATE Latin1_General_100_BIN2, 1, 1);
        -- The two characters before this one, spaces at the start of the text.
        SET @Before = SUBSTRING((N'  ' + @Text) COLLATE Latin1_General_100_BIN2, @Pos, 2);

        IF @Char COLLATE Latin1_General_100_BIN2 IN (N'''', N'"', N'[')
           AND NOT (@InComment = 1 AND @Before COLLATE Latin1_General_100_BIN2 LIKE N'%[A-Za-z0-9_]'
                    AND @Before COLLATE Latin1_General_100_BIN2 NOT LIKE N'[^A-Za-z0-9_][Nn]')
        BEGIN
            -- To the closing character, where a doubled one stands for itself.
            SELECT @Close = CASE WHEN @Char = N'[' THEN N']' ELSE @Char END, @End = @Pos + 1, @Closed = 0;
            WHILE @Closed = 0
            BEGIN
                SET @Found = CHARINDEX(@Close COLLATE Latin1_General_100_BIN2, @Text COLLATE Latin1_General_100_BIN2, @End);
                IF @Found = 0 BEGIN SET @End = @Len + 1; BREAK; END;
                IF SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Found + 1, 1) = @Close
                    SET @End = @Found + 2;
                ELSE
                    SELECT @End = @Found, @Closed = 1;
            END;

            IF @Char = N'[' OR (@Char = N'"' AND @QuotedIdentifier = 1)
                SET @Out += SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @End - @Pos + 1);
            ELSE
            BEGIN
                SET @Body = SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos + 1, @End - @Pos - 1);
                -- "it's" and 'it''s' are the same value, written as the second, so that it can be put back in single quotes.
                IF @Char = N'"' SET @Body = REPLACE(REPLACE(@Body COLLATE Latin1_General_100_BIN2, N'""', N'"'), N'''', N'''''');
                -- A leading % decides whether LIKE can seek, so the wildcards at the ends stay.
                SET @Lead = CASE WHEN LEFT(@Body, 1) COLLATE Latin1_General_100_BIN2 = N'%' THEN 1 ELSE 0 END;
                IF @Lead = 1 SET @Body = SUBSTRING(@Body COLLATE Latin1_General_100_BIN2, 2, @Len);
                SET @Trail = CASE WHEN @Closed = 1 AND RIGHT(@Body, 1) COLLATE Latin1_General_100_BIN2 = N'%' THEN 1 ELSE 0 END;
                IF @Trail = 1 SET @Body = SUBSTRING(@Body COLLATE Latin1_General_100_BIN2, 1, DATALENGTH(@Body) / 2 - 1);
                SET @Out += N'''' + CASE WHEN @Lead = 1 THEN N'%' ELSE N'' END;
                IF DATALENGTH(@Body) > 0
                BEGIN
                    INSERT @Parts (kind, part) VALUES ('T', @Out), ('S', @Body);
                    SET @Out = N'';
                END;
                SET @Out += CASE WHEN @Trail = 1 THEN N'%' ELSE N'' END + N'''';
            END;
            SET @Pos = @End + 1;
        END;
        ELSE IF @InComment = 0 AND @Pair COLLATE Latin1_General_100_BIN2 IN (N'--', N'/*')
        BEGIN
            IF @Pair COLLATE Latin1_General_100_BIN2 = N'--'
            BEGIN
                -- To the line break, which is kept.
                SET @Found = PATINDEX(N'%[' + NCHAR(13) + NCHAR(10) + N']%', SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @Len) COLLATE Latin1_General_100_BIN2);
                SET @End = CASE WHEN @Found = 0 THEN @Len + 1 ELSE @Pos + @Found - 1 END;
            END;
            ELSE
            BEGIN
                -- To the matching end: block comments nest.
                SELECT @End = @Pos + 2, @Depth = 1;
                WHILE @Depth > 0 AND @End <= @Len
                BEGIN
                    SET @Found = CHARINDEX(N'*/' COLLATE Latin1_General_100_BIN2, @Text COLLATE Latin1_General_100_BIN2, @End);
                    SET @Next = CHARINDEX(N'/*' COLLATE Latin1_General_100_BIN2, @Text COLLATE Latin1_General_100_BIN2, @End);
                    IF @Found = 0 SET @End = @Len + 1;
                    ELSE IF @Next > 0 AND @Next < @Found SELECT @End = @Next + 2, @Depth += 1;
                    ELSE SELECT @End = @Found + 2, @Depth -= 1;
                END;
            END;

            IF @RemoveComments = 1
                SET @Out += N' ';
            ELSE
            BEGIN
                INSERT @Parts (kind, part) VALUES ('T', @Out);
                SET @Out = N'';
                -- An unclosed quote in a block comment must not take the end of the comment with it.
                SET @Body = SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @End - @Pos);
                SET @Closed = CASE WHEN @Pair = N'/*' AND @Depth = 0 THEN 1 ELSE 0 END;
                IF @Closed = 1 SET @Body = SUBSTRING(@Body COLLATE Latin1_General_100_BIN2, 1, DATALENGTH(@Body) / 2 - 2);
                INSERT @Parts (kind, part) SELECT kind, part FROM AIIndexTuner.fn_SplitLiterals(@Body, 0, 0, 1) ORDER BY seq;
                IF @Closed = 1 SET @Out = N'*/';
            END;
            SET @Pos = @End;
        END;
        ELSE IF @Pair COLLATE Latin1_General_100_BIN2 IN (N'0x', N'0X')
                AND @Before COLLATE Latin1_General_100_BIN2 NOT LIKE N'%[A-Za-z0-9_@#$]' AND UNICODE(RIGHT(@Before, 1)) < 128   -- not inside a name
        BEGIN
            SET @Found = PATINDEX(N'%[^0-9A-Fa-f]%', SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos + 2, @Len) COLLATE Latin1_General_100_BIN2);
            SET @End = CASE WHEN @Found = 0 THEN @Len + 1 ELSE @Pos + 1 + @Found END;
            INSERT @Parts (kind, part) VALUES ('T', @Out), ('B', SUBSTRING(@Text COLLATE Latin1_General_100_BIN2, @Pos, @End - @Pos));
            SET @Out = N'';
            SET @Pos = @End;
        END;
        ELSE
        BEGIN
            SET @Out += @Char;
            SET @Pos += 1;
        END;
    END;

    IF DATALENGTH(@Out) > 0 INSERT @Parts (kind, part) VALUES ('T', @Out);
    RETURN;
END;
GO

/* What the model is told about a masked value (issue #76): its type and length, never its content. A date
   keeps its layout, with d for each digit, so that conversions can be judged. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_DescribeLiteral(@Kind char(1), @Value nvarchar(max))
RETURNS nvarchar(200)
AS
BEGIN
    IF @Kind = 'B' RETURN CONCAT(N'binary, ', (DATALENGTH(@Value) / 2 - 1) / 2, N' bytes');
    SET @Value = REPLACE(@Value COLLATE Latin1_General_100_BIN2, N'''''', N'''');
    DECLARE @Chars nvarchar(40) = CONCAT(DATALENGTH(@Value) / 2, N' characters');
    RETURN CASE
        WHEN DATALENGTH(@Value) = 72 AND TRY_CONVERT(uniqueidentifier, @Value) IS NOT NULL THEN N'string, uniqueidentifier format'
        WHEN @Value COLLATE Latin1_General_100_BIN2 NOT LIKE N'%[^0-9]%' THEN N'string of digits only, ' + @Chars
        WHEN DATALENGTH(@Value) <= 80 AND @Value COLLATE Latin1_General_100_BIN2 LIKE N'%[0-9]%' AND @Value COLLATE Latin1_General_100_BIN2 NOT LIKE N'%[^-0-9/:. TZ+]%'
            THEN N'string, date or time layout ' + TRANSLATE(@Value COLLATE Latin1_General_100_BIN2, N'0123456789', N'dddddddddd')
        WHEN @Value COLLATE Latin1_General_100_BIN2 LIKE N'%[%_[]%' THEN N'string, ' + @Chars + N', with LIKE wildcard characters inside'
        ELSE N'string, ' + @Chars END;
END;
GO

/* Masks one property of each row in a JSON array of collected rows, before the array joins the payload
   (issue #76), then shortens it as the unmasked text would be. The property holds the raw text.
   Its first 4,000 characters are used; callers pass 4,001, so that longer text is known to be cut and
   gets a "...". The row's QuotedIdentifier (see fn_SplitLiterals) is read and removed.
   Each value becomes a token, #S1# for a string and #B2# for a binary value, the same one everywhere in
   the payload, so the model still sees which queries use the same value. The tokens are kept in the
   caller's #MaskMap. The values never leave the database: sp_AIIndexTuner puts them back in the answer. */
CREATE OR ALTER PROCEDURE AIIndexTuner.usp_MaskRows
    @Json      nvarchar(max) OUTPUT,
    @Property  nvarchar(60),
    @MaxChars  int,
    @Clean     bit,            -- 1 = fn_CleanText, 0 = the first @MaxChars characters
    @MaskLevel tinyint,
    @Hosts     nvarchar(max)   -- for fn_MaskHosts, or NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Json IS NULL RETURN;

    CREATE TABLE #Rows (row_no int PRIMARY KEY, row_json nvarchar(max) COLLATE DATABASE_DEFAULT, txt nvarchar(max) COLLATE DATABASE_DEFAULT, qi bit, was_cut bit);
    CREATE TABLE #Parts (row_no int, seq int, kind char(1) COLLATE DATABASE_DEFAULT, part nvarchar(max) COLLATE DATABASE_DEFAULT, value_hash binary(32), PRIMARY KEY (row_no, seq));

    INSERT #Rows (row_no, row_json, txt, qi, was_cut)
    SELECT CAST(r.[key] AS int), r.value, SUBSTRING(t.value COLLATE Latin1_General_100_BIN2, 1, 4000), CAST(JSON_VALUE(r.value, '$.QuotedIdentifier') AS bit),
           CASE WHEN DATALENGTH(t.value) > 8000 THEN 1 ELSE 0 END
    FROM OPENJSON(@Json) AS r
    OUTER APPLY (SELECT p.value FROM OPENJSON(r.value) AS p WHERE p.[key] = @Property COLLATE Latin1_General_BIN2) AS t;

    INSERT #Parts (row_no, seq, kind, part, value_hash)
    SELECT r.row_no, p.seq, p.kind, p.part, CASE WHEN p.kind <> 'T' THEN HASHBYTES('SHA2_256', p.part) END
    FROM #Rows AS r
    CROSS APPLY AIIndexTuner.fn_SplitLiterals(r.txt, r.qi, CASE WHEN @MaskLevel = 2 THEN 1 ELSE 0 END, 0) AS p;

    INSERT #MaskMap (kind, value_hash, value)
    SELECT n.kind, n.value_hash, n.part
    FROM (SELECT kind, value_hash, part, row_no, seq, ROW_NUMBER() OVER (PARTITION BY kind, value_hash ORDER BY row_no, seq) AS rn
          FROM #Parts WHERE kind <> 'T') AS n
    WHERE n.rn = 1 AND NOT EXISTS (SELECT 1 FROM #MaskMap AS m WHERE m.kind = n.kind AND m.value_hash = n.value_hash)
    ORDER BY n.row_no, n.seq;

    UPDATE r
    SET txt = x.masked + CASE WHEN r.was_cut = 1 THEN N'...' ELSE N'' END
    FROM #Rows AS r
    CROSS APPLY (SELECT STRING_AGG(CASE WHEN p.kind = 'T' THEN p.part ELSE CAST(m.token AS nvarchar(max)) END, N'') WITHIN GROUP (ORDER BY p.seq) AS masked
                 FROM #Parts AS p
                 LEFT JOIN #MaskMap AS m ON m.kind = p.kind AND m.value_hash = p.value_hash
                 WHERE p.row_no = r.row_no) AS x;
    IF @Hosts IS NOT NULL UPDATE #Rows SET txt = AIIndexTuner.fn_MaskHosts(txt, @Hosts);
    UPDATE #Rows SET txt = CASE WHEN @Clean = 1 THEN AIIndexTuner.fn_CleanText(txt, @MaxChars) ELSE LEFT(txt, @MaxChars) END;

    SELECT @Json = N'[' + STRING_AGG(JSON_MODIFY(JSON_MODIFY(row_json, N'$.' + @Property, txt), '$.QuotedIdentifier', NULL), N',') WITHIN GROUP (ORDER BY row_no) + N']'
    FROM #Rows;
END;
GO

/* A model's answer with its tokens replaced by the values they stand for (issue #76). @MaskMap is the JSON
   array of {"token", "value"} from usp_CollectData. The answer is JSON, so each value is escaped for it. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_RestoreMasked(@Answer nvarchar(max), @MaskMap nvarchar(max))
RETURNS nvarchar(max)
AS
BEGIN
    DECLARE @Token nvarchar(30), @Value nvarchar(max);
    DECLARE map_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT token, value FROM OPENJSON(@MaskMap) WITH (token nvarchar(30), value nvarchar(max));
    OPEN map_cur;
    FETCH NEXT FROM map_cur INTO @Token, @Value;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Answer = REPLACE(@Answer COLLATE Latin1_General_100_BIN2, @Token, STRING_ESCAPE(@Value, 'json'));
        FETCH NEXT FROM map_cur INTO @Token, @Value;
    END;
    CLOSE map_cur;
    DEALLOCATE map_cur;
    RETURN @Answer;
END;
GO

/* Whether a Query Store query was compiled with QUOTED_IDENTIFIER ON: its module's setting, or for a
   statement outside one, or a query variant, the session's (bit 64 of set_options). NULL when unknown. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_QueryQuotedIdentifier(@QueryId bigint)
RETURNS bit
AS
BEGIN
    RETURN (SELECT COALESCE(m.uses_quoted_identifier, CAST(CAST(cs.set_options AS bigint) & 64 AS bit))
            FROM sys.query_store_query AS q
            LEFT JOIN sys.query_context_settings AS cs ON cs.context_settings_id = q.context_settings_id
            LEFT JOIN sys.sql_modules AS m ON m.object_id = q.object_id
            WHERE q.query_id = @QueryId);
END;
GO

/* A literal made safe for LIKE ... ESCAPE N'\'. Plan XML object names are bracketed, and an
   unescaped '[' would open a character class. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_EscapeLike(@Value nvarchar(400))
RETURNS nvarchar(800)
AS
BEGIN
    RETURN REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@Value, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\['), N']', N'\]');
END;
GO

/* A column's declared type as it would be written in DDL: nvarchar(max), nvarchar(200),
   decimal(12, 2), datetime2(3), int. Lengths of nchar and nvarchar are in characters. */
CREATE OR ALTER FUNCTION AIIndexTuner.fn_ColumnType(@ObjectId int, @ColumnId int)
RETURNS nvarchar(200)
AS
BEGIN
    RETURN (
        SELECT CONCAT(t.name,
            CASE
                WHEN t.name IN (N'varchar', N'char', N'varbinary', N'binary')
                    THEN CONCAT(N'(', CASE WHEN c.max_length = -1 THEN N'max' ELSE CAST(c.max_length AS nvarchar(10)) END, N')')
                WHEN t.name IN (N'nvarchar', N'nchar')
                    THEN CONCAT(N'(', CASE WHEN c.max_length = -1 THEN N'max' ELSE CAST(c.max_length / 2 AS nvarchar(10)) END, N')')
                WHEN t.name IN (N'decimal', N'numeric')
                    THEN CONCAT(N'(', c.precision, N', ', c.scale, N')')
                WHEN t.name IN (N'datetime2', N'time', N'datetimeoffset')
                    THEN CONCAT(N'(', c.scale, N')')
                ELSE N''
            END)
        FROM sys.columns AS c
        INNER JOIN sys.types AS t ON t.user_type_id = c.user_type_id
        WHERE c.object_id = @ObjectId AND c.column_id = @ColumnId);
END;
GO
