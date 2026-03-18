# Remote Execution Guide - FCI Deployment

## Overview

This guide explains how to run the FCI deployment **without jumping between machines**. All scripts can be executed remotely from a single control node.

## How It Works

```
Traditional Way (Manual):
LAB-DC: Run DC scripts via RDP
  ↓
SQLNODE1: Run node scripts via RDP  ← Jumping between machines!
  ↓
SQLNODE2: Run node scripts via RDP
  ↓
Back to LAB-DC for DNS/SPN

Remote Execution Way (Automated):
LAB-DC (or any node): Run ALL scripts remotely
  ├──> Executes on LAB-DC
  ├──> Executes on SQLNODE1  ← No RDP needed!
  ├──> Executes on SQLNODE2
  └──> Executes on LAB-DC (post-install)
```

## Architecture

### Shared Deployment Folder

All scripts run from a **shared network folder** (`\\LAB-DC\FCIDeployment`):

```
\\LAB-DC\FCIDeployment\
├── config.ini           ← Single config for all nodes
├── ConfigHelper.psm1    ← Module available to all
├── Run-NextStep.ps1     ← Orchestrator
├── dc\                  ← DC scripts
├── install\             ← Installation scripts
├── migration\           ← Migration scripts
└── utils\               ← Utilities
```

**Benefits:**
- **Single config source** - All nodes read same config.ini
- **No file copying** - Scripts already on network share
- **Consistent state** - Everyone sees same scripts
- **Easy updates** - Edit once, all nodes get it

## Setup (One-Time)

### Step 1: Run Setup Script

```powershell
cd f:\\FCI-ConfigBased
.\Setup-RemoteExecution.ps1
```

This script:
1. Enables PSRemoting on all nodes (LAB-DC, SQLNODE1, SQLNODE2)
2. Creates shared folder: `\\LAB-DC\FCIDeployment`
3. Copies all scripts and configs to share
4. Verifies connectivity from all nodes

### Step 2: Verify Config

Check `config.ini`:

```ini
[Environment]
EnableRemoteExecution=Yes
DeploymentShare=\\LAB-DC\FCIDeployment
```

### Step 3: Test Access

From ANY node:

```powershell
# Test network share
Test-Path \\LAB-DC\FCIDeployment
# Should return: True

# Test PSRemoting
Test-WSMan -ComputerName SQLNODE1
Test-WSMan -ComputerName SQLNODE2
# Should return: wsmid details
```

## Usage

### Option 1: Interactive Mode (Recommended)

From ANY domain-joined machine:

```powershell
cd \\LAB-DC\FCIDeployment
.\Run-NextStep.ps1
```

Output:

```
================================================================
  FCI Deployment Helper - Next Step Finder
================================================================

Environment:      Lab
Current Node:     HP
Primary Node:     SQLNODE1

----------------------------------------------------------------
  NEXT STEP
----------------------------------------------------------------

Step 1: Setup AD DS, DNS, iSCSI

Script:     dc\DC-PrepareServer.ps1
Run on:     LAB-DC

Progress:   0 / 22 steps completed

[INFO] This step should run on: LAB-DC
[INFO] Current node: HP

OPTIONS:
  1. RDP to LAB-DC and run: .\dc\DC-PrepareServer.ps1
  2. Use remote execution (requires PSRemoting enabled)

Execute remotely via PSRemoting? (Y/N): Y

[REMOTE] Using shared deployment folder method
[INFO] Share: \\LAB-DC\FCIDeployment

[REMOTE] Executing on LAB-DC...
[REMOTE] Script: \\LAB-DC\FCIDeployment\dc\DC-PrepareServer.ps1

[... script output ...]

[DONE] Remote execution completed successfully
```

### Option 2: Show All Steps

```powershell
.\Run-NextStep.ps1 -ShowAll
```

Output:

```
[  ] TODO Step 1: Setup AD DS, DNS, iSCSI (on LAB-DC)
[  ] TODO Step 2: Create AD accounts (CNO, VCO) (on LAB-DC)
[OK] DONE Step 3: Prepare SQL media share (on LAB-DC)
[  ] TODO Step 4: Create witness share (on LAB-DC)
...
```

### Option 3: Manual Execution (If Remote Fails)

```powershell
# RDP to target node
cd \\LAB-DC\FCIDeployment
.\dc\DC-PrepareServer.ps1
```

