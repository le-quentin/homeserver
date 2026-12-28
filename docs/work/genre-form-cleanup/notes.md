# Genre form cleanup: notes for the spec
Interview session: 071ef52f-0b08-4e7e-99f0-b91e2b800442

## Goal

The genre field of the album files is dirty in its form, and the user wants it clean everywhere, for good, without deciding yet who chooses the genres.

Two defects, both seen in Navidrome and read in the files on 2026-12-28:

- Several genres joined by `;` in one value (`Electronic;Metal;Rock`). Navidrome 0.57.0 splits a tag at `;`, `/` and `,` only when the tag has exactly one value (`model/tag_mappings.go`, `SplitTagValue`, read at tag `v0.57.0`), so a joined string shows as separate genres until the genre pass adds a value beside it: the album then shows one chip `Electronic;Metal;Rock` next to `OST` and `Soundtrack`.
- ID3v1 genre numbers written as genres (`Arena Rock;Art Rock;1;Glam Rock;79;13;…`, `(137)(9)(17)Speed Metal;144`): Navidrome shows chips `1`, `13`, `17`, `79`, `92`.

Done, for the user: every album file known to Lidarr has its genres as separate values, with no `;` and no number; every album Lidarr imports or retags from then on gets the same within about 10 minutes, whether its artist carries a `genre-…` tag or not; and the files already in the library were put right by a catch-up the user ran after reading its list.

