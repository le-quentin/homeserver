# Lidarr

Lidarr runs the official stable release with the LinuxServer image, `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54`, pinned by its version as every image of the repository is. 3.1.6.5079 is the first stable release with plugin support (its release notes: "New: Plugin support"), so the third-party image taken in 2025 as a quick fix is no longer needed. The choice is in `docs/decisions/lidarr-official-image.md`.

## What runs

- **Mounts**: the volume `lidarr-config` as `/config` (the database, `config.xml`, the plugins in `plugins/`), `/mnt/media/downloads` as `/downloads` and `/mnt/media/Musique/Albums` as `/music`, Lidarr's root folder. The singles import relies on both paths (`../beets/README.md`): an album left in the downloads folder is seen by Lidarr as `/downloads/soulseek/<folder>`.
- **Backup**: the `config` volume, every day at 06:45; Lidarr is stopped for the time of it. `MediaCover` (artist and album images, downloaded again by Lidarr), `Backups` (Lidarr's own zips) and `logs` are left out: a restore does not bring them back. `plugins/` is in the backup (`test/check_backup_excludes.sh` checks that `plugins/TypNull` is kept). Backup on demand, restore and retention: `../../../roles/homelab-app/README.md`.
- **Settings**: profiles, root folder, indexers, download clients, plugins and the metadata server are set in Lidarr's UI. Nothing of them is in the repository.

## Migrating from the quick-fix image

Until this change Lidarr ran `blampe/lidarr:lidarr-plugins-2.13.1.4678`: the LinuxServer image of Lidarr's old `plugins` branch plus an nginx proxy that sent the metadata queries to `api.musicinfo.pro`. The first deployment of the new image migrates Lidarr's database, one way (Lidarr's wiki, on moving to plugin support: "database changes can't be undone"). The steps below are done once, by hand, in this order. All commands are run from `ansible/`.

### Before anything

- **Once this change is merged, any deployment that includes Lidarr migrates the database**: `playbooks/all.yaml`, `playbooks/apps_host.yaml`, `playbooks/servarr.yaml` and `playbooks/apps/lidarr/main.yaml`. Run none of them before the two backups below.
- **When**: do the fresh backup and the migration the same day, after the daily backup of 06:45. The retention keeps the last snapshot of each of the last 7 days: a backup made later the same day, cron's included, would replace the fresh one.
- **Decide on the way back within 6 days.** After that the fresh snapshot may have left the retention.
- `ANSIBLE_STDOUT_CALLBACK=default` is part of the commands below that carry it: `ansible.cfg` sets the `dense` display, which shows no task result, so neither the snapshot's identifier nor the messages to read.

### 1. Note the state to compare afterwards

In Lidarr's UI:

- System > Status: the version (2.13.1.4678 is expected).
- The number of artists.
- System > Plugins: whether Tubifarry is listed, and its version.

### 2. Lidarr's own backup

System > Backup, Backup Now, then download the zip. It is the second net: Lidarr's zips are in `Backups`, which the restic backup leaves out, so they are in no snapshot.

### 3. The fresh backup

    ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/backup-app.yaml -e app=lidarr

Lidarr is stopped for the time of the backup, then restarted. To see: the line `snapshot <id> saved` in the output. Write the identifier down: it is what the way back restores. The play fails, after showing the output, if the backup failed.

Run no other backup on demand of Lidarr that day afterwards: it would replace this one in the retention.

### 4. The deployment

    ansible-playbook -i inventories/prod playbooks/apps/lidarr/main.yaml

It starts Lidarr on the new image, which migrates the database, and writes on the host the restore script that can restore a named snapshot (the way back needs it).

### 5. The checks

- On the host, `docker logs lidarr` shows no `Error parsing column 10 (Protocol=TorrentDownloadProtocol - String)` (the known failure of a database of the `plugins` branch read by a Lidarr without plugin support) and no failed migration, and the UI opens.
- System > Status shows 3.1.6.5079.
- The artists (the number noted), the history, the download clients, the indexers and the root folder `/music` are there.
- Settings > Metadata holds nothing left of the quick fix. None is expected: the quick-fix image redirected the queries with nginx, outside Lidarr; its README gives a `metadatasource` row in the database's `Config` table only for installs without Docker.
- System > Plugins lists Tubifarry. Nothing read says whether a plugin installed under 2.13 is still loaded (3.1.6 moved plugins to .NET 8; Tubifarry states no minimum Lidarr version, read on 2026-12-27). If Lidarr did not load it: install it again there from `https://github.com/TypNull/Tubifarry`, then restart Lidarr.
- An artist can be added.

If the migration failed or Lidarr is unusable: the way back, below.

### 6. If adding an artist fails on the official server

Lidarr now uses its official metadata server. Read on 2026-01-05 in Lidarr's issue 5498 (nothing more recent was read): text search was broken on that server, searches by identifier were working. Two ways around it:

- Add the artist by its MusicBrainz identifier.
- The fallback, through the Tubifarry plugin: Settings > Metadata, "Metadata Consumers", "Lidarr Custom", both boxes ticked, `api.musicinfo.pro` as "Metadata Source", then restart Lidarr. From `docs/self-hosted-mirror-setup.md` of github.com/blampe/hearring-aid, which has the exact value to type. It is done in the UI; nothing of it is in the repository.

### 7. Tubifarry afterwards

Tubifarry is kept through the migration as the safety net of step 6 only. Once adding an artist works on the official server, it can be uninstalled, unless its other features are used.

### 8. Removing lidarr-plugins

A second instance, `lidarr-plugins`, same quick-fix image, was still on the host; it is gone from the repository. A one-off play removes it from the host:

    ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/lidarr_plugins.yaml

It removes the `lidarr-plugins` container, its backup cron entry if there is one and `/srv/apps/lidarr-plugins`, and ends with a message naming what is kept. It is also imported in `playbooks/apps_host.yaml`, so a deployment of `apps_host.yaml` or `all.yaml` runs it too; it changes nothing once `lidarr-plugins` is gone.

Kept on the host:

- The Docker volume `lidarr-plugins-config`, the instance's data. To delete it by hand when it is no longer wanted: `docker volume rm lidarr-plugins-config`.
- The quick-fix image, which the way back needs.

Once it has run, the play and its import are deleted from the repository (the root `README.md`, TODO).

### The way back

If the migration failed or Lidarr is unusable, within 6 days of the fresh backup. In this order:

1. Put the previous image back on the image line of `playbooks/apps/lidarr/compose.yml.j2`:

        image: blampe/lidarr:lidarr-plugins-2.13.1.4678

   and deploy it:

        ansible-playbook -i inventories/prod playbooks/apps/lidarr/main.yaml

   The old image may fail to start on the migrated database: expected, the next step replaces the whole volume.

2. Restore the snapshot of step 3:

        ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/restore-app.yaml -e app=lidarr -e restore_volume=config -e restore_snapshot=<id>

   Lidarr is stopped, the volume is replaced by the snapshot's content, and Lidarr is started again. To see: the line `Restore complete for 'config' from snapshot '<id>'`, with your identifier. A closing line without `from snapshot` means the script written before this change ran, and restored the latest snapshot whatever the identifier: deploy Lidarr's playbook (step 1), then restore again.

Why this order: the restore ends by starting Lidarr from the compose file on the host. With the new image still there, the restored database would be migrated again at once. And the restore script able to take a snapshot reaches the host with a deployment of Lidarr's playbook from this change, which both step 4 and the first step here do: the script written before ignores the identifier and restores the latest snapshot, which may be the migrated database.

To check then: System > Status shows the version noted in step 1, and the artists are there. The artist and album images are downloaded again by Lidarr: `MediaCover` is not in the snapshot.

If the identifier is no longer found (the snapshot left the retention), the restore fails before it touches the volume. The second net is then Lidarr's zip of step 2, under the old image: System > Backup, restore from the uploaded file. That needs the old image to start, and nothing here was rehearsed or read on whether it starts on the migrated database. If it does not, there is no UI to upload the zip into: the way left is to give the old image an empty `lidarr-config` volume so that it starts as a new instance, then restore the zip there. That is a volume removed by hand on the host, which no playbook of this repository does: it is yours to decide then, the migrated volume copied aside first.

The image line of `compose.yml.j2` then stays on the previous image until the migration is tried again: any deployment from a checkout that names the new image migrates the database.

### What was rehearsed

On 2026-12-27, on the machine the playbooks are run from, in throwaway containers: `blampe/lidarr:lidarr-plugins-2.13.1.4678` was started on an empty `/config`, and a Torznab indexer, a qBittorrent and a SABnzbd download client were created through its API; then `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54` was started on the same folder.

The result: Lidarr answered as 3.1.6.5079. Its logs showed one database migration (from 80 to 81, `update_images_remote_url`), no `Error parsing column` and no error. The indexer, the two download clients and the default delay profile were returned by the API, and the history and the blocklist were answered. Lidarr set its update branch from `plugins` to `master` by itself.

What it does not prove: that the real database migrates. The rehearsal's database had no artist, no history and no plugin, and its two tables that store a protocol in a column of their own (`Blocklist`, `DownloadHistory`) were empty. An indexer or a download client stores no protocol (it comes from its implementation): the only stored protocol the migration read was the default delay profile's. So the rows of the known failure, those of a real blocklist and download history, were not exercised. The checks of step 5 and the way back carry the rest.
