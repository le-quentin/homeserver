#!/bin/sh
# Checks the genre pass of Lidarr (playbooks/apps/lidarr/genre-tags.py) in the image its Dockerfile builds, in two parts.
# First on real files: the python and the mutagen of that image write the genres of throwaway files of every format handled, and nothing else of them (the other tags, the embedded cover, the version of an ID3 tag, the audio), and put right the form of the genres of files that hold real values (several genres joined by ";", genre numbers), with the names the image's mutagen gives; and the catch-up on the same real values: cleanup lists them and writes nothing, a request left by cleanup --write and one pass write them as the pass above did, byte for byte, and the list is then empty. The files are made with the ffmpeg and the mutagen of the beets image (Lidarr's has no ffmpeg); Lidarr and Navidrome are the fakes of check_lidarr_genre_tags.py, run in the same container as the pass.
# Then the container as the deployment starts it (genre-tags.service as a custom service of the image, a real Lidarr on an empty /config): the service is taken and runs the pass as abc, the pass accepts the real answers of Lidarr's API, a request of a catch-up left through docker exec, as abc as documented and then as root (docker's default, the worst case), is taken and removed by the loop, a stop takes a few seconds and exits 0; and the same files on the official image, which has no python: the service says so once and Lidarr runs.
# Needs docker and the internet (it pulls the two images when they are missing, and the build downloads py3-mutagen from Alpine's mirrors): this is why it is not in run_all.sh. Run it by hand after changing genre-tags.py's three functions that need mutagen (read_genres, write_genres, genre_names) or the form rule (clean), the catch-up, genre-tags.service, the Dockerfile or the image's version. It builds the image under a throwaway tag and removes it at its end, with the one container it starts.

CHECK_IMAGE="homelab-lidarr-check"
TOOLS_IMAGE="lscr.io/linuxserver/beets:2.15.0-ls366"
TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
LIDARR_DIR="$TEST_DIR/../playbooks/apps/lidarr"
WORK="$(mktemp -d)"
# The official image, as the Dockerfile names it; the one container of the second part, removed with the rest whatever happens
OFFICIAL_IMAGE="$(sed -n 's/^FROM  *//p' "$LIDARR_DIR/Dockerfile")"
CONTAINER="homelab-lidarr-check-$$"
trap 'docker rm -f "$CONTAINER" > /dev/null 2>&1; rm -rf "$WORK"; docker rmi "$CHECK_IMAGE" > /dev/null 2>&1' EXIT
ALBUM="music/Artist/Album"
failures=0

fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

ODD="music/Other/Album"
# The files of the form rule: those of an artist with no tag, and those of a tagged one
FORM="music/Plain/Album"
FORMTAGGED="music/Tagged/Album"
# ID3 notations and a line break, apart so that the counts of the table hold
NOTATION="music/Notation/Album"
# The files of the form rule once more, as they are before any pass, for the catch-up
CATCHUP="music/Catchup"
mkdir -p "$WORK/config" "$WORK/$ALBUM" "$WORK/$ODD" "$WORK/$FORM" "$WORK/$FORMTAGGED" "$WORK/$NOTATION" "$WORK/$CATCHUP/Plain/Album" "$WORK/$CATCHUP/Tagged/Album" "$WORK/out"

echo "== building the image"
docker build -q -t "$CHECK_IMAGE" - < "$LIDARR_DIR/Dockerfile" > "$WORK/out/build" 2>&1 \
  || { cat "$WORK/out/build"; echo "FAIL: the image should build"; exit 1; }

# Usage: in_tools <sh script>, in_check <sh script>: runs it in a throwaway container of the beets image (ffmpeg, mutagen 1.48) or of the image built (what the pass will run with), as the current user so that the temporary folders can be removed afterwards.
in_tools() {
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$WORK/music:/music" -v "$WORK/out:/out" \
    --entrypoint sh "$TOOLS_IMAGE" -c "$1"
}
in_check() {
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e PYTHONDONTWRITEBYTECODE=1 \
    -v "$WORK/music:/music" -v "$WORK/out:/out" -v "$WORK/config:/config" \
    -v "$LIDARR_DIR/genre-tags.py:/genre-tags/genre-tags.py:ro" -v "$TEST_DIR/check_lidarr_genre_tags.py:/check/fakes.py:ro" \
    --entrypoint sh "$CHECK_IMAGE" -c "$1"
}

echo "== the image: $(in_check "python3 -c 'import sys, mutagen; print(\"python\", sys.version.split()[0] + \", mutagen\", mutagen.version_string)'")"

# What ffmpeg cannot write: several genres as separate values, a cover in an Ogg file, an ID3v2.2 tag, an ID3v2 tag beside an ID3v1 tag that says something else, a numeric genre atom in an M4A (an MP3 with an ID3v1 tag alone, ffmpeg can)
cat > "$WORK/out/make.py" <<'EOF'
import base64
import shutil
import sys

from mutagen.apev2 import APEv2
from mutagen.flac import FLAC, Picture
from mutagen.id3 import ID3, TALB, TCON
from mutagen.mp3 import MP3
from mutagen.mp4 import MP4
from mutagen.oggopus import OggOpus
from mutagen.oggvorbis import OggVorbis

folder = sys.argv[1]
GENRES = ["Rock", "soundtrack"]

for name, kind in (("flac.flac", FLAC), ("vorbis.ogg", OggVorbis), ("opus.opus", OggOpus)):
    audio = kind(f"{folder}/{name}")
    audio["genre"] = GENRES
    if kind is not FLAC:
        picture = Picture()
        picture.data = open("/out/cover.jpg", "rb").read()
        picture.type, picture.mime, picture.width, picture.height, picture.depth = 3, "image/jpeg", 32, 32, 24
        audio["metadata_block_picture"] = [base64.b64encode(picture.write()).decode("ascii")]
    audio.save()

audio = MP4(f"{folder}/m4a.m4a")
audio["\xa9gen"] = GENRES
audio.save()

# Without mutagen's translation to v2.4, so that the v2.3 tag keeps the frames ffmpeg wrote
for name, version in (("v24.mp3", 4), ("v23.mp3", 3)):
    audio = MP3(f"{folder}/{name}", translate=False)
    assert audio.tags.version[1] == version, (name, audio.tags.version)
    audio.tags.setall("TCON", [TCON(encoding=1 if version == 3 else 3, text=GENRES)])
    audio.save(v1=1, v2_version=version, v23_sep=None)

# An ID3v2.2 tag, written by hand before the audio of the tagless file: mutagen saves only v2.3 and v2.4
def frame(identifier, text):
    data = b"\x00" + text.encode("latin-1")
    return identifier + len(data).to_bytes(3, "big") + data

body = frame(b"TT2", "Title") + frame(b"TP1", "Artist") + frame(b"TAL", "Album") + frame(b"TCO", "Rock")
size = bytes([(len(body) >> shift) & 0x7F for shift in (21, 14, 7, 0)])
with open(f"{folder}/v22.mp3", "wb") as file:
    file.write(b"ID3\x02\x00\x00" + size + body + open(f"{folder}/notag.mp3", "rb").read())

# An ID3v2 tag that holds the album only, then an ID3v1 tag with another album, a comment and more that the v2 tag lacks, and the genre 12 (Other)
def field(text, length):
    return text.encode("latin-1").ljust(length, b"\x00")

v1 = b"TAG" + field("Old title", 30) + field("Old artist", 30) + field("Old album", 30) + b"1987" + field("Old comment", 28) + b"\x00\x07\x0c"
assert len(v1) == 128, len(v1)
for name, version in (("v23v1.mp3", 3), ("v24v1.mp3", 4)):
    with open(f"{folder}/{name}", "wb") as file:
        file.write(open(f"{folder}/notag.mp3", "rb").read())
    tags = ID3()
    tags.add(TALB(encoding=1 if version == 3 else 3, text=["Album"]))
    tags.save(f"{folder}/{name}", v1=0, v2_version=version)
    with open(f"{folder}/{name}", "ab") as file:
        file.write(v1)

# No ID3v1 tag, but "TAG" in the last bytes, where mutagen's save would look for one; and an APEv2 tag at the end, whose "APETAGEX" holds a "TAG" too. The bytes of the latter are kept apart to be compared after the pass
for name in ("falsev1.mp3", "ape.mp3"):
    with open(f"{folder}/{name}", "wb") as file:
        file.write(open(f"{folder}/notag.mp3", "rb").read())
    tags = ID3()
    tags.add(TALB(encoding=3, text=["Album"]))
    tags.save(f"{folder}/{name}", v1=0, v2_version=4)
with open(f"{folder}/falsev1.mp3", "ab") as file:
    file.write(b"TAG" + bytes(range(1, 41)))
