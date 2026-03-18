# FCI Configuration Validation Guide

## Overview

A SQL FCI telepítés validálásához **két script** áll rendelkezésre:

### 1. **Validate-FCI-Config.ps1** - Config fájl validáció
- **Futtatás:** Bárhol (nem kell szerver hozzáférés)
- **Cél:** Config file szintaxis és logikai hibák ellenőrzése
- **Mikor:** Deployment előtt, config fájl módosítása után

### 2. **Validate-FCI-Server.ps1** - Fizikai szerver validáció
- **Futtatás:** MINDKÉT cluster node-on, admin jogokkal
- **Cél:** Server beállítások, disks, cluster konfiguráció ellenőrzése
- **Mikor:**
  - **PRE-deployment:** RAW disks láthatók-e (04-InitializeSharedStorage.ps1 ELŐTT)
  - **POST-deployment:** Minden rendben van-e (cluster létrehozás UTÁN)

---

## Validációs folyamat

### FÁZIS 1: Config fájl validálása (Deployment előtt)

```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\utils

# Validate config file
.\Validate-FCI-Config.ps1 -ConfigPath "..\config-vmware-Production.ini"
```

**Mit ellenőriz:**
- ✅ IP címek formátuma és duplikáció
- ✅ Service account beállítások (formátum, domain prefix NEM kell!)
- ✅ SQL Edition és Product Key
- ✅ Drive letter konfiguráció
- ✅ TempDB/CPU arány
- ✅ CAU beállítások

**Hiba esetén:** Javítsd a config file-t és futtasd újra!

---

### FÁZIS 2: PRE-deployment validáció (RAW disks ellenőrzése)

**Mikor futtatni:** Miután a your infrastructure team hozzáadta a shared VMDK diskeket vSphere-ben, DE MÉG **04-InitializeSharedStorage.ps1 ELŐTT**!

```powershell
# Mindkét node-on futtatni kell!

# SQLNODE01 node-on:
cd C:\SQLFCIToolkit\FCI-ConfigBased\utils
.\Validate-FCI-Server.ps1

# SQLNODE02 node-on:
cd C:\SQLFCIToolkit\FCI-ConfigBased\utils
.\Validate-FCI-Server.ps1
```

**Mit ellenőriz:**
- ✅ RAW disks láthatók-e (unformatted)
- ✅ Disk számossága helyes-e (4 vagy 5 disk)
- ✅ Power Plan = High Performance
- ✅ Pagefile konfigurálva van-e
- ✅ SAN Policy = OnlineAll
- ✅ VMware Tools fut-e

**Expected output:**
```
[6] Disk Configuration Validation
==================================

[MODE] PRE-deployment validation (checking RAW disks)

  [OK] Found 4 RAW disk(s)

  RAW Disks detected:
    Disk 1: 500 GB - SCSI - VMware Virtual Disk
    Disk 2: 5120 GB - SCSI - VMware Virtual Disk
    Disk 3: 1024 GB - SCSI - VMware Virtual Disk
    Disk 4: 2048 GB - SCSI - VMware Virtual Disk

  [OK] Disk count matches config: 4 disks

  NEXT STEPS:
    1. Run on PRIMARY node only: 04-InitializeSharedStorage.ps1
    2. This will format RAW disks with 64KB allocation unit
    3. After formatting, re-run this validator to check POST-deployment
```

**Ha nincs RAW disk:**
1. Ellenőrizd vSphere Client-ben: Hozzá vannak-e adva a shared VMDK-k MINDKÉT VM-hez?
2. Ellenőrizd SCSI controller beállítást: SCSI 1 = Physical Bus Sharing
3. Futtasd: `Get-Disk | Format-Table Number,FriendlyName,Size,PartitionStyle,BusType`

---

### FÁZIS 3: Shared disks formázása (CSAK primary node-on!)

```powershell
# CSAK SQLNODE01 node-on futtatni!
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\04-InitializeSharedStorage.ps1
```

