#!/bin/bash
# sync_revio_to_acacia.sh
# Syncs completed Revio runs from NAS to Acacia S3.
# Completion is detected by the presence of a .bam.pbi index in hifi_reads/.
# Library type is detected from metadata XML: masSeq → pacbio-rna, otherwise → pacbio.
# Already-synced runs are tracked in SYNCED_LOG to avoid re-uploading.
# Creates an Asana task on successful sync.

set -euo pipefail

LOCKFILE="/tmp/sync_revio.lock"

# Prevent two instances running simultaneously (e.g. manual run overlapping with cron)
if ! mkdir "$LOCKFILE" 2>/dev/null; then
    echo "$(date): Another instance is already running (lockfile $LOCKFILE exists), exiting"
    exit 0
fi
trap 'rm -rf "$LOCKFILE"' EXIT

NAS_RUNS="/data/revio"
ACACIA_BASE="s3:ocom-oceangenomes"
LOG_DIR="$HOME/logs/revio_sync"
SYNCED_LOG="$LOG_DIR/synced_runs.txt"
ASANA_TOKEN_FILE="$HOME/asana_token.config"
ASANA_WORKSPACE_GID="1103015454494961"
ASANA_USER_GID="1203755755031589"
DB_CONFIG="$HOME/postgresql_details/oceanomics.cfg"

mkdir -p "$LOG_DIR"
touch "$SYNCED_LOG"

if [[ ! -f "$DB_CONFIG" ]]; then
    echo "$(date): ERROR — database config not found at $DB_CONFIG, exiting" | tee -a "$LOG_DIR/cron.log"
    exit 1
fi
_cfg() { grep "^${1}" "$DB_CONFIG" | sed 's/.*= *//'; }
PG_HOST=$(  _cfg host)
PG_PORT=$(  _cfg port)
PG_DB=$(    _cfg dbname)
PG_USER=$(  _cfg user)
PG_PASS=$(  _cfg password)

# Bail out if the NAS isn't mounted — prevents rclone from seeing an empty dir
# and thinking there's nothing to sync (or worse, syncing nothing over something)
if ! mountpoint -q /media/oceangenomes; then
    echo "$(date): /media/oceangenomes (NAS) is not mounted, exiting" | tee -a "$LOG_DIR/cron.log"
    exit 1
fi

# Detect library type from metadata XML.
# Kinnex/MAS-seq RNA runs have <LibraryType>masSeq</LibraryType>.
# Returns "rna" or "wgs".
detect_library_type() {
    local run_dir="$1"
    if grep -rl --include="*.metadata.xml" "<LibraryType>masSeq</LibraryType>" "$run_dir" \
            2>/dev/null | grep -qv "_preview_"; then
        echo "rna"
    else
        echo "wgs"
    fi
}

# Create an Asana task in the sequencing project for a completed sync.
notify_asana() {
    local run_name="$1"
    local lib_type="$2"
    local dest="$3"
    local pbi_count="$4"

    [[ ! -f "$ASANA_TOKEN_FILE" ]] && { echo "$(date): Asana token not found, skipping notification"; return; }
    local token
    token=$(cat "$ASANA_TOKEN_FILE")

    local type_label
    [[ "$lib_type" == "rna" ]] && type_label="Kinnex RNA" || type_label="HiFi WGS"

    local task_name="Revio backup complete — ${run_name}"
    local task_notes="Run: ${run_name}\nType: ${type_label}\nSMRT cells: ${pbi_count}\nDestination: ${dest}\nSynced: $(date '+%Y-%m-%d %H:%M %Z')"

    curl -s -o /dev/null -w "%{http_code}" \
        -X POST "https://app.asana.com/api/1.0/tasks" \
        -H "Authorization: Bearer ${token}" \
        -H "Content-Type: application/json" \
        -d "{
            \"data\": {
                \"name\": \"${task_name}\",
                \"notes\": \"${task_notes}\",
                \"assignee\": \"${ASANA_USER_GID}\",
                \"workspace\": \"${ASANA_WORKSPACE_GID}\"
            }
        }" | grep -q "^201$" \
        && echo "$(date): Asana task created for $run_name" \
        || echo "$(date): WARNING — Asana notification failed for $run_name"
}

