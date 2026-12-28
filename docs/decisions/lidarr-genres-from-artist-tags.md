# Genres taken from Lidarr's artist tags

Decided 2026-12-27, with the genre pass of Lidarr (`ansible/playbooks/apps/lidarr/`).

The files of an artist carry, as genres, the artist's Lidarr tags that start with `genre-`. A pass that runs every 5 minutes in Lidarr's container writes the genre field of the files concerned, in place, and asks Navidrome for a scan when it wrote one. Since 2026-12-28 the same pass also puts right the form of the genres of the files it handles (a value cut at `;`, a genre number named). What it does in detail, its state, its checks and how it is operated are in `ansible/playbooks/apps/lidarr/README.md`.

Why: an artist's genre was declared twice, by a tag in Lidarr (`ost`, `soundtrack`) and then by hand in Picard. Lidarr's tags are internal labels, never written to files, and Navidrome reads genres from the files only.

The tag is the only source, and the rule is mechanical:

- Only a tag that starts with `genre-` counts, so that a tag used for something else never becomes a genre.
- The code knows no genre: a table of spellings was refused. The prefix is removed, each `-` becomes a space, each word gets a capital first letter, and a word that starts with `_` is written wholly in capitals (`genre-_ost` gives `OST`, `genre-hip-hop` gives `Hip Hop`). Why the `_`: Lidarr stores a label in lower case and its UI accepts only letters, digits, `-` and `_`, so the case cannot be written in the tag itself.
- Everything is done from Lidarr's web UI: no command to run by hand for the routine. Putting or changing a `genre-…` tag on an artist is what makes the pass write the files that artist already has; nothing touches these files until then. An album that Lidarr imports or retags is handled whatever its artist (2026-12-28; until then only a tagged artist's was): the form of its genres is put right, which cannot wait for a tag, since Lidarr writes the `;` at every import and retag.

Genres are added, never removed:

- A genre from a tag is added to the genres the file has (the ones Lidarr wrote), except when the file has one equal to it whatever the case: that one takes the tag's spelling, at its place. A file that is already right is not written, so running the pass twice changes nothing.
- Removing a tag from an artist removes nothing from its files: the pass cannot tell a genre it wrote from one that was there, and keeps no record of what it added. A genre is removed by hand.

A periodic pass, and no Lidarr event:

- A Lidarr Custom Script on "On Release Import" was first chosen, then dropped: Lidarr sends no notification for a Manual Import made with its default "Combine with existing files" (its notification service returns when the import is not a new download, and a manual import sets that from "Replace existing files"), and that is how the albums downloaded with Soulseek are imported. Lidarr's history does record such an import, one line a track.
- The pass asks Lidarr's API which artists carry `genre-…` tags and what was imported or retagged since its last complete pass. It never walks the library.
- Events on top of the pass were weighed and dropped: they would only make the imports of a download client immediate, and bring back a registration through the API, a secret, and two writers on one file.
- Lidarr's API key is not in the inventory: the pass reads it from `/config/config.xml` in the container, and nothing leaves the container but the scan asked of Navidrome, with the account the singles import already uses.
- Cost accepted: up to 5 minutes before a tag reaches the files, about 10 for an album just imported or retagged. Every import and every retag now costs a read of all the files of its album, also for an artist with no tag; a file that is already right is not written.

An image derived from the official one, built on the host:

- Lidarr's image has no tool that writes tags. Lidarr runs `homelab-lidarr:<version>`, the official image (`docs/decisions/lidarr-official-image.md`) plus `py3-mutagen`, built on the host by Lidarr's playbook at each deployment, kept in that host's image store and pushed nowhere, as the backup image is. Nothing is installed on the host itself.
- Over a package installed at each container start by a linuxserver mod: it is downloaded out of sight, and a failure goes unnoticed. A build that fails stops the deployment before Lidarr's container is touched.
- Over the beets container, which has mutagen: it would need the albums mounted and Lidarr's API key as a secret.
- Built by a task of the playbook and not by a `build:` section of the compose file: it does not depend on the compose version of the host.
- The version is written twice, in the `FROM` line of the Dockerfile and in the image line of the compose file, and a check fails when the two differ: both files stay plain to read, and going back to another image stays a change of the image line. On an image with no python, the service of the pass does nothing.