Ez a script:
- Inicializálja a RAW diskeket (GPT partition style)
- Formázza őket **NTFS-re 64KB allocation unit-tal**
- Létrehozza a drive letter-eket (T:, D:, L:, M:)
- Beállítja a megfelelő label-eket

---

### FÁZIS 4: POST-deployment validáció (Formázott disks ellenőrzése)

**Mikor futtatni:** A `04-InitializeSharedStorage.ps1` UTÁN, DE cluster létrehozás ELŐTT (vagy UTÁN is).

```powershell
# Mindkét node-on futtatni kell!

# SQLNODE01 node-on:
cd C:\SQLFCIToolkit\FCI-ConfigBased\utils
.\Validate-FCI-Server.ps1

# SQLNODE02 node-on:
cd C:\SQLFCIToolkit\FCI-ConfigBased\utils
.\Validate-FCI-Server.ps1
```

**Expected output:**
```
[6] Disk Configuration Validation
==================================

[MODE] POST-deployment validation (disks already formatted)

  Checking T: drive...
    [OK] Label: SQL_TempDB
    [OK] Size: 500 GB (expected: 500 GB)
    [OK] File System: NTFS
    [OK] Allocation Unit Size: 64 KB

  Checking D: drive...
    [OK] Label: SQL_Data
    [OK] Size: 5120 GB (expected: 5120 GB)
    [OK] File System: NTFS
    [OK] Allocation Unit Size: 64 KB

  Checking L: drive...
    [OK] Label: SQL_Log
    [OK] Size: 1024 GB (expected: 1024 GB)
    [OK] File System: NTFS
    [OK] Allocation Unit Size: 64 KB

  Checking M: drive...
    [OK] Label: SQL_Backup
    [OK] Size: 2048 GB (expected: 2048 GB)
    [OK] File System: NTFS
    [OK] Allocation Unit Size: 64 KB

[7] Cluster Configuration Validation
=====================================

[OK] Node is part of cluster: SQLCLUSTER01
  Same Subnet Threshold: 10
  Cross Subnet Threshold: 20

  Cluster Shared Disks:
    D: Cluster Disk 1 - Online
    L: Cluster Disk 2 - Online
    M: Cluster Disk 3 - Online
    T: Cluster Disk 4 - Online
```

---

## Hibakeresés

### "SAN Policy: OnlineAll" warning

**Ok:** A SAN Policy nem a Windows Server default értéken van.

**Windows Server default = OfflineShared** (már 2008 óta)

**Miért fontos?**
- **OfflineShared (default):** Shared disks offline maradnak boot után, a cluster service koordinálja őket ✅
- **OnlineAll:** MINDKÉT node megpróbálja online hozni a shared diskeket boot-nál
- Microsoft figyelmeztetés: "OnlineAll can lead to data corruption if disks are shared among multiple servers"

**Mit kell tenni?**
1. **Ellenőrizd:** Szándékosan lett-e megváltoztatva az infrastruktúra team által?
2. **Ha nem szándékos:** Konzultálj az infrastruktúra teammel
3. **Ha bizonytalan vagy:** HAGYD BÉKÉN a meglévő beállítást!

**FIGYELEM:**
- **NE változtasd meg a SAN Policy-t production környezetben konzultáció nélkül!**
- Ha minden jól működik, ne nyúlj hozzá!
- A validációs script csak informál, nem kényszerít változtatást

---

### "Pagefile: Custom size" warning

**Ok:** A pagefile manuálisan van beállítva fix méretre.

**Miért nem jó?**
- Windows automatikus pagefile kezelés **mindig optimálisabban működik**
- Felesleges manuális bonyolítás
- Windows dinamikusan igazítja a méretet igény szerint

**Best Practice:**
```
Pagefile = Automatic (System-managed) ✅
```

