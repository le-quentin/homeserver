# Lidarr

Lidarr runs the official stable release with the LinuxServer image, `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54`, pinned by its version as every image of the repository is. 3.1.6.5079 is the first stable release with plugin support (its release notes: "New: Plugin support"), so the third-party image taken in 2025 as a quick fix is no longer needed. The choice is in `docs/decisions/lidarr-official-image.md`.

## What runs

- **Mounts**: the volume `lidarr-config` as `/config` (the database, `config.xml`, the plugins in `plugins/`), `/mnt/media/downloads` as `/downloads` and `/mnt/media/Musique/Albums` as `/music`, Lidarr's root folder. The singles import relies on both paths (`../beets/README.md`): an album left in the downloads folder is seen by Lidarr as `/downloads/soulseek/<folder>`.
- **Backup**: the `config` volume, every day at 06:45; Lidarr is stopped for the time of it. `MediaCover` (artist and album images, downloaded again by Lidarr), `Backups` (Lidarr's own zips) and `logs` are left out: a restore does not bring them back. `plugins/` is in the backup (`test/check_backup_excludes.sh` checks that `plugins/TypNull` is kept). Backup on demand, restore and retention: `../../../roles/homelab-app/README.md`.
- **Settings**: profiles, root folder, indexers, download clients, plugins and the metadata server are set in Lidarr's UI. Nothing of them is in the repository.

## Genres from the artist's tags

Not deployed yet: the pass (`genre-tags.py`) and its image (`Dockerfile`) are written and checked, but nothing runs them on the host, which still runs the official image as it is.

The files of an artist get, as genres, the artist's Lidarr tags that start with `genre-`: Lidarr's tags are internal labels, never written to files, and Navidrome reads genres from the files only. A pass every 5 minutes (`genre-tags.py`, python with mutagen) writes the genre field of the files concerned, and nothing else of them. It runs in Lidarr's container, in an image derived from the official one (`Dockerfile`: the official image plus `py3-mutagen`).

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

### Checks

From `ansible/`:

- `python3 test/check_lidarr_genre_tags.py`: the rule and the decisions of the pass, with a fake Lidarr and a fake Navidrome on `127.0.0.1` and faked files (mutagen is not on the controller); the standard library only; listed in `test/run_all.sh`.
- `sh test/check_lidarr_genre_tags_image.sh`: the real pass in the image the `Dockerfile` builds, on throwaway files of every format (made with the ffmpeg of the beets image), against the same fake Lidarr: the genres expected, every other tag, the embedded cover, the version of each ID3 tag and the audio unchanged, the files not handled untouched, and a second pass that writes nothing. It needs docker and the internet (the build downloads `py3-mutagen`), so it is run by hand, after a change of the two functions of `genre-tags.py` that touch the files (`read_genres`, `write_genres`), of the `Dockerfile` or of the image's version. It builds the image as `homelab-lidarr-check` and removes it at its end.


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

1. Put the previous image back on the image line of `playbooks/apps/lidarr/compose.yml.j2`:

        image: blampe/lidarr:lidarr-plugins-2.13.1.4678

   and deploy it:

        ansible-playbook -i inventories/prod playbooks/apps/lidarr/main.yaml

   The old image may fail to start on the migrated database: expected, the next step replaces the whole volume.

2. Restore the snapshot:

        ANSIBLE_STDOUT_CALLBACK=default ansible-playbook -i inventories/prod playbooks/restore-app.yaml -e app=lidarr -e restore_volume=config -e restore_snapshot=60c71e1d

   Lidarr is stopped, the volume is replaced by the snapshot's content, and Lidarr is started again. To see: the line `Restore complete for 'config' from snapshot '60c71e1d'`.

Why this order: the restore ends by starting Lidarr from the compose file on the host. With the new image still there, the restored database would be migrated again at once.

To check then: System > Status shows 2.13.1.4678, and the artists are there. The artist and album images are downloaded again by Lidarr: `MediaCover` is not in the snapshot. Everything Lidarr did since the migration (artists added, albums imported) is not in its database any more; the files stay in `/music`.

If the identifier is no longer found (the snapshot left the retention), the restore fails before it touches the volume. The second net is then the zip made by Lidarr itself before the migration (System > Backup, downloaded by hand), restored under the old image: System > Backup, restore from the uploaded file. That needs the old image to start, and nothing was rehearsed or read on whether it starts on the migrated database. If it does not, there is no UI to upload the zip into: the way left is to give the old image an empty `lidarr-config` volume so that it starts as a new instance, then restore the zip there. That is a volume removed by hand on the host, which no playbook of this repository does: it is yours to decide then, the migrated volume copied aside first.

The image line of `compose.yml.j2` then stays on the previous image until the migration is tried again: any deployment from a checkout that names the new image migrates the database.
