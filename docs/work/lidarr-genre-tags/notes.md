# Genres from Lidarr's artist tags: notes for the spec

Interview session: d8242db3-bfea-4820-a024-622024194099

## Goal

The files of an artist get, as genres, what the user declared on that artist in Lidarr, so that Navidrome shows them without a pass in Picard. Today the user puts a tag such as `ost` or `soundtrack` on an artist in Lidarr and then writes the genre by hand in Picard: Lidarr's tags are internal labels, never written to files, and Navidrome reads genres from the files only (it never writes to the music folder).

Done, for the user, with nothing but a web browser on Lidarr's UI and no command line:

- they import an album of an artist tagged `genre-_ost` and `genre-soundtrack`, by any means (a download client, or a Manual Import with its default "Combine with existing files"), and within about 5 minutes its files have the genres `OST` and `Soundtrack`, seen in Navidrome shortly after;
- they put or change a `genre-…` tag on an artist, or on several with Lidarr's mass editor, and within about 5 minutes every file that artist already has in the library gets the genre;
- they retag an album in Lidarr, and the genre is put back after it.

## Decisions

The user's:

- **Which tags count**: only the artist's Lidarr tags whose label starts with `genre-`. Every other tag is ignored, so that tags used for something else never become genres.
- **From a tag to a genre, by a mechanical rule and no table**: the code must not know any genre (the user refused a table of spellings: the tag is the only source). The prefix `genre-` is removed; each `-` becomes a space; each word gets a capital first letter; a word that starts with `_` is written wholly in capitals, the `_` removed. `genre-soundtrack` gives `Soundtrack`, `genre-_ost` gives `OST`, `genre-hip-hop` gives `Hip Hop`, `genre-_uk-garage` gives `UK Garage`. Why the `_`: Lidarr stores a tag's label in lower case and its UI accepts only letters, digits, `-` and `_`, so the case cannot be written in the tag itself.
- **Added, not replaced**: a genre from a tag is added to the genres the file already has (the ones Lidarr wrote), except when the file already has a genre equal to it whatever the case: that one is replaced by the tag's spelling (`soundtrack` becomes `Soundtrack`). Running it twice on a file gives the same result, and a file that already has the right genres is not written.
- **No command line for the routine**: every routine operation is done from a web client, in Lidarr's UI. This ruled out a script run by hand with `docker exec`.
- **A periodic pass, and no Lidarr event**: a pass every 5 minutes, in Lidarr's container. A Lidarr Custom Script on "On Release Import" was first chosen, then dropped: Lidarr sends no notification for a Manual Import made with its default "Combine with existing files" (its `NotificationService` returns when the import's `NewDownload` is false, and a manual import sets it from "Replace existing files"), and that is the user's Soulseek flow. Lidarr's history does record it: seen on the user's instance, one "track file imported" line per track of the album imported by Manual Import that day. Events on top of the pass were weighed and dropped: they would only make download-client imports immediate, and bring back a registration through the API, a secret, and two writers on one file.
- **What a pass does**: it asks Lidarr which artists carry `genre-…` tags and what was imported or retagged since the previous pass; it applies the rule to the imported or retagged files of the tagged artists, and to every file of an artist whose set of `genre-…` tags is not the one it last applied to that artist. It never walks the library.
- **The existing library follows the tags**: putting or changing a `genre-…` tag on an artist is what makes the pass write that artist's existing files, on the NAS. It is the user's own gesture, artist by artist or in batches; nothing touches an artist until then.
- **Where it runs**: Lidarr's image has no tool that writes tags, so Lidarr runs an image derived from the official one, with python and mutagen added, built on apps_vm at deployment and kept in that host's local image store, pushed nowhere, as the backup image `homelab-restic-rclone` already is. Chosen over a package installed at each container start by a linuxserver mod (downloaded out of sight, a failure goes unnoticed) and over the beets container (it would need the albums mounted and Lidarr's API key as a secret).
- **Navidrome is asked for a scan** when a pass changed at least one file, as the singles import does, with the Navidrome account that import already uses.
- **Passes never overlap, and a stop is clean**: one loop runs a pass, waits 5 minutes, and starts again, so a long pass only delays the next one. No maximum duration: cutting a pass in the middle of a write is what would damage a file. When the container is told to stop (the daily backup stops Lidarr at 06:45, a deployment recreates it), the pass finishes the file it is writing and exits. An artist is recorded as done only once all its files are, and the mark in the history moves only after a complete pass, so an interrupted pass is done again and rewrites nothing that is already right. A file that fails is logged, does not stop the others, and is tried again at the next pass. When Lidarr cannot be reached or answers anything unexpected, the pass does nothing and says so.

Defaults:

- The pass is written in Python with mutagen (default: it is what the added package gives, and a shell script cannot write a tag).
- The Alpine package is `py3-mutagen`, which brings python3 (default: the image is Alpine and has neither; checked by `docker run` on `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54`: `python3`, `ffmpeg`, `metaflac`, `id3v2`, `mid3v2` absent; `bash`, `curl`, `wget`, `jq`, `fpcalc` present).
- The derived image keeps the official image's version in its own tag, such as `homelab-lidarr:3.1.6.5079-ls54` (default: every image of the repository is pinned by its version, and a change of version must build a new image).
- The loop is a custom service of the linuxserver image (`/custom-services.d`), run as the image's user `abc`, restarted if it exits, as beets' singles import is (default: the pattern the repository already has, and no second container).
- The pass reads Lidarr's API key from `/config/config.xml` inside the container and calls `localhost:8686` (default: no secret to add to the inventory, and nothing leaves the container).
- The pass's files are copied to the host by Ansible and mounted read-only in the container, a change of one recreating the container, as beets' files are (default: the pattern the repository already has).
- Its state (the mark in the history, the genres last applied to each artist, the files to try again) is a file in the `lidarr-config` volume, outside `logs`, so that it is in the daily backup (default: it must survive a restart, and a restore of Lidarr's database must come with the state that matches it).
- On its first pass ever, with no state, the mark in the history is set to now: what was imported before is reached only through its artist's tags (default: no surprise write at deployment; the tags do not start with `genre-` yet).
- Details of the rule: an empty word (two `-` in a row, or a `-` at the end) is dropped; a tag that is `genre-` alone gives nothing; a `_` that is not the first character of a word is kept as it is; two tags that give the same genre whatever the case give one (default: the least surprising reading of the rule).
- A replaced genre keeps its place in the file's list; an added one goes at the end, in the alphabetical order of the tags (default: a stable result).
- Formats: every file mutagen opens with a genre field (FLAC, MP3, M4A, Ogg, Opus); another file is logged and skipped (default: Lidarr imports these formats).
- What a pass did goes to the container's output, as the singles import's does: a line when a pass changed or failed something, with the number of files, and nothing for a pass with nothing to do (default: the pattern of `docker logs beets`, and no line every 5 minutes).
- The Navidrome account is the one of the singles import, `beets_navidrome_user` and `beets_navidrome_password`, already in the inventory's secrets, given to Lidarr's container by an `env_file` (default: one account for the same request, no new secret).
- The interval is a variable with 300 seconds as its default (default: as `INTERVAL` in the singles import).
- The committed checks: the rule and the pass's decisions with a fake Lidarr API, run in `test/run_all.sh` if they need no docker; the real pass in the derived image on throwaway FLAC and MP3 files, run by hand since it needs docker, as `test/check_beets_singles_tags.sh` is (default: the user's testing rule, and the pattern the repository has).
- Docs: a section in `ansible/playbooks/apps/lidarr/README.md`, a decision in `docs/decisions/`, and the steps left to the user in `docs/backlog.md` (default: where the repository puts them).

## Non-goals

- Removing a genre from files when its tag is removed from the artist.
- Any tag that does not start with `genre-`; any table or list of genres in the repository.
- A trigger for one album of the existing library: Lidarr's tags are per artist.
- A Lidarr Custom Script, any registration through Lidarr's API, Lidarr's API key in the inventory.
- A command to run by hand.
- The singles import (beets), Picard, Navidrome's configuration.
- Changing Lidarr's metadata settings (Tag Audio Files with Metadata, Scrub Existing Tags), or putting any setting of Lidarr in the repository.
- Renaming the user's existing tags (`ost`, `soundtrack`, `movie`): the user does it in Lidarr, and it is what starts the pass on their artists.

## OKs given

- Building an image on apps_vm at deployment (the official Lidarr image plus `py3-mutagen`), kept in the host's local image store: agreed, for Lidarr's container only. Nothing is installed on the host itself.
- A loop that runs in Lidarr's container every 5 minutes: agreed.
- Writing to the music files of `/mnt/media/Musique/Albums` (on the NAS, outside the repository's backups), the genre field only, including the existing files of an artist when the user tags it: agreed. Nothing else of a file may change.
- Asking Navidrome for a scan from Lidarr's container, with the singles import's account: agreed.
- For the run of this plan (`docs/work/lidarr-genre-tags/plan.md`), 2026-12-27, the choice taken at the plan's validation: "D'accord, sans moi".

## Follow live

The user deploys (the repository's agents never reach the hosts), then, in Lidarr's UI: looks at Settings > Tags to see that nothing but artists uses `ost` and `soundtrack` (10 artists each on 2026-12-27, and `movie` on 2); renames them, or puts the new tags on one artist first, to `genre-_ost` and `genre-soundtrack`; sees that artist's genres in Navidrome; then does the others. Then imports an album of a tagged artist by Manual Import and sees its genres. The plan gives these as steps for the user, in order, with what to see at each, and says to start with one artist: the artists tagged today hold several hundred GB.

## Open

- How the image is built: whether the role's restart (`community.docker.docker_compose_v2`, `state: present`, `recreate: always`) builds a missing image from a `build:` section, and whether the compose version on apps_vm accepts `dockerfile_inline`, or a Dockerfile file and a build task as `tasks/restic.yml` does for `homelab-restic-rclone`. The compose version of the host is not known: ask the user for `docker compose version` if the choice depends on it.
- Whether Lidarr's history can be asked for a time window and by event type, and how the pass keeps its mark so that no record is missed or the same one fetched for ever (`GET /api/v1/history/since?date=…` works on the user's instance; its other parameters were not read).
- What a history line of an import or a retag gives to find the file: each has `artistId`, `albumId` and `trackId`; `GET /api/v1/trackfile?artistId=…` (and `albumId`) gives `path` and `dateAdded`. The `data` of an import line was not looked at.
- Whether the pass could meet a file Lidarr is still writing: in Lidarr's source the history line of an import is written after the file is moved and tagged; for a retag it was not read.
- How several genres are stored in an MP3 written by Lidarr (TagLib), and what mutagen reads back: to be seen on a real file, or on one made the same way, before the rule's code is settled.
- Whether mutagen's save of one file can be made safe against a stop in its middle beyond finishing the current file within the stop's grace time (10 seconds by default for `docker stop`, and a large MP3 may be rewritten whole).
- Lidarr's README has "The way back", which tells to put the previous image back "on the image line" of `compose.yml.j2`: it must stay true with the derived image.

## Mockup

none

## Read

- `ansible/playbooks/apps/lidarr/compose.yml.j2`, `main.yaml`, `README.md`: what runs today (mounts `/mnt/media/downloads` as `/downloads`, `/mnt/media/Musique/Albums` as `/music`, volume `lidarr-config` as `/config`), the backup's excludes (`MediaCover`, `Backups`, `logs`), "The way back".
- `ansible/playbooks/apps/beets/singles-import.sh`, `singles-import.service`, `singles-import.env.j2`, `main.yaml`, `compose.yml.j2`, `README.md`: the pattern to follow: a loop as a custom service of a linuxserver image, the files copied to the host and mounted one by one, the recreate on a change (`homelab_app_force_recreate`), the `env_file`, the request of a scan to Navidrome (`startScan` of the Subsonic API with a salted token, never the password), doing nothing when the API it depends on does not answer, and how an app's README is written.
- `ansible/roles/homelab-app/tasks/main.yml`, `handlers/main.yml`, `tasks/restic.yml`: how an app is deployed and restarted, and how an image is already built on the host.
- `ansible/test/check_singles_import.sh`, `check_beets_singles_tags.sh`, `test/run_all.sh`: a check with fakes that runs everywhere, a check that runs a real image by hand, and the list of the checks that run everywhere.
- `docs/decisions/beets-periodic-pass-for-singles.md`, `docs/decisions/lidarr-official-image.md`: why the singles import is a pass and not a hook, and why Lidarr runs this image.
- `docs/backlog.md`: the Lidarr section.
- Measured on apps_vm on 2026-12-27, by the user:
  - reading the genre of the 179 files of one artist (1737 MB) with mutagen 1.48.1, over NFS: 0.8 to 1 s, 0.8 s of CPU, 2 MB read from the NAS the first time and 0 the second;
  - Lidarr's API, from inside its container: `tag/detail` 985 bytes in 18 ms (it gives each tag's `label` and `artistIds`); `history/since` for the whole day 463 kB in 0.57 s for 458 lines (228 `trackFileImported`, 228 `trackFileRetagged`, 1 `grabbed`, 1 `downloadImported`); `trackfile?artistId=…` 36 kB in 55 ms for 49 files; `artist` (the whole list) 4 MB in 0.25 s, which the pass has no need of at every pass.
- Measured on the development machine on 2026-12-27, on throwaway files: mutagen reads about 250 kB of a FLAC and 170 kB of an MP3 that embed a 160 kB cover, 1.5 ms of CPU a file, whatever the length of the track.
- Lidarr's source, branch `develop`, read on 2026-12-27 (the host runs 3.1.6.5079: a detail may differ, check on the real image when it matters):
  - `src/NzbDrone.Core/MediaFiles/AudioTagService.cs`: what Lidarr writes, the genres being the album's, else the artist's; with Scrub Existing Tags every tag of the file is removed first.
  - `src/NzbDrone.Core/MediaFiles/UpgradeMediaFileService.cs`, `TrackImport/ImportApprovedTracks.cs`: each file is moved, then tagged by Lidarr, and the import events are published after all the files of the batch.
  - `src/NzbDrone.Core/Notifications/NotificationService.cs`, `TrackImport/Manual/ManualImportService.cs`: why no notification is sent for a default Manual Import.
  - `frontend/src/Components/Form/TagInputConnector.js`, `src/NzbDrone.Core/Tags/TagService.cs`: a tag's label accepts letters, digits, `-` and `_` in the UI and is stored in lower case; a tag is referenced by its identifier, so renaming one keeps its links.
- Lidarr's settings on the host, seen on a screenshot on 2026-12-27: Tag Audio Files with Metadata = "For new downloads only", Embed Cover Art on, Scrub Existing Tags on.
- Checked by `docker run` on 2026-12-27: `lscr.io/linuxserver/beets:2.15.0-ls366` has python3, mutagen 1.48.1 and ffmpeg, which can make the throwaway audio files of a check.
- Whether the Tubifarry plugin uses Lidarr's tags is not known.
