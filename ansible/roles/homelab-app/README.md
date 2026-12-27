Role Name
=========

An opinionated role to deploy a simple in my homelab setting. Used to easily install and manage new apps.

Requirements
------------

None.

Role Variables
--------------

- `homelab_app_exposed` (default `true`): whether Traefik routes `<name>.<homelab_app_apps_domain>` to the port `homelab_app_internal_port` of the app's main service. When `false`, the main service stays on the Traefik network (to reach the other apps by their container name, and be reached by them) with `traefik.enable: "false"` and no router nor service label, and `homelab_app_internal_port` and `homelab_app_apps_domain` are not needed. For an app with nothing to look at, such as `playbooks/apps/beets`. Checked by `test/check_app_exposure.sh`.

Backups, backup on demand and restore
-------------------------------------

Each entry of `homelab_app_backups` backs up one volume of the app with restic, into a repository of its own (`<remote>/<app>/<volume>`). The deployment writes two scripts on the host, in `homelab_app_target_root_dir`: `backup-<volume>.sh`, which cron runs at the entry's `cron` time, and `restore-<volume>.sh`. The backup script stops the app's container, backs the volume up, applies the retention and restarts the container.

What a snapshot holds, and for how long:

- The paths listed in the entry's `exclude` are not in a snapshot, so a restore does not bring them back. Checked by `test/check_backup_excludes.sh`.
- The retention runs at the end of every backup, on demand or not. It keeps the last snapshot of each of the last `homelab_app_backups_retention_daily` days (7 by default), then of the weeks, months and years of the other `homelab_app_backups_retention_*` variables. A backup on demand is therefore replaced by a later backup of the same day, cron's included, and is gone after `homelab_app_backups_retention_daily` days unless it is the last of its week, month or year.

All commands are run from `ansible/`. `ANSIBLE_STDOUT_CALLBACK=default` is part of them: `ansible.cfg` sets the `dense` display, which prints no task result, so neither restic's output nor the snapshot's identifier.

Back up on demand (`playbooks/backup-app.yaml`):

    ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/backup-app.yaml -e app=lidarr -e backup_volume=config

- `backup_volume` (optional): the volume to back up. Without it, every `backup-*.sh` of the app is run. The playbook fails when there is none to run.
- The app is stopped for the time of the backup. It is the whole script cron runs: the backup, the retention, the statistics file, and the webhook message if it fails.
- The script's output is shown, also when it fails. restic's line `snapshot <id> saved` gives the identifier to restore that backup later.

Restore (`playbooks/restore-app.yaml`):

    ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/restore-app.yaml -e app=lidarr -e restore_volume=config -e restore_snapshot=<id>

- `restore_volume` (optional): the volume to restore. Without it, every volume of the app that has a restore script.
- `restore_snapshot` (optional): the identifier of the snapshot to restore. Without it, `latest` is restored. It needs `restore_volume` (a snapshot belongs to one volume's repository): without it the playbook fails before anything is stopped.
- The app is stopped, the volume is replaced by the snapshot's content, and the app is started again from the compose file on the host. A snapshot that does not exist makes the restore fail before the volume is touched.
- The restore script on the host is the one written by the app's last deployment: one written before `restore_snapshot` existed ignores it and restores `latest`. Deploy the app's playbook first.

`test/check_restore_snapshot.sh` checks the restore script: given a snapshot's identifier it leaves the volume with that snapshot's content exactly, given none it restores the latest, and given an identifier that does not exist it fails and leaves the volume untouched.

Dependencies
------------

None.

Example Playbook
----------------

    - name: "Deploy qbittorrent"
      hosts: servarr
      roles:
        - homelab-app
      vars:
        homelab_app_name: qbittorrent
        homelab_app_cpus: 1.5
        homelab_app_traefik_network: traefik
        homelab_app_apps_domain: "{{ homeserver_domain }}"
        homelab_app_internal_port: 8080
        homelab_app_compose_template: "resources/qbittorrent/compose.yml.j2"
        homelab_app_volume_names:
          - config
        homelab_app_backups:
          - volume: config
            cron: "35 6 * * *"
            # Optional: paths not to back up, relative to the root of the volume
            exclude:
              - logs

License
-------

MIT

Author Information
------------------

Quentin Bonnet, software engineer, Q.Bonnet Software&IT ([website](https://bonnet.software)).
