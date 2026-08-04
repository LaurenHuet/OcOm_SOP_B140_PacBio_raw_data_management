#!/bin/bash
# 05_download_run_pawsey.sh
# Run on: Pawsey (Setonix or Acacia login node)
# Usage: bash 05_download_run_pawsey.sh PACB_YYMMDD_XX /path/to/destination
#
# Downloads a single Revio run from S3 to a local path on Pawsey.
# Verifies the download by checksum.

set -euo pipefail

RUN_ID="${1:-}"
DEST_DIR="${2:-}"

if [[ -z "$RUN_ID" || -z "$DEST_DIR" ]]; then
    echo "Usage: $0 PACB_YYMMDD_XX /path/to/destination"
    echo ""
    echo "Example:"
    echo "  $0 PACB_260511_AMD /scratch/pawsey0964/lhuet/revio"
    exit 1
fi

ACACIA_BASE="s3:ocom-oceangenomes"

# Find the run in S3
if rclone lsf "${ACACIA_BASE}/pacbio/${RUN_ID}/" &>/dev/null; then
    acacia_src="${ACACIA_BASE}/pacbio/${RUN_ID}"
elif rclone lsf "${ACACIA_BASE}/pacbio-rna/${RUN_ID}/" &>/dev/null; then
    acacia_src="${ACACIA_BASE}/pacbio-rna/${RUN_ID}"
else
    echo "ERROR: $RUN_ID not found in S3 under pacbio/ or pacbio-rna/"
    exit 1
fi

mkdir -p "$DEST_DIR/$RUN_ID"

echo "=== Downloading $RUN_ID ==="
echo "Source:      $acacia_src"
echo "Destination: $DEST_DIR/$RUN_ID"
echo ""

# Show audit info if available
echo "--- Backup provenance ---"
rclone cat "$acacia_src/backup_audit.txt" 2>/dev/null || echo "(no audit file found)"
echo ""

rclone sync "$acacia_src" "$DEST_DIR/$RUN_ID" \
    --transfers 8 \
    --checkers 16 \
    --checksum \
    --progress

echo ""
echo "Download complete: $DEST_DIR/$RUN_ID"
