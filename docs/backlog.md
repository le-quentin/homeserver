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
