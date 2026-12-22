# How a single is tagged, and Navidrome's album identity

Decided 2026-12-22, with the automatic import of singles (`ansible/playbooks/apps/beets/`).

Every single gets album artist `Various Artists` and album `Various Tracks`, keeps its real artist, its title and its recording's MusicBrainz identifier, and loses the album's and the album artist's MusicBrainz identifiers, the album's version, the release date, the track and disc numbers, and any tag beets does not know. Files are named `Singles/Various Tracks/Artist - Title.<ext>`.

Why: Navidrome (0.57) identifies an album by `musicbrainz_albumid` when the file has one, otherwise by `albumartistid,album,albumversion,releasedate`. Singles that kept the album-level tags they came with showed as several "Various Tracks" albums and under real compilations. One album needs these four to be the same for every single, hence the same album artist and album, and no album identifier, album artist identifier, album version or release date. Navidrome also reads the release date from `TDRL` / `RELEASEDATE`, and the version from `ALBUMVERSION`, tags beets does not know: this is why the file's tags are emptied and written again (the `scrub` plugin) rather than only edited. The original date is left: it is not part of the identity.

The rule lives in one place, beets' `config.yaml` (`import.set_fields`, the `zero` and `scrub` plugins), checked by `ansible/test/check_beets_singles_tags.sh`. Not kept, each tried against that check: `set_fields` alone (it cannot clear a field), `beet modify` and `import.from_scratch` (they leave the tags beets does not know, and write `0` for the cleared numbers).

Cost accepted: any tag of the source file that beets does not know is lost. The embedded cover is kept.
