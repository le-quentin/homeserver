# Lidarr

Lidarr runs the official stable release, in an image derived from the LinuxServer one: `homelab-lidarr:3.1.6.5079-ls54` is `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54` plus `py3-mutagen` (`Dockerfile`). The official image has no tool that writes tags, and the genre pass below needs one. The playbook builds the image on the host at each deployment, before it touches the container; it stays in that host's image store and is pushed nowhere, as the backup image `homelab-restic-rclone` is. It is pinned by the official image's version, as every image of the repository is, written in two places: the `FROM` line of the `Dockerfile`, from which the playbook takes the tag it builds, and the image line of `compose.yml.j2`. 3.1.6.5079 is the first stable release with plugin support (its release notes: "New: Plugin support"), so the third-party image taken in 2025 as a quick fix is no longer needed. The choices are in `docs/decisions/lidarr-official-image.md` and `docs/decisions/lidarr-genres-from-artist-tags.md`.

## What runs

- **Mounts**: the volume `lidarr-config` as `/config` (the database, `config.xml`, the plugins in `plugins/`, the state of the genre pass), `/mnt/media/downloads` as `/downloads` and `/mnt/media/Musique/Albums` as `/music`, Lidarr's root folder. The singles import relies on both paths (`../beets/README.md`): an album left in the downloads folder is seen by Lidarr as `/downloads/soulseek/<folder>`. Two files of the genre pass, copied to `/srv/apps/lidarr` by the playbook, are mounted read-only: `genre-tags.py` as `/genre-tags/genre-tags.py`, and `genre-tags.service` as `/custom-services.d/genre-tags`.
- **The genre pass**: a loop in Lidarr's container that writes to the files of an artist, as genres, its Lidarr tags that start with `genre-` (below). Its variables come from `genre-tags.env` (an `env_file`, rendered by the playbook with the Navidrome account of the singles import: the playbook stops while `beets_navidrome_user` or `beets_navidrome_password` is missing from the inventory's secrets). A change of the script, of the service, of the env file or of the image recreates the container.
- **Stop**: the container has a grace time of 2 minutes (`stop_grace_period`), so that the genre pass finishes the file it is writing. A stop of Lidarr (the daily backup, a deployment) takes a few seconds, and up to the time of one file's write when a pass is writing.
- **Backup**: the `config` volume, every day at 06:45; Lidarr is stopped for the time of it. `MediaCover` (artist and album images, downloaded again by Lidarr), `Backups` (Lidarr's own zips) and `logs` are left out: a restore does not bring them back. `plugins/` and the state of the genre pass, `genre-tags.json`, are in the backup (`test/check_backup_excludes.sh` checks that `plugins/TypNull` and `genre-tags.json` are kept). Backup on demand, restore and retention: `../../../roles/homelab-app/README.md`.
- **Settings**: profiles, root folder, indexers, download clients, plugins and the metadata server are set in Lidarr's UI. Nothing of them is in the repository.

## Genres from the artist's tags

The files of an artist get, as genres, the artist's Lidarr tags that start with `genre-`: Lidarr's tags are internal labels, never written to files, and Navidrome reads genres from the files only. A pass every 5 minutes (`genre-tags.py`, python with mutagen) writes the genre field of the files concerned, and nothing else of them. It runs in Lidarr's container, in an image derived from the official one (`Dockerfile`: the official image plus `py3-mutagen`). Everything is done from Lidarr's UI: put a `genre-…` tag on an artist (or on several with the mass editor), and within about 5 minutes its files have the genre; import or retag an album of a tagged artist, and its files have it within about 10 minutes.

### The rule

From a tag's label to a genre, mechanically (no genre is known to the code, the tag is the only source): the label starts with `genre-`, else it is ignored; the prefix is removed; the rest is cut at each `-`; an empty word is dropped; a word that starts with `_` loses that `_` and is written wholly in capitals; any other word gets a capital first letter, the rest left as it is (a `_` elsewhere is kept); the words are joined by one space; no word left gives no genre. Why the `_`: Lidarr stores a label in lower case, and its UI accepts only letters, digits, `-` and `_`.

| Label | Genre |
|---|---|
| `genre-soundtrack` | `Soundtrack` |
| `genre-_ost` | `OST` |
| `genre-hip-hop` | `Hip Hop` |
| `genre-_uk-garage` | `UK Garage` |
| `genre-lo_fi` | `Lo_fi` |
| `genre-trip--hop-` | `Trip Hop` |
| `genre-` , `genre--` | none |
| `ost`, `genres-x`, `mygenre-x` | ignored |

The genres of an artist are the rule applied to its `genre-…` labels in the alphabetical order of the labels; two labels that give the same genre whatever the case give one, the first.

A genre is added, never removed. For each genre of the artist, in that order: when the file has values equal to it whatever the case, the first is replaced by the tag's spelling at its place (`soundtrack` becomes `Soundtrack`) and the others are removed; otherwise the genre is added at the end. Every other genre of the file stays, in its order (in an MP3, an empty value of the genre frame too, except in a frame that also holds a numeric reference, which is read as below). A file that is already right is not written. Removing a tag from an artist removes nothing from its files.

An MP3 cannot hold every genre: its ID3 genre frame reads some strings as a reference to a genre of ID3v1 (`80` is `Folk`, `CR` is `Cover`, `RX` is `Remix`: the labels `genre-80`, `genre-_cr`, `genre-_rx`). A genre that the frame does not read back as itself, asked of mutagen (no list in the code), is not written to MP3 files: the artist's other genres are, the other formats get it, and the log says it once a pass (`80: an MP3 genre frame cannot hold this genre, it is not written to MP3 files`).

### What a pass does

It never walks the library. The rules, also in the header of `genre-tags.py`:

- **Lidarr is asked first**, with the API key, the port and the URL base of `/config/config.xml`: its tags with their artists (`GET /api/v1/tag/detail`) and its history (`GET /api/v1/history/since`). When it cannot be reached or answers anything unexpected, the pass does nothing at all and its state is not touched; the log says so when it starts and when it ends, not at every pass.
- **An artist whose set of `genre-…` tags is not the one last applied to it** has all its files handled (`GET /api/v1/trackfile?artistId=`). The set is recorded only once every file is done, so an interrupted pass does the artist again, and rewrites nothing that is already right. A set that is now empty is recorded and nothing is read.
- **An import or a retag of an artist that has genres** (the history records `trackFileImported` and `trackFileRetagged`) leads to its album, whose files are all handled (`GET /api/v1/trackfile?albumId=`): a retag by Lidarr removes the genre, and the pass puts it back. History is asked from the mark of the last complete pass moved back by 10 minutes, and a record is new when its `id` is above the last one handled: Lidarr dates a record before it inserts it, so a date alone could miss one. On its first pass ever, with no state, the mark is set to now and no record is handled: what was imported before is reached only through its artist's tags.
- **A file modified less than 60 seconds ago waits for the next pass** (`SETTLE_SECONDS`): Lidarr may still be writing it, and two writers on one file is what damages it. An album imported in the last minute before a pass gets its genres at the pass after. A file dated 60 seconds or more in the future does not wait.
- **Formats**: FLAC, MP3, M4A, Ogg Vorbis and Opus. A file of another type that mutagen opens (a WAV, say), or one it does not open, is logged once as skipped and left alone.
- **An ID3 tag keeps its version**, and several genres are separate values of the genre frame in both versions. In an ID3v2.3 tag they are separated by a null: joined by `/`, mutagen's default, they would be read back as one genre, added again at every handling. An MP3 with no ID3 tag gets a v2.4 tag that holds the genre only; An ID3v1 tag beside the ID3v2 one is kept byte for byte, so its genre is not updated, and none is created or removed: the pass loads the MP3 without it (`load_v1=False`, else mutagen copies into the ID3v2 tag the fields that only the ID3v1 one has) and puts its 128 bytes back after the save (else mutagen rewrites it from the ID3v2 frames). An MP3 whose tag is neither v2.3 nor v2.4 (a v2.2, or an ID3v1 tag alone) is logged as skipped and left alone: mutagen saves only v2.3 and v2.4, so writing it would rewrite the whole tag in another version. An MP3 with `TAG` in its last 131 bytes anywhere but at the start of an ID3v1 tag or in `APETAGEX` is skipped and logged too: mutagen would take these bytes for an ID3v1 tag and overwrite them.
- **A genre string is never split**: the genres of a file are the list mutagen gives. A v2.3 tag whose genres are one string joined by `/` (`Rock/soundtrack`) is one genre: the artist's genres are added beside it (`Rock/soundtrack`, `OST`, `Soundtrack`), and a genre equal to one inside the string is not replaced.
- **A file that fails** is logged with its path, does not stop the others, and is tried again at the next pass: its artist stays out of the state, or its album goes into the list to try again. The same failure of the same file is logged once, not at every pass (kept in memory only: after a restart it is logged once more). An album Lidarr no longer knows is dropped. A path outside `/music` fails.
- **The file being written is recorded in the state before the write and cleared after it.** mutagen writes in place: a pass killed in the middle of a write may leave a damaged file. The next pass then says `<path> may be damaged`, and tries its album again.
- **A stop** (the container told to stop) is noticed between two files: the pass ends there, the mark in the history does not move, and what was finished is kept.
- **When at least one file was written, Navidrome is asked for a scan** (`startScan` of the Subsonic API, with a salted token, never the password), with the account of the singles import (`../beets/README.md`), also after a stop. A failed request is logged and changes nothing else.

The log goes to the container's output, each line starting with a UTC timestamp: one line for a pass that wrote, failed, skipped or left files waiting (`3 artist(s), 2 album(s): 41 file(s) written, 0 failed, 2 waiting`, with `, 2 skipped` and `(stopped before the end)` when it applies), one line a failed or a skipped file, one line a genre that MP3 files cannot hold, and nothing for a pass with nothing to do.

What mutagen does that is worth knowing, seen in the image (python 3.14.11, mutagen 1.47.0) with `test/check_lidarr_genre_tags_image.sh`:

- When it loads an ID3v2.3 tag, mutagen turns its frames into their v2.4 form in memory (`TYER` becomes `TDRC`), and saving as v2.3 writes them as they then are. The pass loads an MP3 without that translation (`translate=False`), so that a v2.3 tag is saved with the frames it had.
- A genre given by its ID3 number (`(17)` in an MP3, the numeric `gnre` atom in an M4A) is read as its name (`Rock`), and written back as that name when the file is written for a genre to add: in an M4A, the `gnre` atom is then replaced by a text atom (`©gen`). A file that needs no genre is not written, and keeps its number.
- The genre frame mutagen writes in a v2.3 tag that had one keeps its encoding; in the tag it adds to a tagless MP3 it is UTF-8.

### The state

`/config/genre-tags.json`, in the `lidarr-config` volume: `{"version": 1, "history": {"since": "<ISO UTC>", "last_id": 0}, "artists": {"<artistId>": ["genre-_ost", "genre-soundtrack"]}, "retry_albums": [{"artistId": 1, "albumId": 2}], "writing": null}`. `history` is the mark (the time the last complete pass started, and the highest history `id` seen); `artists` the set of `genre-…` labels last applied to each artist; `retry_albums` the albums with a file that failed or waited; `writing` is `null`, or the file being written as `{"path": "/music/…", "artistId": 1, "albumId": 2}`. It is written by a temporary file renamed over it. A state file that cannot be read as this ends the pass with nothing done and a log line: the pass never guesses a state. Deleting the file makes the next pass a first one: every artist that has `genre-…` tags is handled again, and nothing that is already right is rewritten.

The script: `genre-tags.py [loop|once]`. Its variables: `NAVIDROME_URL`, `NAVIDROME_USER`, `NAVIDROME_PASSWORD`, required; optional, with their defaults: `LIDARR_CONFIG=/config/config.xml`, `LIDARR_URL` (empty: `http://localhost:<Port><UrlBase>` from `config.xml`), `MUSIC_DIR=/music`, `STATE_FILE=/config/genre-tags.json`, `INTERVAL=300`, `SETTLE_SECONDS=60`, `STARTUP_WAIT=60`. In `loop` mode it waits `STARTUP_WAIT` (the service starts with the container, before Lidarr answers), runs a pass, waits `INTERVAL`, and again: passes never overlap, and a stop during a wait exits at once.

### Operating

- **What a pass did**: `docker logs lidarr`. The lines of the pass start with a UTC timestamp (`2026-12-27T22:29:31Z 1 artist(s), 0 album(s): 41 file(s) written, 0 failed, 0 waiting`), Lidarr's own with their level between brackets: `docker logs lidarr 2>&1 | grep -E '^[0-9]{4}-'` shows the pass alone. A pass with nothing to do logs nothing, and a scan asked of Navidrome with success neither. When the container starts, the image says it took the service: `[custom-init] genre-tags: service detected, copying...`.
- **Starting it on the existing library** is putting the tag: nothing touches an artist until it carries a `genre-…` tag. Start with one small artist; an artist with many files is written file after file, over NFS, and the pass after it only starts once that one ends.
- **`<path> may be damaged`**: the previous pass was killed while it wrote this file (the host went down, or a write lasted longer than the grace time of the stop). Play the file; if it is damaged, import its album again: the music files are not in the repository's backups. The pass tries the album again by itself.
- **`<path>: skipped`**: a file the pass does not write (a format with no genre field handled, an ID3 tag that is neither v2.3 nor v2.4, an MP3 whose end mutagen would take for an ID3v1 tag). It is left alone and not tried again; its genre is written by hand, in Picard.
- **A failed file** (`… failed`, one line with its path) is tried again at every pass, and logged again only when its failure changes. A file that keeps failing because mutagen can no longer open it may have been written by Lidarr and the pass at the same time: raise `SETTLE_SECONDS` in `genre-tags.env.j2`.
- **`Lidarr unreachable or unexpected, nothing done: …`**: said once, then `Lidarr answers and the state is read again: the passes resume` when it ends. Nothing is written meanwhile. If it lasts with Lidarr's UI up, Lidarr's API answers something the pass does not expect: the line says what.
- **`could not ask Navidrome for a scan`**: the files are written, and the genres show at Navidrome's own next scan. Check that the account of the singles import exists in Navidrome and is an admin (`../beets/README.md`). A change of that account or of its password needs Lidarr deployed too: its container keeps the values it started with.
- **Lidarr's own tagging**: Lidarr writes its genres (the album's, else the artist's) when it tags a file, and knows nothing of the pass's: a retag of an album removes them, and the pass puts them back within about 10 minutes. Lidarr's retag preview is expected to list the files of a tagged artist for their genre. Settings > Metadata > Tag Audio Files with Metadata must not be set to the choice that keeps all files in sync with MusicBrainz: Lidarr would then undo the genres at each refresh of the artist. It is "For new downloads only" on the host (seen 2026-12-27).
- **Removing a genre** is done by hand, in Picard: removing the tag from the artist removes nothing.
- **After a restore** of the `config` volume, the state comes back with the database it matches, and the pass goes on from there: the files keep the genres written since the snapshot, and an artist tagged since is no longer tagged in Lidarr. A snapshot made before the pass existed holds no state: the next pass is a first one, which handles every artist that has `genre-…` tags and rewrites nothing that is already right.
- **Doing an artist again**: remove its `genre-…` tags, wait for a pass (5 minutes), put them back. Doing them all again: see "The state".
- **A change of Lidarr's version** changes two lines, the `FROM` line of the `Dockerfile` and the image line of `compose.yml.j2`: `test/check_lidarr_genre_tags.py` fails when they differ. Run `test/check_lidarr_genre_tags_image.sh` on the new version (its python and its mutagen may differ), then deploy: the playbook builds `homelab-lidarr:<new version>`. The image of the previous version stays on the host until `docker rmi` removes it.
- **A deployment** builds the image every time; docker's build cache makes it the same image when the `Dockerfile` and the official image did not change, and the build task then reports no change, so the container is not recreated for it (read in the module's code, not yet seen on the host: if every deployment says "Force recreate requested" with nothing changed, drop `force_source` from the build task and let the tag alone decide, a change of the `Dockerfile`'s content then needing a new tag). When Alpine's mirrors cannot be reached and the cache does not hold the package, the build fails and the play stops before the container is touched: Lidarr keeps running as it was; deploy again.

### The container

What the deployment takes from the image (seen on `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54` and on the image built from it, on 2026-12-27; `test/check_lidarr_genre_tags_image.sh` checks them again):

- The official image is Alpine 3.24.4 and has neither python nor any tool that writes tags (`python3`, `ffmpeg`, `metaflac`, `id3v2`, `mid3v2` absent; `bash`, `curl`, `jq` present). `py3-mutagen` is 1.47.0-r2 in its `community` repository and brings python 3.14.11.
- The build: the `Dockerfile` is copied to `/srv/apps/lidarr/image/`, a folder of its own, so that `genre-tags.env` (a secret) is not in what the build sends to docker. The image is `homelab-lidarr:<the version of the FROM line>`, in the host's image store only.
- `genre-tags.service` is mounted read-only as `/custom-services.d/genre-tags`: a custom service of the linuxserver image, copied when the container starts and supervised as `custom-svc-genre-tags`, which runs the script in `loop` mode as the image's user `abc` (`PUID`/`PGID`) and is started again if it exits. On the host the file must be **owned by root, mode 0755** (executable, not writable by others): the image warns otherwise, and took the file all the same when tried. A change of the service or of the script needs the container recreated or restarted (a running loop keeps the script it started with).
- Without `python3` in the image, the service says so once (`genre-tags: no python3 in this image, the genre pass does not run`) and sleeps: this is what happens on the image "The way back" puts back.
- The variables of the script come from `genre-tags.env` (the service gets the container's environment through `with-contenv`): `NAVIDROME_URL=http://navidrome:4533`, `NAVIDROME_USER`, `NAVIDROME_PASSWORD`. The others keep their defaults (above). Lidarr's API key is not in the inventory: the pass reads it from `/config/config.xml`, and calls `localhost`.
- Lidarr answers a few seconds after the container starts; the first pass waits 60 seconds (`STARTUP_WAIT`).
- A stop: the service receives TERM at once, and the image waits for it as long as docker's grace time runs (a service that took 40 seconds to exit was waited for, with 60 seconds of grace), then the container exits about 3 seconds later, with code 0. With docker's default 10 seconds, a pass still writing a large file would be killed: hence the 2 minutes. The pass ends after the file it is writing; during a wait it exits at once (the check's stop takes 3 seconds).

### Checks

From `ansible/`:

- `python3 test/check_lidarr_genre_tags.py`: the rule and the decisions of the pass, with a fake Lidarr and a fake Navidrome on `127.0.0.1` and faked files (mutagen is not on the controller), and that the image line of `compose.yml.j2` names the version of the `Dockerfile`'s `FROM` line (compared only while that line names `homelab-lidarr`: "The way back" puts another image there); the standard library only; listed in `test/run_all.sh`.
- `sh test/check_lidarr_genre_tags_image.sh`, in two parts. The real pass in the image the `Dockerfile` builds, on throwaway files of every format (made with the ffmpeg of the beets image), against the same fake Lidarr: the genres expected, every other tag, the embedded cover, the version of each ID3 tag and the audio unchanged, the files not handled untouched, and a second pass that writes nothing. Then the container as the deployment starts it, with a real Lidarr on an empty `/config`: the service taken by the image with no warning and the pass running as `abc`; a tag created through Lidarr's real API and the real answers of `tag/detail` and `history/since` accepted by the pass, which logs nothing; a stop that takes a few seconds and exits 0; and the same files on the official image, where the service says once that there is no python and Lidarr runs. It needs docker and the internet (the build downloads `py3-mutagen`), so it is run by hand, after a change of the two functions of `genre-tags.py` that touch the files (`read_genres`, `write_genres`), of `genre-tags.service`, of the `Dockerfile` or of the image's version. It builds the image as `homelab-lidarr-check` and removes it at its end, with the container it starts.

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

1. Put the previous image back on the image line of `playbooks/apps/lidarr/compose.yml.j2`, which holds `image: homelab-lidarr:3.1.6.5079-ls54` (the image derived from the official one):

        image: blampe/lidarr:lidarr-plugins-2.13.1.4678

   and deploy it:

        ansible-playbook -i inventories/prod playbooks/apps/lidarr/main.yaml

   The old image may fail to start on the migrated database: expected, the next step replaces the whole volume.

   Nothing else of the compose file changes: the files of the genre pass stay mounted, and the playbook still builds the derived image, which nothing runs. The genre pass then does nothing: the previous image has no python, and the service says so once in `docker logs lidarr` and sleeps. This was tried on the official image without python only (`test/check_lidarr_genre_tags_image.sh`), not on `blampe/lidarr:lidarr-plugins-2.13.1.4678`: if the service does anything else there (an error line that repeats), remove its mount from `compose.yml.j2` and deploy again.

2. Restore the snapshot:

        ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/restore-app.yaml -e app=lidarr -e restore_volume=config -e restore_snapshot=60c71e1d

   Lidarr is stopped, the volume is replaced by the snapshot's content, and Lidarr is started again. To see: the line `Restore complete for 'config' from snapshot '60c71e1d'`.

Why this order: the restore ends by starting Lidarr from the compose file on the host. With the new image still there, the restored database would be migrated again at once.

To check then: System > Status shows 2.13.1.4678, and the artists are there. The restored volume holds no state of the genre pass (the snapshot was made before it existed), and the files keep the genres already written: a later return to the derived image starts as a first pass, which handles every artist that then has `genre-…` tags. The artist and album images are downloaded again by Lidarr: `MediaCover` is not in the snapshot. Everything Lidarr did since the migration (artists added, albums imported) is not in its database any more; the files stay in `/music`.

If the identifier is no longer found (the snapshot left the retention), the restore fails before it touches the volume. The second net is then the zip made by Lidarr itself before the migration (System > Backup, downloaded by hand), restored under the old image: System > Backup, restore from the uploaded file. That needs the old image to start, and nothing was rehearsed or read on whether it starts on the migrated database. If it does not, there is no UI to upload the zip into: the way left is to give the old image an empty `lidarr-config` volume so that it starts as a new instance, then restore the zip there. That is a volume removed by hand on the host, which no playbook of this repository does: it is yours to decide then, the migrated volume copied aside first.

The image line of `compose.yml.j2` then stays on the previous image until the migration is tried again: any deployment from a checkout that names the new image migrates the database.
