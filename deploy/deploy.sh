#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

DEPLOY_HOST="${DEPLOY_HOST:-root@shimmermathlabs.com}"
DOMAIN="${DOMAIN:-metacog.shimmermathlabs.com}"
REMOTE_DIR="/opt/metacog"
SERVICE_NAME="metacog"
SITE_NAME="${DOMAIN}"

cd "${ROOT_DIR}"

echo "==> Building locally"
npm run build

echo "==> Ensuring remote user and directories on ${DEPLOY_HOST}"
ssh "${DEPLOY_HOST}" "
set -euo pipefail
id -u ${SERVICE_NAME} >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin ${SERVICE_NAME}
install -d -m 0755 ${REMOTE_DIR}
install -d -m 0755 /etc/nginx/snippets
"

echo "==> Syncing build artifacts to ${DEPLOY_HOST}:${REMOTE_DIR}"
rsync -az --delete \
  --exclude 'bin' \
  --exclude 'node_modules' \
  --exclude '.lockfile.sha256' \
  dist package.json package-lock.json \
  "${DEPLOY_HOST}:${REMOTE_DIR}/"

echo "==> Ensuring local Node binary and production dependencies"
ssh "${DEPLOY_HOST}" "
set -euo pipefail
cd ${REMOTE_DIR}
NODE_SRC=\$(readlink -f /usr/bin/node)
install -d -m 0755 ${REMOTE_DIR}/bin
if [ ! -x ${REMOTE_DIR}/bin/node ] || ! cmp -s \"\${NODE_SRC}\" ${REMOTE_DIR}/bin/node; then
  install -m 0755 \"\${NODE_SRC}\" ${REMOTE_DIR}/bin/node
fi
NEW_HASH=\$(sha256sum package-lock.json | awk '{print \$1}')
OLD_HASH=\$(cat .lockfile.sha256 2>/dev/null || true)
if [ \"\${NEW_HASH}\" != \"\${OLD_HASH}\" ] || [ ! -d node_modules ]; then
  npm ci --omit=dev --no-audit --no-fund
  echo \"\${NEW_HASH}\" > .lockfile.sha256
else
  echo 'Dependencies unchanged; skipping npm ci.'
fi
chown -R root:${SERVICE_NAME} ${REMOTE_DIR}
chmod -R u=rwX,g=rX,o= ${REMOTE_DIR}
"

echo "==> Syncing systemd unit and nginx configs"
scp -q "${SCRIPT_DIR}/metacog.service" "${DEPLOY_HOST}:/etc/systemd/system/${SERVICE_NAME}.service"
scp -q "${SCRIPT_DIR}/nginx-location.conf" "${DEPLOY_HOST}:/etc/nginx/snippets/metacog-location.conf"

if ! ssh "${DEPLOY_HOST}" "test -f /etc/nginx/sites-available/${SITE_NAME}"; then
  echo "==> Bootstrapping nginx site for ${DOMAIN}"
  scp -q "${SCRIPT_DIR}/nginx-site.conf" "${DEPLOY_HOST}:/etc/nginx/sites-available/${SITE_NAME}"
  ssh "${DEPLOY_HOST}" "
    set -euo pipefail
    ln -sfn /etc/nginx/sites-available/${SITE_NAME} /etc/nginx/sites-enabled/${SITE_NAME}
    nginx -t
    systemctl reload nginx
  "
fi

echo "==> Ensuring TLS certificate for ${DOMAIN}"
ssh "${DEPLOY_HOST}" "
set -euo pipefail
if [ ! -d /etc/letsencrypt/live/${DOMAIN} ]; then
  certbot --nginx -d ${DOMAIN} --non-interactive --agree-tos --redirect
fi
nginx -t
systemctl reload nginx
"

echo "==> Restarting ${SERVICE_NAME}.service"
ssh "${DEPLOY_HOST}" "
set -euo pipefail
systemctl daemon-reload
systemctl enable ${SERVICE_NAME}.service >/dev/null
systemctl restart ${SERVICE_NAME}.service
for i in \$(seq 1 20); do
  if curl -fsS http://127.0.0.1:8789/health >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
curl -fsS http://127.0.0.1:8789/health
echo
"

echo "==> Verifying https://${DOMAIN}/health"
curl -fsS "https://${DOMAIN}/health"
echo
echo "==> Deployed cleanly to https://${DOMAIN}/mcp"