In place, and no copy:

- The files are on the NAS, outside the repository's backups, and mutagen writes a file in place. The agreement is for the genre field only: nothing else of a file may change. This is why an ID3 tag keeps its version (a v2.3 tag is saved as v2.3, its genres as separate values of the genre frame), and why a file that could not be written without changing more is left alone and logged as skipped: an MP3 whose tag is neither ID3v2.3 nor ID3v2.4, and an MP3 whose last bytes mutagen would take for an ID3v1 tag that is not there, and overwrite.
- An ID3v1 tag beside the ID3v2 one is kept byte for byte, so its genre is not updated. mutagen's default would copy into the ID3v2 tag the fields that only the ID3v1 tag has, and rewrite the whole ID3v1 tag from the ID3v2 frames (a comment erased, an album filled). Refused: accepting that rewrite, and skipping every MP3 that carries both tags, which would leave them without their genre; readers take the ID3v2 tag first.
- A genre that an MP3 cannot hold as written is not written to MP3 files: an ID3 genre frame reads some strings as a reference to a numbered genre (`80` as `Folk`, `CR` as `Cover`, `RX` as `Remix`), and the pass would add such a genre again at every handling. A genre that the form rule would not leave as it is in a file's format is not written to the files of that format: it is asked of mutagen, with no list in the code, and the log says it. The other formats get such a genre, but a bare number mutagen knows (`80`): since the form of the genres is put right in every format, it would be turned into its name (`Folk`) there too, and added again. `genre-250` is therefore written to MP3 files: mutagen reads `250` back as `Unknown`, but the rule keeps a number mutagen does not know as it is.
- A genre value is cut by the pass at `;`, and nowhere else (2026-12-28; until then a genre string was never split). Why cut: Lidarr writes several genres as one value joined by `;`, and Navidrome 0.57.0 splits a value at `;` only when the field holds exactly one value, so the genre the pass added beside such a value made the album show one genre `Electronic;Metal;Rock`. Why not at `/` or `,`: they are found inside a genre (`Hip Hop/Rap`), and `;` is not. With the cut, a piece that is an ID3v1 genre number becomes the genre's name and duplicates are removed whatever the case: Lidarr writes such numbers, and Navidrome shows them as genres. The name is the one mutagen gives, with no table in the code, as for the rest; a number mutagen does not know is kept as it is and logged, never replaced by `Unknown`. The `(n)` prefix and the `CR` and `RX` references are read in MP3 files only: they are notations of ID3, and `(Live)` in a FLAC must stay. An MP3's genre frame is read as its text, not as mutagen names it, so that a number is seen and written as its name; an empty value of the frame, kept until then, is dropped as any empty piece.
- A file modified less than 60 seconds ago waits for the next pass: Lidarr may still be writing it, and two writers on one file is what damages it.
- Passes never overlap (one loop: a pass, a wait, and again) and have no maximum duration: cutting a pass in the middle of a write is what would damage a file. At a stop the pass finishes the file it is writing and exits, and Lidarr's container has a grace time of 2 minutes instead of docker's 10 seconds, within which a pass writing a large file would be killed. Cost accepted: a stop of Lidarr (the daily backup, a deployment) may take up to the time of one file's write.
- A kill in the middle of a write cannot be made impossible, so it is at least seen: the file being written is recorded in the state before the write and cleared after it, and a pass that finds one says that this file may be damaged.
- The state is a file in Lidarr's `config` volume, so that it is in the daily backup and a restore of Lidarr's database comes with the state that matches it. An artist is recorded as done only once all its files are, and what is tried again is an album, resolved again through the API, not a path that may have changed.

History by identifier:

- History is asked from the time of the last complete pass, moved back by 10 minutes, and a record is new when its identifier is above the last one handled. Lidarr dates a record before it inserts it, so a date alone could miss one; identifiers grow with insertions.
- A record leads to its album, not to its file: the path of a file may have changed since, and the rule changes nothing in a file that is already right.
- On its first pass, with no state, the mark is set to now: what was imported before is reached only through its artist's tags, so a deployment writes no file by itself.
