# Backlog

## Singles import (beets)

- [ ] Leftovers in `downloads/soulseek` (covers, `.nfo`, emptied folders, tracks that were not filed) are cleaned by hand. Open question for the user: may the import delete them? Their "pas de point 4" was read as a no.
- [ ] The recursive `chown` of `/mnt/media/downloads` in slskd's playbook (`post_tasks`) walks the whole NFS folder at each deployment.

## Backups

- [ ] A restore that fails leaves its temporary volume, `<app>-<volume>-restore`, on the host, and the restore script (`ansible/roles/homelab-app/templates/restic-restore.sh.j2`) does not empty it before the next restore. After an unknown snapshot identifier it is empty (restic fails before writing), so nothing follows. After a restore interrupted halfway, a second restore of another snapshot would be made on top of what the first left there, and the files of the first that the second does not hold would end up in the app's volume. Until the script removes it, delete the volume by hand after a failed restore (`docker volume rm <app>-<volume>-restore`). Open question for the user: may the restore script delete that volume on the host at the start of each restore?

## Lidarr on the official image

The migration was done on 2026-12-27 (`ansible/playbooks/apps/lidarr/README.md` says what it showed).

- [ ] Remove "The way back" from Lidarr's README: the way back is no longer wanted.
- [ ] Tubifarry is loaded but System > Plugins lists no installed plugin, and it logs a Spotify token error at startup: find out why, or install it again from its GitHub URL, when the next step is taken up.
- [ ] The next step: slskd as a download source inside Lidarr. Tubifarry's Slskd indexer is already there, switched off for searches; whether it is the plugin to use is not chosen yet.