size = len(open(f"{folder}/ape.mp3", "rb").read())
ape = APEv2()
ape["Title"] = "Title"
ape.save(f"{folder}/ape.mp3")
with open("/out/ape.end", "wb") as file:
    file.write(open(f"{folder}/ape.mp3", "rb").read()[size:])

# Apart, for the artist whose genres an ID3 genre frame does not all read back as themselves: a FLAC and MP3s, two of them with an empty genre between two others
odd = sys.argv[2]
audio = FLAC(f"{odd}/flac.flac")
audio["genre"] = ["Rock"]
audio.save()
for name, version, genres in (("numeric.mp3", 4, ["Rock"]), ("empty23.mp3", 3, ["Rock", "", "Pop"]), ("empty24.mp3", 4, ["Rock", "", "Pop"])):
    with open(f"{odd}/{name}", "wb") as file:
        file.write(open(f"{folder}/notag.mp3", "rb").read())
    tags = ID3()
    tags.add(TCON(encoding=1 if version == 3 else 3, text=genres))
    tags.save(f"{odd}/{name}", v1=0, v2_version=version, v23_sep=None)

# A numeric genre atom (gnre, 18: Rock, the ID3v1 number plus one) in place of the text one ffmpeg wrote for "ZZ": the same size
path = f"{folder}/gnre.m4a"
data = bytearray(open(path, "rb").read())
start = data.index(b"\xa9gen")
assert data[start + 8:start + 12] == b"data" and data[start + 20:start + 22] == b"ZZ", data[start:start + 24]
data[start:start + 4] = b"gnre"
data[start + 12:start + 16] = b"\x00\x00\x00\x00"
data[start + 20:start + 22] = b"\x00\x12"
open(path, "wb").write(data)

# The form of the genres, on the real values of the table of docs/work/genre-form-cleanup/notes.md: for an artist with no tag (form), and for one tagged OST and Soundtrack (tagged). A row that names no format is an MP3, as ID3v2.3 and as ID3v2.4. Each file is a copy of one above, with its tags and its cover
form, tagged = sys.argv[3], sys.argv[4]

def mp3s(target, name, genres):
    for version in (3, 4):
        copy = f"{target}/{name}2{version}.mp3"
        shutil.copy(f"{folder}/v2{version}.mp3", copy)
        audio = MP3(copy, translate=False)
        audio.tags.setall("TCON", [TCON(encoding=1 if version == 3 else 3, text=genres)])
        audio.save(v1=1, v2_version=version, v23_sep=None)

mp3s(form, "row1-", ["Arena Rock;Art Rock;1;Glam Rock;79;13;Pop Rock;92;17;Music Hall;Baroque Pop"])
mp3s(form, "row2-", ["(137)(9)(17)Speed Metal;144"])
mp3s(form, "row3-", ["(40)Art Rock;17"])
mp3s(form, "row4-", ["(26)Art Rock;1;3;8;13;Pop Rock;67;Psychedelic Pop;93;17;Art Pop;Progressive Pop;32;Merseybeat"])
mp3s(tagged, "joined-", ["Electronic;Metal;Rock", "OST", "Soundtrack"])
mp3s(tagged, "right-", ["Classical", "OST", "Soundtrack"])
mp3s(form, "case-", ["Rock; rock ;;Hip Hop/Rap", "ROCK"])
mp3s(form, "unknown-", ["Rock;250"])
# Not a row of the table: a frame that holds a number between brackets alone
mp3s(form, "bare-", ["(17)"])
for name, genres in (("folk.flac", ["Contemporary Folk;Folk Rock;Progressive Folk;Progressive Rock;Rock"]), ("live.flac", ["(Live);17;CR"])):
    shutil.copy(f"{folder}/flac.flac", f"{form}/{name}")
    audio = FLAC(f"{form}/{name}")
    audio["genre"] = genres
    audio.save()
shutil.copy(f"{folder}/m4a.m4a", f"{form}/glam.m4a")
audio = MP4(f"{form}/glam.m4a")
audio["\xa9gen"] = ["Glam Rock;Rock"]
audio.save()
# The numeric genre atom, for an artist with no genre
shutil.copy(path, f"{form}/gnre.m4a")

# A notation mutagen reads as another one, and a line break, where its reading of a genre stops
notation = sys.argv[5]
mp3s(notation, "double-", ["(17)80"])
mp3s(notation, "break-", ["Rock\nPop"])
EOF

# Reads the files straight with mutagen, one "<file><tab><line>" a line: the version of an ID3 tag, every tag (a long value, such as a cover, as its md5), and on lines that start with GENRE what the pass may change
cat > "$WORK/out/dump.py" <<'EOF'
import hashlib
import os
import sys

import mutagen
from mutagen.mp3 import MP3

def short(value):
    text = repr(value)
    return text if len(text) < 300 else "md5 " + hashlib.md5(text.encode()).hexdigest()

for path in sorted(sys.argv[1:]):
    name = os.path.basename(path)
    audio = mutagen.File(path)
    lines = [f"TYPE {type(audio).__name__}"]
    genres = []
    if isinstance(audio, MP3):
        # As they are in the file, without mutagen's translation to v2.4
        audio = MP3(path, translate=False, load_v1=False)
        with open(path, "rb") as file:
            end = file.read()[-128:]
        if len(end) == 128 and end.startswith(b"TAG"):
            lines.append("ID3V1 " + end.hex())
        if audio.tags is not None:
            lines.append("VERSION " + ".".join(str(number) for number in audio.tags.version))
            for key in sorted(audio.tags.keys()):
                if key == "TCON":
                    genres = audio.tags[key].genres
                    lines.append(f"GENRE FRAME text={audio.tags[key].text!r} encoding={int(audio.tags[key].encoding)}")
                else:
                    lines.append(f"{key}={short(audio.tags[key])}")
    elif audio is not None and audio.tags is not None:
        for key in sorted(audio.tags.keys()):
            if key.lower() in ("genre", "\xa9gen", "gnre"):
                genres = audio.tags[key]
            else:
                lines.append(f"{key}={short(audio.tags[key])}")
        for picture in getattr(audio, "pictures", []):
            lines.append(f"PICTURE {picture.type} {picture.mime} md5 {hashlib.md5(picture.data).hexdigest()}")
    lines.append("TAGS none" if audio is None or audio.tags is None else f"GENRES {'|'.join(str(genre) for genre in genres)}")
    if name.endswith(".m4a"):
        data = open(path, "rb").read()
        lines.append(f"GENRE ATOMS gnre={data.count(b'gnre')} text={data.count(bytes([0xa9]) + b'gen')}")
    for line in lines:
        print(f"{name}\t{line}")
EOF

echo "== generating the files"
# A dozen tags besides the genre, as a file tagged by Lidarr carries them
TAGS="-metadata title=Title -metadata artist=Artist -metadata album=Album -metadata album_artist=Somebody -metadata date=1999 -metadata track=3/12 -metadata disc=1/2 -metadata composer=Composer -metadata comment=Comment -metadata copyright=Copyright -metadata publisher=Label -metadata lyrics=Words -metadata ISRC=USRC17607839 -metadata MUSICBRAINZ_TRACKID=11111111-1111-4111-8111-111111111111"
# Usage (in the image): $SILENCE <output options and file>, $COVERED <output options and file>
SILENCE="ffmpeg -loglevel error -f lavfi -t 3 -i anullsrc"
COVERED="$SILENCE -i /out/cover.jpg -map 0:a -map 1:v -c:v copy -disposition:v attached_pic"
in_tools "
  cd /$ALBUM &&
  ffmpeg -loglevel error -f lavfi -i color=c=red:s=32x32 -frames:v 1 /out/cover.jpg &&
  $COVERED $TAGS flac.flac &&
  $COVERED $TAGS -b:a 64k -id3v2_version 4 v24.mp3 &&
  $COVERED $TAGS -b:a 64k -id3v2_version 3 v23.mp3 &&
  $COVERED $TAGS -b:a 64k -id3v2_version 3 -metadata genre=Rock/soundtrack v23-joined.mp3 &&
  $SILENCE -map_metadata -1 -fflags +bitexact -b:a 64k -id3v2_version 0 -write_id3v1 0 notag.mp3 &&
  $SILENCE $TAGS -metadata genre=Rock -b:a 64k -id3v2_version 0 -write_id3v1 1 v1.mp3 &&
  $COVERED $TAGS -c:a aac -b:a 64k m4a.m4a &&
  $COVERED $TAGS -c:a aac -b:a 64k -metadata genre=ZZ gnre.m4a &&
  $SILENCE $TAGS -c:a libvorbis vorbis.ogg &&
  $SILENCE $TAGS -c:a libopus -b:a 64k opus.opus &&
  $SILENCE $TAGS wav.wav &&
  $SILENCE $TAGS /$ODD/flac.flac &&
  python3 /out/make.py /$ALBUM /$ODD /$FORM /$FORMTAGGED /$NOTATION
