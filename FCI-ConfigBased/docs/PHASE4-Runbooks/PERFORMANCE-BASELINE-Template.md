# Performance Baseline Report - SQL Server FCI

**Version:** 1.0
**Date:** [FILL IN: YYYY-MM-DD]
**Environment:** SQLCLUSTER01 Cluster (SQLFCI01 FCI)
**Author:** [FILL IN: Name]

---

## 1. Server Configuration

### 1.1 Hardware / VM Summary

```powershell
# Run on the active node
$fciName = "SQLFCI01"

# OS and hardware info
Write-Host "=== SERVER INFO ===" -ForegroundColor Cyan
[PSCustomObject]@{
    Hostname    = $env:COMPUTERNAME
    OS          = (Get-CimInstance Win32_OperatingSystem).Caption
    CPU         = (Get-CimInstance Win32_Processor).Name
    Cores       = (Get-CimInstance Win32_Processor).NumberOfCores
    LogicalProc = (Get-CimInstance Win32_ComputerSystem).NumberOfLogicalProcessors
    MemoryGB    = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
} | Format-List
```

**Recorded values:**

| Parameter | Value |
|-----------|-------|
| Active node | [FILL IN] |
| CPU | [FILL IN] |
| Cores | [FILL IN] |
| Logical processors | [FILL IN] |
| Physical memory (GB) | [FILL IN] |
| OS version | [FILL IN] |

### 1.2 SQL Server Configuration

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT
    SERVERPROPERTY('ProductVersion') AS [Version],
    SERVERPROPERTY('ProductLevel') AS [CU],
    SERVERPROPERTY('Edition') AS [Edition],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'max server memory (MB)') AS [MaxMemoryMB],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'max degree of parallelism') AS [MaxDOP],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'cost threshold for parallelism') AS [CostThreshold]
" | Format-List
```

**Recorded values:**

| Parameter | Value |
|-----------|-------|
| SQL Server version | [FILL IN] |
| CU level | [FILL IN] |
| Edition | [FILL IN] |
| Max Server Memory (MB) | [FILL IN] |
| MaxDOP | [FILL IN] |
| Cost Threshold | [FILL IN] |

---

## 2. CPU Metrics

### 2.1 SQL Server CPU Usage

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
-- Current CPU usage
SELECT
    (SELECT cpu_count FROM sys.dm_os_sys_info) AS [LogicalCPU],
    (SELECT sqlserver_start_time FROM sys.dm_os_sys_info) AS [SQLStart],
    record_id,
    SQLProcessUtilization AS [SQL_CPU_Percent],
    SystemIdle AS [System_Idle],
    100 - SystemIdle - SQLProcessUtilization AS [Other_CPU],
    DATEADD(ms, -1 * ((SELECT cpu_ticks/(cpu_ticks/ms_ticks) FROM sys.dm_os_sys_info) - [timestamp]), GETDATE()) AS [Timestamp]
FROM (
    SELECT
        record.value('(./Record/@id)[1]', 'int') AS record_id,
        record.value('(./Record/SchedulerMonitorEvent/SystemHealth/SystemIdle)[1]', 'int') AS SystemIdle,
        record.value('(./Record/SchedulerMonitorEvent/SystemHealth/ProcessUtilization)[1]', 'int') AS SQLProcessUtilization,
        [timestamp]
    FROM (
        SELECT [timestamp], CONVERT(xml, record) AS record
        FROM sys.dm_os_ring_buffers
        WHERE ring_buffer_type = N'RING_BUFFER_SCHEDULER_MONITOR'
        AND record LIKE '%<SystemHealth>%'
    ) AS x
) AS y
ORDER BY record_id DESC
" | Select-Object -First 10 | Format-Table
```

**Recorded values:**

| Timestamp | SQL CPU % | Other CPU % | Idle % |
|-----------|-----------|-------------|--------|
| [FILL IN] | | | |
| [FILL IN] | | | |
| [FILL IN] | | | |

---

## 3. Memory Metrics

### 3.1 SQL Server Memory

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
-- Memory summary
SELECT
    physical_memory_in_use_kb / 1024 AS [PhysicalUsedMB],
    locked_page_allocations_kb / 1024 AS [LockedPagesMB],
    large_page_allocations_kb / 1024 AS [LargePagesMB],
    total_virtual_address_space_kb / 1024 AS [VirtualMB],
    available_commit_limit_kb / 1024 AS [FreeCommitMB],
    page_fault_count AS [PageFaults]