**Hogyan állítsd át Automatic-ra:**
1. System Properties → Advanced → Performance Settings → Advanced
2. Virtual Memory → Change
3. **Pipáld be:** "Automatically manage paging file size for all drives"
4. OK → Reboot

**FONTOS:** SOHA ne tiltsd le a pagefile-t! SQL Server kell neki.

---

### "StandardAccountName must NOT include domain prefix" hiba

**Ok:** A config-ban domain prefix-szel adtad meg a service account nevet.

**HIBÁS config:**
```ini
[ServiceAccounts]
StandardAccountName=VINCO\sqladmins   # ← ROSSZ! Domain prefix van benne
```

**HELYES config:**
```ini
[General]
DomainNetBIOS=VINCO

[ServiceAccounts]
StandardAccountName=sqladmins   # ← JÓ! CSAK az account név, domain NÉLKÜL
```

**Miért?**
A script **automatikusan hozzáfűzi** a domain prefix-et:
```powershell
$sqlSvcAccount = "$DomainNetBIOS\$StandardAccountName"
# Eredmény: "VINCO\sqladmins" ✅
```

Ha a config-ban már benne van a domain prefix:
```powershell
$sqlSvcAccount = "VINCO\VINCO\sqladmins"  ❌ DUPLA DOMAIN!
```

**Ugyanez gMSA esetén:**
```ini
[ServiceAccounts]
AccountType=gMSA
gMSAName=svc-sql-fci01   # ← JÓ! Sem domain, sem $ jel nem kell!
```

A script automatikusan hozzáadja:
- Domain prefix: `VINCO\svc-sql-fci01$`
- Dollar sign: gMSA accountok végén kell a `$` jel

---

### "SAPassword contains PowerShell special characters" warning

**Ok:** Az SA (vagy service account) jelszó tartalmaz olyan karaktereket amik problémát okozhatnak a PowerShell/SQL setup.exe parancssorban.

**Példa problémás jelszó:**
```
22NdcP-Au*&dR4@uzzz$WB^7xPfXMw
              ^          ^ PROBLÉMA! & és $ jelek = PowerShell special characters
```

**Veszélyes karakterek:**

| Karakter | Miért problémás | Severity |
|----------|-----------------|----------|
| `&` | PowerShell command separator | ❌ CRITICAL |
| `\|` | PowerShell pipeline | ❌ CRITICAL |
| `$` | PowerShell változó prefix | ❌ CRITICAL |
| `` ` `` | PowerShell escape karakter | ❌ CRITICAL |
| `"` `'` | String delimiters | ❌ CRITICAL |
| `\` | PowerShell escape, path separator | ❌ CRITICAL |
| `<` `>` | Redirection operators | ⚠️ WARNING |
| `^` | CMD escape | ⚠️ WARNING |

**Biztonságos karakterek jelszóhoz:**
```
✅ Alphanumeric: a-z, A-Z, 0-9
✅ Speciális: ! @ # * - _ . + = /
✅ Szóköz: " " (space - de kerüld)

❌ Veszélyes: & | $ ` " ' \ (backslash)
⚠️ Óvatosan: < > ^
```

**Példa BIZTONSÁGOS erős jelszó:**
```
P@ssw0rd!2025#SQL*Strong_Pwd/XYZ
✅ Nincs veszélyes karakter (/ jel OK!)
✅ Kisbetű, nagybetű, szám, speciális
✅ 33 karakter hosszú
```

**Miért probléma?**
A script így adja át a jelszót az SQL setup.exe-nek:
```powershell
$setupArgs += "/SAPWD=`"$saPassword`""
Start-Process -FilePath "setup.exe" -ArgumentList $setupArgs
```

Ha a jelszó tartalmaz `&` jelet:
```powershell
# Eredeti jelszó: Pass&Word
"/SAPWD=`"Pass&Word`""
# PowerShell ezt így értelmezi:
# 1. "/SAPWD=`"Pass"  ← Első parancs
# 2. "Word`""         ← Második parancs (hibás!)

