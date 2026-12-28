#!/bin/zsh

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="$SCRIPT_DIR/.."

cd "$SCRIPT_DIR"

set -e
ansible-playbook -i "$PROJECT_DIR/inventories/prod" --syntax-check "$PROJECT_DIR/playbooks/all.yaml"
"$SCRIPT_DIR/check_vpn_keys.sh"
"$SCRIPT_DIR/check_vpn_watchdog.sh"
"$SCRIPT_DIR/check_singles_import.sh"
python3 "$SCRIPT_DIR/check_lidarr_genre_tags.py"
"$SCRIPT_DIR/check_adguard_user_rules.sh"
"$SCRIPT_DIR/check_backup_excludes.sh"
"$SCRIPT_DIR/check_restore_snapshot.sh"
"$SCRIPT_DIR/check_app_exposure.sh"
set +e

vagrant destroy -f --no-tty

vagrant up --no-tty && \
ssh-keygen -R 192.168.121.101 && \

ansible-playbook -e 'host_key_checking=False' -i "$PROJECT_DIR/inventories/test" "$PROJECT_DIR/playbooks/all.yaml" --ssh-common-args='-o StrictHostKeyChecking=no'

vagrant destroy -f --no-tty
