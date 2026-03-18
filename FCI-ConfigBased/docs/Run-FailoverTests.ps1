<#
.SYNOPSIS
    Automatic Failover Test Script - SQL Server FCI

.DESCRIPTION
    Executes 4 failover scenarios and generates a report from templates.
    Scenarios:
      1. Planned failover (Move-ClusterGroup)
      2. Unplanned failover (Cluster Service stop)
      3. Storage maintenance (Backup disk offline/online)
      4. SQL Server service crash (sqlservr process termination)

.PARAMETER ConfigPath
    Path to the Config.ini file.

.PARAMETER OutputPath
    Path to the generated report.

.PARAMETER SkipScenario
    Skip scenarios (1-4). E.g.: -SkipScenario 2,4

.EXAMPLE
    .\Run-FailoverTests.ps1 -ConfigPath "C:\SQLFCIToolkit\FCI-ConfigBased\ConfigHypervLab\config.ini"
#>

param(
    [string]$ConfigPath,
    [string]$OutputPath,
    [int[]]$SkipScenario = @()
)

$ErrorActionPreference = 'Continue'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path

# --- Load ConfigHelper ---
$configHelperPath = Join-Path (Split-Path $scriptDir -Parent) 'ConfigHelper.psm1'
if (-not (Test-Path $configHelperPath)) {
    Write-Error "ConfigHelper.psm1 not found: $configHelperPath"
    exit 1
}
Import-Module $configHelperPath -Force

if ($ConfigPath) {
    $config = Get-Config -ConfigPath $ConfigPath
} else {
    $labConfig = Join-Path (Split-Path $scriptDir -Parent) 'ConfigHypervLab\config.ini'
    if (Test-Path $labConfig) {
        $config = Get-Config -ConfigPath $labConfig
    } else {
        $config = Get-Config
    }
}

# --- Variables ---
$fciName     = $config['FCI']['FCIName']
$fciIP       = $config['FCI']['FCIIP']
$node1       = $config['Nodes']['Node1']
$node2       = $config['Nodes']['Node2']
$node1IP     = $config['Nodes']['Node1IP']
$node2IP     = $config['Nodes']['Node2IP']
$clusterName = $config['Cluster']['ClusterName']
$port        = $config['FCI']['Port']
$tesztelo    = $env:USERNAME
$datum       = Get-Date -Format 'yyyy-MM-dd'
$datumFile   = Get-Date -Format 'yyyyMMdd_HHmmss'

if (-not $OutputPath) {
    $OutputPath = Join-Path $scriptDir "FAILOVER-TEST-REPORT-$datumFile.md"
}

# --- Helper functions ---

function Write-Step {
    param([string]$Message, [string]$Color = 'Cyan')
    $ts = Get-Date -Format 'HH:mm:ss'
    Write-Host "[$ts] $Message" -ForegroundColor $Color
}

function Get-ClusterState {
    $state = @{}
    try {
        $nodes = Get-ClusterNode -ErrorAction Stop
        $state['Nodes'] = $nodes | ForEach-Object {
            @{ Name = $_.Name; State = $_.State.ToString() }
        }
        $group = Get-ClusterGroup 'SQL Server (MSSQLSERVER)' -ErrorAction Stop
        $state['FCI_State'] = $group.State.ToString()
        $state['FCI_Owner'] = $group.OwnerNode.Name
        $disks = Get-ClusterResource -ErrorAction SilentlyContinue |
            Where-Object ResourceType -eq 'Physical Disk'
        $state['Disks'] = $disks | ForEach-Object {
            @{ Name = $_.Name; State = $_.State.ToString() }
        }
    } catch {
        $state['Error'] = $_.Exception.Message
    }
    return $state
}

function Test-SqlConnection {
    param([string]$Server, [int]$TimeoutSec = 5)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $result = Invoke-Sqlcmd -ServerInstance $Server `
            -Query 'SELECT @@SERVERNAME AS [Node], GETDATE() AS [Time]' `
            -ConnectionTimeout $TimeoutSec -QueryTimeout $TimeoutSec -ErrorAction Stop
        $sw.Stop()
        return @{ Success = $true; Node = $result.Node; Time = $result.Time; LatencyMs = $sw.ElapsedMilliseconds }
    } catch {
        $sw.Stop()
        return @{ Success = $false; Error = $_.Exception.Message; LatencyMs = $sw.ElapsedMilliseconds }
    }
}