# Hasonlóan veszélyes: $ jel
# Eredeti jelszó: Pass$Word
"/SAPWD=`"Pass$Word`""
# PowerShell: $Word → változó (valószínűleg üres)
# Eredmény: "/SAPWD=`"Pass`"" (elveszett a jelszó vége!)
```

**Megoldás:**
1. Generálj új jelszót CSAK biztonságos karakterekkel
2. Frissítsd a config-ot
3. Futtasd újra a validációt

---

### "SQL Media Path NOT accessible" hiba

**Ok:** Az SQL Server installation média nem elérhető a szerverről.

**Lehetséges okok:**

1. **UNC path network probléma:**
   ```
   SQLMediaPath=\\fileserver\Deployment\Applications\Microsoft\SQL_2019_Enterprise\Extracted
   ```
   - Network share nem elérhető
   - Tűzfal blokkolja az SMB forgalmat
   - DNS name resolution probléma
   - Current user nincs jogosultsága az UNC path-hoz

2. **Local path probléma:**
   - DVD/ISO nincs mountolva
   - Path nem létezik
   - Elgépelés a config-ban

**Hogyan ellenőrizd:**
```powershell
# Teszteld a path elérhetőségét
Test-Path "\\fileserver\Deployment\Applications\Microsoft\SQL_2019_Enterprise\Extracted"

# Ellenőrizd hogy setup.exe megvan-e
Test-Path "\\fileserver\Deployment\Applications\Microsoft\SQL_2019_Enterprise\Extracted\setup.exe"

