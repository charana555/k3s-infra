#!/bin/bash
set -e

# Creates immich-backup-secrets in the backup namespace:
#   discord-webhook-url - Discord webhook for backup notifications.
#                         Reuse the same webhook Beszel alerts through
#                         (Beszel hub -> Notifications, or Discord channel
#                         Settings -> Integrations -> Webhooks).
#   serve-password      - Shared secret between immich-backup-serve (rclone
#                         WebDAV on the Dell) and the immich-backup CronJob.
#
# Kept out-of-band on purpose (no template in manifests/): ArgoCD self-heal
# must never be able to revert real credentials to placeholders - same
# pattern as scripts/create-sftpgo-secrets.sh.
#
# Usage: ./scripts/create-immich-backup-secrets.sh   (run where kubectl works)

echo "Creating immich-backup-secrets in the backup namespace..."
echo ""

read -p "Discord webhook URL: " DISCORD_WEBHOOK_URL
if [ -z "$DISCORD_WEBHOOK_URL" ]; then
    echo "Webhook URL is required."
    exit 1
fi

read -p "Serve password [press Enter to generate]: " SERVE_PASSWORD
if [ -z "$SERVE_PASSWORD" ]; then
    SERVE_PASSWORD=$(openssl rand -hex 16)
    echo "Generated password: ${SERVE_PASSWORD}"
fi

# Must be alphanumeric: it is embedded in the rclone WebDAV URL on the client
if ! echo "$SERVE_PASSWORD" | grep -qE '^[A-Za-z0-9]+$'; then
    echo "Password must be alphanumeric only (no symbols - it goes into a URL)."
    exit 1
fi

kubectl create secret generic immich-backup-secrets \
    --from-literal=discord-webhook-url="$DISCORD_WEBHOOK_URL" \
    --from-literal=serve-password="$SERVE_PASSWORD" \
    --namespace=backup \
    --dry-run=client -o yaml | kubectl apply -f -

echo ""
echo "Secret 'immich-backup-secrets' created/updated in the backup namespace"
echo ""
echo "Next steps:"
echo "1. Merge to main - ArgoCD deploys manifests/06-backup/ within ~3 minutes"
echo "2. Verify the serve pod:  kubectl -n backup get pods -o wide"
echo "3. Test the backup:       ./scripts/trigger-immich-backup.sh"
