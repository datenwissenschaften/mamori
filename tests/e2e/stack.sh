#!/usr/bin/env bash
# End-to-end on a disposable machine (CI) as root with Docker and systemd: a fresh Trivy stack on a mounted volume
# runs its pinned image, the agent runs the Trivy scan through its job unit and refuses it once the volume is gone,
# and a hand-built stack is adopted with no difference, then refused once it differs.
# Usage: sudo tests/e2e/stack.sh
set -euo pipefail

INSTALL="$(cd "$(dirname "$0")/../../skills/mamori/scripts/stack" && pwd)/install.sh"
readonly INSTALL
STACK="$(dirname "${INSTALL}")"
readonly STACK
readonly FRESH=/srv/mamori-stack-e2e
readonly HAND=/srv/mamori-adopt-e2e
readonly FILES=(-f compose.base.yaml -f compose.mamori.yaml)

step() { echo "--- $*"; }

fails() {
    if "$@"; then
        echo "should have failed: $*" >&2
        exit 1
    fi
}

clean_up() {
    cd /
    systemctl disable --now mamori-agent.service mamori-trivy.timer >/dev/null 2>&1 || true
    rm -rf /etc/mamori/agent.yaml /usr/lib/mamori
    (cd "${HAND}/trivy" 2>/dev/null && docker compose -f docker-compose.yml down --volumes >/dev/null 2>&1) || true
    umount "${FRESH}" "${HAND}" 2>/dev/null || true
    rm -rf "${FRESH}" "${HAND}"
}
trap clean_up EXIT
trap 'echo "failed at line ${LINENO}" >&2' ERR

step "install refuses a folder that is not mounted"
mkdir -p "${FRESH}" "${HAND}"
fails bash "${INSTALL}" trivy "${FRESH}"

step "a fresh Trivy stack on the mounted volume"
mount -t tmpfs mamori-e2e "${FRESH}"
bash "${INSTALL}" trivy "${FRESH}"
cd "${FRESH}/trivy"
grep -q 'aquasec/trivy:.*@sha256:' compose.mamori.yaml
[[ -d data/cache ]]
docker compose "${FILES[@]}" run --rm trivy --version | grep -q '^Version: '

step "a second run changes nothing"
cp compose.mamori.yaml /tmp/mamori-e2e-overlay
bash "${INSTALL}" trivy "${FRESH}"
cmp compose.mamori.yaml /tmp/mamori-e2e-overlay

step "the agent runs the Trivy scan through its timer's unit"
bash "${STACK}/maintenance.sh"
mkdir -p /etc/mamori
(umask 077 && printf 'version: 1\nname: e2e\nstack_root: %s\njobs:\n  trivy: {}\n' "${FRESH}" >/etc/mamori/agent.yaml)
bash "${STACK}/agent.sh"
systemctl start mamori-job@trivy.service || { journalctl -u mamori-job@trivy -u mamori-agent --no-pager | tail -n 40; exit 1; }
report="$(find "${FRESH}/reports/trivy" -name trivy.json)"
python3 -c 'import json, sys; json.load(open(sys.argv[1]))["counts"]' "${report}"
grep -q 'aquasec/trivy' "$(dirname "${report}")/summary.md"
[[ -z "$(find "${FRESH}/trivy/scan" -name '*.tar')" ]]
curl --fail --silent --unix-socket /run/mamori/agent.sock http://agent/v1/runs | grep -q '"result": "ok"'

step "a job refuses the volume once it is not mounted"
cd /
umount "${FRESH}"
fails systemctl start mamori-job@trivy.service
curl --fail --silent --unix-socket /run/mamori/agent.sock http://agent/v1/status | grep -q '"mounted": false'
mount -t tmpfs mamori-e2e "${FRESH}"

step "a hand-built stack is adopted with no difference"
mount -t tmpfs mamori-e2e "${HAND}"
mkdir -p "${HAND}/trivy"
cd "${HAND}/trivy"
sed 's|^\(\s*image:\).*|\1 docker.io/aquasec/trivy:0.77.0|' "$(dirname "${INSTALL}")/compose/trivy/compose.base.yaml" >docker-compose.yml
docker compose -p trivy-hand -f docker-compose.yml create >/dev/null 2>&1
bash "${INSTALL}" trivy "${HAND}" adopt
grep -q '"name": "trivy-hand"' compose.mamori.yaml
grep -q 'aquasec/trivy:0.77.0@sha256:' compose.mamori.yaml

step "adopt refuses a stack that differs, and names the difference without its value"
sed -i 's|^\(\s*\)TRIVY_CACHE_DIR: /cache|&\n\1EXAMPLE_TOKEN: not-a-real-value|' docker-compose.yml
docker compose -p trivy-hand -f docker-compose.yml create --force-recreate >/dev/null 2>&1
if output="$(bash "${INSTALL}" trivy "${HAND}" adopt 2>&1)"; then
    echo "adopt should have failed" >&2
    exit 1
fi
grep -q 'services.trivy.environment.EXAMPLE_TOKEN' <<<"${output}"
fails grep -q 'not-a-real-value' <<<"${output}"

echo "stack end-to-end: all steps passed"