FROM sys.dm_os_process_memory

-- Buffer pool usage by database
SELECT TOP 10
    CASE database_id
        WHEN 32767 THEN 'ResourceDB'
        ELSE DB_NAME(database_id)
    END AS [Database],
    COUNT(*) * 8 / 1024 AS [BufferPoolMB],
    COUNT(*) AS [Pages]
FROM sys.dm_os_buffer_descriptors
GROUP BY database_id
ORDER BY COUNT(*) DESC

-- Memory clerk statistics
SELECT TOP 10
    type AS [MemoryClerk],
    SUM(pages_kb) / 1024 AS [UsedMB]
FROM sys.dm_os_memory_clerks
GROUP BY type
ORDER BY SUM(pages_kb) DESC
"
```

**Recorded values:**

| Metric | Value |
|--------|-------|
| Physical memory usage (MB) | [FILL IN] |
| Total buffer pool size (MB) | [FILL IN] |
| Page Life Expectancy (PLE) | [FILL IN] |
| Page fault count | [FILL IN] |

### 3.2 Page Life Expectancy

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT
    object_name,
    counter_name,
    cntr_value AS [PLE_seconds],
    cntr_value / 60 AS [PLE_minutes]
FROM sys.dm_os_performance_counters
WHERE counter_name = 'Page life expectancy'
AND object_name LIKE '%Buffer Manager%'
"
```

> **Recommended value:** PLE > 300 seconds (5 minutes). If consistently lower, memory expansion is needed.

---

## 4. I/O Metrics

### 4.1 Disk Response Times by Database

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT
    DB_NAME(vfs.database_id) AS [Database],
    mf.physical_name AS [File],
    mf.type_desc AS [Type],
    vfs.num_of_reads AS [Reads],
    vfs.num_of_writes AS [Writes],
    CASE WHEN vfs.num_of_reads > 0
        THEN vfs.io_stall_read_ms / vfs.num_of_reads
        ELSE 0 END AS [AvgReadMs],
    CASE WHEN vfs.num_of_writes > 0
        THEN vfs.io_stall_write_ms / vfs.num_of_writes
        ELSE 0 END AS [AvgWriteMs],
    vfs.io_stall AS [TotalStallMs],
    CAST(vfs.size_on_disk_bytes / 1024.0 / 1024.0 AS DECIMAL(10,1)) AS [SizeMB]
FROM sys.dm_io_virtual_file_stats(NULL, NULL) vfs
JOIN sys.master_files mf ON vfs.database_id = mf.database_id AND vfs.file_id = mf.file_id
ORDER BY vfs.io_stall DESC
"
```

**Recorded values (top 5 slowest):**

| Database | File type | Avg read (ms) | Avg write (ms) |
|----------|-----------|---------------|----------------|
| [FILL IN] | | | |
| [FILL IN] | | | |
| [FILL IN] | | | |

> **Target values:** Read < 20ms, Write < 20ms. If consistently higher, storage tuning is needed.

### 4.2 Drive-Level I/O

```powershell
# Windows-level disk statistics
Get-Counter '\PhysicalDisk(*)\Avg. Disk sec/Read','\PhysicalDisk(*)\Avg. Disk sec/Write' -SampleInterval 5 -MaxSamples 3 |
    ForEach-Object { $_.CounterSamples } |
    Where-Object { $_.InstanceName -ne '_total' } |
    Format-Table Path, @{N='ValueMs';E={[math]::Round($_.CookedValue * 1000, 2)}}
