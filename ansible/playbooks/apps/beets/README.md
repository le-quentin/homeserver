# beets: singles import

Files by itself the single tracks downloaded with slskd: every 15 minutes, a pass (`singles-import.sh`) gives the folders of `/mnt/media/downloads/soulseek` that hold singles to beets, which matches each track against MusicBrainz, moves it to `/mnt/media/Musique/Singles/Various Tracks/` as `Artist - Title.<ext>` and tags it so that Navidrome shows every single in one album, "Various Tracks" by "Various Artists". Albums are left alone, for a manual import in Lidarr. The pass then asks Navidrome for a scan. The choices behind this are in `docs/decisions/`.

## What a pass does

It looks at each direct subfolder of the downloads folder (slskd files a download under the last segment of its remote folder), and counts its audio files at any depth (`mp3 flac m4a ogg opus wav aac wma aiff aif ape wv`, whatever the case). The rules, also in the header of `singles-import.sh`:

- **slskd is asked first** for its downloads (`GET /api/v0/transfers/downloads`). When it cannot be reached or answers anything unexpected, the pass does nothing at all: never import without knowing what is still to come.
- **A folder with a transfer that is not finished waits** (any state that does not start with `Completed`: queued, in progress…). An album still downloading holds 3 files at first, and would be scattered into singles. The transfers of a folder are the ones whose remote directory ends with the folder's name.
- **A folder with an audio file written less than 2 minutes ago waits.** slskd's incomplete folder is a local disk and the downloads folder an NFS mount, so a finished file arrives by a copy, not by an atomic rename.
- **A folder of more than 4 audio files is an album**, left in place for Lidarr (which sees it as `/downloads/soulseek/...`). It is an album when either holds. First, the audio files on disk plus the audio files slskd lists for the folder that never arrived (no transfer of that file name is `Completed, Succeeded`, from any peer) are more than 4: an album of 12 where 9 transfers failed leaves 3 files with nothing pending, and is still an album. Second, one peer's folder (one username and remote directory) lists more than 4 distinct audio files in slskd, whatever the state of their transfers: an album that lost files after its download is still one. Singles taken from different peers' folders of the same name ("Music", "mp3") keep being imported, as long as no single peer's folder lists more than 4. Accepted: an EP of 4 tracks or fewer goes to the singles; more than 4 singles taken over time from the same peer's same remote folder wait, with the log line `left for Lidarr, an album`, until the transfers are cleared in slskd ("remove all completed", or the failed ones when they are what adds up) or the folder is imported in Lidarr. The same message with failed transfers behind it means: clear the failed transfers in slskd. The rules rest on slskd's list: once the transfers of a folder are gone from it (cleared after 9 of 12 failed, say), only the number of audio files on disk protects.
- **Folders whose name starts with a dot are never looked at** (the glob skips them).
- **The other folders are given to beets** (`beet -c /singles/config.yaml import -q -s <folders>`). Audio files lying directly at the root of the downloads folder are not imported: slskd puts none there, and a loose file has no folder to count.
- **When at least one track was filed, Navidrome is asked for a scan** (`startScan` of the Subsonic API, with a salted token, never the password): it scans by itself only once a day, and cannot watch files over NFS. A failed request changes nothing else.

A folder's verdict is logged (`docker logs beets`) when it changes, not at every pass; what beets says is logged with it, except what it says at every pass of the files it already tried. `/config/import.log` (in the `beets-config` volume) lists what beets skipped; beets adds an `import started` line to it at each pass that has a folder to give it.

## How a single is tagged

The rule is in `config.yaml` and nowhere else, so that anything else that tags singles reuses it:

| | Fields | By |
|---|---|---|
| Set | album artist `Various Artists`, album `Various Tracks` | `import.set_fields` |
| Kept, from MusicBrainz | artist, title, the recording's MusicBrainz identifier (and what else MusicBrainz gives for a recording: composer, ISRC, artist identifier…) | the match |
| Cleared | the album's and the album artist's MusicBrainz identifiers, the album's version (`MusicBrainz Album Comment`), the release date (year, month, day), the track and disc numbers and their totals | the `zero` plugin, with `update_database` so that beets' library agrees with the file |
| Cleared too | `ALBUMARTISTS`, the album artist's sort name and credit | the `zero` plugin |
| Removed | every tag beets does not know, such as `RELEASEDATE` / `TDRL` or `ALBUMVERSION` carried by the source file | the `scrub` plugin, which empties the file's tags and writes beets' own back; the embedded cover is kept |

