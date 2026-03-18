# Azure Cloud Witness - Quick Start Guide

## What is Cloud Witness?

Azure Cloud Witness is a **quorum witness** for Windows Failover Clusters that uses Azure Blob Storage instead of traditional file shares or disk witnesses.

### Key Benefits

✅ **Zero infrastructure** - No file server or witness disk required
✅ **High availability** - Azure 99.9%+ SLA
✅ **Low cost** - < $1/month
✅ **Zero maintenance** - No patching or management
✅ **Geographic redundancy** - Multi-region support

---

## Quick Start (3 Steps)

### Step 1: Create Azure Storage Account

**Option A: Automated (Recommended)**

```powershell
cd FCI-ConfigBased\optional
.\Setup-AzureCloudWitness.ps1
```

This script will:
- Guide you through Azure login
- Create storage account
- Retrieve access key
- Copy configuration to clipboard

**Option B: Manual (Azure Portal)**

1. Go to [Azure Portal](https://portal.azure.com)
2. Create **Storage Account**:
   - Name: `your-storage-account` (lowercase, globally unique)
   - Region: `westeurope` (for Hungary/EU)
   - Redundancy: **LRS** (cheapest)
3. Copy **Access Key 1**

---

### Step 2: Update config.ini

Edit `FCI-ConfigBased\config.ini`:

```ini
[Quorum]
QuorumType=CloudWitness
CloudWitnessAccountName=your-storage-account
CloudWitnessKey=YOUR_AZURE_STORAGE_ACCESS_KEY_HERE

# Comment out previous file share witness:
# QuorumType=NodeAndFileShareMajority
# WitnessShare=\\LAB-DC\SQLCLUSTER01-Witness
```

See `config.ini.CloudWitness.example` for full example.

---

### Step 3: Configure Cluster

**For NEW cluster** (not created yet):

```powershell
cd FCI-ConfigBased\install
.\05-CreateCluster.ps1
# Cloud Witness configured automatically!
```

**For EXISTING cluster** (already created):

```powershell
cd FCI-ConfigBased\optional
.\ConfigureQuorum.ps1
# Switches to Cloud Witness
```

---

## Verification

```powershell
# Check quorum status
Get-ClusterQuorum

# Expected output:
# QuorumResource: Cloud Witness
# QuorumType: NodeMajority (with witness)
```

---

## Testing & Troubleshooting

### Test Configuration

```powershell
cd FCI-ConfigBased\optional
.\Test-CloudWitness.ps1
```

This script tests:
1. ✅ config.ini configuration
2. ✅ Network connectivity to Azure
3. ✅ Cluster quorum status
4. ✅ Storage account accessibility

### Common Issues

**Issue: "Access Denied"**
- Cause: Incorrect access key
- Solution: Verify key in Azure Portal → Storage Account → Access Keys

**Issue: "Cannot connect to Azure"**
- Cause: Firewall blocking port 443 (HTTPS)
- Solution: Check outbound firewall rules

**Issue: "Cloud Witness not configured"**
- Cause: Script needs manual run (existing cluster)
- Solution: Run `.\ConfigureQuorum.ps1`

---

## Azure Trial Account (For Testing)

### Get Free Trial

1. Go to [Azure Free Account](https://azure.microsoft.com/free)
2. Sign up (free trial: $200 credit, 30 days)
3. Create storage account (< $0.10/month for witness)

### Cleanup After Testing

```powershell
# Delete storage account (avoid charges)
Remove-AzStorageAccount -ResourceGroupName "your-resource-group" -Name "your-storage-account" -Force

# Delete resource group
Remove-AzResourceGroup -Name "your-resource-group" -Force
```

---

## Files in This Directory

| File | Purpose |
|------|---------|
| **Setup-AzureCloudWitness.ps1** | Create Azure storage account (automated) |
| **Test-CloudWitness.ps1** | Verify Cloud Witness configuration |
| **ConfigureQuorum.ps1** | Configure cluster quorum (all types) |
| **config.ini.CloudWitness.example** | Example configuration snippet |
| **Practice-DNSCutover.ps1** | DNS cutover practice (unrelated to witness) |

---

## Comparison: File Share vs Disk vs Cloud

| Feature | File Share | Disk | **Cloud Witness** |
|---------|-----------|------|-------------------|
| Infrastructure | File server | SAN disk | **Azure only** |
| Monthly cost | Server hosting | Storage cost | **< $1** |
| Maintenance | OS patching | Monitoring | **Zero** |
| Availability | Single site | Single site | **99.9% SLA** |
| Best for | On-premises | Shared storage | **Cloud/hybrid** |

---

## Security Notes

- Access key is **sensitive** - treat like a password
- Store in secure location (Azure Key Vault recommended for production)
- Can be regenerated if compromised (Key 1 or Key 2)
- Use **LRS** (Locally Redundant) for cost savings
- Use **GRS** (Geo-Redundant) for cross-region backup (costs more)

---

## Cost Estimate

**Azure Cloud Witness Monthly Cost:**
- Storage account: **$0.10 - $1.00/month**
- Quorum blob: < 1 MB
- No egress charges (minimal data transfer)

**Free Tier (12 months):**
- 5 GB LRS blob storage included
- Cloud Witness usage: **FREE** (well under 5 GB)

---

## Documentation

- **Full Guide**: `../docs/AZURE-CLOUD-WITNESS-GUIDE.md`
- **Microsoft Docs**: [Deploy Cloud Witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-cloud-witness)
- **Azure Pricing**: [Storage Pricing](https://azure.microsoft.com/pricing/details/storage/blobs/)

---

## Summary

**For your FCI deployment:**

1. Run `.\Setup-AzureCloudWitness.ps1` (15 minutes)
2. Update `config.ini` with credentials
3. Run `.\ConfigureQuorum.ps1` (or create new cluster)
4. Verify with `Get-ClusterQuorum`

**Total cost**: < $1/month
**Maintenance**: Zero
**Availability**: 99.9%+ SLA

---

**Last Updated**: 2026-01-05
**Author**: István Sáfár
