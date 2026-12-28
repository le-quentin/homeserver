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

## Genres from Lidarr's tags

The files of an artist get, as genres, its Lidarr tags that start with `genre-` (`ansible/playbooks/apps/lidarr/README.md`, `docs/decisions/lidarr-genres-from-artist-tags.md`). Deployed on prod on 2026-12-28: the image built, the pass running every 5 minutes, a second deployment that recreated nothing, and the first artists tagged, their files written.

Follow-ups:

- [ ] Several genres joined in one string in the MP3 files: seen on 2026-12-28 on two albums of the library, whose ID3v2.3 genre frame held one value such as `Electronic;Metal;Rock`, not written by the pass. The pass does not split it and adds its genres as values beside it, so Navidrome shows `Electronic;Metal;Rock`, `OST`, `Soundtrack`. To find out: which tool writes that string (Lidarr, or Picard), whether Navidrome showed it as separate genres before the pass added values to the frame, and whether Navidrome can split it by a setting; then decide where it is put right. A change of its own.
- [ ] Whether the Tubifarry plugin uses Lidarr's tags, and what a `genre-…` tag on an artist does there.
- [ ] The task that renders `singles-import.env` in beets' playbook has no `diff: false`: a run with `--diff` (the dry run of the root README) prints `beets_navidrome_password` on the terminal when the file is new or changes. Lidarr's `genre-tags.env` task has it.

## Backups

Follow-ups:

- [ ] A restore that fails leaves its temporary volume, `<app>-<volume>-restore`, on the host, and the restore script (`ansible/roles/homelab-app/templates/restic-restore.sh.j2`) does not empty it before the next restore. After an unknown snapshot identifier it is empty (restic fails before writing), so nothing follows. After a restore interrupted halfway, a second restore of another snapshot would be made on top of what the first left there, and the files of the first that the second does not hold would end up in the app's volume. Until the script removes it, delete the volume by hand after a failed restore (`docker volume rm <app>-<volume>-restore`). Open question for the user: may the restore script delete that volume on the host at the start of each restore?

## Lidarr on the official image

The migration was done on 2026-12-27 (`ansible/playbooks/apps/lidarr/README.md` says what it showed).

To do by hand:

- [ ] Delete the volume of the removed second instance when it is no longer wanted: `docker volume rm lidarr-plugins-config`.

Follow-ups:

- [ ] Remove "The way back" from Lidarr's README once it is no longer wanted (the snapshot `60c71e1d` is kept at least until 2027-01-02).
- [ ] Tubifarry is loaded but System > Plugins lists no installed plugin, and it logs a Spotify token error at startup: find out why, or install it again from its GitHub URL, when the next step is taken up.
- [ ] The next step: slskd as a download source inside Lidarr. Tubifarry's Slskd indexer is already there, switched off for searches; whether it is the plugin to use is not chosen yet.