Why three mechanisms: `set_fields` cannot clear a field (an empty value becomes the track's name, a number becomes 0); `zero` clears only the fields beets knows; `import.from_scratch` and `beet modify` do not remove the tags beets does not know either, and write `0` for the numbers. What `scrub` loses: every tag beets does not know (ratings and play counts, synced lyrics, chapters, DJ cues, custom frames); kept: genre, comment, unsynced lyrics, ReplayGain, every embedded image. `scrub` deletes the tags and then writes them back, which is not atomic: a container stopped in between leaves a filed track with no tags; beets' database still has them, and `beet -c /singles/config.yaml write` restores them. `test/check_beets_singles_tags.sh` holds each of these to account. The original date is left as it comes.

## What stays in the downloads folder

Nothing is ever deleted there: covers, `.nfo` and the folders emptied of their tracks stay, cleaned by hand. So does a track beets did not file:

- **no sure match** (the best of the 40 candidates asked from MusicBrainz, `musicbrainz.search_limit`, is under 70 % of similarity, `match.strong_rec_thresh: 0.30`; see `docs/decisions/lenient-match-for-singles.md`) or **already in the library** (same artist and title): beets records the file as tried (`import.incremental`, in `/config/state.pickle`) and does not look it up again. Handle it in Picard, which mounts the same folder as `/soulseek-downloads`.
- **MusicBrainz did not answer** when the track was looked up: beets gives up after its retries (`Error searching MusicBrainz`, or `Error in 'MusicBrainz` for an identifier lookup, in `docker logs beets`), skips the file and records it as tried all the same. The pass notices the error in beet's output, logs it and keeps a marker file (`RETRY_FILE`); the next pass runs `beet import` with `-I` (not incremental) and so tries those files again, and the marker is dropped after a pass without the error. The marker must survive a restart of the container: the deployment sets `RETRY_FILE=/config/singles-import.retry` (the script's default, `/tmp/singles-import.verdicts.retry`, is lost at a restart). By hand: `docker exec -u abc beets beet -c /singles/config.yaml import -q -s -I "/downloads/<folder>"`.
- **a file re-downloaded to a path beets already tried** (the history is keyed by path, filed tracks included) is never tried: use the same `-I` command.
- **a track added later to a folder that already holds skipped ones** may bring the folder over 4 audio files: it waits as an album. Move it with Picard.

A track filed under a wrong artist and title (a wrong match is possible in quiet mode): correct it in Picard, in `Singles/Various Tracks/`. If an album is ever taken for singles, the folder's transfers were not recognised: send one answer of `GET /api/v0/transfers/downloads` (how slskd names the folder and serialises `state` is what the rules rely on; read in slskd 0.26.2: `state` is a string such as `Completed, Succeeded`, `InProgress`, `Queued, Remotely`).

## Setup by hand, before the first deployment

