# Lidarr

Lidarr runs the official stable release with the LinuxServer image, `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54`, pinned by its version as every image of the repository is. 3.1.6.5079 is the first stable release with plugin support (its release notes: "New: Plugin support"), so the third-party image taken in 2025 as a quick fix is no longer needed. The choice is in `docs/decisions/lidarr-official-image.md`.

## What runs

- **Mounts**: the volume `lidarr-config` as `/config` (the database, `config.xml`, the plugins in `plugins/`), `/mnt/media/downloads` as `/downloads` and `/mnt/media/Musique/Albums` as `/music`, Lidarr's root folder. The singles import relies on both paths (`../beets/README.md`): an album left in the downloads folder is seen by Lidarr as `/downloads/soulseek/<folder>`.
- **Backup**: the `config` volume, every day at 06:45; Lidarr is stopped for the time of it. `MediaCover` (artist and album images, downloaded again by Lidarr), `Backups` (Lidarr's own zips) and `logs` are left out: a restore does not bring them back. `plugins/` is in the backup (`test/check_backup_excludes.sh` checks that `plugins/TypNull` is kept). Backup on demand, restore and retention: `../../../roles/homelab-app/README.md`.
- **Settings**: profiles, root folder, indexers, download clients, plugins and the metadata server are set in Lidarr's UI. Nothing of them is in the repository.


## Migrated from the quick-fix image

Until 2026-12-27 Lidarr ran `blampe/lidarr:lidarr-plugins-2.13.1.4678`: the LinuxServer image of Lidarr's old `plugins` branch plus an nginx proxy that sent the metadata queries to `api.musicinfo.pro`. The move to the official image was made that day, by hand, on the main instance. It migrated Lidarr's database one way.

What the migration showed:

- **The database**: one migration, from 80 to 81 (`update_images_remote_url`), with no `Error parsing column` and no failed migration in the container's logs. Lidarr set its update branch from `plugins` to `master` by itself.
- **The library**: the artists and their track counts were the same before and after; System > Status shows 3.1.6.5079.
- **The metadata server**: an artist was found by a text search and added on the official server, with no plugin setting, and an album was downloaded. The fallback to `api.musicinfo.pro` was not needed and was not set.
- **Tubifarry**: the plugin installed under 2.13 is still loaded (its Slskd indexer answers a search), but System > Plugins lists no installed plugin, and the logs show `SpotifyRequestGenerator: Error occurred while creating a Spotify token` at startup. Neither is explained. Its Slskd indexer was switched off for searches in Settings > Indexers, until slskd as a download source is set up on purpose.
- **`lidarr-plugins`**: the second instance, on the same quick-fix image, was removed from the host by a one-off play, since deleted. Its Docker volume, `lidarr-plugins-config`, is kept: `docker volume rm lidarr-plugins-config` on the host deletes it when it is no longer wanted. The quick-fix image is left on the host: the way back needs it.

### The way back, while the snapshot is kept

The snapshot made just before the migration is `60c71e1d` (2026-12-27 13:06). The retention keeps the last snapshot of each of the last 7 days, so it is there at least until 2027-01-02; `restic snapshots` on the host says whether it still is afterwards. This section goes once the way back is no longer wanted. All commands are run from `ansible/`, in this order:

1. Put the previous image back on the image line of `playbooks/apps/lidarr/compose.yml.j2`:

        image: blampe/lidarr:lidarr-plugins-2.13.1.4678

   and deploy it:

        ansible-playbook -i inventories/prod playbooks/apps/lidarr/main.yaml

   The old image may fail to start on the migrated database: expected, the next step replaces the whole volume.

2. Restore the snapshot:

        ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/restore-app.yaml -e app=lidarr -e restore_volume=config -e restore_snapshot=60c71e1d

   Lidarr is stopped, the volume is replaced by the snapshot's content, and Lidarr is started again. To see: the line `Restore complete for 'config' from snapshot '60c71e1d'`.

Why this order: the restore ends by starting Lidarr from the compose file on the host. With the new image still there, the restored database would be migrated again at once.

To check then: System > Status shows 2.13.1.4678, and the artists are there. The artist and album images are downloaded again by Lidarr: `MediaCover` is not in the snapshot. Everything Lidarr did since the migration (artists added, albums imported) is not in its database any more; the files stay in `/music`.

If the identifier is no longer found (the snapshot left the retention), the restore fails before it touches the volume. The second net is then the zip made by Lidarr itself before the migration (System > Backup, downloaded by hand), restored under the old image: System > Backup, restore from the uploaded file. That needs the old image to start, and nothing was rehearsed or read on whether it starts on the migrated database. If it does not, there is no UI to upload the zip into: the way left is to give the old image an empty `lidarr-config` volume so that it starts as a new instance, then restore the zip there. That is a volume removed by hand on the host, which no playbook of this repository does: it is yours to decide then, the migrated volume copied aside first.

The image line of `compose.yml.j2` then stays on the previous image until the migration is tried again: any deployment from a checkout that names the new image migrates the database.
