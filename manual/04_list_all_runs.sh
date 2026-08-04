#!/bin/bash
# 04_list_all_runs.sh
# Run on: amphitrite or Pawsey (any machine with rclone configured)
# Usage: bash 04_list_all_runs.sh
#
# Lists all Revio runs in S3 across both buckets (pacbio/ and pacbio-rna/),
# showing which have a backup_audit.txt (i.e. were backed up with this pipeline).
# Compares against the local NAS if run from amphitrite.

set -euo pipefail

ACACIA_BASE="s3:ocom-oceangenomes"
SYNCED_LOG="$HOME/logs/revio_sync/synced_runs.txt"

echo "=== Revio runs in S3 ==="
echo ""

for bucket_path in "pacbio" "pacbio-rna"; do
    echo "--- $bucket_path ---"
    printf "%-30s %s\n" "RUN" "AUDIT"
    echo "----------------------------------------------"
    runs=$(rclone lsf "${ACACIA_BASE}/${bucket_path}/" 2>/dev/null | grep "^PACB_" | tr -d '/')
    if [[ -z "$runs" ]]; then
        echo "(none)"
    else
        while IFS= read -r run; do
            if rclone lsf "${ACACIA_BASE}/${bucket_path}/${run}/backup_audit.txt" &>/dev/null; then
                audit="audit present"
            else
                audit="NO AUDIT FILE"
            fi
            printf "%-30s %s\n" "$run" "$audit"
        done <<< "$runs"
    fi
    echo ""
done

# If on amphitrite, show what's on NAS but not in S3
if [[ -d /data/revio ]]; then
    echo "--- On NAS but not yet backed up ---"
    for run_dir in /data/revio/PACB_*/; do
        run=$(basename "$run_dir")
        if ! rclone lsf "${ACACIA_BASE}/pacbio/${run}/" &>/dev/null && \
           ! rclone lsf "${ACACIA_BASE}/pacbio-rna/${run}/" &>/dev/null; then
            synced_status=""
            [[ -f "$SYNCED_LOG" ]] && grep -qxF "$run" "$SYNCED_LOG" && synced_status=" (marked synced locally — possible mismatch!)"
            echo "  $run$synced_status"
        fi
    done
fi
