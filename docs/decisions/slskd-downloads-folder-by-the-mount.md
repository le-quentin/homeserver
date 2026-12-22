# slskd's downloads folder is set by the mount

Decided 2026-12-22, with the automatic import of singles (`ansible/playbooks/apps/beets/`).

slskd downloads into `/mnt/media/downloads/soulseek`, and the repository says so with the container's mount alone: `/mnt/media/downloads/soulseek:/downloads` in `ansible/playbooks/apps/slskd/compose.yml.j2`. Inside the container the path stays `/downloads`, as slskd's own configuration has it (`directories.downloads: /downloads`).

Why a folder of its own: slskd downloaded into the root of `/mnt/media/downloads`, flat with qBittorrent, radarr, sonarr and lidarr, so nothing told a Soulseek download from a torrent. The singles import, Picard and Lidarr's manual import all need to know which folders are slskd's.

Why the mount, and not a setting:

- slskd's YAML (`/app/slskd.yml`, in its volume, edited from its UI since `SLSKD_REMOTE_CONFIGURATION=true`) wins over environment variables: a downloads folder given in the compose file's environment would be ignored as soon as the YAML names one.
- That YAML is not managed by the repository, and is not going to be: it is what the UI writes.
- The mount is then the only place in the repository that decides it, and it needs nothing changed in slskd.

What it requires: slskd does not create the folder, and docker would create it owned by root. slskd's playbook creates it before the role restarts the container (`pre_tasks`, owner and group 1000, not recursive). The value `/downloads` in slskd's YAML is checked by hand once (see the app's README of beets): changed in the UI, it would send the downloads to a path that is not mounted.

Cost accepted: what slskd had downloaded at the root of `/mnt/media/downloads` stays there, no longer visible from slskd.