1. In slskd's UI (its options, which edit `/app/slskd.yml`), add an API key: `web.authentication.api_keys.<name>.key`, 16 to 255 characters; the default read-only role is enough. Check there that `directories.downloads` is `/downloads`: the repository sets where slskd downloads by what it mounts on that path, and a different value would send the downloads elsewhere.
2. In Navidrome, create an account for the import, **admin** (Navidrome 0.57 only lets an admin start a scan).
3. Put `beets_slskd_api_key`, `beets_navidrome_user` and `beets_navidrome_password` in `inventories/prod/group_vars/servarr/secrets.yaml` (and in `staging`'s when that inventory is deployed). None of them may hold a single quote, a backslash or a line break (a value written as a YAML block ends with one): each is written between single quotes in `singles-import.env`, so that compose takes it as it is. The playbook stops with a message while one is missing or `TODO`.

   Lidarr's genre pass asks Navidrome for its scans with the same account (`../lidarr/README.md`): a change of the account or of its password needs Lidarr deployed too, and Lidarr's playbook also stops, at its own assert, on an inventory without `beets_navidrome_user` and `beets_navidrome_password` (`staging`'s secrets do not hold them today).
4. Deploy `playbooks/setup_apps_host.yaml` (the music folders, created only when missing), then `playbooks/apps/slskd/main.yaml` (it creates `/mnt/media/downloads/soulseek`), `playbooks/apps/picard/main.yaml` and `playbooks/apps/beets/main.yaml`; or `playbooks/all.yaml`. slskd and Picard are recreated: slskd's transfers in progress are interrupted. From then on slskd downloads into `/mnt/media/downloads/soulseek`; what it left at the root of `/mnt/media/downloads` stays there, and slskd no longer sees it.
5. Download one track in slskd: within about 15 minutes it is in Navidrome under the single album "Various Tracks", and gone from the downloads folder. Download an album: it is left in place.

## Operating

- **Where the state lives**: the docker volume `beets-config` (`/config` in the container), backed up daily at 06:20 like the other apps' volumes: beets' library (`musiclibrary.blb`), the history of the files already tried (`state.pickle`), the import log (`import.log`) and the retry marker (`singles-import.retry`). Nothing else is kept: the files in `/srv/apps/beets` are written again by each deployment, and a change of any of them recreates the container.
- **What a pass did**: `docker logs beets` (the verdict of each folder when it changes, and what beets said). **What was skipped**: `/config/import.log`, e.g. `docker exec beets cat /config/import.log`.
- **Make beets try a track again** (it was skipped, then fixed by hand, or MusicBrainz knows it now): `docker exec -u abc beets beet -c /singles/config.yaml import -q -s -I "/downloads/<folder>"`. `-I` leaves the history aside for this run; without it a path already tried is never tried again.
- **Leftovers**: a track that was not filed is handled in Picard, which mounts the downloads folder as `/soulseek-downloads` (save it to `/storage/Singles/Various Tracks/`); an album is imported in Lidarr with its manual import, from `/downloads/soulseek/<folder>`. Covers, `.nfo` and emptied folders are deleted by hand.
- **slskd cannot be reached** (`docker logs beets` says so at each change, and nothing is imported): check the API key, then the name of gluetun's container in slskd's stack, expected `slskd-vpn-client-1` (`docker ps`); another name goes into `SLSKD_URL` in `singles-import.env.j2`.
- **The daily backup stops the container at 06:20**, possibly in the middle of a move between the two NFS folders. beets removes the source only after the copy: at worst a partial file stays in `Singles/Various Tracks/` beside its intact source in the downloads folder. Delete the partial file; the source is tried again at the next pass if beets had not recorded it, otherwise with the `-I` command above.
- After a deployment that failed part-way, the container may still run the previous `config.yaml` or script, since it reads them when it starts: `docker restart beets` picks the new files up (the daily backup's stop and start does it too).

## The container

What the deployment takes from here (checked on the image below):

- Image: `lscr.io/linuxserver/beets:2.15.0-ls366` (beets 2.15.0). It has `curl`, `jq`, `md5sum`, `s6-setuidgid`, `ffmpeg`, `ffprobe`, and the `zero` and `scrub` plugins.
- `config.yaml` is mounted read-only as `/singles/config.yaml`, and `BEET_CONFIG=/singles/config.yaml`. beet reads it with `-c`, on top of the `/config/config.yaml` the image's init copies into the volume at first start; `config.yaml` sets again every setting of that file that would change the result (plugins, paths, replacements, copy or move). A `beet` typed by hand in the container without `-c /singles/config.yaml` uses the image's settings, not these.
- `singles-import.sh` is mounted read-only as `/singles/singles-import.sh` (the wrapper runs it with `sh`: it needs no execute bit).
- `singles-import.service` is mounted read-only as `/custom-services.d/singles-import`: a custom service of the linuxserver image, which runs the script in `loop` mode as the image's user `abc` (`PUID`/`PGID`) and restarts it if it exits. On the host the file must be **owned by root, mode 0755** (executable, not writable by others): the image warns otherwise. The image copies it when the container starts: a change of the wrapper needs the container recreated or restarted, as does a change of the script (a running loop keeps the script it started with).
- The variables of the script, given by an `env_file` (the service gets the container's environment through `with-contenv`): `SLSKD_URL`, `SLSKD_API_KEY`, `NAVIDROME_URL`, `NAVIDROME_USER`, `NAVIDROME_PASSWORD`, `BEET_CONFIG`, all required; optional, with their defaults: `DOWNLOADS_DIR=/downloads`, `MAX_SINGLES=4`, `SETTLE_MINUTES=2`, `INTERVAL=900`, `VERDICTS_FILE=/tmp/singles-import.verdicts` (only to log a verdict when it changes), `RETRY_FILE=$VERDICTS_FILE.retry` (set to `/config/singles-import.retry` by the deployment, see above). `VERDICTS_FILE` is left in `/tmp`: after a restart of the container, each folder's verdict is logged once more, nothing else.
- Mounts the configuration expects: the library folder as `/music`, the downloads folder as `/downloads`, the volume as `/config` (`BEETSDIR` in the image: `musiclibrary.blb`, `state.pickle`, `import.log`).
- The image's own `beet web` service keeps running on port 8337: the image has no switch to disable it.

## Checks

From `ansible/`:

- `test/check_singles_import.sh`: the rules of the pass, with fakes for `curl` and `beet` (needs `jq`); listed in `test/run_all.sh`.
- `test/check_beets_singles_tags.sh`: real beets in the image above, against MusicBrainz: where a single is filed, each tag set, kept and cleared, what stays in place and is not tried again. It needs docker and the internet, so it is run by hand, after a change of `config.yaml` or of the image tag. It fails, saying so, when MusicBrainz does not answer one of its lookups: run it again later.
