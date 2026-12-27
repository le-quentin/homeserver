# Backlog

## Singles import (beets)

To do by hand, before and at the first deployment (the detail is in `ansible/playbooks/apps/beets/README.md`):

- [ ] In slskd's UI, add an API key (16 to 255 characters, the default read-only role is enough) and check that `directories.downloads` is `/downloads`.
- [ ] In Navidrome, create an admin account for the import.
- [ ] Put `beets_slskd_api_key`, `beets_navidrome_user` and `beets_navidrome_password` in `inventories/prod/group_vars/servarr/secrets.yaml` (and in `staging`'s when that inventory is deployed), none holding a single quote.
- [ ] Deploy `setup_apps_host.yaml`, then slskd, picard and beets (or `all.yaml`). slskd's transfers in progress are interrupted.
- [ ] Follow the first real import live: download one track in slskd and see it, within about 15 minutes, in Navidrome under a single "Various Tracks", gone from the downloads folder; download an album and see it left in place. `docker logs beets` tells what each pass decided. This is also where it shows if slskd names its folders or its transfers' states otherwise than the rules expect, or if gluetun's container is not named `slskd-vpn-client-1`.
- [ ] After that first deployment, check that `/mnt/media/downloads/soulseek` is owned by uid 1000 and that slskd completes a download into it. With `all.yaml`, Picard is deployed before slskd and mounts the folder first: docker then creates it as root, and slskd's playbook puts its owner right just after.

Follow-ups:

- [ ] Put the existing singles right with the same tagging rule (beets' `config.yaml`): the three "Various Tracks" albums, the compilations under "Various Artists", the playlist folders under `Singles/`.
- [ ] Clean the root of `/mnt/media/downloads` of slskd's old downloads: slskd no longer sees them.
- [ ] Leftovers in `downloads/soulseek` (covers, `.nfo`, emptied folders, tracks that were not filed) are cleaned by hand. Open question for the user: may the import delete them? Their "pas de point 4" was read as a no.
- [ ] The recursive `chown` of `/mnt/media/downloads` in slskd's playbook (`post_tasks`) walks the whole NFS folder at each deployment.

## Backups

Follow-ups:

- [ ] A restore that fails leaves its temporary volume, `<app>-<volume>-restore`, on the host, and the restore script (`ansible/roles/homelab-app/templates/restic-restore.sh.j2`) does not empty it before the next restore. After an unknown snapshot identifier it is empty (restic fails before writing), so nothing follows. After a restore interrupted halfway, a second restore of another snapshot would be made on top of what the first left there, and the files of the first that the second does not hold would end up in the app's volume. Until the script removes it, delete the volume by hand after a failed restore (`docker volume rm <app>-<volume>-restore`). Open question for the user: may the restore script delete that volume on the host at the start of each restore?

## Lidarr on the official image

To do by hand (the detail is in `ansible/playbooks/apps/lidarr/README.md`):

- [ ] Follow the migration procedure of that README, step by step. Warning: once this change is merged, any deployment that includes Lidarr (`all.yaml`, `apps_host.yaml`, `servarr.yaml`, Lidarr's own playbook) migrates its database one way. Run none before the two backups of the procedure (Lidarr's own zip, downloaded, and the fresh backup on demand, its snapshot identifier written down).
- [ ] Lidarr starts on the new image: System > Status shows 3.1.6.5079, and `docker logs lidarr` shows no `Error parsing column` and no failed migration.
- [ ] The library, the history and the settings are there (artists, download clients, indexers, the root folder `/music`).
- [ ] System > Plugins shows Tubifarry.
- [ ] An artist can be added.
- [ ] `lidarr-plugins` is gone from the host (the one-off play `playbooks/lidarr_plugins.yaml`) and its volume `lidarr-plugins-config` is still there.
- [ ] Delete the volume when it is no longer wanted: `docker volume rm lidarr-plugins-config`.

Follow-ups:

- [ ] Delete `ansible/playbooks/lidarr_plugins.yaml` and its import in `apps_host.yaml` once it has run on apps_vm.
- [ ] Trim the migration section of Lidarr's README once the migration is settled.
- [ ] The next step: slskd as a download source inside Lidarr, through a plugin (not chosen yet).