" || fail "could not generate the files"

# Usage: audio_md5 <name of the run> [folder, default the album]: the md5 of the decoded audio of each file, by ffmpeg
audio_md5() {
  in_tools "cd /${2:-$ALBUM} && for file in *; do echo \"\$file \$(ffmpeg -loglevel error -i \"\$file\" -map 0:a -f md5 -)\"; done" > "$WORK/out/$1.audio" 2>&1
}
# Usage: dump <name of the run> [folder, default the album]: what mutagen reads of each file, in the image built
dump() { in_check "python3 /out/dump.py /${2:-$ALBUM}/*" > "$WORK/out/$1.tags" 2>&1 || fail "could not read the files ($1): $(tail -n 3 "$WORK/out/$1.tags")"; }
# Usage: others <name of the run>: its dump without what the pass may change, and without the tagless file (it gets a tag)
others() { grep -v -e "$(printf '\t')GENRE" -e '^notag\.mp3' "$WORK/out/$1.tags"; }
# Usage: expect_line <name of the run> <file> <line>: the dump of the run has this line for the file
expect_line() {
  grep -qxF "$(printf '%s\t%s' "$2" "$3")" "$WORK/out/$1.tags" \
    || fail "$2 ($1): expected '$3', got: $(grep "^$2$(printf '\t')" "$WORK/out/$1.tags" | cut -f 2 | grep -e GENRE -e VERSION -e TAGS -e TYPE | tr '\n' ';')"
}
# Usage: expect_logged <name of the run> <text> [times, default 1]
expect_logged() {
  [ "$(grep -cF -- "$2" "$WORK/out/$1.log")" -eq "${3:-1}" ] || fail "the log of $1 should have ${3:-1} line(s) with '$2'"
}

audio_md5 before
dump before
for file in flac.flac v24.mp3 v23.mp3 m4a.m4a vorbis.ogg opus.opus; do expect_line before "$file" "GENRES Rock|soundtrack"; done
expect_line before v24.mp3 "VERSION 2.4.0"
expect_line before v23.mp3 "VERSION 2.3.0"
expect_line before v23-joined.mp3 "VERSION 2.3.0"
expect_line before v23-joined.mp3 "GENRES Rock/soundtrack"
expect_line before v22.mp3 "VERSION 2.2.0"
expect_line before v1.mp3 "TAGS none"
grep -q "^v1\.mp3$(printf '\t')ID3V1 " "$WORK/out/before.tags" || fail "v1.mp3 should carry an ID3v1 tag"
for file in v23v1.mp3 v24v1.mp3; do
  grep -q "^$file$(printf '\t')ID3V1 " "$WORK/out/before.tags" || fail "$file should carry an ID3v1 tag beside its ID3v2 tag"
  [ "$(grep -c "^$file$(printf '\t')" "$WORK/out/before.tags")" -eq 5 ] || fail "$file should hold the album only in its ID3v2 tag: $(grep "^$file$(printf '\t')" "$WORK/out/before.tags" | cut -f 2 | cut -c 1-80 | tr '\n' ';')"
done
expect_line before v23v1.mp3 "VERSION 2.3.0"
expect_line before v24v1.mp3 "VERSION 2.4.0"
expect_line before notag.mp3 "TAGS none"
expect_line before gnre.m4a "GENRE ATOMS gnre=1 text=0"
expect_line before wav.wav "TYPE WAVE"
for file in falsev1.mp3 ape.mp3; do expect_line before "$file" "VERSION 2.4.0"; done
grep -q APETAGEX "$WORK/out/ape.end" && tail -c "$(wc -c < "$WORK/out/ape.end")" "$WORK/$ALBUM/ape.mp3" | cmp -s - "$WORK/out/ape.end" \
  || fail "ape.mp3 should end with an APEv2 tag before the pass"
[ "$(others before | grep -c '^flac\.flac')" -ge 14 ] || fail "the FLAC should carry a dozen tags and a cover: $(grep -c '^flac\.flac' "$WORK/out/before.tags") line(s)"
for file in flac.flac v24.mp3 v23.mp3 v23-joined.mp3 m4a.m4a gnre.m4a vorbis.ogg opus.opus; do
  grep "^$file$(printf '\t')" "$WORK/out/before.tags" | grep -qi -e 'PICTURE' -e 'APIC' -e 'covr' -e 'metadata_block_picture' \
    || fail "$file should embed a cover before the pass"
done
cp "$WORK/$ALBUM/wav.wav" "$WORK/$ALBUM/v22.mp3" "$WORK/$ALBUM/v1.mp3" "$WORK/$ALBUM/falsev1.mp3" "$WORK/out/"

# The artist carries two genre tags and one that is not: its genres are OST and Soundtrack, in that order
cat > "$WORK/config/config.xml" <<'EOF'
<Config>
  <BindAddress>*</BindAddress>
  <Port>8686</Port>
  <UrlBase></UrlBase>
  <ApiKey>fake-api-key</ApiKey>
</Config>
EOF
{
  echo '{"tags": [{"id": 1, "label": "genre-soundtrack", "artistIds": [1]}, {"id": 2, "label": "genre-_ost", "artistIds": [1]}, {"id": 3, "label": "ost", "artistIds": [1]}],'
  echo ' "history": [], "trackfiles": ['
  number=0
  for file in "$WORK/$ALBUM"/*; do
    [ "$number" -eq 0 ] || echo ','
    number=$((number + 1))
    printf '  {"id": %s, "artistId": 1, "albumId": 10, "path": "/%s/%s"}' "$number" "$ALBUM" "${file##*/}"
  done
  echo ']}'
} > "$WORK/out/lidarr.json"