```

---

## 5. Wait Statistics

### 5.1 Top Waits

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
-- Top 15 waits (benign waits filtered out)
SELECT TOP 15
    wait_type AS [WaitType],
    waiting_tasks_count AS [WaitingTasks],
    wait_time_ms / 1000.0 AS [TotalWaitSec],
    CASE WHEN waiting_tasks_count > 0
        THEN wait_time_ms / waiting_tasks_count
        ELSE 0 END AS [AvgWaitMs],
    signal_wait_time_ms / 1000.0 AS [SignalWaitSec],
    100.0 * wait_time_ms / SUM(wait_time_ms) OVER() AS [Percent]
FROM sys.dm_os_wait_stats
WHERE wait_type NOT IN (
    'CLR_SEMAPHORE','LAZYWRITER_SLEEP','RESOURCE_QUEUE','SQLTRACE_BUFFER_FLUSH',
    'SLEEP_TASK','SLEEP_SYSTEMTASK','WAITFOR','HADR_FILESTREAM_IOMGR_IOCOMPLETION',
    'CHECKPOINT_QUEUE','REQUEST_FOR_DEADLOCK_SEARCH','XE_TIMER_EVENT',
    'XE_DISPATCH_WAIT','FT_IFTS_SCHEDULER_IDLE_WAIT','LOGMGR_QUEUE',
    'ONDEMAND_TASK_QUEUE','BROKER_TO_FLUSH','BROKER_TASK_STOP',
    'CLR_MANUAL_EVENT','CLR_AUTO_EVENT','DISPATCHER_QUEUE_SEMAPHORE',
    'BROKER_RECEIVE_WAITFOR','PREEMPTIVE_XE_GETTARGETSTATE',
    'DIRTY_PAGE_POLL','BROKER_EVENTHANDLER','TRACEWRITE',
    'SP_SERVER_DIAGNOSTICS_SLEEP','SQLTRACE_INCREMENTAL_FLUSH_SLEEP',
    'WAIT_XTP_CKPT_CLOSE','XE_LIVE_TARGET_TVF'
)
AND waiting_tasks_count > 0
ORDER BY wait_time_ms DESC
"
```

**Recorded top 5 waits:**

| Wait type | Percent | Avg wait (ms) | Interpretation |
|-----------|---------|---------------|----------------|
| [FILL IN] | | | |
| [FILL IN] | | | |
| [FILL IN] | | | |
| [FILL IN] | | | |
| [FILL IN] | | | |

### 5.2 Wait Type Interpretation Table

| Wait type | Meaning | Action |
|-----------|---------|--------|
| CXPACKET / CXCONSUMER | Parallel query wait | Check MaxDOP setting |
| PAGEIOLATCH_SH/EX | I/O wait (slow disk) | Investigate storage performance |
| LCK_M_* | Lock contention | Look for blocking queries |
| WRITELOG | Transaction log write | Log disk performance |
| SOS_SCHEDULER_YIELD | CPU pressure | CPU expansion or query optimization |
| PAGELATCH_* | TempDB contention | Increase number of TempDB files |

---

## 6. Query Performance

### 6.1 Top 10 Slowest Queries

```powershell
Invoke-Sqlcmd -ServerInstance $fciName -Query "
SELECT TOP 10
    qs.total_elapsed_time / qs.execution_count / 1000 AS [AvgMs],
    qs.execution_count AS [Executions],
    qs.total_logical_reads / qs.execution_count AS [AvgLogReads],
    qs.total_physical_reads / qs.execution_count AS [AvgPhysReads],
    qs.total_worker_time / qs.execution_count / 1000 AS [AvgCPUMs],
    DB_NAME(st.dbid) AS [Database],
    LEFT(st.text, 200) AS [QuerySnippet]
FROM sys.dm_exec_query_stats qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) st
WHERE qs.execution_count > 10
ORDER BY qs.total_elapsed_time / qs.execution_count DESC
" | Format-Table -Wrap
```

---

## 7. Tuning Recommendations

To be filled in based on baseline measurement:

| # | Area | Current value | Recommendation | Priority |
|---|------|---------------|----------------|----------|
| 1 | Max Server Memory | [FILL IN] MB | | |
| 2 | MaxDOP | [FILL IN] | | |
| 3 | Cost Threshold | [FILL IN] | | |
| 4 | TempDB files | [FILL IN] count | | |
| 5 | I/O latency | [FILL IN] ms | | |
| 6 | PLE | [FILL IN] sec | | |

---

## 8. Baseline Comparison

This section is to be filled in during subsequent measurements:

| Metric | Baseline ([DATE]) | Current ([DATE]) | Change |
|--------|-------------------|------------------|--------|
| SQL CPU % (avg) | | | |
| Buffer Pool (MB) | | | |
| PLE (sec) | | | |
| Avg I/O latency (ms) | | | |
| Top wait type | | | |
| Active sessions | | | |
