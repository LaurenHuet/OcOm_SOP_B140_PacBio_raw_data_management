#!/bin/bash
# 03_verify_backup.sh
# Run on: amphitrite (or any machine with rclone configured)
# Usage: bash 03_verify_backup.sh PACB_YYMMDD_XX
#
# Verifies a completed backup by comparing file counts and sizes between
# the NAS and S3, and checks that the backup_audit.txt is present in S3.

set -euo pipefail

RUN_ID="${1:-}"
if [[ -z "$RUN_ID" ]]; then
    echo "Usage: $0 PACB_YYMMDD_XX"
    exit 1
fi

NAS_DIR="/data/revio/${RUN_ID}"
ACACIA_BASE="s3:ocom-oceangenomes"

# Try WGS path first, fall back to RNA
if rclone lsf "${ACACIA_BASE}/pacbio/${RUN_ID}/" &>/dev/null; then
    acacia_dest="${ACACIA_BASE}/pacbio/${RUN_ID}"
    lib_type="HiFi WGS"
elif rclone lsf "${ACACIA_BASE}/pacbio-rna/${RUN_ID}/" &>/dev/null; then
    acacia_dest="${ACACIA_BASE}/pacbio-rna/${RUN_ID}"
    lib_type="Kinnex RNA"
else
    echo "ERROR: $RUN_ID not found in S3 under pacbio/ or pacbio-rna/"
    exit 1
fi

echo "=== Backup verification: $RUN_ID ==="
echo "Type:        $lib_type"
echo "S3 path:     $acacia_dest"
echo ""

# NAS stats
if [[ -d "$NAS_DIR" ]]; then
    nas_size=$(du -sb "$NAS_DIR" 2>/dev/null | cut -f1)
    nas_files=$(find "$NAS_DIR" -type f 2>/dev/null | wc -l)
    echo "[NAS] Size:  $(numfmt --to=iec-i --suffix=B "$nas_size")  ($nas_files files)"
else
    echo "[NAS] Directory not found — run may have been removed from NAS"
    nas_size=0
    nas_files=0
fi

# S3 stats
s3_info=$(rclone size "$acacia_dest" 2>/dev/null)
s3_files=$(echo "$s3_info" | grep "Total objects" | grep -oP '\d+')
s3_bytes=$(echo "$s3_info" | grep "Total size" | grep -oP '\d+(?= Byte)')
s3_size_human=$(echo "$s3_info" | grep "Total size" | grep -oP '[\d.]+ \w+(?= \()')
echo "[S3]  Size:  ${s3_size_human}  ($s3_files files)"
echo ""

# Comparison
if [[ "$nas_files" -gt 0 ]]; then
    if [[ "$nas_files" -eq "$s3_files" ]]; then
        echo "[FILES] Match: $nas_files files on both NAS and S3"
    else
        echo "[FILES] MISMATCH: NAS=$nas_files  S3=$s3_files"
    fi

    size_diff=$(( nas_size - s3_bytes ))
    if [[ "${size_diff#-}" -lt 1048576 ]]; then
        echo "[SIZE]  Match (within 1 MiB tolerance)"
    else
        echo "[SIZE]  MISMATCH: NAS=$(numfmt --to=iec-i --suffix=B "$nas_size")  S3=$(numfmt --to=iec-i --suffix=B "$s3_bytes")"
    fi
    echo ""
fi

# Check audit file
echo "[AUDIT] Checking for backup_audit.txt in S3..."
if rclone cat "$acacia_dest/backup_audit.txt" 2>/dev/null; then
    echo ""
    echo "[AUDIT] Audit file found."
else
    echo "[AUDIT] WARNING: No backup_audit.txt found in S3."
fi
