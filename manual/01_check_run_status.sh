#!/bin/bash
# 01_check_run_status.sh
# Run on: amphitrite
# Usage: bash 01_check_run_status.sh PACB_YYMMDD_XX
#
# Checks a Revio run against the OceanGenomes database and the NAS.
# Reports which barcodes are expected, which are present, and which are missing.
# Use this to determine whether a run is ready to back up.

set -euo pipefail

RUN_ID="${1:-}"
if [[ -z "$RUN_ID" ]]; then
    echo "Usage: $0 PACB_YYMMDD_XX"
    exit 1
fi

NAS_DIR="/data/revio/${RUN_ID}"
SYNCED_LOG="$HOME/logs/revio_sync/synced_runs.txt"
DB_CONFIG="$HOME/postgresql_details/oceanomics.cfg"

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

echo "=== Run: $RUN_ID ==="
echo ""

# Check NAS
if [[ -d "$NAS_DIR" ]]; then
    echo "[NAS] Directory found: $NAS_DIR"
else
    echo "[NAS] ERROR: Directory not found at $NAS_DIR"
    exit 1
fi

# Check synced log
if [[ -f "$SYNCED_LOG" ]] && grep -qxF "$RUN_ID" "$SYNCED_LOG"; then
    echo "[BACKUP] Already marked as backed up in synced_runs.txt"
else
    echo "[BACKUP] Not yet marked as backed up"
fi
echo ""

# Query database for expected barcodes
echo "[DB] Querying OceanGenomes database for expected barcodes..."
expected=$(PGPASSWORD="$PG_PASS" psql -h "$PG_HOST" -p "$PG_PORT" \
    --user "$PG_USER" -d "$PG_DB" -At \
    -c "SELECT p.barcode, s.og_id, s.cell_id
        FROM sequencing s
        JOIN pacbio_library p ON s.pacbio_library_tube_id = p.pacbio_library_tube_id
        WHERE s.run_id = '${RUN_ID}'
        ORDER BY s.cell_id, p.barcode;" 2>/dev/null)

if [[ -z "$expected" ]]; then
    echo "[DB] WARNING: Run not found in database. Cannot verify completion."
    exit 1
fi

echo "[DB] Expected samples:"
printf "%-12s %-12s %s\n" "BARCODE" "OG_ID" "CELL"
echo "--------------------------------------"
while IFS='|' read -r barcode og_id cell_id; do
    printf "%-12s %-12s %s\n" "$barcode" "$og_id" "${cell_id:-—}"
done <<< "$expected"
echo ""

# Check NAS for each barcode
echo "[NAS] Checking hifi_reads on NAS..."
printf "%-12s %s\n" "BARCODE" "STATUS"
echo "--------------------------------------"
all_present=true
while IFS='|' read -r barcode og_id cell_id; do
    [[ -z "$barcode" ]] && continue
    pbi_file=$(find "$NAS_DIR" -path "*/hifi_reads/*.${barcode}.bam.pbi" 2>/dev/null | head -1)
    if [[ -n "$pbi_file" ]]; then
        printf "%-12s PRESENT  (%s)\n" "$barcode" "$(basename "$(dirname "$(dirname "$pbi_file")")")"
    else
        printf "%-12s MISSING\n" "$barcode"
        all_present=false
    fi
done <<< "$expected"

echo ""
if $all_present; then
    echo "[RESULT] All barcodes present on NAS — run is ready to back up."
else
    echo "[RESULT] Some barcodes still missing — run is still in progress."
fi
