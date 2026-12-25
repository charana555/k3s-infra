#!/bin/bash
set -euo pipefail

# =============================================================================
# Manual trigger for the Immich -> Dell rclone backup
# Usage: ./scripts/trigger-immich-backup.sh
#
# The CronJob itself checks node readiness and sends Discord notifications;
# this wrapper just creates a one-off Job from it and follows the logs.
# =============================================================================

JOB_NAME="immich-backup-manual-$(date +%s)"

echo "Creating job ${JOB_NAME}..."
kubectl create job --from=cronjob/immich-backup -n backup "${JOB_NAME}"

echo ""
echo "Logs (Ctrl-C stops following only - the backup keeps running):"
kubectl logs -f "job/${JOB_NAME}" -n backup

if kubectl wait --for=condition=complete --timeout=30s "job/${JOB_NAME}" -n backup >/dev/null 2>&1; then
    echo "✓ Backup completed"
else
    echo "✗ Backup failed - inspect with:"
    echo "  kubectl -n backup describe job ${JOB_NAME}"
    exit 1
fi
