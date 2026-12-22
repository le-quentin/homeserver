# Singles ingestion: notes for the spec

Interview session: 2e3d2713-e026-45ad-a056-7eff01049e26

## Goal

Today a single track downloaded with slskd reaches the music library only by hand: Picard does not see the downloads folder, so files are copied over SSH, then tagged in Picard. The user wants no SSH and no copy: a track picked in slskd lands by itself in the singles library, correctly tagged, and shows in Navidrome.

Done, for the user: they download one track in slskd, do nothing else, and within a pass of the import plus a Navidrome scan the track appears in Navidrome under album artist "Various Artists", in one single album "Various Tracks", with its real artist and title, and is gone from the downloads folder. A full album downloaded with slskd is left alone for a manual import in Lidarr.

Context the plan needs: the library has two halves made by hand on 2025-08-09 (commit `cce8d08`), never declared in the repository. On apps_vm, `/mnt/media/Musique/` holds `Albums/` (Lidarr's root, mounted as `/music` in Lidarr), `Singles/` and `library/`, the latter holding two symlinks `Albums -> ../Albums/` and `Singles -> ../Singles/`; Navidrome reads `/music/library`. `Singles/` today holds one folder per playlist (`80s`, `Chanson Fronssaise`, `Dark celtic`, `Gaming - Final Fantasy`, `Gaming - Platform`, `Gaming - RPG`, `Mounin-Bounnet`, `Soft rock`, `Spotify Likes`, `Todo - Choreographies`, `Todo - Covers`) with files under their original names plus leftovers of slsk-batchdl (`_index.csv`, `album.nfo`, `discart.*`, `folder.jpg`), and an `out.log`. All of `/mnt/media` is an NFS mount of the NAS.

## Decisions

- slskd downloads into `/mnt/media/downloads/soulseek` instead of the root of `/mnt/media/downloads`, which it shares flat with qBittorrent, radarr, sonarr and lidarr: without it nothing tells a Soulseek download from a torrent (user).
- That change is made by the container's mount (`/mnt/media/downloads/soulseek:/downloads` in slskd's compose), not by slskd's settings: slskd's YAML file (`/app/slskd.yml` in the `slskd-app-data` volume, edited from its UI, holding `directories.downloads: /downloads` and `incomplete: /incomplete`) wins over environment variables, so the mount is the only way to keep the setting in the repository without managing that file (default: slskd's documented precedence is "Default Values < Environment Variables < YAML Configuration File < Command Line Arguments"). The folder must exist and be writable by uid 1000: slskd does not create it.
- The import is done by beets in a container of its own, in singleton mode (`beet import -s`, quiet mode, files moved, not copied), tagging from MusicBrainz (user, on the assistant's proposal).
- Image `lscr.io/linuxserver/beets`, version pinned as every other image of the repository is (default: same publisher and same PUID/PGID convention as the other apps). Its web UI (port 8337) is not exposed, and beets gets no Homepage entry (default: nothing to look at there).
- The import runs by itself, as a periodic pass every 15 minutes (user for automatic; default for the period and for a periodic pass over an slskd webhook or script: a script runs inside slskd's own container, a webhook needs an HTTP receiver to write, and the event data comes from the Soulseek network).
- A folder holding more than 4 audio files is left in place, for a manual import in Lidarr, which already mounts `/mnt/media/downloads` (user, on the assistant's recommendation: when the rule is wrong a folder merely waits, whereas a manual trigger forgotten would scatter an album into retagged singles). Known and accepted: an EP of 4 tracks or fewer taken whole through slskd goes to the singles.
- A folder is processed only once slskd has no transfer in progress or queued for it, asked through slskd's API: otherwise an album still downloading holds 3 files at first and would be taken for singles (user).
- Imported singles land in one folder, `Singles/Various Tracks/`, named `Artist - Title` (user for one folder and the naming; default for the folder's name: it matches the album's). The existing playlist folders are not touched. Playlists live in Navidrome, whose `data` volume is already backed up daily.
- Tags written on each imported single: album artist `Various Artists`, album `Various Tracks`; the real artist, the title and the recording's MusicBrainz identifier are kept; the album's MusicBrainz identifier, the album's version, the release date, the track and disc numbers are cleared (user). Reason: Navidrome 0.57 identifies an album by `musicbrainz_albumid` when present, otherwise by `albumartistid,album,albumversion,releasedate` (the default before 0.65), which is why the library shows three "Various Tracks" albums today, and real compilations under Various Artists.
- A track beets does not match with confidence, or that is already in its library, is left where it is for a manual pass in Picard, is not tried again at every pass, and raises no notification (user for left in place; default for the rest: retrying queries MusicBrainz every 15 minutes for nothing, and a notification is a mechanism nobody asked for).
- Picard also mounts the downloads folder, so that the leftovers can be handled from its UI without SSH (user).
- After a pass that filed at least one track, the import asks Navidrome for a scan through its API (user): Navidrome only scans daily at 10:10 (`ND_SCANNER_SCHEDULE`), and file watching does not work over NFS.
- Ansible declares `/mnt/media/Musique/Albums`, `Singles`, `library` and the two symlinks, creating what is missing and never touching their content, and never recursing into them (user).
- The beets volume is backed up daily like the other apps' (user).
- Nothing is deleted in `downloads/soulseek` by this change: non-audio leftovers (covers, `.nfo`) and folders emptied of their tracks stay, to be cleaned by hand (user: asked whether the import may delete them, they answered "pas de point 4"; read as a no, the cautious reading, and told to them. They may have meant only the five old folders: if they say so, the cleaning becomes allowed).
- No guard on the first deployment for content already in `downloads/soulseek`: the user emptied it themselves on 2026-12-22.
- Base branch: `master` (user).

## Non-goals

- Putting the existing singles right (the three "Various Tracks", the compilations under Various Artists, the playlist folders): wanted by the user as a follow-up once this flow is validated, with the same tagging rule; it rewrites existing files and is a change of its own.
- Moving Lidarr from the fork `blampe/lidarr:lidarr-plugins-2.13.1.4678` to the official stable image (3.1.6.5079 or later, a one-way database migration): a separate change.
- slskd as a fallback source inside Lidarr (a plugin, automatic search only): postponed by the user. It will put albums requested by Lidarr in the same downloads folder; the threshold and the "no transfer pending" rule above are what keeps this import from taking them, so they must not be weakened.
- Cleaning the root of `/mnt/media/downloads` of what slskd left there before the change.
- Managing slskd's YAML or Navidrome's playlists from the repository.

## OKs given

- A new container (beets) on apps_vm, with a new Docker volume backed up daily: yes.
- Creating `Albums`, `Singles`, `library` and the two symlinks under `/mnt/media/Musique` when missing: yes.
- Moving tracks from `downloads/soulseek` into `Singles` and rewriting their tags: yes.
- An slskd API key and a Navidrome account, both created by the user themselves and stored in the group's `secrets.yaml` (git-crypt): yes. The plan says when it needs them and under which variable names, and the user fills them in; an agent never reads nor writes that file's values.
- Deleting leftovers in `downloads/soulseek`: no (see Decisions).
- Linking git-crypt's key into this change's worktree: yes. A worktree cannot be checked out here otherwise, since git-crypt looks for its key in `.git/worktrees/<name>/git-crypt` and not in `.git/git-crypt` (`smudge filter git-crypt failed`). This worktree was made with `git worktree add --no-checkout`, a symlink `.git/worktrees/singles-ingestion/git-crypt -> ../../git-crypt`, then `git reset --hard HEAD`; the secrets are decrypted in it as in the main checkout and the encryption filter stays active for commits. The OK covers this worktree only.

## Follow live

The first real import: after the deployment the user downloads one track in slskd and checks that it reaches Navidrome under a single "Various Tracks". The change is not reported done before they have seen it.

## Open

- How the pass is scheduled inside or beside the linuxserver image (a loop as the container's command, a sidecar, the image's own hooks), and how the script reaches slskd: slskd shares gluetun's network namespace (`network_mode: service:vpn-client`), so its API answers on the `vpn-client` container, port 5030, on the `servarr` network.
- How beets clears the album-level tags and sets album and album artist on singletons: `set_fields`, the `zero` plugin (which does not act on "as-is" imports), or a `beet modify` after the import. The docs read do not say what `set_fields` does on singletons, nor that `zero` covers `mb_albumid`: verify on real files before fixing the phase.
- How "not tried again" is kept: beets' `incremental` is directory-based and its docs do not say how it behaves in singleton mode; a list kept by the script is the fallback.
- What quiet mode leaves behind for a skipped file: the docs say it is skipped, not that it stays in place (expected, to verify).
- Which Navidrome endpoint and which account rights a scan needs (Subsonic `startScan`; from memory it needs an admin account, to verify), and whether a scan of the whole NFS library per import is acceptable or a path-limited scan exists in 0.57.
- How slskd lays completed files out under its downloads folder (its docs only describe the incomplete folder): seen on the host, one subfolder named after the remote folder.

## Mockup

none

## Read

- `ansible/playbooks/apps/slskd/compose.yml.j2`, `ansible/playbooks/apps/slskd/main.yaml`: slskd behind gluetun, its mounts (`/mnt/media/Musique:/data`, `/mnt/media/downloads:/downloads`, `/soulseek-downloads:/incomplete`), the post-task that fixes the owners of the download folders.
- `ansible/playbooks/apps/picard/compose.yml.j2`: mounts only `/mnt/media/Musique` as `/storage`.
- `ansible/playbooks/apps/navidrome/compose.yml.j2`, `main.yaml`: `ND_MUSICFOLDER=/music/library`, the daily scan, the daily backup of `data`; the model of a plain app using the `homelab-app` role.
- `ansible/playbooks/apps/lidarr/compose.yml.j2`: Lidarr's mounts (`/mnt/media/downloads:/downloads`, `/mnt/media/Musique/Albums:/music`), to check a folder left in `downloads/soulseek` is reachable from it.
- `ansible/roles/homelab-app/` (`README.md`, `defaults/main.yml`, `tasks/main.yml`): what an app declares (volumes, backups, port, VPN).
- `ansible/playbooks/apps/vpn-watchdog/` and `ansible/test/check_vpn_watchdog.sh`: the repository's precedent for a script shipped with an app and its committed check, run on the controller with fakes; `ansible/test/run_all.sh` lists the checks. The threshold, the "no transfer pending" rule and the "left in place" cases are to be checked the same way.
- `ansible/playbooks/apps_host.yaml`: where the music apps are imported (Navidrome, Feishin, Picard, slskd).
- `ansible/playbooks/setup_apps_host.yaml`: the NFS mount of `/mnt/media`, the natural neighbour of the music folders' declaration.
- `ansible/inventories/prod/group_vars/servarr/secrets.yaml` (git-crypt) and `vars.yaml`: where slskd's secrets and variables live; `ansible/inventories/staging/group_vars/servarr/secrets.yaml` mirrors it.
- `README.md`: the TODO list, the only product doc; the project's `CLAUDE.md`: never SSH into the hosts, live data is asked from the user.
- Docs read on 2026-12-22: beets `reference/cli.html`, `reference/config.html`, `plugins/zero.html` (stable is 2.15.0, 2026-12-06); `docs.linuxserver.io/images/docker-beets/` (volumes `/config`, `/music`, `/downloads`); slskd `docs/config.md` (sources' precedence, `integration` scripts and webhooks); Navidrome `docs/usage/configuration/persistent-ids/`.