What the host showed (read-only, 2026-12-28, the `Albums/` folder as Lidarr's container sees it, `/music`): 7 347 MP3, 2 640 FLAC, 188 M4A read. A `;` in the genre of 1 681 MP3 ID3v2.3 (490 in one value; 1 191 in a frame of several values, the ones the pass already wrote), 1 395 MP3 ID3v2.4 (one value), 402 FLAC (one value), 22 M4A (one value). Numbers in 6 MP3 ID3v2.3, all dated 2025-08, each the first track of an album (Queen, Anthrax ×2, Muse, The Beatles…). 48 MP3 v2.3 dated 2026-12 hold a `;` in one value: Lidarr 3.1.6.5079 still writes them. 46 M4A and 23 MP3 are not opened by mutagen. Lidarr's settings: `writeAudioTags=newFiles`, `scrubAudioTags=true`.

Where the `;` comes from: Lidarr writes genres through TagLib#, which joins the values of an ID3v2.3 genre frame by `;` (`TextIdentificationFrame.cs`, read on upstream `mono/taglib-sharp`, not on Lidarr's fork `Openur.TagLibSharp` 2.5.0.10). Why FLAC, M4A and v2.4 files hold them too, and why only a first track gets numbers, is not explained; the cleanup does not depend on it.

## Decisions

The rule (the user's):

- It holds for every format the pass handles: MP3 (ID3v2.3 and v2.4), FLAC, Ogg Vorbis, Opus, M4A.
- Each value of the genre field is cut at every `;`.
- A piece that is a genre number becomes the genre's name: numbers must never stay in a file.
- Duplicates are removed, whatever the case.
- The result is written as separate values, the way the pass writes today (in an ID3v2.3 tag, values separated by a null; the tag keeps its version).
- `/` and `,` are never cut: `Hip Hop/Rap` stays one genre.

Where it applies (the user's):

- To the files of the artists that carry `genre-…` tags, as part of what the pass already does to them: cleaned, then the artist's genres merged in.
- To every album Lidarr imports or retags, whether its artist carries a `genre-…` tag or not. This goes back on "nothing touches an artist until it carries a tag".
- To the existing library, by a catch-up run by hand.

The catch-up (the user's):

- A command the user runs in Lidarr's container (`docker exec`). With no option it lists every file it would write, with its genres before and after, and writes nothing; with an explicit option it writes.
- It covers the files Lidarr knows (its API, artist by artist), not the folder: files in `Albums/` that Lidarr does not know stay as they are, to be put right in Picard. "The pass never walks the library" stays true.
- No journal of the previous genres: the list shown before the write is the only trace, kept by the user if they want it.

Defaults:

- A piece is trimmed of its surrounding spaces, and an empty piece is dropped (default: `Rock; rock ;;` must not give an empty genre).
- Among duplicates the first is kept, at its place, with its spelling; a genre from the artist's tags still takes the tag's spelling, as today (default: the existing merge rule, unchanged).
- A number's name is the one mutagen gives, with no table in the code (default: the decision already refuses a table of genres). Seen in the image: `40` gives `Alt. Rock`, `137` `Heavy Metal`, `144` `Thrash Metal`.
- A number mutagen does not know (it answers `Unknown`) is kept as it is and logged (default: never replace something not understood by `Unknown`).
- A bare number is turned into its name in every format; the `(n)` prefix and the `CR`/`RX` references are read only in MP3 files, as mutagen reads an ID3 genre frame today (default: they are ID3 notations; `(Live)` in a FLAC must stay).
- A file whose genres are already clean is not written (default: the pass's existing rule, and what makes the catch-up safe to run again).
- The catch-up and the periodic pass never write at the same time (default: the decision's "two writers on one file is what damages it"). How is left to the plan.
- The catch-up keeps every guard of the pass: only the genre field changes, an ID3 tag keeps its version, an ID3v1 tag is kept byte for byte, the files the pass skips are skipped, a file modified less than 60 seconds ago is left for later, a stop ends after the file being written, and the file being written is recorded so that a kill is seen (default: the agreement on in-place writes is unchanged).
- The catch-up also merges the artist's `genre-…` genres into the files of a tagged artist, as a pass would (default: one rule for a file, whoever handles it; the 1 191 files the pass already wrote are put right this way).
- The catch-up asks Navidrome for a scan when it wrote at least one file (default: as a pass does).
- After deployment the periodic pass does not replay the history of imports made before: old files are reached by the catch-up only (default: a deployment writes no file by itself, as decided).
- An import or a retag of an artist with no `genre-…` tag is handled like one of a tagged artist: through the history record to its album, all of whose files are cleaned (default: the existing path, widened).
- The decision `docs/decisions/lidarr-genres-from-artist-tags.md` is updated in place where it said "a genre string is never split" and "nothing touches an artist until then", with the reason; Lidarr's README and both checks follow (default: the docs state what is, not the history).

The rule on real values, computed with the mutagen of the image (1.47.0) and shown to the user in the interview:

| Before | After |
|---|---|
| `Arena Rock;Art Rock;1;Glam Rock;79;13;Pop Rock;92;17;Music Hall;Baroque Pop` | `Arena Rock`, `Art Rock`, `Classic Rock`, `Glam Rock`, `Hard Rock`, `Pop`, `Pop Rock`, `Progressive Rock`, `Rock`, `Music Hall`, `Baroque Pop` |
| `(137)(9)(17)Speed Metal;144` | `Heavy Metal`, `Metal`, `Rock`, `Speed Metal`, `Thrash Metal` |
| `(40)Art Rock;17` | `Alt. Rock`, `Art Rock`, `Rock` |
| `(26)Art Rock;1;3;8;13;Pop Rock;67;Psychedelic Pop;93;17;Art Pop;Progressive Pop;32;Merseybeat` | `Ambient`, `Art Rock`, `Classic Rock`, `Dance`, `Jazz`, `Pop`, `Pop Rock`, `Psychedelic`, `Psychedelic Pop`, `Psychedelic Rock`, `Rock`, `Art Pop`, `Progressive Pop`, `Classical`, `Merseybeat` |
| `Electronic;Metal;Rock`, `OST`, `Soundtrack` | `Electronic`, `Metal`, `Rock`, `OST`, `Soundtrack` |
| `Classical`, `OST`, `Soundtrack` | unchanged, not written |
| FLAC `Contemporary Folk;Folk Rock;Progressive Folk;Progressive Rock;Rock` | five values |
| M4A `Glam Rock;Rock` | `Glam Rock`, `Rock` |
| `Rock; rock ;;Hip Hop/Rap`, `ROCK` | `Rock`, `Hip Hop/Rap` |
| `Rock;250` | `Rock`, `250` (logged) |
| FLAC `(Live);17;CR` | `(Live)`, `Rock`, `CR` |

## Non-goals

- Who decides the genres (MusicBrainz through Lidarr, the artist's tags, Picard): put off by the user. No genre is removed, renamed, grouped or filtered beyond the rule above.
- Cutting at `/` or `,`.
- The singles (`Singles/`, written by beets) and any file Lidarr does not know.
- Changing what Lidarr writes, or its settings.
- A setting on Navidrome's side: none helps, its split applies to a tag of one value only.
- A journal or a way back for the catch-up.

## OKs given

- The catch-up rewrites in place the genre field of about 3 500 files on the NAS, which have no backup: agreed, run by the user, after its list.
- The pass now writes files of artists that carry no `genre-…` tag, at each import or retag.
- SSH to the host was allowed for read-only reads in the interview session only. It is not given to the sessions that plan or implement: the project's rule holds there (never SSH, ask the user for live data).

## Follow live

- The rule on real values, before the code: the table above was shown to the user in the interview. The plan's first phase turns it into the checks' cases; a case whose result differs from the table is put to the user before going on.
- The deployment and the catch-up: the user does both. The plan ends with the steps written for them in `docs/backlog.md`, each with what is to be seen: deploy Lidarr's playbook; run the catch-up's list and read it; run it with the write option; see the result in Navidrome on the albums named in Goal; import an album of an artist with no `genre-…` tag and see its genres separate within about 10 minutes.

## Open

- How the catch-up and the periodic pass are kept from writing at the same time (a lock they share, the catch-up handed to the loop, or another way), within the decision's constraints: no cut in the middle of a write, the state file never written by two processes at once.
- The catch-up's name, its option, and the form of its list (it will be about 3 500 lines: readable, and usable through a pipe).
- Whether the state file needs a new version for the history of untagged artists, and how a state written by today's pass is taken over.

## Mockup

none

## Read

- `ansible/playbooks/apps/lidarr/genre-tags.py`: the pass; `read_genres`, `write_genres` and `merge` are where the rule lands, `run_pass` filters history records by artists that have genres, `main` knows `loop` and `once`.
- `ansible/playbooks/apps/lidarr/README.md`, "Genres from the artist's tags": the as-built doc, to update (the rules, the state, Operating, Checks).
- `docs/decisions/lidarr-genres-from-artist-tags.md`: the decision this goes back on in two places; its section "In place, and no copy" is the agreement the catch-up must keep.
- `ansible/test/check_lidarr_genre_tags.py`: the rule and the pass against a fake Lidarr, with faked files (no mutagen on the controller).
- `ansible/test/check_lidarr_genre_tags_image.sh`: the real pass in the built image on throwaway files of every format; where the number-to-name cases need the real mutagen.
- `ansible/playbooks/apps/lidarr/genre-tags.service` and `compose.yml.j2`: how the loop runs in the container (user `abc`, the 2 minutes of grace).
- `docs/backlog.md`: the section of the genre pass was dropped from it on 2026-12-28; the steps for the user go in a new section.
