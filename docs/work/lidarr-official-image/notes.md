# Lidarr on the official image: notes for the spec

Interview session: 2e3d2713-e026-45ad-a056-7eff01049e26

## Goal

Lidarr runs a third-party image, `blampe/lidarr:lidarr-plugins-2.13.1.4678`, taken in 2025 as a quick fix when Lidarr's metadata server broke: the LinuxServer image of the old `plugins` branch plus an nginx proxy that sends metadata queries to `api.musicinfo.pro`. It was never updated since, and searching for and adding an artist no longer works there. The official stable release now has plugin support, so the fork is no longer needed.

Done, for the user: Lidarr runs the official stable image, pinned; its library, history, settings and installed plugin (Tubifarry, in `plugins/TypNull` of the config volume) are still there after the database migration; the second instance `lidarr-plugins` is gone from the repository and from the host, its volume kept; and a written procedure in the repository takes them through the migration step by step, its checks and its way back. The user deploys and migrates themselves: the project never lets an agent connect to the hosts. They want the whole change prepared without further questions where none is needed, and a report at the end.

This is the second of three steps on the music flow: singles are imported by beets (done, `ansible/playbooks/apps/beets/`); this one; then slskd as a fallback download source inside Lidarr through a plugin, which needs this one.

## Decisions

