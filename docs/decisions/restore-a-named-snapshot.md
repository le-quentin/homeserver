# Restore a named snapshot

Decided 2026-12-27, with the move of Lidarr to the official image (`ansible/playbooks/apps/lidarr/`).

The restore script of the `homelab-app` role (`restore-<volume>.sh` on the host) takes an optional first argument, the identifier of the snapshot to restore, and restores `latest` when it is given none. `playbooks/restore-app.yaml` passes it from `-e restore_snapshot=<id>`, which needs `-e restore_volume=<volume>`: a snapshot belongs to one volume's repository. Its counterpart, `playbooks/backup-app.yaml`, runs an app's backup script on demand and shows its output, where restic prints the identifier (`snapshot <id> saved`).

Why: a change that migrates an app's data one way (a new image that upgrades a database) needs a way back to the state from just before. Restoring `latest` does not give it: the daily backup that follows the migration makes the migrated data the latest snapshot. And nothing but cron ran a backup, so there was no way to take that state on demand.

Why not a tag on the fresh backup, kept out of the retention: it needs a second mechanism to keep the tagged snapshot (`forget --keep-tag`, in every app's backup script) and a third to remove it once it is no longer needed.

Why not stopping the cron for the time of the migration: it is state left on the host by hand, to be put back by hand, and a forgotten one means no backup at all.

What the retention then imposes: it keeps the last snapshot of each of the last `homelab_app_backups_retention_daily` days (7). A backup on demand is replaced by a later backup of the same day, so it is made after that day's cron backup; and it is gone once it is older than those days, so the way back is decided within 6 days.

Why a playbook for the backup on demand, and not an SSH command: it needs nothing but the inventory, as the restore does. Both are run with `ANSIBLE_STDOUT_CALLBACK=default`: `ansible.cfg` sets the `dense` display, which prints no task result, and it is not changed (it is every deployment's display).

Every existing use is unchanged: without `restore_snapshot`, `latest` is restored (`restore-servarr.sh` calls it so), and the backup scripts are those cron runs, untouched.

A deployment is what puts the new restore script on the host: each app's `restore-<volume>.sh` is rewritten at that app's next deployment. Until then the host keeps the old script, which ignores the argument and restores `latest`: deploy the app before restoring a named snapshot.

The restore's temporary volume, `<app>-<volume>-restore`, is handled as before: a restore that fails leaves it on the host (see `docs/backlog.md`).

`ansible/test/check_restore_snapshot.sh` runs the rendered backup and restore scripts on a fake volume and a local repository: a named snapshot is restored exactly, `latest` by default, and an identifier that does not exist fails without touching the volume.
