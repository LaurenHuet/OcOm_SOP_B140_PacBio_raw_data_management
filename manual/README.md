# Manual Backup SOP — PacBio Revio Data

This folder contains individual scripts for manually managing Revio data backups. Use these when you need to check, trigger, or verify a backup outside of the automated nightly cron job.

For the automated pipeline, see [../automated/](../automated/).

---

## Prerequisites

| Requirement | Where to set up |
|-------------|----------------|
| `rclone` configured with `s3` remote | `~/.config/rclone/rclone.conf` |
| AWS credentials | `~/.aws/credentials` |
| PostgreSQL client (`psql`) | `sudo apt install postgresql-client` |
| Database config file | `~/postgresql_details/oceanomics.cfg` — see automated/README.md §4 |
| Asana token (optional, for notifications) | `~/asana_token.config` |

Scripts 01–04 run on **amphitrite**. Script 05 runs on **Pawsey**.

---

## Scripts

### `01_check_run_status.sh` — Is a run ready to back up?

Run this first to see whether a run has finished sequencing and is complete on the NAS.

```bash
bash 01_check_run_status.sh PACB_YYMMDD_XX
```

What it does:
- Queries the OceanGenomes database for all expected barcodes for the run
- Checks which barcodes have a `.hifi_reads.bcXXXX.bam.pbi` index file on the NAS
- Reports `PRESENT` or `MISSING` for each barcode
- Tells you whether the run is ready to back up

**A run is complete when all barcodes are PRESENT.** Missing barcodes mean SMRTLink is still transferring data from the instrument.

---

### `02_sync_run.sh` — Manually back up a run

Use this to back up a specific run to S3. Also use it to re-sync a run that was partially or incorrectly backed up.

```bash
bash 02_sync_run.sh PACB_YYMMDD_XX
```

What it does:
- Detects whether the run is HiFi WGS or Kinnex RNA (from metadata XML)
- Syncs to `s3:ocom-oceangenomes/pacbio/` or `s3:ocom-oceangenomes/pacbio-rna/`
- Uploads a `backup_audit.txt` to the S3 run folder
- Marks the run as complete in `~/logs/revio_sync/synced_runs.txt`
- Creates an Asana task

If the run was previously backed up partially, the script removes it from `synced_runs.txt` automatically before re-syncing.

> **Note:** This runs in the foreground. For large runs (400+ GiB) use `nohup` or run inside tmux so it survives if you log off:
> ```bash
> tmux new -s backup
> bash 02_sync_run.sh PACB_YYMMDD_XX
> # Ctrl+B then D to detach
> ```

---

### `03_verify_backup.sh` — Verify a completed backup

Run this after a backup completes (automated or manual) to confirm the data in S3 matches the NAS.

```bash
bash 03_verify_backup.sh PACB_YYMMDD_XX
```

What it does:
- Compares file counts and total sizes between NAS and S3
- Displays the `backup_audit.txt` from S3 showing when and how the run was backed up
- Flags mismatches or missing audit files

---

### `04_list_all_runs.sh` — Overview of all runs

Lists all Revio runs currently in S3 and shows whether each has an audit file. If run from amphitrite, also shows what's on the NAS but not yet in S3.

```bash
bash 04_list_all_runs.sh
```

Use this to get a quick picture of backup status across all runs.

---

### `05_download_run_pawsey.sh` — Download a run on Pawsey

Run this on **Pawsey** (Setonix or an Acacia login node) to download a run from S3 for analysis.

```bash
bash 05_download_run_pawsey.sh PACB_YYMMDD_XX /path/to/destination
```

Example:
```bash
bash 05_download_run_pawsey.sh PACB_260511_AMD /scratch/pawsey0964/lhuet/revio
```

What it does:
- Finds the run in S3 (checks both `pacbio/` and `pacbio-rna/`)
- Prints the `backup_audit.txt` so you can confirm the data provenance before downloading
- Downloads with checksum verification

> Pawsey requires `rclone` to be configured with the same `s3` remote and AWS credentials. If rclone is not available, load it via module: `module load rclone`

---

## Common workflows

### A new run has appeared on the NAS — is it ready?

```bash
bash 01_check_run_status.sh PACB_YYMMDD_XX
```

If all barcodes are PRESENT, the nightly cron will pick it up at 2am. If you need it backed up sooner, run `02_sync_run.sh`.

### The cron missed a run / the NAS was down overnight

```bash
# Check what's missing
bash 04_list_all_runs.sh

# Back it up now
bash 02_sync_run.sh PACB_YYMMDD_XX

# Confirm it's right
bash 03_verify_backup.sh PACB_YYMMDD_XX
```

### A run was partially backed up and needs to be re-done

```bash
# 02_sync_run.sh handles this — it removes the run from the synced log automatically
bash 02_sync_run.sh PACB_YYMMDD_XX
bash 03_verify_backup.sh PACB_YYMMDD_XX
```

### Downloading data on Pawsey for analysis

```bash
# On Pawsey
bash 05_download_run_pawsey.sh PACB_260511_AMD /scratch/pawsey0964/$USER/revio
```

---

## S3 bucket structure

```
s3://ocom-oceangenomes/
├── pacbio/
│   ├── PACB_YYMMDD_XX/
│   │   ├── backup_audit.txt        ← provenance file written by this pipeline
│   │   └── r84154_YYYYMMDD_HHMMSS/
│   │       ├── 1_A01/
│   │       │   └── hifi_reads/
│   │       └── ...
│   └── ...
└── pacbio-rna/
    └── PACB_YYMMDD_XX/
        └── ...
```
