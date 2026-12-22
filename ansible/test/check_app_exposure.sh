#!/bin/zsh
# An app is exposed through Traefik unless its playbook says otherwise (homelab_app_exposed, see
# roles/homelab-app). Renders the role's compose patch for both: the patch of an exposed app is the one
# the role rendered before the switch existed (fixtures/patch-exposed.yml, byte for byte), and the patch
# of an app that is not exposed disables Traefik, carries no router nor service label, and needs
# neither a domain nor a port.
# Runs on the controller only: nothing connects to the hosts.

SCRIPT_DIR="${0:A:h}"
cd "$SCRIPT_DIR/.." # ansible.cfg is read from the current directory

set -e
export EXPOSURE_TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$EXPOSURE_TEST_DIR"' EXIT

ansible-playbook test/check_app_exposure.yaml > "$EXPOSURE_TEST_DIR/render.log" 2>&1 \
  || { cat "$EXPOSURE_TEST_DIR/render.log"; echo "FAIL: the patch of an app that is not exposed"; exit 1; }

diff -u test/fixtures/patch-exposed.yml "$EXPOSURE_TEST_DIR/patch-exposed.yml" \
  || { echo "FAIL: the patch of an exposed app changed"; exit 1; }

echo "OK: an exposed app keeps its patch, an app that is not exposed gets no Traefik route"
