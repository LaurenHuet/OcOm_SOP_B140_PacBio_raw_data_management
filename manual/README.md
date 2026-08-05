# Manual Backup SOP — PacBio Revio Data

**Repository:** [OcOm_SOP_B140_PacBio_raw_data_management](https://github.com/LaurenHuet/OcOm_SOP_B140_PacBio_raw_data_management)

This folder contains individual scripts for manually managing Revio data backups. Use these when you need to check, trigger, or verify a backup outside of the automated nightly cron job.

For the automated pipeline, see [../automated/](../automated/).

---

## Prerequisites

| Requirement | Where to set up |
|-------------|----------------|
| `rclone` configured with `s3` remote | `~/.config/rclone/rclone.conf` |
| AWS credentials | `~/.aws/credentials` |
| PostgreSQL client (`psql`) | `sudo apt install postgresql-client` |
| Database config file | `~/postgresql_details/oceanomics.cfg` — see lab archives entry page for setup instructions |
| Asana token (optional, for notifications) | `~/asana_token.config` |

Scripts 01–04 run on **amphitrite**. The BAM staging and renaming step (§ below) runs on **Pawsey**.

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

> **Note:** This runs in the foreground. For large runs (400+ GiB) run inside tmux so it survives if you log off:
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


---

## Downstream: BAM staging, renaming, and pacbio-sra backup (Pawsey)

Once a run is backed up to `s3:ocom-oceangenomes/pacbio/`, the BAM files still carry PacBio barcode names (e.g. `bc2082`). Before they can be used downstream, they need to be:

1. **Renamed** — prepend the OG sample number to the filename: `bc2082.bam` → `OG2166_bc2082.bam`
2. **Staged to scratch** on Pawsey for analysis
3. **Backed up to `pacbio-sra/`** — organised by OG under `s3:ocom-oceangenomes/pacbio-sra/<OG>/hifi/`

This is handled by the **`hifi_backup_yield`** repo at `https://github.com/Minderoo-OceanOmics-Centre-UWA/hifi_backup_yield.git` on oceanomics github (clone to Pawsey to run).

### What it does

```
s3:ocom-oceangenomes/pacbio/<RUN>/.../m84154_XXXXXX_s1.hifi_reads.bc2082.bam
    ↓  get_yield.sh   — downloads reports.zip, parses barcodes.report.json → yield CSV
    ↓  run.py         — looks up bc2082 → OG2166 in the yield CSV,
                        submits one SLURM job per BAM:
                          • copies to scratch: /scratch/pawsey0964/.../OG2166/hifi/OG2166_m84154_...bc2082.bam
                          • backs up to S3:    s3:ocom-oceangenomes/pacbio-sra/OG2166/hifi/
    ↓  push_yield.py  — runs after all copy jobs (SLURM afterok), loads yield into DB
```

Unassigned BAMs are staged only when a SMRT cell contains exactly one OG sample — multi-sample cells are skipped with a warning.

### Steps to run on Pawsey

**1. Set the run name in `config.py`:**

```python
RUN_NAME = "PACB_YYMMDD_XX"
```

Also update `ACCOUNT` and `EMAIL` if needed (defaults are `pawsey1348` / `lauren.huet@uwa.edu.au`).

**2. Dry run first — check barcode → OG mappings and BAM paths without submitting:**

```bash
python3 run.py --dry-run
```

Review the output to confirm all expected barcodes have an OG mapping and the S3 paths look correct. Any barcode without a mapping will be listed as `SKIP`.

**3. Submit for real:**

```bash
python3 run.py
```

This submits one SLURM job per BAM file, plus a final yield-push job that runs after all copies complete.

**4. Monitor jobs:**

```bash
squeue -u $USER
# check individual job logs — path is set by LOG_DIR in config.py (default: $SCRATCH_BASE/logs)
ls /scratch/pawsey0964/$USER/logs/
```

### Yield CSV

`get_yield.sh` downloads the `reports.zip` from S3 and parses `barcodes.report.json` to produce a CSV at `yield/<RUN>_yield.csv` with columns:

```
SampleName, Barcode, BarcodeQuality, HiFiReads, HiFiReadLength, HiFiReadQuality, HiFiYield, PolymeraseReadLength
```

This CSV drives the barcode → OG renaming, and is also pushed to the `hifi_reads_qc` table in the OceanGenomes database.

### Notes

- Requires `rclone` on Pawsey: `module load rclone/1.68.1` (handled automatically inside SLURM jobs)
- Requires the PostgreSQL config at `~/postgresql_details/oceanomics.cfg` (same as amphitrite setup)
- Re-running is safe — DB upsert uses `ON CONFLICT ... DO UPDATE`
- The yield push runs inside a Singularity container (`psycopg2:0.1.sif`) — no pip install needed

---

## S3 bucket structure

```
s3://ocom-oceangenomes/
├── pacbio/                              ← raw run data (backed up by this pipeline)
│   ├── PACB_YYMMDD_XX/
│   │   ├── backup_audit.txt            ← provenance file written by this pipeline
│   │   └── r84154_YYYYMMDD_HHMMSS/
│   │       ├── 1_A01/
│   │       │   └── hifi_reads/
│   │       │       ├── *.hifi_reads.bc2082.bam
│   │       │       └── *.hifi_reads.bc2082.bam.pbi
│   │       └── ...
│   └── ...
├── pacbio-rna/                          ← Kinnex RNA runs (same structure)
│   └── PACB_YYMMDD_XX/
│       └── ...
└── pacbio-sra/                          ← renamed by OG (populated by hifi_backup_yield repo)
    └── OG2166/
        └── hifi/
            └── OG2166_m84154_XXXXXX_s1.hifi_reads.bc2082.bam
```