function Wait-SqlOnline {
    param([string]$Server, [int]$MaxWaitSec = 120, [int]$PollIntervalMs = 1000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $attempts = 0
    while ($sw.Elapsed.TotalSeconds -lt $MaxWaitSec) {
        $attempts++
        $test = Test-SqlConnection -Server $Server -TimeoutSec 3
        if ($test.Success) {
            $sw.Stop()
            return @{
                Success    = $true
                ElapsedMs  = $sw.ElapsedMilliseconds
                ElapsedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
                Attempts   = $attempts
                ActiveNode = $test.Node
            }
        }
        Start-Sleep -Milliseconds $PollIntervalMs
    }
    $sw.Stop()
    return @{
        Success    = $false
        ElapsedMs  = $sw.ElapsedMilliseconds
        ElapsedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        Attempts   = $attempts
        ActiveNode = $null
    }
}

function Get-DatabaseStates {
    param([string]$Server)
    try {
        return Invoke-Sqlcmd -ServerInstance $Server `
            -Query 'SELECT name, state_desc FROM sys.databases ORDER BY name' -ErrorAction Stop
    } catch {
        return $null
    }
}

function Get-ActiveSessionCount {
    param([string]$Server)
    try {
        $r = Invoke-Sqlcmd -ServerInstance $Server `
            -Query 'SELECT COUNT(*) AS Cnt FROM sys.dm_exec_sessions WHERE is_user_process = 1' -ErrorAction Stop
        return $r.Cnt
    } catch {
        return -1
    }
}

function Get-OtherNode {
    param([string]$CurrentNode)
    if ($CurrentNode -eq $node1) { return $node2 } else { return $node1 }
}

# --- Report storage ---
$report = @{
    Scenario1 = @{ Executed = $false }
    Scenario2 = @{ Executed = $false }
    Scenario3 = @{ Executed = $false }
    Scenario4 = @{ Executed = $false }
}

# --- Preliminary checks ---
Write-Host ''
Write-Host '============================================================' -ForegroundColor Yellow
Write-Host ' SQL Server FCI Failover Test Script' -ForegroundColor Yellow
Write-Host " Cluster: $clusterName | FCI: $fciName" -ForegroundColor Yellow
Write-Host " Nodes: $node1, $node2" -ForegroundColor Yellow
Write-Host " Date: $datum" -ForegroundColor Yellow
Write-Host '============================================================' -ForegroundColor Yellow
Write-Host ''

Write-Step 'Preliminary checks...'
$preCheck = Get-ClusterState
if ($preCheck['Error']) {
    Write-Host "[ERROR] Cluster not available: $($preCheck['Error'])" -ForegroundColor Red
    exit 1
}

$sqlPre = Test-SqlConnection -Server $fciName
if (-not $sqlPre.Success) {
    Write-Host "[ERROR] SQL Server not available: $($sqlPre.Error)" -ForegroundColor Red
    exit 1
}

$allNodesUp = ($preCheck['Nodes'] | Where-Object { $_.State -eq 'Up' }).Count -eq 2
if (-not $allNodesUp) {
    Write-Host '[WARNING] Not both nodes are UP!' -ForegroundColor Yellow
}

Write-Step "FCI active node: $($preCheck['FCI_Owner'])" 'Green'
Write-Step "SQL Server available ($($sqlPre.LatencyMs) ms)" 'Green'
Write-Host ''

# =====================================================================
# SZCENARIQ 1: TERVEZETT FAILOVER
# =====================================================================

if ($SkipScenario -notcontains 1) {
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ' SZCENARIQ 1: Tervezett failover' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan

    $s1 = @{ Executed = $true }
    $s1['BeforeOwner'] = (Get-ClusterGroup 'SQL Server (MSSQLSERVER)').OwnerNode.Name
    $s1['TargetNode'] = Get-OtherNode $s1['BeforeOwner']
    $s1['BeforeTime'] = Get-Date -Format 'HH:mm:ss'
    $s1['BeforeSessions'] = Get-ActiveSessionCount -Server $fciName

    Write-Step "Aktiv node: $($s1['BeforeOwner']) => Cel: $($s1['TargetNode'])"
    Write-Host ''
    Write-Host '  Nyomj ENTER-t a failover inditasahoz, vagy S a kihagyashoz...' -ForegroundColor Yellow -NoNewline
    $userInput = Read-Host
    if ($userInput -eq 'S' -or $userInput -eq 's') {
        Write-Step 'Szcenariq 1 kihagyva.' 'Yellow'
        $s1['Executed'] = $false
        $s1['Result'] = 'KIHAGYVA'
    } else {
        $s1['FailoverStart'] = Get-Date
        $s1['FailoverStartStr'] = Get-Date -Format 'HH:mm:ss.fff'
        Write-Step 'Move-ClusterGroup indul...'
        try {
            Move-ClusterGroup 'SQL Server (MSSQLSERVER)' -Node $s1['TargetNode'] -ErrorAction Stop | Out-Null
            $s1['MoveResult'] = 'OK'
            Write-Step "Move-ClusterGroup: OK" 'Green'
        } catch {
            $s1['MoveResult'] = 'HIBA: ' + $_.Exception.Message
            Write-Step "Move-ClusterGroup HIBA: $($_.Exception.Message)" 'Red'
        }

        # Ellenorizzuk a cluster allapotot kozvetlenul a move utan
        Start-Sleep -Seconds 2
        $postMoveGroup = Get-ClusterGroup 'SQL Server (MSSQLSERVER)' -ErrorAction SilentlyContinue
        $postMoveOwner = if ($postMoveGroup) { $postMoveGroup.OwnerNode.Name } else { 'ISMERETLEN' }
        $postMoveState = if ($postMoveGroup) { $postMoveGroup.State.ToString() } else { 'ISMERETLEN' }
        Write-Step "Cluster Group allapot: $postMoveState - Owner: $postMoveOwner" 'Cyan'

        Write-Step 'Varakozas SQL Server ujraindulasara...'
        $s1Wait = Wait-SqlOnline -Server $fciName -MaxWaitSec 120
        $s1['FailoverEnd'] = Get-Date
        $s1['FailoverEndStr'] = Get-Date -Format 'HH:mm:ss.fff'
        $s1['DowntimeSec'] = $s1Wait.ElapsedSec
        $s1['DowntimeMs'] = $s1Wait.ElapsedMs
        $s1['NewOwner'] = $s1Wait.ActiveNode

        # Diagnosztika kiiras
        Write-Step "Wait-SqlOnline eredmeny: Success=$($s1Wait.Success), ActiveNode=$($s1Wait.ActiveNode), Attempts=$($s1Wait.Attempts), Elapsed=$($s1Wait.ElapsedSec)s" 'Cyan'

        if ($s1Wait.Success) {
            $dbStates = Get-DatabaseStates -Server $fciName
            $s1['AllDbOnline'] = ($dbStates | Where-Object state_desc -ne 'ONLINE').Count -eq 0
            $s1['DbCount'] = $dbStates.Count
            $s1['AfterSessions'] = Get-ActiveSessionCount -Server $fciName

            # Owner ellenorzes - case-insensitive, NetBIOS nev osszehasonlitas
            $ownerMatch = $s1['NewOwner'] -like "*$($s1['TargetNode'])*"
            if (-not $ownerMatch) {
                # Probalj cluster-bol lekerdezni
                $clusterOwner = (Get-ClusterGroup 'SQL Server (MSSQLSERVER)').OwnerNode.Name
                $ownerMatch = $clusterOwner -eq $s1['TargetNode']
                $s1['NewOwner'] = $clusterOwner
            }

            $s1['Result'] = 'SIKERES'
            Write-Step "SIKERES! Leallas: $($s1['DowntimeSec']) mp - Uj owner: $($s1['NewOwner'])" 'Green'
        } else {
            # Meg egy utolso ellenorzes - hatha mar online de a Wait-SqlOnline nem vette eszre
            $lastCheck = Test-SqlConnection -Server $fciName -TimeoutSec 10
            if ($lastCheck.Success) {
                $s1['NewOwner'] = $lastCheck.Node
                $s1['Result'] = 'SIKERES'
                Write-Step "SIKERES (kesleltetett)! Node: $($lastCheck.Node)" 'Green'
            } else {
                $s1['Result'] = 'SIKERTELEN'
                Write-Step "SIKERTELEN! SQL nem elerheto 120 mp utan. Utolso hiba: $($lastCheck.Error)" 'Red'
                # Cluster allapot kiiras hibakereseshez
                Write-Step 'Cluster allapot:' 'Yellow'
                Get-ClusterNode | Format-Table Name, State | Out-String | Write-Host
                Get-ClusterGroup | Format-Table Name, State, OwnerNode | Out-String | Write-Host
            }
        }
    }
    $report['Scenario1'] = $s1
    Write-Host ''
}

# =====================================================================
# SZCENARIQ 2: NEM TERVEZETT FAILOVER
# =====================================================================

if ($SkipScenario -notcontains 2) {
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ' SZCENARIQ 2: Nem tervezett failover' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan

    $s2 = @{ Executed = $true }
    $s2['BeforeOwner'] = (Get-ClusterGroup 'SQL Server (MSSQLSERVER)').OwnerNode.Name
    $s2['TargetNode'] = Get-OtherNode $s2['BeforeOwner']
    $s2['BeforeTime'] = Get-Date -Format 'HH:mm:ss'

    Write-Step "Aktiv node: $($s2['BeforeOwner'])"
    Write-Host ''
    Write-Host '  FIGYELEM: Cluster Service leallitasa az aktiv node-on!' -ForegroundColor Red
    Write-Host '  Nyomj ENTER-t a folytatáshoz, vagy S a kihagyashoz...' -ForegroundColor Yellow -NoNewline
    $userInput = Read-Host
    if ($userInput -eq 'S' -or $userInput -eq 's') {
        Write-Step 'Szcenariq 2 kihagyva.' 'Yellow'
        $s2['Executed'] = $false
        $s2['Result'] = 'KIHAGYVA'
    } else {
        $s2['CrashStart'] = Get-Date
        $s2['CrashStartStr'] = Get-Date -Format 'HH:mm:ss.fff'
        Write-Step "Stop-Service ClusSvc on $($s2['BeforeOwner'])..."
        try {
            Invoke-Command -ComputerName $s2['BeforeOwner'] -ScriptBlock {
                Stop-Service ClusSvc -Force
            } -ErrorAction Stop
            $s2['CrashMethod'] = 'Stop-Service ClusSvc (remote)'
        } catch {
            if ($env:COMPUTERNAME -eq $s2['BeforeOwner']) {
                Stop-Service ClusSvc -Force
                $s2['CrashMethod'] = 'Stop-Service ClusSvc (local)'
            } else {
                $s2['CrashMethod'] = 'HIBA: ' + $_.Exception.Message
            }
        }

        Write-Step 'Varakozas automatikus failover-re...'
        Start-Sleep -Seconds 5
        $s2Wait = Wait-SqlOnline -Server $fciName -MaxWaitSec 180 -PollIntervalMs 2000
        $s2['CrashEnd'] = Get-Date
        $s2['CrashEndStr'] = Get-Date -Format 'HH:mm:ss.fff'
        $s2['DowntimeSec'] = $s2Wait.ElapsedSec
        $s2['NewOwner'] = $s2Wait.ActiveNode

        if ($s2Wait.Success) {
            $s2['Result'] = 'SIKERES'
            Write-Step "SIKERES! Failover: $($s2['DowntimeSec']) mp" 'Green'
            Write-Step "Kiesett node helyreallitasa: $($s2['BeforeOwner'])..."
            Start-Sleep -Seconds 10
            try {
                Invoke-Command -ComputerName $s2['BeforeOwner'] -ScriptBlock {
                    Start-Service ClusSvc
                } -ErrorAction Stop
            } catch {
                Write-Step 'Cluster Service kezi ujrainditast igenyel.' 'Yellow'
            }
            Start-Sleep -Seconds 15
            $s2State = Get-ClusterState
            $s2['AfterNodes'] = $s2State['Nodes']
            $s2['BothNodesUp'] = ($s2State['Nodes'] | Where-Object { $_.State -eq 'Up' }).Count -eq 2
        } else {
            $s2['Result'] = 'SIKERTELEN'
            Write-Step 'SIKERTELEN!' 'Red'
        }
    }
    $report['Scenario2'] = $s2
    Write-Host ''
}

# =====================================================================
# SZCENARIQ 3: STORAGE KARBANTARTAS
# =====================================================================

if ($SkipScenario -notcontains 3) {
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ' SZCENARIQ 3: Storage karbantartas' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan

    $s3 = @{ Executed = $true }
    $allDisks = Get-ClusterResource | Where-Object ResourceType -eq 'Physical Disk'
    Write-Step 'Cluster diszkek:'
    $allDisks | ForEach-Object {
        Write-Host "  - $($_.Name): $($_.State) (Group: $($_.OwnerGroup))" -ForegroundColor Gray
    }

    $backupDisk = $allDisks | Where-Object { $_.OwnerGroup -notlike 'SQL Server*' } | Select-Object -First 1
    if (-not $backupDisk) { $backupDisk = $allDisks | Select-Object -Last 1 }

    $s3['DiskName'] = $backupDisk.Name
    $s3['DiskState'] = $backupDisk.State.ToString()
    $s3['BeforeTime'] = Get-Date -Format 'HH:mm:ss'

    Write-Host ''
    Write-Host "  Teszt diszk: $($s3['DiskName'])" -ForegroundColor Yellow
    Write-Host '  Nyomj ENTER-t a folytatáshoz, vagy S a kihagyashoz...' -ForegroundColor Yellow -NoNewline
    $userInput = Read-Host
    if ($userInput -eq 'S' -or $userInput -eq 's') {
        Write-Step 'Szcenariq 3 kihagyva.' 'Yellow'
        $s3['Executed'] = $false
        $s3['Result'] = 'KIHAGYVA'
    } else {
        $s3['OfflineTime'] = Get-Date -Format 'HH:mm:ss'
        Write-Step "Diszk offline: $($s3['DiskName'])..."
        try {
            Suspend-ClusterResource $s3['DiskName'] -ErrorAction Stop
            $s3['OfflineResult'] = 'OK'
        } catch {
            try {
                Stop-ClusterResource $s3['DiskName'] -ErrorAction Stop
                $s3['OfflineResult'] = 'OK (Stop)'
            } catch {
                $s3['OfflineResult'] = 'HIBA: ' + $_.Exception.Message
            }
        }

        Start-Sleep -Seconds 3
        $sqlTest = Test-SqlConnection -Server $fciName
        $s3['SqlWhileOffline'] = $sqlTest.Success
        if ($sqlTest.Success) {
            Write-Step 'SQL Server MUKODIK diszk nelkul.' 'Green'
        } else {
            Write-Step 'SQL Server NEM elerheto!' 'Red'
        }

        Write-Step 'Diszk visszahozasa online-ba...'
        $s3['OnlineTime'] = Get-Date -Format 'HH:mm:ss'
        try {
            Start-ClusterResource $s3['DiskName'] -ErrorAction Stop
            Start-Sleep -Seconds 3
            $s3['OnlineResult'] = 'OK'
            Write-Step 'Diszk ujra online.' 'Green'
        } catch {
            $s3['OnlineResult'] = 'HIBA: ' + $_.Exception.Message
        }

        $diskAfter = Get-ClusterResource $s3['DiskName']
        $s3['AfterState'] = $diskAfter.State.ToString()

        if ($s3['SqlWhileOffline'] -and $s3['OnlineResult'] -eq 'OK') {
            $s3['Result'] = 'SIKERES'
            Write-Step 'SIKERES!' 'Green'
        } else {
            $s3['Result'] = 'RESZBEN SIKERES'
        }
    }
    $report['Scenario3'] = $s3
    Write-Host ''
}

# =====================================================================
# SZCENARIQ 4: SQL SERVER SERVICE CRASH
# =====================================================================

if ($SkipScenario -notcontains 4) {
    Write-Host '============================================================' -ForegroundColor Cyan
    Write-Host ' SZCENARIQ 4: SQL Server service crash' -ForegroundColor Cyan
    Write-Host '============================================================' -ForegroundColor Cyan

    $s4 = @{ Executed = $true }
    $s4['BeforeOwner'] = (Get-ClusterGroup 'SQL Server (MSSQLSERVER)').OwnerNode.Name
    $s4['BeforeTime'] = Get-Date -Format 'HH:mm:ss'

    Write-Host ''
    Write-Host '  FIGYELEM: sqlservr.exe kenyszeritett leallitasa!' -ForegroundColor Red
    Write-Host '  Nyomj ENTER-t a folytatáshoz, vagy S a kihagyashoz...' -ForegroundColor Yellow -NoNewline
    $userInput = Read-Host
    if ($userInput -eq 'S' -or $userInput -eq 's') {
        Write-Step 'Szcenariq 4 kihagyva.' 'Yellow'
        $s4['Executed'] = $false
        $s4['Result'] = 'KIHAGYVA'
    } else {
        $s4['CrashStart'] = Get-Date
        $s4['CrashStartStr'] = Get-Date -Format 'HH:mm:ss.fff'
        Write-Step 'sqlservr.exe kenyszeritett leallitasa...'
        try {
            $activeNode = $s4['BeforeOwner']
            Invoke-Command -ComputerName $activeNode -ScriptBlock {
                Get-Process sqlservr -ErrorAction Stop | Stop-Process -Force
            } -ErrorAction Stop
            $s4['CrashMethod'] = 'Stop-Process sqlservr (remote)'
        } catch {
            if ($env:COMPUTERNAME -eq $s4['BeforeOwner']) {
                Get-Process sqlservr -ErrorAction SilentlyContinue | Stop-Process -Force
                $s4['CrashMethod'] = 'Stop-Process sqlservr (local)'
            } else {
                $s4['CrashMethod'] = 'HIBA: ' + $_.Exception.Message
            }
        }

        # 1. FAZIS: Varakozas automatikus recovery-re (30 mp)
        Write-Step 'Varakozas automatikus recovery-re (30 mp)...'
        Start-Sleep -Seconds 5
        $s4Wait = Wait-SqlOnline -Server $fciName -MaxWaitSec 30 -PollIntervalMs 2000
        $s4['AutoRecovery'] = $s4Wait.Success

        if ($s4Wait.Success) {
            # Automatikusan helyreállt
            $s4['CrashEnd'] = Get-Date
            $s4['CrashEndStr'] = Get-Date -Format 'HH:mm:ss.fff'
            $s4['DowntimeSec'] = $s4Wait.ElapsedSec
            $s4['NewOwner'] = $s4Wait.ActiveNode
            if ($s4['NewOwner'] -eq $s4['BeforeOwner']) {
                $s4['Recovery'] = 'Automatikus restart - ugyanazon a node-on'
            } else {
                $s4['Recovery'] = 'Automatikus failover ' + $s4['BeforeOwner'] + ' => ' + $s4['NewOwner']
            }
            $s4['Result'] = 'SIKERES'
            Write-Step "SIKERES! $($s4['Recovery']) - $($s4['DowntimeSec']) mp" 'Green'
        } else {
            # 2. FAZIS: Nem jott vissza magától - diagnosztika
            Write-Step 'SQL Server nem allt helyre automatikusan. Diagnosztika...' 'Yellow'

            $groupState = Get-ClusterGroup 'SQL Server (MSSQLSERVER)' -ErrorAction SilentlyContinue
            $groupStatus = if ($groupState) { $groupState.State.ToString() } else { 'ISMERETLEN' }
            $groupOwner  = if ($groupState) { $groupState.OwnerNode.Name } else { 'ISMERETLEN' }
            Write-Step "Cluster Group allapot: $groupStatus - Owner: $groupOwner" 'Yellow'

            # Failed resource-ok listazasa
            $failedRes = Get-ClusterResource -ErrorAction SilentlyContinue | Where-Object State -eq 'Failed'
            if ($failedRes) {
                Write-Step 'Failed resource-ok:' 'Yellow'
                $failedRes | ForEach-Object {
                    Write-Host "    - $($_.Name): $($_.State) ($($_.ResourceType))" -ForegroundColor Yellow
                }
            }

            # 3. FAZIS: Failed resource-ok ujrainditasa egyenkent
            Write-Step 'Helyreallitas: Failed resource-ok ujrainditasa...' 'Cyan'
            $s4['ManualRecoveryStart'] = Get-Date -Format 'HH:mm:ss.fff'
            $failedRes = Get-ClusterResource -ErrorAction SilentlyContinue | Where-Object State -eq 'Failed'
            if ($failedRes) {
                foreach ($res in $failedRes) {
                    Write-Step "  Ujrainditom: $($res.Name) ($($res.ResourceType))..." 'Yellow'
                    try {
                        $res | Start-ClusterResource -ErrorAction Stop
                        Write-Step "  $($res.Name): OK" 'Green'
                    } catch {
                        Write-Step "  $($res.Name): HIBA - $($_.Exception.Message)" 'Red'
                    }
                    Start-Sleep -Seconds 3
                }
            }

            # 4. FAZIS: Start-ClusterGroup (ha meg mindig nem online)
            Start-Sleep -Seconds 5
            $groupCheck = Get-ClusterGroup 'SQL Server (MSSQLSERVER)' -ErrorAction SilentlyContinue
            if ($groupCheck -and $groupCheck.State -ne 'Online') {
                Write-Step 'Start-ClusterGroup...' 'Cyan'
                try {
                    Start-ClusterGroup 'SQL Server (MSSQLSERVER)' -ErrorAction Stop | Out-Null
                    Write-Step 'Start-ClusterGroup: OK' 'Green'
                    $s4['RecoveryMethod'] = 'Start-ClusterGroup (failed resource-ok ujrainditasa utan)'
                } catch {
                    $startError = $_.Exception.Message
                    Write-Step "Start-ClusterGroup HIBA: $startError" 'Yellow'

                    # 5. FAZIS: Failover a masik node-ra
                    $otherNode = Get-OtherNode $groupOwner
                    Write-Step "Failover probalasa: $otherNode..." 'Cyan'
                    try {
                        Move-ClusterGroup 'SQL Server (MSSQLSERVER)' -Node $otherNode -ErrorAction Stop | Out-Null
                        Write-Step "Move-ClusterGroup $otherNode : OK" 'Green'
                        $s4['RecoveryMethod'] = 'Kezi failover ' + $groupOwner + ' => ' + $otherNode
                    } catch {
                        Write-Step "Move-ClusterGroup HIBA: $($_.Exception.Message)" 'Yellow'

                        # 6. FAZIS: Utolso lehetoseg - Cluster Service restart
                        Write-Step 'Utolso lehetoseg: Cluster Service restart...' 'Cyan'
                        try {
                            Restart-Service ClusSvc -Force -ErrorAction Stop
                            Start-Sleep -Seconds 15
                            Start-ClusterGroup 'SQL Server (MSSQLSERVER)' -ErrorAction Stop | Out-Null
                            $s4['RecoveryMethod'] = 'Cluster Service restart + Start-ClusterGroup'
                            Write-Step 'Cluster Service restart: OK' 'Green'
                        } catch {
                            $s4['RecoveryMethod'] = 'SIKERTELEN - kezi beavatkozas szukseges'
                            Write-Step "Minden automatikus recovery SIKERTELEN: $($_.Exception.Message)" 'Red'
                        }
                    }
                }
            } else {
                $s4['RecoveryMethod'] = 'Failed resource-ok ujrainditasa'
            }

            # Varakozas a recovery utan
            Write-Step 'Varakozas SQL Server-re a recovery utan...'
            Start-Sleep -Seconds 5
            $s4WaitRetry = Wait-SqlOnline -Server $fciName -MaxWaitSec 60 -PollIntervalMs 2000
            $s4['CrashEnd'] = Get-Date
            $s4['CrashEndStr'] = Get-Date -Format 'HH:mm:ss.fff'
            $s4['ManualRecoveryEnd'] = Get-Date -Format 'HH:mm:ss.fff'

            # Teljes leallas ido: crash start-tol mostanig
            $totalDown = (Get-Date) - $s4['CrashStart']
            $s4['DowntimeSec'] = [math]::Round($totalDown.TotalSeconds, 1)

            if ($s4WaitRetry.Success) {
                $s4['NewOwner'] = $s4WaitRetry.ActiveNode
                $s4['Recovery'] = 'Locked/Failed allapotbol kezi helyreallitas - ' + $s4['RecoveryMethod']
                $s4['Result'] = 'SIKERES (kezi recovery)'
                Write-Step "SIKERES! Recovery: $($s4['RecoveryMethod']) - Teljes leallas: $($s4['DowntimeSec']) mp" 'Green'
            } else {
                $s4['NewOwner'] = ''
                $s4['Recovery'] = 'SIKERTELEN - ' + $s4['RecoveryMethod']
                $s4['Result'] = 'SIKERTELEN'
                Write-Step "SIKERTELEN! SQL Server nem elerheto. Kezi beavatkozas szukseges." 'Red'
                Write-Step 'Cluster allapot:' 'Yellow'
                Get-ClusterNode -ErrorAction SilentlyContinue | Format-Table Name, State | Out-String | Write-Host
                Get-ClusterGroup -ErrorAction SilentlyContinue | Format-Table Name, State, OwnerNode | Out-String | Write-Host
                Get-ClusterResource -ErrorAction SilentlyContinue | Where-Object State -ne 'Online' | Format-Table Name, State, ResourceType | Out-String | Write-Host
            }
        }
    }
    $report['Scenario4'] = $s4
    Write-Host ''
}

# =====================================================================
# RIPORT GENERALAS - Template alapu
# =====================================================================

Write-Host '============================================================' -ForegroundColor Green
Write-Host ' Riport generalasa...' -ForegroundColor Green
Write-Host '============================================================' -ForegroundColor Green

$s1 = $report['Scenario1']
$s2 = $report['Scenario2']
$s3 = $report['Scenario3']
$s4 = $report['Scenario4']

# Elore kiszamolt ertekek
$genTimestamp  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$headerEnv     = $clusterName + ' Cluster - ' + $fciName + ' FCI'
$headerNodes   = $node1 + ' [' + $node1IP + '], ' + $node2 + ' [' + $node2IP + ']'

$s1Result   = if ($s1.Executed) { $s1.Result } else { 'KIHAGYVA' }
$s2Result   = if ($s2.Executed) { $s2.Result } else { 'KIHAGYVA' }
$s3Result   = if ($s3.Executed) { $s3.Result } else { 'KIHAGYVA' }
$s4Result   = if ($s4.Executed) { $s4.Result } else { 'KIHAGYVA' }

$s1Downtime = if ($s1.Executed -and $s1.DowntimeSec) { [string]$s1.DowntimeSec + ' mp' } else { 'N/A' }
$s2Downtime = if ($s2.Executed -and $s2.DowntimeSec) { [string]$s2.DowntimeSec + ' mp' } else { 'N/A' }
$s3Downtime = if ($s3.Executed) { '0 mp - nem volt leallas' } else { 'N/A' }
$s4Downtime = if ($s4.Executed -and $s4.DowntimeSec) { [string]$s4.DowntimeSec + ' mp' } else { 'N/A' }

$s1Note = if ($s1.Executed -and $s1.NewOwner) { $s1.BeforeOwner + ' => ' + $s1.NewOwner } else { '' }
$s2Note = if ($s2.Executed -and $s2.CrashMethod) { $s2.CrashMethod } else { '' }
$s3Note = if ($s3.Executed -and $s3.DiskName) { 'Diszk: ' + $s3.DiskName } else { '' }
$s4Note = if ($s4.Executed -and $s4.Recovery) { $s4.Recovery } else { '' }

# Scenario pre-computed values
$s1_BeforeTime    = if ($s1.BeforeTime) { $s1.BeforeTime } else { '' }
$s1_BeforeOwner   = if ($s1.BeforeOwner) { $s1.BeforeOwner } else { '' }
$s1_TargetNode    = if ($s1.TargetNode) { $s1.TargetNode } else { '' }
$s1_FailoverStart = if ($s1.FailoverStartStr) { $s1.FailoverStartStr } else { '' }
$s1_FailoverEnd   = if ($s1.FailoverEndStr) { $s1.FailoverEndStr } else { '' }
$s1_MoveResult    = if ($s1.MoveResult) { $s1.MoveResult } else { '' }
$s1_NewOwner      = if ($s1.NewOwner) { $s1.NewOwner } else { '' }
$s1_NodeCheck     = if ($s1.NewOwner -eq $s1.TargetNode) { 'OK' } else { 'NOK' }
$s1_SqlCheck      = if ($s1.Result -eq 'SIKERES') { 'OK' } else { 'NOK' }
$s1_DbCheck       = if ($s1.AllDbOnline) { 'OK - ' + [string]$s1.DbCount + ' db ONLINE' } else { 'ELLENORIZENDO' }
$s1_Sessions      = if ($s1.AfterSessions) { [string]$s1.AfterSessions + ' session' } else { '' }
$s1_DownFull      = if ($s1.DowntimeSec) { [string]$s1.DowntimeSec + ' masodperc - ' + [string]$s1.DowntimeMs + ' ms' } else { '' }

$s2_BeforeOwner   = if ($s2.BeforeOwner) { $s2.BeforeOwner } else { '' }
$s2_BeforeTime    = if ($s2.BeforeTime) { $s2.BeforeTime } else { '' }
$s2_CrashStart    = if ($s2.CrashStartStr) { $s2.CrashStartStr } else { '' }
$s2_CrashEnd      = if ($s2.CrashEndStr) { $s2.CrashEndStr } else { '' }
$s2_CrashMethod   = if ($s2.CrashMethod) { $s2.CrashMethod } else { '' }
$s2_NewOwner      = if ($s2.NewOwner) { $s2.NewOwner } else { '' }
$s2_DownSec       = if ($s2.DowntimeSec) { [string]$s2.DowntimeSec } else { '' }
$s2_CrashCheck    = if ($s2.CrashMethod -and $s2.CrashMethod -notlike 'HIBA*') { 'OK' } else { 'NOK' }
$s2_FoCheck       = if ($s2.Result -eq 'SIKERES') { 'OK' } else { 'NOK' }
$s2_SqlCheck      = if ($s2.Result -eq 'SIKERES') { 'OK' } else { 'NOK' }
$s2_NodeCheck     = if ($s2.BothNodesUp) { 'OK' } else { 'Kezi helyreallitas szukseges' }

$s3_DiskName      = if ($s3.DiskName) { $s3.DiskName } else { '' }
$s3_OfflineTime   = if ($s3.OfflineTime) { $s3.OfflineTime } else { '' }
$s3_OfflineResult = if ($s3.OfflineResult) { $s3.OfflineResult } else { '' }
$s3_OnlineTime    = if ($s3.OnlineTime) { $s3.OnlineTime } else { '' }
$s3_OnlineResult  = if ($s3.OnlineResult) { $s3.OnlineResult } else { '' }
$s3_AfterState    = if ($s3.AfterState) { $s3.AfterState } else { '' }
$s3_SqlWhile      = if ($s3.SqlWhileOffline) { 'IGEN - mukodik' } else { 'NEM - lealllt!' }

$s4_BeforeOwner    = if ($s4.BeforeOwner) { $s4.BeforeOwner } else { '' }
$s4_BeforeTime     = if ($s4.BeforeTime) { $s4.BeforeTime } else { '' }
$s4_CrashStart     = if ($s4.CrashStartStr) { $s4.CrashStartStr } else { '' }
$s4_CrashEnd       = if ($s4.CrashEndStr) { $s4.CrashEndStr } else { '' }
$s4_CrashMethod    = if ($s4.CrashMethod) { $s4.CrashMethod } else { '' }
$s4_Recovery       = if ($s4.Recovery) { $s4.Recovery } else { '' }
$s4_DownSec        = if ($s4.DowntimeSec) { [string]$s4.DowntimeSec } else { '' }
$s4_SqlCheck       = if ($s4.Result -like 'SIKERES*') { 'OK' } else { 'NOK' }
$s4_AutoRecovery   = if ($s4.AutoRecovery) { 'IGEN - automatikus' } else { 'NEM - kezi recovery szukseges' }
$s4_ManualStart    = if ($s4.ManualRecoveryStart) { $s4.ManualRecoveryStart } else { 'N/A - nem volt szukseges' }
$s4_RecoveryMethod = if ($s4.RecoveryMethod) { $s4.RecoveryMethod } else { '' }

# Template beolvasas es csere
$mainTemplate = Join-Path $scriptDir 'FAILOVER-TESZT-RIPORT-Template.md'
$templateDir  = Join-Path $scriptDir 'templates'

if (-not (Test-Path $mainTemplate)) {
    Write-Host "[HIBA] Template nem talalhato: $mainTemplate" -ForegroundColor Red
    exit 1
}

$md = Get-Content $mainTemplate -Raw -Encoding UTF8

# Globalis cserek
$md = $md.Replace('{{DATUM}}', $datum)
$md = $md.Replace('{{HEADER_ENV}}', $headerEnv)
$md = $md.Replace('{{TESZTELO}}', $tesztelo)
$md = $md.Replace('{{HEADER_NODES}}', $headerNodes)
$md = $md.Replace('{{FCI_IP}}', $fciIP)
$md = $md.Replace('{{PORT}}', $port)
$md = $md.Replace('{{TIMESTAMP}}', $genTimestamp)
$md = $md.Replace('{{S1_RESULT}}', $s1Result)
$md = $md.Replace('{{S1_DOWNTIME}}', $s1Downtime)
$md = $md.Replace('{{S1_NOTE}}', $s1Note)
$md = $md.Replace('{{S2_RESULT}}', $s2Result)
$md = $md.Replace('{{S2_DOWNTIME}}', $s2Downtime)
$md = $md.Replace('{{S2_NOTE}}', $s2Note)
$md = $md.Replace('{{S3_RESULT}}', $s3Result)
$md = $md.Replace('{{S3_DOWNTIME}}', $s3Downtime)
$md = $md.Replace('{{S3_NOTE}}', $s3Note)
$md = $md.Replace('{{S4_RESULT}}', $s4Result)
$md = $md.Replace('{{S4_DOWNTIME}}', $s4Downtime)
$md = $md.Replace('{{S4_NOTE}}', $s4Note)

# Scenario blokkok
$s1Block = ''
if ($s1.Executed) {
    $s1File = Join-Path $templateDir 'scenario1.md'
    if (Test-Path $s1File) {
        $s1Block = Get-Content $s1File -Raw -Encoding UTF8
        $s1Block = $s1Block.Replace('{{S1_BEFORE_TIME}}', $s1_BeforeTime)
        $s1Block = $s1Block.Replace('{{S1_BEFORE_OWNER}}', $s1_BeforeOwner)
        $s1Block = $s1Block.Replace('{{S1_TARGET_NODE}}', $s1_TargetNode)
        $s1Block = $s1Block.Replace('{{S1_FO_START}}', $s1_FailoverStart)
        $s1Block = $s1Block.Replace('{{S1_FO_END}}', $s1_FailoverEnd)
        $s1Block = $s1Block.Replace('{{S1_MOVE_RESULT}}', $s1_MoveResult)
        $s1Block = $s1Block.Replace('{{S1_NEW_OWNER}}', $s1_NewOwner)
        $s1Block = $s1Block.Replace('{{S1_NODE_CHECK}}', $s1_NodeCheck)
        $s1Block = $s1Block.Replace('{{S1_SQL_CHECK}}', $s1_SqlCheck)
        $s1Block = $s1Block.Replace('{{S1_DB_CHECK}}', $s1_DbCheck)
        $s1Block = $s1Block.Replace('{{S1_SESSIONS}}', $s1_Sessions)
        $s1Block = $s1Block.Replace('{{S1_DOWN_FULL}}', $s1_DownFull)
    }
}
$md = $md.Replace('{{SCENARIO1_BLOCK}}', $s1Block)

$s2Block = ''
if ($s2.Executed) {
    $s2File = Join-Path $templateDir 'scenario2.md'
    if (Test-Path $s2File) {
        $s2Block = Get-Content $s2File -Raw -Encoding UTF8
        $s2Block = $s2Block.Replace('{{S2_BEFORE_OWNER}}', $s2_BeforeOwner)
        $s2Block = $s2Block.Replace('{{S2_BEFORE_TIME}}', $s2_BeforeTime)
        $s2Block = $s2Block.Replace('{{S2_CRASH_START}}', $s2_CrashStart)
        $s2Block = $s2Block.Replace('{{S2_CRASH_END}}', $s2_CrashEnd)
        $s2Block = $s2Block.Replace('{{S2_CRASH_METHOD}}', $s2_CrashMethod)
        $s2Block = $s2Block.Replace('{{S2_NEW_OWNER}}', $s2_NewOwner)
        $s2Block = $s2Block.Replace('{{S2_DOWN_SEC}}', $s2_DownSec)
        $s2Block = $s2Block.Replace('{{S2_CRASH_CHECK}}', $s2_CrashCheck)
        $s2Block = $s2Block.Replace('{{S2_FO_CHECK}}', $s2_FoCheck)
        $s2Block = $s2Block.Replace('{{S2_SQL_CHECK}}', $s2_SqlCheck)
        $s2Block = $s2Block.Replace('{{S2_NODE_CHECK}}', $s2_NodeCheck)
    }
}
$md = $md.Replace('{{SCENARIO2_BLOCK}}', $s2Block)

$s3Block = ''
if ($s3.Executed) {
    $s3File = Join-Path $templateDir 'scenario3.md'
    if (Test-Path $s3File) {
        $s3Block = Get-Content $s3File -Raw -Encoding UTF8
        $s3Block = $s3Block.Replace('{{S3_DISK_NAME}}', $s3_DiskName)
        $s3Block = $s3Block.Replace('{{S3_OFFLINE_TIME}}', $s3_OfflineTime)
        $s3Block = $s3Block.Replace('{{S3_OFFLINE_RESULT}}', $s3_OfflineResult)
        $s3Block = $s3Block.Replace('{{S3_ONLINE_TIME}}', $s3_OnlineTime)
        $s3Block = $s3Block.Replace('{{S3_ONLINE_RESULT}}', $s3_OnlineResult)
        $s3Block = $s3Block.Replace('{{S3_AFTER_STATE}}', $s3_AfterState)
        $s3Block = $s3Block.Replace('{{S3_SQL_WHILE}}', $s3_SqlWhile)
    }
}
$md = $md.Replace('{{SCENARIO3_BLOCK}}', $s3Block)

$s4Block = ''
if ($s4.Executed) {
    $s4File = Join-Path $templateDir 'scenario4.md'
    if (Test-Path $s4File) {
        $s4Block = Get-Content $s4File -Raw -Encoding UTF8
        $s4Block = $s4Block.Replace('{{S4_BEFORE_OWNER}}', $s4_BeforeOwner)
        $s4Block = $s4Block.Replace('{{S4_BEFORE_TIME}}', $s4_BeforeTime)
        $s4Block = $s4Block.Replace('{{S4_CRASH_START}}', $s4_CrashStart)
        $s4Block = $s4Block.Replace('{{S4_CRASH_END}}', $s4_CrashEnd)
        $s4Block = $s4Block.Replace('{{S4_CRASH_METHOD}}', $s4_CrashMethod)
        $s4Block = $s4Block.Replace('{{S4_RECOVERY}}', $s4_Recovery)
        $s4Block = $s4Block.Replace('{{S4_DOWN_SEC}}', $s4_DownSec)
        $s4Block = $s4Block.Replace('{{S4_SQL_CHECK}}', $s4_SqlCheck)
        $s4Block = $s4Block.Replace('{{S4_AUTO_RECOVERY}}', $s4_AutoRecovery)
        $s4Block = $s4Block.Replace('{{S4_MANUAL_START}}', $s4_ManualStart)
        $s4Block = $s4Block.Replace('{{S4_RECOVERY_METHOD}}', $s4_RecoveryMethod)
    }
}
$md = $md.Replace('{{SCENARIO4_BLOCK}}', $s4Block)

# Riport mentese
$md | Out-File -FilePath $OutputPath -Encoding UTF8
Write-Host ''
Write-Step "Riport mentve: $OutputPath" 'Green'
Write-Host ''

# DOCX generalas
$docxPath = $OutputPath -replace '\.md$', '.docx'
$pandocAvailable = Get-Command pandoc -ErrorAction SilentlyContinue
if ($pandocAvailable) {
    Write-Step 'DOCX generalas pandoc-cal...'
    pandoc $OutputPath -o $docxPath --from=gfm+pipe_tables --to=docx
    if ($LASTEXITCODE -eq 0) {
        Write-Step "DOCX mentve: $docxPath" 'Green'
    } else {
        Write-Step 'DOCX generalas sikertelen.' 'Yellow'
    }
} else {
    Write-Step 'pandoc nem elerheto - futtasd: generate-docx.cmd' 'Yellow'
}

Write-Host ''
Write-Host '============================================================' -ForegroundColor Green
Write-Host ' TESZT BEFEJEZVE' -ForegroundColor Green
Write-Host '============================================================' -ForegroundColor Green