# Usage: genre_pass <name of the run> [name of the fake Lidarr's data, default lidarr]: one pass, as the service runs it but once, against the fakes started in the same container; SETTLE_SECONDS=0 since the files were just made. Its log goes to $WORK/out/<name>.log, a line a scan asked to $WORK/out/<name>.scans.
genre_pass() {
  : > "$WORK/out/$1.scans"
  in_check "
    python3 /check/fakes.py serve /out/${2:-lidarr}.json 8686 4533 /out/$1.scans &
    fakes=\$!
    tries=0
    until curl -s -f -o /dev/null -H 'X-Api-Key: fake-api-key' http://127.0.0.1:8686/api/v1/tag/detail; do
      tries=\$((tries + 1)); [ \"\$tries\" -lt 50 ] || { echo 'the fake Lidarr did not start'; exit 1; }
      sleep 0.2
    done
    NAVIDROME_URL=http://127.0.0.1:4533 NAVIDROME_USER=fake-user NAVIDROME_PASSWORD=fake-password SETTLE_SECONDS=0 \
      python3 /genre-tags/genre-tags.py once
    status=\$?
    kill \$fakes
    exit \$status
  " > "$WORK/out/$1.log" 2>&1 || fail "the pass should end normally ($1): $(tail -n 3 "$WORK/out/$1.log")"
}

echo "== first pass"
genre_pass pass1
audio_md5 after
dump after

# One added at the end, one replaced in place, the others kept
for file in flac.flac v24.mp3 v23.mp3 m4a.m4a vorbis.ogg opus.opus; do expect_line after "$file" "GENRES Rock|Soundtrack|OST"; done
# An ID3v1 tag beside the ID3v2 one: the genre goes in the v2 tag, which gets no other frame, and the v1 tag stays byte for byte (both compared with every other tag below)
for file in v23v1.mp3 v24v1.mp3; do expect_line after "$file" "GENRES OST|Soundtrack"; done
expect_line after v23v1.mp3 "VERSION 2.3.0"
expect_line after v24v1.mp3 "VERSION 2.4.0"
# The genres of an ID3 tag are separate values of its frame, in v2.3 as in v2.4
expect_line after v24.mp3 "GENRE FRAME text=['Rock', 'Soundtrack', 'OST'] encoding=3"
expect_line after v23.mp3 "GENRE FRAME text=['Rock', 'Soundtrack', 'OST'] encoding=1"
# A string joined by "/" is one genre, never cut at "/": both genres are added beside it
expect_line after v23-joined.mp3 "GENRES Rock/soundtrack|OST|Soundtrack"
# The tagless MP3 gets a v2.4 tag that holds the genre only
expect_line after notag.mp3 "VERSION 2.4.0"
expect_line after notag.mp3 "GENRES OST|Soundtrack"
[ "$(grep -c '^notag\.mp3' "$WORK/out/after.tags")" -eq 4 ] || fail "the tagless MP3 should have the genre and nothing else: $(grep '^notag\.mp3' "$WORK/out/after.tags" | cut -f 2 | tr '\n' ';')"
# A numeric genre atom is read as its name, and written back as a text atom
expect_line after gnre.m4a "GENRES Rock|OST|Soundtrack"
expect_line after gnre.m4a "GENRE ATOMS gnre=0 text=1"
# An APEv2 tag at the end of an MP3: the genre is written and the tag stays byte for byte at the end
expect_line after ape.mp3 "GENRES OST|Soundtrack"
tail -c "$(wc -c < "$WORK/out/ape.end")" "$WORK/$ALBUM/ape.mp3" | cmp -s - "$WORK/out/ape.end" || fail "the APEv2 tag at the end of ape.mp3 should be unchanged"
# Every other tag, the cover and the version of each ID3 tag
others before > "$WORK/out/before.others"
others after > "$WORK/out/after.others"
cmp -s "$WORK/out/before.others" "$WORK/out/after.others" \
  || fail "nothing but the genres should change: $(diff "$WORK/out/before.others" "$WORK/out/after.others" | cut -c 1-400 | tr '\n' ';')"
[ "$(wc -l < "$WORK/out/before.audio")" -eq 16 ] || fail "the audio of the 16 files should have been read: $(cat "$WORK/out/before.audio")"
cmp -s "$WORK/out/before.audio" "$WORK/out/after.audio" \
  || fail "the audio should not change: $(diff "$WORK/out/before.audio" "$WORK/out/after.audio" | tr '\n' ';')"
for file in wav.wav v22.mp3 v1.mp3 falsev1.mp3; do
  cmp -s "$WORK/out/$file" "$WORK/$ALBUM/$file" || fail "$file should be untouched, byte for byte"
  expect_logged pass1 "/$ALBUM/$file: skipped"
done
expect_logged pass1 "1 artist(s), 0 album(s): 12 file(s) written, 0 failed, 0 waiting, 4 skipped"
[ "$(wc -l < "$WORK/out/pass1.log")" -eq 5 ] || fail "the first pass should log 5 lines"
[ "$(wc -l < "$WORK/out/pass1.scans")" -eq 1 ] || fail "the first pass should ask for one scan"
grep -q '"writing": null' "$WORK/config/genre-tags.json" && grep -q '"1": \["genre-_ost", "genre-soundtrack"\]' "$WORK/config/genre-tags.json" \
  || fail "the state should hold the artist and no file being written: $(cat "$WORK/config/genre-tags.json" 2>&1)"

echo "== second pass, from no state: every file is read again, none is written"
rm -f "$WORK/config/genre-tags.json"
sleep 1; touch "$WORK/out/marker"
(cd "$WORK/$ALBUM" && md5sum ./*) > "$WORK/out/before.md5"
genre_pass pass2
(cd "$WORK/$ALBUM" && md5sum ./*) > "$WORK/out/after.md5"
cmp -s "$WORK/out/before.md5" "$WORK/out/after.md5" || fail "the second pass should change no file: $(diff "$WORK/out/before.md5" "$WORK/out/after.md5" | tr '\n' ';')"
modified="$(find "$WORK/$ALBUM" -newer "$WORK/out/marker")"
[ -z "$modified" ] || fail "the second pass should modify no file, got: $modified"
expect_logged pass2 "1 artist(s), 0 album(s): 0 file(s) written, 0 failed, 0 waiting, 4 skipped"
[ "$(wc -l < "$WORK/out/pass2.scans")" -eq 0 ] || fail "the second pass should ask for no scan"

echo "== another artist: genres an ID3 genre frame does not read back as themselves, and empty genres"
{
  echo '{"tags": [{"id": 1, "label": "genre-80", "artistIds": [2]}, {"id": 2, "label": "genre-_cr", "artistIds": [2]}, {"id": 3, "label": "genre-_ost", "artistIds": [2]}, {"id": 4, "label": "genre-_rx", "artistIds": [2]}],'
  echo ' "history": [], "trackfiles": ['
  number=0
  for file in "$WORK/$ODD"/*; do
    [ "$number" -eq 0 ] || echo ','
    number=$((number + 1))
    printf '  {"id": %s, "artistId": 2, "albumId": 20, "path": "/%s/%s"}' "$number" "$ODD" "${file##*/}"
  done
  echo ']}'
} > "$WORK/out/odd.json"
rm -f "$WORK/config/genre-tags.json"
genre_pass odd1 odd
dump odd "$ODD"
# A FLAC holds them all but the number, which would be turned into its name; an MP3 gets the others only, and loses its empty value
expect_line odd flac.flac "GENRES Rock|CR|OST|RX"
expect_line odd numeric.mp3 "GENRES Rock|OST"
expect_line odd empty23.mp3 "GENRE FRAME text=['Rock', 'Pop', 'OST'] encoding=1"
expect_line odd empty24.mp3 "GENRE FRAME text=['Rock', 'Pop', 'OST'] encoding=3"
expect_logged odd1 "1 artist(s), 0 album(s): 4 file(s) written, 0 failed, 0 waiting"
for genre in 80 CR RX; do expect_logged odd1 " $genre: an MP3 genre frame cannot hold this genre"; done
expect_logged odd1 " 80: a genre number is turned into the genre's name, it is not written to the files that are not MP3"
rm -f "$WORK/config/genre-tags.json"
(cd "$WORK/$ODD" && md5sum ./*) > "$WORK/out/before.md5"
genre_pass odd2 odd
(cd "$WORK/$ODD" && md5sum ./*) > "$WORK/out/after.md5"
cmp -s "$WORK/out/before.md5" "$WORK/out/after.md5" || fail "a second pass should change none of these files: $(diff "$WORK/out/before.md5" "$WORK/out/after.md5" | tr '\n' ';')"

echo "== the form of the genres: an import of an artist with no tag, and a tagged artist, on the real values"
# Artist 3 has no tag: its album is reached through a history record, which a state makes new (a first pass handles no record). Artist 4 is tagged OST and Soundtrack
{
  echo '{"tags": [{"id": 1, "label": "genre-soundtrack", "artistIds": [4]}, {"id": 2, "label": "genre-_ost", "artistIds": [4]}],'
  echo ' "history": [{"id": 1, "date": "2026-01-01T00:00:00Z", "eventType": "trackFileImported", "artistId": 3, "albumId": 30}], "trackfiles": ['
  number=0
  for file in "$WORK/$FORM"/* "$WORK/$FORMTAGGED"/*; do
    [ "$number" -eq 0 ] || echo ','
    number=$((number + 1))
    case "$file" in
      "$WORK/$FORM"/*) printf '  {"id": %s, "artistId": 3, "albumId": 30, "path": "/%s/%s"}' "$number" "$FORM" "${file##*/}" ;;
      *) printf '  {"id": %s, "artistId": 4, "albumId": 40, "path": "/%s/%s"}' "$number" "$FORMTAGGED" "${file##*/}" ;;
    esac
  done
  echo ']}'
} > "$WORK/out/form.json"
form_state() { echo '{"version": 1, "history": {"since": "2026-01-01T00:00:00Z", "last_id": 0}, "artists": {}, "retry_albums": [], "writing": null}' > "$WORK/config/genre-tags.json"; }
# Usage: expect_frame <name of the run> <name of the two MP3s, without their version> <the text of their genre frame, as python shows a list>
expect_frame() {
  expect_line "$1" "${2}23.mp3" "GENRE FRAME text=$3 encoding=1"
  expect_line "$1" "${2}24.mp3" "GENRE FRAME text=$3 encoding=3"
}
audio_md5 form-before "$FORM"
audio_md5 tagged-before "$FORMTAGGED"
dump form-before "$FORM"
dump tagged-before "$FORMTAGGED"
# The values before, as the table gives them
expect_frame form-before row1- "['Arena Rock;Art Rock;1;Glam Rock;79;13;Pop Rock;92;17;Music Hall;Baroque Pop']"
expect_frame form-before row2- "['(137)(9)(17)Speed Metal;144']"
expect_frame form-before row3- "['(40)Art Rock;17']"
expect_frame form-before row4- "['(26)Art Rock;1;3;8;13;Pop Rock;67;Psychedelic Pop;93;17;Art Pop;Progressive Pop;32;Merseybeat']"
expect_frame tagged-before joined- "['Electronic;Metal;Rock', 'OST', 'Soundtrack']"
expect_frame tagged-before right- "['Classical', 'OST', 'Soundtrack']"
expect_frame form-before case- "['Rock; rock ;;Hip Hop/Rap', 'ROCK']"
expect_frame form-before unknown- "['Rock;250']"
expect_frame form-before bare- "['(17)']"
expect_line form-before folk.flac "GENRES Contemporary Folk;Folk Rock;Progressive Folk;Progressive Rock;Rock"
expect_line form-before live.flac "GENRES (Live);17;CR"
expect_line form-before glam.m4a "GENRES Glam Rock;Rock"
expect_line form-before gnre.m4a "GENRES Rock"
expect_line form-before gnre.m4a "GENRE ATOMS gnre=1 text=0"
expect_line form-before row1-23.mp3 "VERSION 2.3.0"
expect_line form-before row1-24.mp3 "VERSION 2.4.0"
(cd "$WORK/music" && md5sum Plain/Album/* Tagged/Album/*) > "$WORK/out/form-before.md5"
# Kept as they are now, for the catch-up below
cp -p "$WORK/$FORM"/* "$WORK/$CATCHUP/Plain/Album/" && cp -p "$WORK/$FORMTAGGED"/* "$WORK/$CATCHUP/Tagged/Album/" || fail "could not copy the files of the form rule for the catch-up"
form_state
genre_pass form1 form
audio_md5 form-after "$FORM"
audio_md5 tagged-after "$FORMTAGGED"
dump form-after "$FORM"
dump tagged-after "$FORMTAGGED"
(cd "$WORK/music" && md5sum Plain/Album/* Tagged/Album/*) > "$WORK/out/form-after.md5"
# The values after, as the table gives them, to the letter: a row that differs is put to the user, never adjusted
expect_frame form-after row1- "['Arena Rock', 'Art Rock', 'Classic Rock', 'Glam Rock', 'Hard Rock', 'Pop', 'Pop Rock', 'Progressive Rock', 'Rock', 'Music Hall', 'Baroque Pop']"
expect_frame form-after row2- "['Heavy Metal', 'Metal', 'Rock', 'Speed Metal', 'Thrash Metal']"
expect_frame form-after row3- "['Alt. Rock', 'Art Rock', 'Rock']"
expect_frame form-after row4- "['Ambient', 'Art Rock', 'Classic Rock', 'Dance', 'Jazz', 'Pop', 'Pop Rock', 'Psychedelic', 'Psychedelic Pop', 'Psychedelic Rock', 'Rock', 'Art Pop', 'Progressive Pop', 'Classical', 'Merseybeat']"
expect_frame tagged-after joined- "['Electronic', 'Metal', 'Rock', 'OST', 'Soundtrack']"
# Unchanged, not written
expect_frame tagged-after right- "['Classical', 'OST', 'Soundtrack']"
expect_frame form-after case- "['Rock', 'Hip Hop/Rap']"
# A number mutagen does not know is kept as it is, and logged
expect_frame form-after unknown- "['Rock', '250']"
expect_logged form1 "'250' holds a genre number mutagen does not know, it is kept as it is"
expect_line form-after folk.flac "GENRES Contemporary Folk|Folk Rock|Progressive Folk|Progressive Rock|Rock"
# Outside an MP3 only a bare number is one: the brackets and the reference stay
expect_line form-after live.flac "GENRES (Live)|Rock|CR"
expect_line form-after glam.m4a "GENRES Glam Rock|Rock"
# A frame that holds a number between brackets alone is written as its name
expect_frame form-after bare- "['Rock']"
# A numeric genre atom, for an artist with no genre: nothing of its genres changes, the file is not written
expect_line form-after gnre.m4a "GENRES Rock"
expect_line form-after gnre.m4a "GENRE ATOMS gnre=1 text=0"
for file in Plain/Album/gnre.m4a Tagged/Album/right-23.mp3 Tagged/Album/right-24.mp3; do
  [ -n "$(grep -F "$file" "$WORK/out/form-before.md5")" ] && [ "$(grep -F "$file" "$WORK/out/form-before.md5")" = "$(grep -F "$file" "$WORK/out/form-after.md5")" ] \
    || fail "$file should not be written, byte for byte"
done
# Every other tag, the cover, the version of each ID3 tag, and the audio
for run in form tagged; do
  others "$run-before" > "$WORK/out/before.others"
  others "$run-after" > "$WORK/out/after.others"
  [ -s "$WORK/out/before.others" ] && cmp -s "$WORK/out/before.others" "$WORK/out/after.others" \
    || fail "nothing but the genres should change ($run): $(diff "$WORK/out/before.others" "$WORK/out/after.others" | cut -c 1-400 | tr '\n' ';')"
  cmp -s "$WORK/out/$run-before.audio" "$WORK/out/$run-after.audio" \
    || fail "the audio should not change ($run): $(diff "$WORK/out/$run-before.audio" "$WORK/out/$run-after.audio" | tr '\n' ';')"
done
[ "$(wc -l < "$WORK/out/form-before.audio")" -eq 18 ] || fail "the audio of the 18 files of the artist with no tag should have been read: $(cat "$WORK/out/form-before.audio")"
[ "$(wc -l < "$WORK/out/tagged-before.audio")" -eq 4 ] || fail "the audio of the 4 files of the tagged artist should have been read: $(cat "$WORK/out/tagged-before.audio")"
# 17 of the 18 files of the album imported, 2 of the 4 of the tagged artist
expect_logged form1 "1 artist(s), 1 album(s): 19 file(s) written, 0 failed, 0 waiting"
[ "$(wc -l < "$WORK/out/form1.log")" -eq 2 ] || fail "the pass should log 2 lines"
[ "$(wc -l < "$WORK/out/form1.scans")" -eq 1 ] || fail "the pass should ask for one scan"
# A second pass that handles the same record and the same artist again: every file is read, none is written
form_state
genre_pass form2 form
(cd "$WORK/music" && md5sum Plain/Album/* Tagged/Album/*) > "$WORK/out/form-again.md5"
cmp -s "$WORK/out/form-after.md5" "$WORK/out/form-again.md5" || fail "a second pass should change none of these files: $(diff "$WORK/out/form-after.md5" "$WORK/out/form-again.md5" | tr '\n' ';')"
expect_logged form2 "'250' holds a genre number mutagen does not know, it is kept as it is"
[ "$(wc -l < "$WORK/out/form2.log")" -eq 1 ] || fail "the second pass should log the number it does not know, and nothing else"
[ "$(wc -l < "$WORK/out/form2.scans")" -eq 0 ] || fail "the second pass should ask for no scan"
grep -q '"last_id": 1' "$WORK/config/genre-tags.json" || fail "the second pass should have handled the record: $(cat "$WORK/config/genre-tags.json" 2>&1)"

echo "== the catch-up: cleanup lists the real values and writes nothing, a request and one pass write them, and the list is then empty"
# The files of the form rule as they were before their pass, known to Lidarr as two other artists: 6 has no tag, 7 is tagged OST and Soundtrack. No history: nothing but the catch-up reaches them, once the state holds the tags of artist 7 as applied
{
  echo '{"tags": [{"id": 1, "label": "genre-soundtrack", "artistIds": [7]}, {"id": 2, "label": "genre-_ost", "artistIds": [7]}],'
  echo ' "history": [], "trackfiles": ['
  number=0
  for file in "$WORK/$CATCHUP/Plain/Album"/* "$WORK/$CATCHUP/Tagged/Album"/*; do
    [ "$number" -eq 0 ] || echo ','
    number=$((number + 1))
    case "$file" in
      */Plain/Album/*) printf '  {"id": %s, "artistId": 6, "albumId": 60, "path": "/%s/Plain/Album/%s"}' "$number" "$CATCHUP" "${file##*/}" ;;
      *) printf '  {"id": %s, "artistId": 7, "albumId": 70, "path": "/%s/Tagged/Album/%s"}' "$number" "$CATCHUP" "${file##*/}" ;;
    esac
  done
  echo ']}'
} > "$WORK/out/catchup.json"
catchup_state() { echo '{"version": 1, "history": {"since": "2026-01-01T00:00:00Z", "last_id": 0}, "artists": {"7": ["genre-_ost", "genre-soundtrack"]}, "retry_albums": [], "writing": null}' > "$WORK/config/genre-tags.json"; }
# Usage: cleanup_list <name of the run>: the list of cleanup against the fakes, as genre_pass runs a pass: its stdout to $WORK/out/<name>.list, its stderr to $WORK/out/<name>.log, a line a scan asked to $WORK/out/<name>.scans
cleanup_list() {
  : > "$WORK/out/$1.scans"
  in_check "
    python3 /check/fakes.py serve /out/catchup.json 8686 4533 /out/$1.scans &
    fakes=\$!
    tries=0
    until curl -s -f -o /dev/null -H 'X-Api-Key: fake-api-key' http://127.0.0.1:8686/api/v1/tag/detail; do
      tries=\$((tries + 1)); [ \"\$tries\" -lt 50 ] || { echo 'the fake Lidarr did not start'; exit 1; }
      sleep 0.2
    done
    NAVIDROME_URL=http://127.0.0.1:4533 NAVIDROME_USER=fake-user NAVIDROME_PASSWORD=fake-password SETTLE_SECONDS=0 \
      python3 /genre-tags/genre-tags.py cleanup > /out/$1.list 2> /out/$1.log
    status=\$?
    kill \$fakes
    exit \$status
  " > "$WORK/out/$1.out" 2>&1 || fail "the list should end with status 0 ($1): $(tail -n 3 "$WORK/out/$1.out" "$WORK/out/$1.log" 2>&1 | tr '\n' ';')"
}
# Usage: expect_listed <name of the run> <path under the folder of the catch-up> <genres before> <genres after>: the list has this line, to the letter
expect_listed() {
  grep -qxF "$(printf '/%s/%s\t%s\t%s' "$CATCHUP" "$2" "$3" "$4")" "$WORK/out/$1.list" || fail "the list ($1) should have '$2: $3 -> $4', got: $(grep -F "/$2" "$WORK/out/$1.list" | tr '\t' '>')"
}
catchup_md5() { (cd "$WORK/$CATCHUP" && md5sum Plain/Album/* Tagged/Album/*) > "$WORK/out/$1.md5"; }
catchup_md5 catchup-before
cmp -s "$WORK/out/form-before.md5" "$WORK/out/catchup-before.md5" || fail "the files of the catch-up should be those of the form rule before their pass"
rm -f "$WORK/config/genre-tags.json"
cleanup_list list1
# The rows of the table, as the list shows them; a file already right, and the numeric genre atom of an artist with no genre, have no line
expect_listed list1 Plain/Album/row1-23.mp3 "Arena Rock;Art Rock;1;Glam Rock;79;13;Pop Rock;92;17;Music Hall;Baroque Pop" "Arena Rock | Art Rock | Classic Rock | Glam Rock | Hard Rock | Pop | Pop Rock | Progressive Rock | Rock | Music Hall | Baroque Pop"
expect_listed list1 Plain/Album/row2-24.mp3 "(137)(9)(17)Speed Metal;144" "Heavy Metal | Metal | Rock | Speed Metal | Thrash Metal"
expect_listed list1 Plain/Album/row3-23.mp3 "(40)Art Rock;17" "Alt. Rock | Art Rock | Rock"
expect_listed list1 Plain/Album/row4-24.mp3 "(26)Art Rock;1;3;8;13;Pop Rock;67;Psychedelic Pop;93;17;Art Pop;Progressive Pop;32;Merseybeat" "Ambient | Art Rock | Classic Rock | Dance | Jazz | Pop | Pop Rock | Psychedelic | Psychedelic Pop | Psychedelic Rock | Rock | Art Pop | Progressive Pop | Classical | Merseybeat"
for version in 23 24; do
  expect_listed list1 "Tagged/Album/joined-$version.mp3" "Electronic;Metal;Rock | OST | Soundtrack" "Electronic | Metal | Rock | OST | Soundtrack"
  expect_listed list1 "Plain/Album/case-$version.mp3" "Rock; rock ;;Hip Hop/Rap | ROCK" "Rock | Hip Hop/Rap"
  expect_listed list1 "Plain/Album/unknown-$version.mp3" "Rock;250" "Rock | 250"
  expect_listed list1 "Plain/Album/bare-$version.mp3" "(17)" "Rock"
done
expect_listed list1 Plain/Album/folk.flac "Contemporary Folk;Folk Rock;Progressive Folk;Progressive Rock;Rock" "Contemporary Folk | Folk Rock | Progressive Folk | Progressive Rock | Rock"
expect_listed list1 Plain/Album/live.flac "(Live);17;CR" "(Live) | Rock | CR"
expect_listed list1 Plain/Album/glam.m4a "Glam Rock;Rock" "Glam Rock | Rock"
[ "$(wc -l < "$WORK/out/list1.list")" -eq 19 ] || fail "the list should have 19 lines, the files the pass wrote: $(wc -l < "$WORK/out/list1.list")"
[ "$(grep -c "$(printf '^[^\t]*\t[^\t]*\t[^\t]*$')" "$WORK/out/list1.list")" -eq 19 ] || fail "each line of the list should have three fields"
! grep -q -e '/right-' -e '/gnre\.m4a' "$WORK/out/list1.list" || fail "a file that is not to be written should have no line: $(grep -e '/right-' -e '/gnre\.m4a' "$WORK/out/list1.list" | tr '\t' '>')"
expect_logged list1 "'250' holds a genre number mutagen does not know, it is kept as it is"
expect_logged list1 "3 artist(s), 22 file(s) read: 19 to write, 0 skipped, 0 failed"
[ "$(wc -l < "$WORK/out/list1.log")" -eq 2 ] || fail "the list should say 2 lines on stderr: $(tr '\n' ';' < "$WORK/out/list1.log")"
# Nothing is written: no file, no state, no request, no scan asked
catchup_md5 catchup-listed
cmp -s "$WORK/out/catchup-before.md5" "$WORK/out/catchup-listed.md5" || fail "the list should change no file: $(diff "$WORK/out/catchup-before.md5" "$WORK/out/catchup-listed.md5" | tr '\n' ';')"
[ ! -e "$WORK/config/genre-tags.json" ] && [ ! -e "$WORK/config/genre-tags.cleanup" ] || fail "the list should leave neither a state nor a request: $(ls "$WORK/config")"
[ "$(wc -l < "$WORK/out/list1.scans")" -eq 0 ] || fail "the list should ask for no scan"
# The request, then one pass: the files are written as the pass above wrote the ones they were copied from, byte for byte
catchup_state
in_check "NAVIDROME_URL=http://127.0.0.1:4533 NAVIDROME_USER=fake-user NAVIDROME_PASSWORD=fake-password python3 /genre-tags/genre-tags.py cleanup --write" > "$WORK/out/ask.log" 2>&1 \
  || fail "cleanup --write should end with status 0: $(tail -n 3 "$WORK/out/ask.log")"
[ -f "$WORK/config/genre-tags.cleanup" ] || fail "cleanup --write should leave the request"
catchup_md5 catchup-asked
cmp -s "$WORK/out/catchup-before.md5" "$WORK/out/catchup-asked.md5" || fail "cleanup --write should change no file"
genre_pass catchup1 catchup
catchup_md5 catchup-after
cmp -s "$WORK/out/form-after.md5" "$WORK/out/catchup-after.md5" \
  || fail "the catch-up should write the files as the pass did, byte for byte: $(diff "$WORK/out/form-after.md5" "$WORK/out/catchup-after.md5" | tr '\n' ';')"
# The files written are the files listed
diff "$WORK/out/catchup-before.md5" "$WORK/out/catchup-after.md5" | sed -n 's/^> [0-9a-f]*  //p' | sort > "$WORK/out/catchup.written"
cut -f 1 "$WORK/out/list1.list" | sed "s|^/$CATCHUP/||" | sort > "$WORK/out/catchup.listed"
[ -s "$WORK/out/catchup.written" ] && cmp -s "$WORK/out/catchup.written" "$WORK/out/catchup.listed" \
  || fail "the files written should be the files listed: $(diff "$WORK/out/catchup.listed" "$WORK/out/catchup.written" | tr '\n' ';')"
expect_logged catchup1 "catch-up: starts, 3 artist(s)"
expect_logged catchup1 "catch-up: Artist 6 (artist 6): 17 file(s) written, 0 failed, 0 waiting"
expect_logged catchup1 "catch-up: Artist 7 (artist 7): 2 file(s) written, 0 failed, 0 waiting"
expect_logged catchup1 "catch-up: done, 3 artist(s), 22 file(s) read: 19 written, 0 failed, 0 waiting"
[ "$(wc -l < "$WORK/out/catchup1.log")" -eq 5 ] || fail "the pass of the catch-up should log 5 lines: $(tr '\n' ';' < "$WORK/out/catchup1.log")"
[ "$(wc -l < "$WORK/out/catchup1.scans")" -eq 1 ] || fail "the pass of the catch-up should ask for one scan"
[ ! -e "$WORK/config/genre-tags.cleanup" ] || fail "the pass should remove the request"
grep -q '"writing": null' "$WORK/config/genre-tags.json" && grep -q '"retry_albums": \[\]' "$WORK/config/genre-tags.json" || fail "the state should hold no file being written and no album to try again: $(cat "$WORK/config/genre-tags.json" 2>&1)"
# The list is then empty, and a pass with no request does no catch-up
cleanup_list list2
[ ! -s "$WORK/out/list2.list" ] || fail "the list should be empty after the catch-up: $(tr '\t' '>' < "$WORK/out/list2.list" | head -n 3 | tr '\n' ';')"
expect_logged list2 "3 artist(s), 22 file(s) read: 0 to write, 0 skipped, 0 failed"
genre_pass catchup2 catchup
catchup_md5 catchup-again
cmp -s "$WORK/out/catchup-after.md5" "$WORK/out/catchup-again.md5" || fail "the list and the pass after the catch-up should change no file"
! grep -q 'catch-up' "$WORK/out/catchup2.log" || fail "a pass with no request should do no catch-up: $(tr '\n' ';' < "$WORK/out/catchup2.log")"
[ "$(wc -l < "$WORK/out/catchup2.scans")" -eq 0 ] || fail "the pass after the catch-up should ask for no scan"

# The second part: the container itself, as the deployment starts it, with a real Lidarr on an empty /config.
# Usage: start_lidarr <image> <name of the run>: the two files of the pass, its three variables, an empty folder as /config and one as /music, the current user as PUID/PGID so that the folders can be removed afterwards; waits until Lidarr answers. The first pass starts after 20 seconds, when Lidarr answers (it did after 3 seconds when this was written), then one every 2 seconds.
# The service file is put in through a tar stream that says root owns it, as the deployment's copy does on the host: mounted from the checkout it is owned by the developer, and the image then warns ("not owned by root") though it takes it all the same.
start_lidarr() {
  mkdir -p "$WORK/$2/config" "$WORK/$2/music" "$WORK/$2/custom-services.d"
  cp "$LIDARR_DIR/genre-tags.service" "$WORK/$2/custom-services.d/genre-tags"
  chmod 755 "$WORK/$2/custom-services.d" "$WORK/$2/custom-services.d/genre-tags"
  docker create --name "$CONTAINER" --stop-timeout 120 \
    -e PUID="$(id -u)" -e PGID="$(id -g)" -e TZ=Europe/Paris \
    -e NAVIDROME_URL=http://127.0.0.1:4533 -e NAVIDROME_USER=fake-user -e NAVIDROME_PASSWORD=fake-password \
    -e STARTUP_WAIT=20 -e INTERVAL=2 \
    -v "$WORK/$2/config:/config" -v "$WORK/$2/music:/music" \
    -v "$LIDARR_DIR/genre-tags.py:/genre-tags/genre-tags.py:ro" "$1" > "$WORK/out/$2.create" 2>&1 \
    && tar -C "$WORK/$2" --owner=0 --group=0 -cf - custom-services.d | docker cp - "$CONTAINER:/" >> "$WORK/out/$2.create" 2>&1 \
    && docker start "$CONTAINER" >> "$WORK/out/$2.create" 2>&1 \
    || { fail "the container of $1 should start ($2): $(tail -n 3 "$WORK/out/$2.create")"; return 1; }
  tries=0
  until in_lidarr 'curl -s -f -o /dev/null http://localhost:8686/ping'; do
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || { fail "Lidarr should answer within a minute ($2)"; return 1; }
    sleep 1
  done
}
# Usage: in_lidarr <sh script>: runs it in the running container
in_lidarr() { docker exec "$CONTAINER" sh -c "$1" 2>&1; }
# Usage: container_log <name of the run>: the container's output so far, to $WORK/out/<name>.log
container_log() { docker logs "$CONTAINER" > "$WORK/out/$1.log" 2>&1; }
# Usage: pass_lines <name of the run>: the lines of the pass in that log (they start with a UTC timestamp; Lidarr's start with its level between brackets)
pass_lines() { grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z ' "$WORK/out/$1.log"; }
# Usage: wait_for_passes <state file>: returns once the state file has changed twice, so that one whole pass at least ran since the call (each pass that reaches Lidarr saves the state with the time it started)
wait_for_passes() {
  changes=0
  tries=0
  last="$(cat "$1" 2> /dev/null)"
  while [ "$changes" -lt 2 ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 120 ] || return 1
    sleep 0.5
    state="$(cat "$1" 2> /dev/null)"
    [ "$state" = "$last" ] || { changes=$((changes + 1)); last="$state"; }
  done
}
# Usage: stop_lidarr <name of the run>: a stop within a few seconds (the grace time is 2 minutes, as in compose.yml.j2: a stop that used it up would mean the service was waited for until its kill) and a container that exits 0, not 137; then the container is removed
stop_lidarr() {
  before="$(date +%s)"
  docker stop "$CONTAINER" > /dev/null 2>&1 || fail "the container should stop ($1)"
  seconds=$(($(date +%s) - before))
  code="$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER" 2>&1)"
  echo "   stopped in $seconds second(s), exit code $code"
  [ "$seconds" -le 20 ] || fail "the stop should take a few seconds, took $seconds ($1)"
  [ "$code" = 0 ] || fail "the container should exit 0 at a stop, got $code ($1)"
  container_log "$1"
  docker rm -f "$CONTAINER" > /dev/null 2>&1
}

# Usage: carried_out <requests left so far>: the loop takes the request at its next pass, says when the catch-up starts and ends, and removes it; the passes go on, and have logged these catch-ups and nothing else
carried_out() {
  tries=0
  until container_log caught && [ "$(pass_lines caught | grep -c 'catch-up: done')" -ge "$1" ] && [ ! -e "$REQUEST" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || { fail "the loop should carry the catch-up out and remove the request: $(pass_lines caught | tr '\n' ';') $(ls -ln "$REQUEST" 2>&1)"; break; }
    sleep 0.5
  done
  wait_for_passes "$STATE" || fail "passes should go on after the catch-up: $(cat "$STATE" 2>&1)"
  container_log caught
  [ "$(pass_lines caught | grep -c 'catch-up: starts, 0 artist(s)$')" -eq "$1" ] || fail "the catch-up should start once a request: $(pass_lines caught | tr '\n' ';')"
  [ "$(pass_lines caught | grep -c 'catch-up: done, 0 artist(s), 0 file(s) read: 0 written, 0 failed, 0 waiting$')" -eq "$1" ] || fail "the catch-up should end once a request: $(pass_lines caught | tr '\n' ';')"
  [ "$(pass_lines caught | wc -l)" -eq $((2 * $1)) ] || fail "the passes should log the catch-ups and nothing else: $(pass_lines caught | tr '\n' ';')"
  [ ! -e "$REQUEST" ] || fail "the request should stay removed"
}

echo "== ID3 notations and a line break: an import of an artist with no tag"
{
  echo '{"tags": [], "history": [{"id": 1, "date": "2026-01-01T00:00:00Z", "eventType": "trackFileImported", "artistId": 5, "albumId": 50}], "trackfiles": ['
  number=0
  for file in "$WORK/$NOTATION"/*; do
    [ "$number" -eq 0 ] || echo ','
    number=$((number + 1))
    printf '  {"id": %s, "artistId": 5, "albumId": 50, "path": "/%s/%s"}' "$number" "$NOTATION" "${file##*/}"
  done
  echo ']}'
} > "$WORK/out/notation.json"
audio_md5 notation-before "$NOTATION"
dump notation-before "$NOTATION"
expect_frame notation-before double- "['(17)80']"
expect_frame notation-before break- "['Rock\nPop']"
(cd "$WORK/$NOTATION" && md5sum ./*) > "$WORK/out/notation-before.md5"
form_state
genre_pass notation1 notation
audio_md5 notation-after "$NOTATION"
dump notation-after "$NOTATION"
(cd "$WORK/$NOTATION" && md5sum ./*) > "$WORK/out/notation-after.md5"
# Read to its end in one write: no number is left in the file
expect_frame notation-after double- "['Rock', 'Folk']"
# Kept whole: the file is not written, what follows the line break is not lost
expect_frame notation-after break- "['Rock\nPop']"
[ "$(grep -F break- "$WORK/out/notation-before.md5")" = "$(grep -F break- "$WORK/out/notation-after.md5")" ] || fail "the files with a line break should not be written, byte for byte"
expect_logged notation1 "'Rock\nPop' holds a line break, it is kept as it is"
expect_logged notation1 "0 artist(s), 1 album(s): 2 file(s) written, 0 failed, 0 waiting"
[ "$(wc -l < "$WORK/out/notation1.log")" -eq 2 ] || fail "the pass should log 2 lines: $(tr '\n' ';' < "$WORK/out/notation1.log")"
others notation-before > "$WORK/out/before.others"
others notation-after > "$WORK/out/after.others"
[ -s "$WORK/out/before.others" ] && cmp -s "$WORK/out/before.others" "$WORK/out/after.others" \
  || fail "nothing but the genres should change (notation): $(diff "$WORK/out/before.others" "$WORK/out/after.others" | cut -c 1-400 | tr '\n' ';')"
[ -s "$WORK/out/notation-before.audio" ] && cmp -s "$WORK/out/notation-before.audio" "$WORK/out/notation-after.audio" \
  || fail "the audio should not change (notation): $(diff "$WORK/out/notation-before.audio" "$WORK/out/notation-after.audio" | tr '\n' ';')"
form_state
genre_pass notation2 notation
(cd "$WORK/$NOTATION" && md5sum ./*) > "$WORK/out/notation-again.md5"
cmp -s "$WORK/out/notation-after.md5" "$WORK/out/notation-again.md5" || fail "a second pass should change none of these files: $(diff "$WORK/out/notation-after.md5" "$WORK/out/notation-again.md5" | tr '\n' ';')"
[ "$(wc -l < "$WORK/out/notation2.log")" -eq 1 ] || fail "the second pass should log the line break, and nothing else"

echo "== the container, as the deployment starts it: the service, a real Lidarr, a stop"
if start_lidarr "$CHECK_IMAGE" container; then
  STATE="$WORK/container/config/genre-tags.json"
  in_lidarr 's6-svstat /run/service/custom-svc-genre-tags' | grep -q '^up ' || fail "the image should supervise the service as custom-svc-genre-tags: $(in_lidarr 's6-svstat /run/service/custom-svc-genre-tags')"
  in_lidarr 'ps -ef' | grep -q '^abc .*python3 /genre-tags/genre-tags.py loop$' || fail "the pass should run as abc: $(in_lidarr 'ps -ef' | grep genre-tags)"
  # A tag through the real API, with the key Lidarr wrote in its config.xml as the pass reads it; a label comes back in lower case
  answer="$(in_lidarr 'key="$(sed -n "s/.*<ApiKey>\(.*\)<\/ApiKey>.*/\1/p" /config/config.xml)"
    curl -s -X POST -H "X-Api-Key: $key" -H "Content-Type: application/json" -d "{\"label\": \"genre-_OST\"}" http://localhost:8686/api/v1/tag' | tr -d ' \n')"
  [ "$answer" = '{"label":"genre-_ost","id":1}' ] || fail "Lidarr should create the tag genre-_ost, answered: $answer"
  wait_for_passes "$STATE" || fail "passes should run after the tag is created: $(cat "$STATE" 2>&1)"
  # No artist carries the tag and the history is empty: a mark, and nothing else
  grep -qE '^\{"version": 1, "history": \{"since": "20[0-9-]{8}T[0-9:]{8}Z", "last_id": 0\}, "artists": \{\}, "retry_albums": \[\], "writing": null\}$' "$STATE" \
    || fail "the state should hold a mark, last_id 0 and no artist: $(cat "$STATE" 2>&1)"
  container_log started
  grep -q '\[custom-init\] genre-tags: copied' "$WORK/out/started.log" || fail "the image should say it copied the service genre-tags"
  ! grep -q -e 'not owned by root' -e 'write permissions for others' "$WORK/out/started.log" || fail "the image should not warn about the service file, owned by root and mode 0755"
  # The real answers of tag/detail and history/since are accepted: a pass with nothing to do logs nothing
  [ -z "$(pass_lines started)" ] || fail "the passes should log nothing, got: $(pass_lines started | head -n 5 | tr '\n' ';')"
  # The catch-up, asked as on the host, with the documented commands: as abc, the user of the loop. The list first, against the real answer of Lidarr for its artists (it has none)
  REQUEST="$WORK/container/config/genre-tags.cleanup"
  [ "$(docker exec -u abc "$CONTAINER" id -un 2>&1)" = abc ] || fail "docker exec -u abc should run as abc in the container: $(docker exec -u abc "$CONTAINER" id -un 2>&1)"
  listed="$(docker exec -u abc "$CONTAINER" python3 /genre-tags/genre-tags.py cleanup 2> "$WORK/out/container-list.log")" \
    || fail "cleanup should end with status 0 against the real Lidarr: $(tail -n 3 "$WORK/out/container-list.log")"
  [ -z "$listed" ] || fail "the list of an empty Lidarr should be empty: $listed"
  grep -qF '0 artist(s), 0 file(s) read: 0 to write, 0 skipped, 0 failed' "$WORK/out/container-list.log" || fail "cleanup should say its counts on stderr: $(cat "$WORK/out/container-list.log")"
  [ ! -e "$REQUEST" ] || fail "cleanup should leave no request"
  docker exec -u abc "$CONTAINER" python3 /genre-tags/genre-tags.py cleanup --write > "$WORK/out/container-ask.log" 2>&1 \
    || fail "cleanup --write should end with status 0 in the container: $(tail -n 3 "$WORK/out/container-ask.log")"
  grep -qF 'Catch-up asked (/config/genre-tags.cleanup)' "$WORK/out/container-ask.log" || fail "cleanup --write should say the request is left: $(cat "$WORK/out/container-ask.log")"
  carried_out 1
  # The worst case: a request left by root, docker's default, which the loop removes though it is not its own
  [ "$(docker exec "$CONTAINER" id -u 2>&1)" = 0 ] || fail "docker exec should run as root by default in the container: $(docker exec "$CONTAINER" id -u 2>&1)"
  docker exec "$CONTAINER" python3 /genre-tags/genre-tags.py cleanup --write > "$WORK/out/container-ask-root.log" 2>&1 \
    || fail "cleanup --write should end with status 0 as root: $(tail -n 3 "$WORK/out/container-ask-root.log")"
  grep -qF 'Catch-up asked (/config/genre-tags.cleanup)' "$WORK/out/container-ask-root.log" || fail "cleanup --write as root should say the request is left: $(cat "$WORK/out/container-ask-root.log")"
  carried_out 2
  # That silence is not a log that goes nowhere: a state the pass cannot read is said in the container's output
  echo 'not a state' > "$STATE"
  tries=0
  until container_log trouble && pass_lines trouble | grep -q 'cannot read /config/genre-tags.json as the state'; do
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || { fail "the log of the pass should be in the container's output: $(pass_lines trouble | tr '\n' ';')"; break; }
    sleep 0.5
  done
  stop_lidarr container
fi
docker rm -f "$CONTAINER" > /dev/null 2>&1

echo "== no python: the same files on the official image"
if start_lidarr "$OFFICIAL_IMAGE" wayback; then
  # Long enough for the image to start the service again, were it to exit
  sleep 5
  in_lidarr 'curl -s -f -o /dev/null http://localhost:8686/ping' || fail "Lidarr should still answer on the official image"
  in_lidarr 's6-svstat /run/service/custom-svc-genre-tags' | grep -q '^up ' || fail "the service should stay up on the official image: $(in_lidarr 's6-svstat /run/service/custom-svc-genre-tags')"
  stop_lidarr wayback
  [ "$(grep -c '^genre-tags: no python3 in this image' "$WORK/out/wayback.log")" -eq 1 ] || fail "the service should say once that the image has no python3: $(grep -c 'genre-tags: ' "$WORK/out/wayback.log") line(s)"
  [ -z "$(pass_lines wayback)" ] || fail "no pass should run on the official image: $(pass_lines wayback | head -n 3 | tr '\n' ';')"
  [ ! -e "$WORK/wayback/config/genre-tags.json" ] || fail "no state should be written on the official image"
fi
docker rm -f "$CONTAINER" > /dev/null 2>&1

if [ "$failures" -gt 0 ]; then
  for run in pass1 pass2 odd1 odd2 form1 form2 list1 catchup1 list2 catchup2; do echo "-- the log of $run"; sed 's/^/    /' "$WORK/out/$run.log"; done
  for run in started caught container wayback; do
    [ ! -e "$WORK/out/$run.log" ] || { echo "-- the container's output, $run, without Lidarr's own lines"; grep -v '^\[' "$WORK/out/$run.log" | grep -e genre-tags -e custom -e '^[0-9]' | sed 's/^/    /'; }
  done
  echo "-- the files after the first pass"; grep -e GENRE -e VERSION -e TAGS -e TYPE "$WORK/out/after.tags" | sed 's/^/    /'
  grep -e GENRE "$WORK/out/odd.tags" | sed 's/^/    /'
  echo "-- the files of the form rule, after their pass"; cat "$WORK/out/form-after.tags" "$WORK/out/tagged-after.tags" 2> /dev/null | grep -e GENRE -e VERSION | sed 's/^/    /'
  echo "$failures failure(s)"
  exit 1
fi
echo "OK: the genre pass writes the genres of real files, and nothing else of them; the container runs it, and stops cleanly"
