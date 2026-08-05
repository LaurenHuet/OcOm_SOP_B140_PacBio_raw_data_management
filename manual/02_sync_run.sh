#!/bin/bash
# 02_sync_run.sh
# Run on: amphitrite
# Usage: bash 02_sync_run.sh PACB_YYMMDD_XX
#
# Manually syncs a single Revio run from the NAS to S3.
# Removes the run from synced_runs.txt first if it was previously marked complete
# (e.g. to re-sync a partial backup).
# Creates an Asana task and writes a backup_audit.txt on success.

set -euo pipefail

RUN_ID="${1:-}"
if [[ -z "$RUN_ID" ]]; then
    echo "Usage: $0 PACB_YYMMDD_XX"
    exit 1
fi

NAS_DIR="/data/revio/${RUN_ID}"
ACACIA_BASE="s3:ocom-oceangenomes"
LOG_DIR="$HOME/logs/revio_sync"
SYNCED_LOG="$LOG_DIR/synced_runs.txt"
ASANA_TOKEN_FILE="$HOME/asana_token.config"
ASANA_WORKSPACE_GID="1103015454494961"
ASANA_USER_GID="1203755755031589"
DB_CONFIG="$HOME/postgresql_details/oceanomics.cfg"

mkdir -p "$LOG_DIR"

if [[ ! -f "$DB_CONFIG" ]]; then
    echo "ERROR: database config not found at $DB_CONFIG"
    echo "See the README for setup instructions."
    exit 1
fi
_cfg() { grep "^${1}" "$DB_CONFIG" | sed 's/.*= *//'; }
PG_HOST=$(  _cfg host)
PG_PORT=$(  _cfg port)
PG_DB=$(    _cfg dbname)
PG_USER=$(  _cfg user)
PG_PASS=$(  _cfg password)

if [[ ! -d "$NAS_DIR" ]]; then
    echo "ERROR: $NAS_DIR not found on NAS"
    exit 1
fi

if ! mountpoint -q /media/oceangenomes; then
    echo "ERROR: NAS not mounted at /media/oceangenomes"
    exit 1
fi

# Remove from synced log if present (allows re-sync)
if grep -qxF "$RUN_ID" "$SYNCED_LOG" 2>/dev/null; then
    echo "NOTE: $RUN_ID was in synced_runs.txt — removing so it will be re-synced"
    sed -i "/^${RUN_ID}$/d" "$SYNCED_LOG"
fi

# Detect library type
if grep -rl --include="*.metadata.xml" "<LibraryType>masSeq</LibraryType>" "$NAS_DIR" \
        2>/dev/null | grep -qv "_preview_"; then
    lib_type="rna"
    type_label="Kinnex RNA"
    acacia_dest="$ACACIA_BASE/pacbio-rna/$RUN_ID"
else
    lib_type="wgs"
    type_label="HiFi WGS"
    acacia_dest="$ACACIA_BASE/pacbio/$RUN_ID"
fi

pbi_count=$(find "$NAS_DIR" -path "*/hifi_reads/*.bam.pbi" 2>/dev/null | grep -v unassigned | wc -l)

echo "=== Syncing $RUN_ID ==="
echo "Type:        $type_label"
echo "SMRT cells:  $pbi_count"
echo "Source:      $NAS_DIR"
echo "Destination: $acacia_dest"
echo ""

run_log="$LOG_DIR/sync_${RUN_ID}.log"

rclone sync "$NAS_DIR" "$acacia_dest" \
    --transfers 4 \
    --checkers 8 \
    --checksum \
    --progress \
    --log-file "$run_log" \
    --log-level INFO

echo ""
echo "Sync complete. Writing audit file..."

local_audit="$LOG_DIR/backup_audit_${RUN_ID}.txt"
{
    echo "run:          $RUN_ID"
    echo "type:         $type_label"
    echo "smrt_cells:   $pbi_count"
    echo "source:       $NAS_DIR"
    echo "destination:  $acacia_dest"
    echo "backed_up_at: $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "backed_up_by: $(hostname)"
    echo "rclone:       $(rclone version | head -1)"
    echo "checksum:     verified (rclone --checksum)"
} > "$local_audit"

rclone copyto "$local_audit" "$acacia_dest/backup_audit.txt" \
    && echo "Audit file uploaded to $acacia_dest/backup_audit.txt" \
    || echo "WARNING: audit file upload failed"

echo "$RUN_ID" >> "$SYNCED_LOG"
echo "$RUN_ID marked as complete in synced_runs.txt"

# Asana notification
if [[ -f "$ASANA_TOKEN_FILE" ]]; then
    token=$(cat "$ASANA_TOKEN_FILE")
    curl -s -o /dev/null -w "%{http_code}" \
        -X POST "https://app.asana.com/api/1.0/tasks" \
        -H "Authorization: Bearer ${token}" \
        -H "Content-Type: application/json" \
        -d "{
            \"data\": {
                \"name\": \"Revio backup complete — ${RUN_ID}\",
                \"notes\": \"Run: ${RUN_ID}\nType: ${type_label}\nSMRT cells: ${pbi_count}\nDestination: ${acacia_dest}\nSynced: $(date '+%Y-%m-%d %H:%M %Z')\",
                \"assignee\": \"${ASANA_USER_GID}\",
                \"workspace\": \"${ASANA_WORKSPACE_GID}\"
            }
        }" | grep -q "^201$" \
        && echo "Asana task created" \
        || echo "WARNING: Asana notification failed"
else
    echo "NOTE: No Asana token found at $ASANA_TOKEN_FILE — skipping notification"
fi

echo ""
echo "Done. Log: $run_log"