synced=0
skipped=0
failed=0

for run_dir in "$NAS_RUNS"/PACB_*/; do
    [[ -d "$run_dir" ]] || continue
    run_name=$(basename "$run_dir")

    # Skip runs we've already successfully synced
    if grep -qxF "$run_name" "$SYNCED_LOG"; then
        (( skipped++ )) || true
        continue
    fi

    # Check completion against the database: get expected barcodes for this run,
    # then verify every one has a .hifi_reads.bcXXXX.bam.pbi on the NAS.
    expected_barcodes=$(PGPASSWORD="$PG_PASS" psql -h "$PG_HOST" -p "$PG_PORT" \
        --user "$PG_USER" -d "$PG_DB" -At \
        -c "SELECT p.barcode FROM sequencing s
            JOIN pacbio_library p ON s.pacbio_library_tube_id = p.pacbio_library_tube_id
            WHERE s.run_id = '${run_name}';" 2>/dev/null)

    if [[ -z "$expected_barcodes" ]]; then
        echo "$(date): $run_name — not found in database, skipping"
        continue
    fi

    missing=0
    pbi_count=0
    while IFS= read -r barcode; do
        [[ -z "$barcode" ]] && continue
        found=$(find "$run_dir" -path "*/hifi_reads/*.${barcode}.bam.pbi" 2>/dev/null | wc -l)
        if [[ "$found" -eq 0 ]]; then
            (( missing++ )) || true
        else
            (( pbi_count++ )) || true
        fi
    done <<< "$expected_barcodes"

    if [[ "$missing" -gt 0 ]]; then
        echo "$(date): $run_name — $missing barcode(s) not yet on NAS, still in progress, skipping"
        continue
    fi

    # Route to the correct bucket based on library type
    lib_type=$(detect_library_type "$run_dir")
    if [[ "$lib_type" == "rna" ]]; then
        acacia_dest="$ACACIA_BASE/pacbio-rna/$run_name"
    else
        acacia_dest="$ACACIA_BASE/pacbio/$run_name"
    fi

    echo "$(date): Syncing $run_name → $acacia_dest ($pbi_count SMRT cell(s), type=$lib_type)"
    run_log="$LOG_DIR/sync_${run_name}.log"

    if rclone sync "$run_dir" "$acacia_dest" \
            --transfers 4 \
            --checkers 8 \
            --checksum \
            --progress \
            --log-file "$run_log" \
            --log-level INFO; then
        echo "$run_name" >> "$SYNCED_LOG"
        echo "$(date): OK — $run_name synced successfully"

        # Write audit file and upload it to S3 alongside the run data
        local_audit="$LOG_DIR/backup_audit_${run_name}.txt"
        [[ "$lib_type" == "rna" ]] && type_label="Kinnex RNA" || type_label="HiFi WGS"
        {
            echo "run:          $run_name"
            echo "type:         $type_label"
            echo "smrt_cells:   $pbi_count"
            echo "source:       $run_dir"
            echo "destination:  $acacia_dest"
            echo "backed_up_at: $(date '+%Y-%m-%d %H:%M:%S %Z')"
            echo "backed_up_by: $(hostname)"
            echo "rclone:       $(rclone version --check 2>/dev/null | head -1 || rclone version | head -1)"
            echo "checksum:     verified (rclone --checksum)"
        } > "$local_audit"
        rclone copyto "$local_audit" "$acacia_dest/backup_audit.txt" \
            && echo "$(date): Audit file uploaded to $acacia_dest/backup_audit.txt" \
            || echo "$(date): WARNING — audit file upload failed for $run_name"

        notify_asana "$run_name" "$lib_type" "$acacia_dest" "$pbi_count"
        (( synced++ )) || true
    else
        echo "$(date): FAILED — $run_name, see $run_log" | tee -a "$LOG_DIR/cron.log"
        (( failed++ )) || true
    fi
done

echo "$(date): Done. Synced=$synced Skipped(already done)=$skipped Failed=$failed" \
    | tee -a "$LOG_DIR/cron.log"
