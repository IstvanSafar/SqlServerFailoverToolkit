# CRITICAL: Page File Disabled – SQL Server Fails to Start

**Detection date:** 2025-12-20
**Environment:** LAB environment
**Diagnostic time:** ~2 hours

---

## Symptoms

### 1. SQL Server cluster group gets stuck in "Pending" or "OnlinePending" state

```powershell
Get-ClusterGroup "SQL Server (MSSQLSERVER)"

Name                     State      OwnerNode
----                     -----      ---------
SQL Server (MSSQLSERVER) Pending    SQLNODE01
```

### 2. SQL Server service enters a restart loop
- Service starts, runs for 1–2 minutes, then stops
- Automatically restarts
- Loop repeats indefinitely

### 3. ERRORLOG shows memory-related errors

```
2025-12-20 22:27:11.76 spid22s  SQL Server is now ready for client connections.
2025-12-20 22:28:37.53 spid9s   SQL Server is terminating in response to 'stop' request.
2025-12-20 22:28:48.69 Server   Failed to commit page exclusion bitmap.
2025-12-20 22:28:48.69 Server   Failed to commit page exclusion bitmap.
... (repeats 12 times)
```

### 4. Cannot connect to SQL Server
- Management Studio: connection timeout
- sqlcmd: cannot connect
- SQL appears to start but does not accept connections

---

## Root Cause

**The page file was set to 0 (disabled) by the `02-InitializeLocalDisks.ps1` script!**

### Why does this cause issues with SQL Server?

1. SQL Server requires a page file
   - Even when sufficient physical RAM is available
   - Windows uses the page file for virtual memory commits
   - SQL allocates large memory regions on startup (TempDB, buffer pool)

2. Without a page file
   - Windows cannot allocate virtual memory
   - SQL startup fails
   - Cluster detects a 3-minute startup timeout
   - Cluster terminates the SQL process
   - Automatic retry → restart loop

3. The error message is misleading
   - "Failed to commit page exclusion bitmap" looks like an internal SQL error
   - It is actually a Windows memory allocation issue
   - The real cause: no page file

---

## Diagnostics

### Check page file state

```powershell
Get-WmiObject -Query "SELECT * FROM Win32_PageFileSetting"
```

```powershell
Get-WmiObject Win32_PageFileUsage
```

```powershell
SystemPropertiesAdvanced.exe
```

### Check ERRORLOG

```powershell
$errorlog = "C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG"
Get-Content $errorlog | Select-String "page exclusion bitmap"
```

---

## SOLUTION: Enable the Page File

### Quick fix (LAB)

```powershell
$cs = Get-WmiObject Win32_ComputerSystem -EnableAllPrivileges
$cs.AutomaticManagedPagefile = $True
$cs.Put()

Restart-Computer -Force
```

```powershell
Start-ClusterGroup "SQL Server (MSSQLSERVER)"
```

---

### Permanent fix (fixed size)

```powershell
$cs = Get-WmiObject Win32_ComputerSystem -EnableAllPrivileges
$cs.AutomaticManagedPagefile = $False
$cs.Put()

$pf = Get-WmiObject -Class Win32_PageFileSetting -List
$pf.Create("C:\pagefile.sys", 16384, 32768)

Restart-Computer -Force
```

---

### GUI method

1. `SystemPropertiesAdvanced.exe`
2. Performance → Settings → Advanced → Virtual Memory
3. Uncheck automatic management
4. Select C: drive
5. System managed size
   or
   Custom: 16384 / 32768 MB
6. OK → Restart

---

## Prevention

**CRITICAL:**
The `02-InitializeLocalDisks.ps1` script has been updated and no longer modifies page file settings.

### Old behavior (removed)
- Set the page file based on config.ini
- `PageFileType=None` → page file disabled
- SQL Server would not start

### New, safe behavior
- Script skips page file configuration
- Windows default settings are preserved
- Page file management is the responsibility of the infrastructure team

Never disable the page file on a SQL Server node — not even in a LAB environment!

---

## Verification After Fix

```powershell
Get-WmiObject Win32_PageFileUsage | Format-List
```

```powershell
Start-ClusterGroup "SQL Server (MSSQLSERVER)"
Get-ClusterGroup "SQL Server (MSSQLSERVER)"
```

```powershell
Get-Content "C:\Program Files\Microsoft SQL Server\MSSQL15.MSSQLSERVER\MSSQL\Log\ERRORLOG" -Tail 50 |
Select-String "page exclusion bitmap"
```

```powershell
sqlcmd -S SQLFCI01 -Q "SELECT @@SERVERNAME, @@VERSION"
```

---

## Lessons Learned

- The error message does not indicate the page file
- SQL starts briefly, then stops
- Easy to mistake for a cluster timeout problem

**Lesson:**
If SQL Server fails to start → checking the page file should be the first step