**Note:** Even manual execution uses the shared folder, ensuring config.ini is accessible!

## How Config.ini Works in Remote Execution

### Problem Solved

**Before (broken):**
```powershell
# On SQLNODE1
Invoke-Command -ComputerName SQLNODE2 {
    & C:\Scripts\04-InitializeSharedStorage.ps1
    # ERROR: config.ini not found!
    # ERROR: ConfigHelper.psm1 not found!
}
```

**After (working):**
```powershell
# From anywhere
Invoke-Command -ComputerName SQLNODE2 {
    Set-Location \\LAB-DC\FCIDeployment
    & .\install\04-InitializeSharedStorage.ps1
    # SUCCESS: config.ini found in current directory
    # SUCCESS: ConfigHelper.psm1 found
}
```

### How Scripts Find Config

All scripts use `ConfigHelper.psm1`:

```powershell
# In every script:
Import-Module "$PSScriptRoot\..\ConfigHelper.psm1" -Force
$Config = Get-Config

# ConfigHelper looks for config.ini in:
# 1. Current script folder: install\config.ini
# 2. Parent folder: config.ini
# 3. Merges hierarchically
```

When running from `\\LAB-DC\FCIDeployment`:
- `$PSScriptRoot` = `\\LAB-DC\FCIDeployment\install`
- Parent = `\\LAB-DC\FCIDeployment`
- ✅ config.ini found!

## Troubleshooting

### Error: "Deployment share not accessible"

**Cause:** Setup-RemoteExecution.ps1 not run

**Solution:**
```powershell
.\Setup-RemoteExecution.ps1
```

### Error: "PSRemoting failed"

**Cause:** PSRemoting not enabled on target node

**Solution (on target node):**
```powershell
Enable-PSRemoting -Force
```

### Error: "Access denied"

**Cause:** Not running as Domain Admin

**Solution:**
- Run PowerShell as Domain Admin
- Or add your account to local Administrators on all nodes

### Error: "Cannot find config.ini"

**Cause:** Running from local copy instead of shared folder

**Solution:**
```powershell
# Wrong:
cd f:\\FCI-ConfigBased
.\Run-NextStep.ps1

# Correct:
cd \\LAB-DC\FCIDeployment
.\Run-NextStep.ps1
```

## Prerequisites

### Network Requirements
- All nodes must be on same network
- DNS resolution working (node names resolve)
- SMB file sharing enabled (Windows default)

### Domain Requirements
- All nodes domain-joined
- OR TrustedHosts configured (workgroup)

### Permissions
- Domain Admin (recommended)
- OR Local Administrator on all target nodes
- Read/Write access to deployment share

### PowerShell Requirements
- PowerShell 5.1+ on all nodes
- PSRemoting enabled (Setup-RemoteExecution.ps1 enables this)

## Production Environment

### Setup for Production

In production, DC already exists, so:

1. **Create share on available file server** (not DC):
   ```ini
   [Environment]
   DeploymentShare=\\FileServer\FCIDeployment
   ```

2. **Copy scripts to share:**
   ```powershell
   Copy-Item f:\\FCI-ConfigBased\* \\FileServer\FCIDeployment\ -Recurse
   ```

3. **Update config.ini:**
   ```ini
   [Environment]
   EnvironmentType=Production  # Skips DC setup
   DeploymentShare=\\FileServer\FCIDeployment
   ```

4. **Run from primary node:**
   ```powershell
   # On SQLNODE1
   cd \\FileServer\FCIDeployment
   .\Run-NextStep.ps1
   ```

## Summary

### Without Remote Execution
- ❌ RDP to LAB-DC → run scripts → reboot → RDP again
- ❌ RDP to SQLNODE1 → run scripts → reboot → RDP again
- ❌ RDP to SQLNODE2 → run scripts → reboot → RDP again
- ❌ Jump back to LAB-DC for post-install
- ⏱️ **Time wasted:** 30+ minutes jumping between machines

### With Remote Execution
- ✅ Run from ONE machine (even your laptop!)
- ✅ Scripts execute on correct target node automatically
- ✅ No RDP jumping
- ✅ Single config.ini for all
- ✅ Progress tracking works
- ⏱️ **Time saved:** 30+ minutes

---

**Created:** 2025-11-05
**Version:** 1.0
