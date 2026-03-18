# WSUS + CAU Testing Guide (LAB Environment)

**Created:** 2026-01-06
**Purpose:** Setup WSUS for CAU testing in LAB environment

---

## Overview

**Why WSUS for CAU Testing?**
- Production uses WSUS (not Windows Update directly)
- Testing CAU with WSUS validates production scenario
- Controlled update deployment (approve updates manually)
- No internet connection required after initial sync

---

## Part 1: Install WSUS on LAB-DC

### Step 1: Run Installation Script

```powershell
# On LAB-DC:
cd C:\SQLFCIToolkit\FCI-ConfigBased\dc

# Install WSUS
.\07-InstallWSUS.ps1

# This will:
# - Install WSUS role
# - Configure content storage (C:\WSUS)
# - Configure firewall rules (Port 8530/8531)
# - Optionally run initial synchronization
```

**Duration:** 30-60 minutes (including initial sync)

---

### Step 2: Approve Updates in WSUS

```powershell
# On LAB-DC:
# Open WSUS Console
Start-Process wsus.msc

# Manual Steps in GUI:
# 1. Connect to WSUS server (LAB-DC:8530)
# 2. Navigate: Updates → All Updates
# 3. Filter: Status = "Any", Approval = "Unapproved"
# 4. Select updates you want to test
# 5. Right-click → Approve
# 6. Select "All Computers" → "Approved for Install"
# 7. Click OK
```

**Tip:** For CAU testing, approve a small set of updates (3-5) to speed up testing.

---

## Part 2: Configure SQL Nodes to Use WSUS

### Step 3: Point SQL Nodes to WSUS

```powershell
# On BOTH SQL Nodes (SQLNODE01, SQLNODE02):

# Set WSUS server URL
$wsusServer = "http://LAB-DC:8530"

# Configure Windows Update to use WSUS
Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" `
    -Name "WUServer" -Value $wsusServer -Force

Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" `
    -Name "WUStatusServer" -Value $wsusServer -Force

Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" `
    -Name "UseWUServer" -Value 1 -Force -Type DWord

# Restart Windows Update service
Restart-Service wuauserv

Write-Host "[OK] Node configured to use WSUS: $wsusServer" -ForegroundColor Green
```

**Verify:**

```powershell
# Check if node can see WSUS updates
wuauclt /detectnow
Start-Sleep -Seconds 10
Get-WindowsUpdate -Verbose

# Expected: Should show updates from WSUS server
```

---

## Part 3: Update config.ini for WSUS

### Step 4: Configure CAU to Use WSUS

Edit `C:\SQLFCIToolkit\FCI-ConfigBased\install\config.ini`:

```ini
[CAU]
# Update Source: WSUS (instead of WindowsUpdate)
UpdateSource=WSUS

# WSUS Server URL
WSUSServer=http://LAB-DC:8530

# Test schedule (daily for LAB testing)
DaysOfWeek=Monday,Tuesday,Wednesday,Thursday,Friday,Saturday,Sunday
WeeksOfMonth=1,2,3,4
StartTime=22:00

# Safety settings
MaxFailedNodes=1
MaxRetriesPerNode=3
RequireAllNodesOnline=True
StopOnPluginFailure=True
```

---

## Part 4: Configure CAU

### Step 5: Run CAU Configuration Script

```powershell
# On any cluster node:
cd C:\SQLFCIToolkit\FCI-ConfigBased\install

# Configure CAU
.\10-ConfigureCAU.ps1

# This will:
# - Install CAU feature
# - Configure self-updating mode
# - Set up scheduled update runs
# - Configure WSUS as update source
```

---

## Part 5: Test CAU

### Step 6: Manual CAU Test Run

```powershell
# On any cluster node:
cd C:\SQLFCIToolkit\FCI-ConfigBased\install

# Test CAU manually (don't wait for schedule)
Invoke-CauRun -ClusterName SQLCLUSTER01 -Force -Verbose

# This will:
# - Scan all nodes for updates
# - Download updates from WSUS
# - Install updates on Node1 (failover SQL to Node2)
# - Reboot Node1 if needed
# - Install updates on Node2 (failover SQL to Node1)
# - Reboot Node2 if needed
```

**Monitor Progress:**

```powershell
# In another PowerShell window:
Get-CauRun -ClusterName SQLCLUSTER01

# Watch cluster failover:
Get-ClusterResource | Where-Object {$_.ResourceType -eq 'SQL Server'}
```

---

## Troubleshooting

### Issue: Nodes don't see WSUS updates

**Solution:**

```powershell
# On each node:
# 1. Verify WSUS registry keys
Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"

# Expected output:
# WUServer        : http://LAB-DC:8530
# WUStatusServer  : http://LAB-DC:8530

