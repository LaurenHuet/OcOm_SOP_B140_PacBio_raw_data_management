# Revio Backup Automation

**Repository:** [OcOm_SOP_B140_PacBio_raw_data_management](https://github.com/LaurenHuet/OcOm_SOP_B140_PacBio_raw_data_management)

Automated nightly backup of PacBio Revio sequencing runs from the NAS (`/data/revio`) to AWS S3 at Pawsey.

## Overview

- Runs nightly at **2am** via cron on `amphitrite` (the Linux workstation the NAS is mounted to)
- Detects completed runs by checking all expected barcodes against the OceanGenomes database
- Routes WGS runs to `s3:ocom-oceangenomes/pacbio/` and Kinnex RNA runs to `s3:ocom-oceangenomes/pacbio-rna/`
- Creates an Asana task on successful sync
- Prevents re-uploading with a log of completed runs

## Files

| File | Purpose |
|------|---------|
| `sync_revio_to_acacia.sh` | Main backup script |
| `~/logs/revio_sync/synced_runs.txt` | Tracks successfully synced runs (not in repo) |
| `~/logs/revio_sync/cron.log` | Cron run summary log (not in repo) |
| `~/logs/revio_sync/backup_audit_PACB_*.txt` | Per-run audit files, also uploaded to S3 (not in repo) |
| `~/asana_token.config` | Asana personal access token (not in repo, keep secret) |

## Dependencies

- `rclone` — configured with Acacia S3 credentials (Pawsey)
- `psql` — PostgreSQL client for the OceanGenomes database
- `curl` — for Asana API notifications

## Setup

### 1. AWS credentials

AWS credentials are stored in `~/.aws/credentials`. To update:

```bash
code ~/.aws/credentials # edit directly with your personal credentials
```

### 2. rclone

rclone is already configured on amphitrite. Ensure your AWS credentials are configured 

```bash
code ~/.config/rclone/rclone.conf
# test with
rclone listremotes
# should show: s3:
```
### 3. Asana token

Store your Asana personal access token in `~/asana_token.config` (one line, no newline):

```bash
echo -n "your_token_here" > ~/asana_token.config
chmod 600 ~/asana_token.config
```

To generate a token: Asana → Profile → My Settings → Apps → Personal Access Tokens

### 4. OceanGenomes database

The script queries a PostgreSQL database to verify that a run is complete before backing it up. It fetches the expected barcodes for a run ID and checks that every one has a `.hifi_reads.bcXXXX.bam.pbi` index file on the NAS. If any barcodes are missing, the run is skipped until the next cron cycle.

Connection details are read from `~/postgresql_details/oceanomics.cfg` — **create this file before running any scripts.** See the lab archives for the current host and password.

**If using VS Code:**

```bash
mkdir ~/postgresql_details
code ~/postgresql_details/oceanomics.cfg
```

**If using nano:**

```bash
mkdir ~/postgresql_details
nano ~/postgresql_details/oceanomics.cfg
```

Paste the following into the file (fill in host and password from lab archives), then save (`Ctrl+S`, or `Ctrl+X` → Y in nano):

```ini
[postgres]
dbname = oceanomics_genomes
user = postgres
password = <see lab archives>
host = <see lab archives>
port = 5432
```

```bash
chmod 600 ~/postgresql_details/oceanomics.cfg
```

**Test the connection once the config is in place:**

```bash
cfg() { grep "^${1}" ~/postgresql_details/oceanomics.cfg | sed 's/.*= *//'; }
PGPASSWORD="$(cfg password)" psql -h "$(cfg host)" -p "$(cfg port)" --user "$(cfg user)" -d "$(cfg dbname)" -c "SELECT 1;"
```

**Installing the PostgreSQL client (if not already present):**

```bash
sudo apt install postgresql-client
```

**Key tables used by the script:**

- `sequencing` — one row per sample per run; links `run_id`, `og_id`, and `pacbio_library_tube_id`
- `pacbio_library` — maps `pacbio_library_tube_id` to a barcode (e.g. `bc2032`)

**Query to check expected barcodes for a run:**

```sql
SELECT s.og_id, s.cell_id, p.barcode
FROM sequencing s
JOIN pacbio_library p ON s.pacbio_library_tube_id = p.pacbio_library_tube_id
WHERE s.run_id = 'PACB_YYMMDD_XX'
ORDER BY s.cell_id;
```

### 5. Cron job

The cron runs as the `lhuet` user. To view or edit:

```bash
crontab -e
```

The entry should be:

```
0 2 * * * /bin/bash /home/lhuet/sync_revio_to_acacia.sh >> /home/lhuet/logs/revio_sync/cron.log 2>&1
```

## How it works

1. Checks that the NAS is mounted at `/media/oceangenomes` — exits safely if not
2. Uses a lockfile (`/tmp/sync_revio.lock`) to prevent overlapping runs
3. For each `PACB_*` directory on the NAS not already in `synced_runs.txt`:
   - Queries the database for the expected barcodes for that run ID
   - Checks that every barcode has a `.hifi_reads.bcXXXX.bam.pbi` file on the NAS
   - If any barcodes are missing, skips the run (still in progress)
   - Detects library type from `*.metadata.xml` (`masSeq` → Kinnex RNA)
   - Runs `rclone sync` to the appropriate S3 path
   - On success: writes a `backup_audit.txt` file and uploads it to the S3 run folder, adds the run to `synced_runs.txt`, and creates an Asana task

## Manual sync

### 5. Renaming bam files and backing up SRA data

This is handeled in the ref_genomes_automation pipline and is not part of the data managment here. However there are scripts to run this manually in the manual section of this repo.


To manually trigger a sync (e.g. after fixing a problem run):

```bash
# Remove from synced log if previously marked complete
sed -i '/^PACB_YYMMDD_XX$/d' ~/logs/revio_sync/synced_runs.txt

# Run the script in background (survives logout)
nohup bash ~/sync_revio_to_acacia.sh >> ~/logs/revio_sync/manual_run_$(date +%Y%m%d).log 2>&1 &
echo "PID: $!"
```

## Audit file

After every successful backup, a `backup_audit.txt` file is written and uploaded to the root of the run's S3 folder (e.g. `s3:ocom-oceangenomes/pacbio/PACB_260511_AMD/backup_audit.txt`). It records:

```
run:          PACB_260511_AMD
type:         HiFi WGS
smrt_cells:   8
source:       /data/revio/PACB_260511_AMD/
destination:  s3:ocom-oceangenomes/pacbio/PACB_260511_AMD
backed_up_at: 2026-06-03 14:22:11 AWST
backed_up_by: amphitrite
rclone:       rclone v1.65.0
checksum:     verified (rclone --checksum)
```

A copy is also kept locally at `~/logs/revio_sync/backup_audit_PACB_YYMMDD_XX.txt`.

To check whether a run in S3 has an audit file:

```bash
rclone ls s3:ocom-oceangenomes/pacbio/PACB_YYMMDD_XX/backup_audit.txt
```

## Monitoring

```bash
# Check what has been synced
cat ~/logs/revio_sync/synced_runs.txt

# Check cron history
tail -50 ~/logs/revio_sync/cron.log

# Check a specific run's rclone log
cat ~/logs/revio_sync/sync_PACB_YYMMDD_XX.log

# Compare NAS vs synced
diff <(ls /data/revio/PACB_*/ -d | xargs -n1 basename | sort) \
     <(sort ~/logs/revio_sync/synced_runs.txt)
```

## Troubleshooting

**Cron running but nothing syncing**
- Check `cron.log` — if you see `/media/oceangenomes is not mounted`, the NAS was down at 2am. The run will be picked up the next night automatically.
- Check that the run ID exists in the OceanGenomes database (`sequencing` table).

**Partial backup**
- Remove the run from `synced_runs.txt` and re-run manually (see above).
- The script will skip the run if not all barcodes are present on the NAS yet.

**Asana notification failing**
- Check `~/asana_token.config` exists and contains a valid token.
- Test: `curl -H "Authorization: Bearer $(cat ~/asana_token.config)" https://app.asana.com/api/1.0/users/me`

**Run not in database**
- The script will log `not found in database, skipping` and skip the run.
- Add the run to the OceanGenomes database (`sequencing` + `pacbio_library` tables) then re-run.