# Network connectivity teszt
Test-NetConnection -ComputerName fileserver -Port 445
```

**Megoldás:**
1. Ellenőrizd a network share elérhetőségét
2. Verify permissions (current user Read jogosultság kell)
3. Ha your infrastructure team kezeli: kérd meg hogy tegyék elérhetővé
4. Alternatíva: Másold le lokálisan és módosítsd a config-ot

---

### "No RAW disks found" hiba (PRE-deployment)

**Ok:** vSphere nem adta hozzá a shared VMDK-kat vagy SCSI Bus Sharing nincs beállítva.

**Megoldás:**
1. vSphere Client → VM settings → Hard Disk
2. Ellenőrizd hogy **SCSI 1** controller-en vannak-e a disks
3. SCSI 1 settings → **SCSI Bus Sharing = Physical**
4. Mindkét VM-en ugyanazok a shared VMDK-k vannak hozzáadva
5. Windows-ban futtasd: `Get-Disk | Format-Table`

---

### "Allocation Unit Size: 4 KB (should be 64 KB)" warning (POST-deployment)

**Ok:** A disk NEM a 04-InitializeSharedStorage.ps1 scripttel lett formázva, hanem kézzel.

**Megoldás:**
1. Töröld a partition-t
2. Futtasd újra: `04-InitializeSharedStorage.ps1`
3. VAGY formázd újra manuálisan 64KB allocation unit-tal:
   ```powershell
   Format-Volume -DriveLetter D -FileSystem NTFS -AllocationUnitSize 65536 -NewFileSystemLabel "SQL_Data"
   ```

---

### "LPIM is DISABLED" warning (POST-deployment)

**Ok:** Lock Pages in Memory nincs beállítva (vagy SQL még nem indult újra).

**Megoldás:**
```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\Enable-LPIM.ps1
```

**FONTOS:** Mindkét node-on futtatni kell!

---

### "IFI is DISABLED" warning (POST-deployment)

**Ok:** Instant File Initialization nincs beállítva.

**Megoldás:**
```powershell
cd C:\SQLFCIToolkit\FCI-ConfigBased\install
.\Enable-IFI.ps1
```

**FONTOS:** Mindkét node-on futtatni kell!

---

## VMware Best Practices (Manuális ellenőrzés vSphere Client-ből)

A következőket **NEM TUDJA** ellenőrizni a Windows guest OS-ből:

### 1. CPU Hot-Add (TILTVA kell legyen!)
- vSphere Client → VM → Edit Settings → VM Options → Advanced
- **CPU Hot Plug = DISABLED** ✅
- **WHY:** vNUMA topology megőrzése érdekében

### 2. Memory Reservation
- vSphere Client → VM → Edit Settings → Resources → Memory
- **Reservation = Allocated Memory - 4-6 GB** ✅
- Pl. 64 GB RAM VM esetén: Reservation = 58-60 GB
- **WHY:** SQL Server memória nem kerül paging-re hypervisor szinten

### 3. SCSI Controller
- vSphere Client → VM → Edit Settings → Hard Disk
- **SCSI 0:** Operating System (VMware Paravirtual SCSI)
- **SCSI 1:** SQL Shared Disks (VMware Paravirtual SCSI)
- **SCSI 1 Bus Sharing = Physical** ✅
- **WHY:** SCSI-3 Persistent Reservations támogatása FCI-hez

### 4. Disk Provisioning
- vSphere Client → Datastore Browser → VMDK properties
- **Format:** Eager Zeroed Thick ✅
- **WHY:** Teljesítmény és SCSI-3 PR kompatibilitás

### 5. VMware Tools
- vSphere Client → VM → Summary → VMware Tools
- **Status:** Running (current) ✅
- **WHY:** Optimalizált driverek (PVSCSI, vmxnet3)

---

## Checklist - Átadás előtt

### Config validáció
- [ ] `Validate-FCI-Config.ps1` - PASSED (0 errors)

### Server validáció (MINDKÉT node-on!)
- [ ] `Validate-FCI-Server.ps1` (PRE) - 4 RAW disk látható
- [ ] `Validate-FCI-Server.ps1` (PRE) - SQL installation media elérhető
- [ ] `04-InitializeSharedStorage.ps1` - Shared disks formázva
- [ ] `Validate-FCI-Server.ps1` (POST) - PASSED (0 errors, 0 warnings)

### VMware best practices (vSphere Client)
- [ ] CPU Hot-Add = DISABLED (mindkét VM)
- [ ] Memory Reservation beállítva (mindkét VM)
- [ ] SCSI 1 Bus Sharing = Physical (mindkét VM)
- [ ] Shared VMDK = Eager Zeroed Thick
- [ ] VMware Tools futnak és naprakészek

### Windows Server beállítások (MINDKÉT node!)
- [ ] Power Plan = High Performance
- [ ] **Pagefile = Automatic (System-managed)** - BEST PRACTICE
- [ ] SAN Policy ellenőrizve (Windows Server default = OfflineShared)
- [ ] LPIM enabled (ha config-ban true)
- [ ] IFI enabled

### Cluster beállítások
- [ ] Cluster létrehozva és online
- [ ] Cluster disks online állapotban
- [ ] SameSubnetThreshold = 10
- [ ] CrossSubnetThreshold = 20
- [ ] Quorum configured (Cloud Witness vagy Disk Witness)

### SQL Server (telepítés után)
- [ ] FCI telepítve és online
- [ ] Max Server Memory beállítva
- [ ] TempDB file count = CPU count
- [ ] Collation helyes (SQL_Latin1_General_CP1_CI_AS)

---

## Összefoglalás

**Gyors ellenőrzés (production átadás előtt):**

```powershell
# Config ellenőrzés (1x, bárhol)
.\Validate-FCI-Config.ps1 -ConfigPath "..\config-vmware-Production.ini"

# Server ellenőrzés (mindkét node-on)
.\Validate-FCI-Server.ps1

# vSphere Client manuális ellenőrzés
# - CPU Hot-Add DISABLED
# - Memory Reservation beállítva
# - SCSI Bus Sharing = Physical
```

Ha mind **PASSED** és **0 errors**, akkor a környezet **production-ready**! 🎉