# 2. Force update detection
wuauclt /resetauthorization /detectnow

# 3. Check Windows Update service
Get-Service wuauserv
```

---

### Issue: CAU fails with "No updates found"

**Cause:** Updates not approved in WSUS

**Solution:**

```powershell
# On LAB-DC:
# 1. Open WSUS console (wsus.msc)
# 2. Check: Updates → All Updates → Unapproved
# 3. Approve some updates
# 4. Wait 15 minutes for nodes to sync
# 5. Retry CAU
```

---

### Issue: CAU times out

**Cause:** Too many updates, slow download

**Solution:**

```powershell
# Approve fewer updates in WSUS (3-5 for testing)
# Or increase CAU timeout:
Invoke-CauRun -ClusterName SQLCLUSTER01 -MaxRetriesPerNode 5 -Force
```

---

## Cluster Service Failed to Start (After Restart)

### Is This Error Critical?

**Short Answer:** Usually **NOT critical** - it's a transient error during restart.

**Check Current Status:**

```powershell
# Run diagnostic script:
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\DIAG-ClusterServiceFailedToStart.ps1

# This will:
# - Check cluster service status
# - Check other node status
# - Verify quorum configuration
# - Attempt to start cluster service if needed
# - Provide recommendations
```

### When is it Critical?

**Critical IF:**
- Cluster service won't start at all (stuck in "Stopped" state)
- Both nodes fail to start cluster service
- Quorum witness unavailable
- Cluster resources can't come online

**NOT Critical IF:**
- Cluster service eventually starts (even after 1-2 minutes)
- Cluster resources come online
- SQL FCI is accessible
- Only happened during simultaneous restart

### Common Causes

1. **Both nodes restarted simultaneously**
   - During CAU or planned maintenance
   - Neither node has "latest" cluster config
   - **Fix:** Start cluster service on one node first

2. **Network delay during startup**
   - Cluster network not ready when service starts
   - **Fix:** Wait 1-2 minutes, service usually recovers

3. **Quorum witness temporarily unavailable**
   - File share witness offline
   - Cloud witness network issue
   - **Fix:** Ensure witness is accessible

### Fix Process

```powershell
# Step 1: Run diagnostics
.\DIAG-ClusterServiceFailedToStart.ps1

# Step 2: If cluster service is stopped, try starting it
Start-Service ClusSvc

# Step 3: Wait 1-2 minutes
Start-Sleep -Seconds 120

# Step 4: Check cluster status
Get-ClusterNode

# Step 5: If still failing, use Force Quorum (LAST RESORT!)
Start-ClusterNode -Name $env:COMPUTERNAME -ForceQuorum
```

---

## Summary

### WSUS Setup Checklist:
- [ ] WSUS installed on LAB-DC (`dc\07-InstallWSUS.ps1`)
- [ ] Initial synchronization completed
- [ ] Updates approved in WSUS console
- [ ] SQL nodes configured to use WSUS
- [ ] config.ini updated (`UpdateSource=WSUS`)
- [ ] CAU configured (`install\10-ConfigureCAU.ps1`)
- [ ] Manual CAU test successful

### Cluster Service Error:
- [ ] Ran diagnostics (`DIAG-ClusterServiceFailedToStart.ps1`)
- [ ] Cluster service is running now (transient error)
- [ ] OR Fixed with `Start-Service ClusSvc`
- [ ] OR Fixed with `Start-ClusterNode -ForceQuorum` (last resort)
- [ ] Cluster resources online
- [ ] SQL FCI accessible

---

## Quick Reference

### WSUS Commands:

```powershell
# Check WSUS sync status
Get-WsusServer | Select Name, PortNumber
(Get-WsusServer).GetSubscription().GetSynchronizationStatus()

# Manual sync
(Get-WsusServer).GetSubscription().StartSynchronization()

# Count updates
(Get-WsusServer).GetUpdates() | Group-Object -Property UpdateApprovalAction
```

### CAU Commands:

```powershell
# Check CAU configuration
Get-CauClusterRole -ClusterName SQLCLUSTER01

# Manual CAU run
Invoke-CauRun -ClusterName SQLCLUSTER01 -Force

# Monitor CAU progress
Get-CauRun -ClusterName SQLCLUSTER01

# CAU run history
Get-CauReport -ClusterName SQLCLUSTER01 -Detailed
```

### Cluster Diagnostics:

```powershell
# Cluster service status
Get-Service ClusSvc

# Cluster node status
Get-ClusterNode

# Cluster resources
Get-ClusterResource | Where-Object {$_.State -ne 'Online'}

# Cluster quorum
Get-ClusterQuorum

# Cluster log (last 60 minutes)
Get-ClusterLog -TimeSpan 60 -Destination C:\Temp
```

---

**Good luck with your CAU testing!** 🚀