- Image: `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54`, the `latest` (stable) tag of LinuxServer on 2026-12-23, pinned by its version as every image of the repository is (default: the image the fork is built on, same PUID/PGID and `/config` layout; 3.1.6.5079 is the first stable release with plugin support, "You don't need to switch branches", wiki.servarr.com/lidarr/plugins-install). Not the 4.0 pre-releases (default: they move to .NET 10, and nothing read says what that does to plugins).
- The migration is done directly on the main instance, with the way back ready, not rehearsed first on another instance (user). Before the deployment: a fresh backup of the `lidarr-config` volume and a backup zip made by Lidarr itself (System > Backup) downloaded by the user. If the migration fails or Lidarr is unusable after it: the previous image is put back and the volume restored with the existing `playbooks/restore-app.yaml`.
- The way back must restore the state from before the migration, not merely the latest snapshot: the role's restore script (`restic-restore.sh.j2`) restores `latest`, and the daily backup at 06:45 would make the migrated database the latest. The procedure must say so and handle it (default: the simplest that holds, the writer's to choose, see Open).
- The procedure lives in the repository, next to the app (default: `ansible/playbooks/apps/lidarr/README.md`, as beets and the VPN watchdog have theirs), each step a command the user runs and what they must see.
- After the migration Lidarr uses the official metadata server, and the user tries adding an artist (user). The procedure describes the fallback: setting `api.musicinfo.pro` through the Tubifarry plugin (Settings > Metadata, "Metadata Consumers", "Lidarr Custom", both boxes, the URL in "Metadata Source", then a restart; from blampe/hearring-aid's self-hosted guide), done by the user in the UI, nothing of it in the repository. Adding an artist by its MusicBrainz identifier is the workaround to mention while text search is broken upstream.
- The `lidarr-plugins` instance is removed: its playbook folder, its container and its files on the host; its Docker volume `lidarr-plugins-config` is kept, for the user to delete by hand (user). The role's `remove.yml` deletes the volumes too, so it cannot be used as it is for this.
- Plugins after the upgrade: the procedure has the user check System > Plugins and update or reinstall Tubifarry from its GitHub URL if Lidarr does not load it (default: nothing read says whether a plugin installed under 2.13 survives, and 3.1.6 moved plugins to .NET 8). Tubifarry is kept through the migration only as the safety net for the metadata fallback below; the procedure then says it can be uninstalled once adding an artist works on the official server, unless the user uses its other features (user, 2026-12-27: asked what it would still be for). The plugin for slskd in the next step is not chosen yet.
- The comments of `compose.yml.j2` about the quick-fix images go, the decision is recorded in `docs/decisions/`, and the README's and backlog's mentions follow (default: the docs say what is true).
- Base branch: `master`.

## Non-goals

- slskd as a download source inside Lidarr (a plugin, automatic search only, torrents preferred): the next step, postponed by the user.
- Changing Lidarr's settings, profiles or root folder, or managing them from the repository.
- Importing the albums waiting in `/mnt/media/downloads/soulseek`: done by hand in Lidarr.
- Updating Navidrome, slskd or the other servarr apps.

## OKs given

- Replacing Lidarr's image, which migrates its database one way at the next deployment: yes, with the way back above.
- Removing the `lidarr-plugins` container and its files on the host, its volume kept: yes.
- Linking git-crypt's key into this change's worktree: yes (the user asked for a worktree of its own, and agreed to this link for the two previous ones). A worktree cannot be checked out here otherwise: git-crypt looks for its key in `.git/worktrees/<name>/git-crypt`. This one was made with `git worktree add --no-checkout`, a symlink `.git/worktrees/lidarr-official-image/git-crypt -> ../../git-crypt`, then `git reset --hard HEAD`. A new worktree's venv has no Ansible: borrow the main checkout's, `PATH=/home/quentin/perso/homeserver/.venv/bin:$PATH`.
- Not given, and not to be taken: deleting the `lidarr-plugins-config` volume; any connection of an agent to the hosts.

## Follow live

The migration itself: the user runs the deployment and checks Lidarr afterwards (it starts, the library and the history are there, System > Plugins shows Tubifarry, an artist can be added). Nothing of the change can prove that from the repository: the report at the end says plainly what was checked here (syntax, the repository's checks) and what only the user's deployment will show.

## Open

- How the way back restores the pre-migration state: a restore of a named snapshot (the restore script takes none today), a tag on the fresh backup, or a procedure that keeps the window before the next 06:45 backup and stops the cron meanwhile. The backup also leaves out `MediaCover`, `Backups` and `logs` (`homelab_app_backups.exclude`): Lidarr's own zips are therefore not in the restic snapshot, hence the zip downloaded by the user.
- How the fresh backup is made on demand without an agent on the host: the role writes `/srv/apps/lidarr/backup-config.sh` for cron; whether a playbook or a command given to the user runs it.
- How `lidarr-plugins` is removed without its volume: a one-off play (the repository has a precedent, `playbooks/slsk_batchdl.yaml`, imported in `apps_host.yaml` and noted in the README's TODO to delete once run), or the role's removal made able to keep volumes.
- Whether a 2.13 database of the old `plugins` branch migrates to 3.1.6 stable: no official page says so. The wiki only says a switch back to `master` works "once its version is the same as or newer than the one you run", which holds here (2.13 to 3.1.6). The error to recognise if it does not: `Error parsing column 10 (Protocol=TorrentDownloadProtocol - String)`. If the writer can prove it cheaply off the host (a throwaway container of the new image on a copy of a database is not available here: the data is on the host), say so; otherwise the procedure's checks and way back carry it.
- Whether the blampe image left anything in the database to undo: its README only gives, for non-Docker installs, a row `metadatasource` in the `Config` table; the Docker image redirects by nginx and should leave none. The procedure may have the user check Settings > Metadata.

## Mockup

none

## Read

- `ansible/playbooks/apps/lidarr/compose.yml.j2`, `main.yaml`: the image line and its quick-fix comments, the mounts (`/mnt/media/downloads:/downloads`, `/mnt/media/Musique/Albums:/music`), the daily backup of `config` at 06:45 and its excludes.
- `ansible/playbooks/apps/lidarr-plugins/`: the instance to remove (same image, volume `lidarr-plugins-config`, port 8686, not imported by `servarr.yaml`, backups commented out).
- `ansible/playbooks/servarr.yaml`, `apps_host.yaml`: where apps are imported; `ansible/playbooks/slsk_batchdl.yaml`: the precedent of a one-off removal play.
- `ansible/roles/homelab-app/`: `tasks/remove.yml` (asks for a typed confirmation, removes the volumes), `tasks/restic.yml` and `templates/restic-backup.sh.j2`, `restic-restore.sh.j2` (restores `latest` into the volume), `tasks/restic_restore_app.yml`; `README.md`.
- `ansible/playbooks/restore-app.yaml`, `tasks/restore-app.yaml`, `restore-servarr.sh`: the restore the way back relies on.
- `ansible/test/check_backup_excludes.sh` (it names `plugins/TypNull` in Lidarr's volume) and `ansible/test/run_all.sh`: the repository's checks.
- `ansible/playbooks/apps/beets/README.md`: the form of an app's procedure and operating notes; `docs/decisions/`, `docs/backlog.md`, `README.md` (TODO).
- The project's `CLAUDE.md`: never SSH into the hosts; live data is asked from the user.
- Sources read on 2026-12-22 and 2026-12-27: github.com/Lidarr/Lidarr/releases (stable 3.1.6.5079, "New: Plugin support", "Do not attempt to update Lidarr within an existing docker container"; pre-release 4.0.0.5292); github.com/linuxserver/docker-lidarr releases (`3.1.6.5079-ls54`, tags `latest`, `develop`, `nightly`); wiki.servarr.com/lidarr/plugins-install ("Back up Lidarr from System > Backup before you continue", "database changes can't be undone") and /lidarr/tips-and-tricks (backup and restore from the UI); github.com/Lidarr/Lidarr/issues/5498 (metadata server: text search broken, searches by identifier working, as of 2026-01-05; nothing more recent read); github.com/blampe/hearring-aid and its `docs/self-hosted-mirror-setup.md`; github.com/TypNull/Tubifarry (no minimum Lidarr version stated).
