#!/bin/sh
# Checks how beets files and tags a single with playbooks/apps/beets/config.yaml: real beets, in the image
# pinned below (the one compose.yml.j2 deploys), matching against MusicBrainz. Two generated files carrying
# the artist, title and length of well-known recordings and dirty album-level tags must come out in
# "Various Tracks/" with the tags of the README; a file nobody can match and a second copy of a filed
# track must stay where they are, and not be looked up again.
# Needs docker and the internet (it pulls the image and makes a handful of requests to MusicBrainz, a
# public service): this is why it is not in run_all.sh. Run it by hand after changing config.yaml or
# the image tag.

IMAGE="lscr.io/linuxserver/beets:2.15.0-ls366"
TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG="$TEST_DIR/../playbooks/apps/beets/config.yaml"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
failures=0

mkdir -p "$WORK/config" "$WORK/music" "$WORK/downloads" "$WORK/out"

# Reads the tags straight from the file with mutagen, one "<name>=<value>" a line: not beets' database
cat > "$WORK/out/tags.py" <<'EOF'
import sys
import mutagen

tags = mutagen.File(sys.argv[1]).tags
for name in sorted(tags.keys()):
    value = tags[name]
    values = value if isinstance(value, list) else getattr(value, "text", [getattr(value, "data", value)])
    print(f"{name}={';'.join(str(v) for v in values)}")
EOF

# Usage: in_image <sh script>: runs it in a throwaway container of the image, as the current user so
# that the temporary folders can be removed afterwards. /config starts as the image's init leaves it.
in_image() {
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/config \
    -v "$WORK/config:/config" -v "$WORK/music:/music" -v "$WORK/downloads:/downloads" \
    -v "$WORK/out:/out" -v "$CONFIG:/singles/config.yaml:ro" \
    --entrypoint sh "$IMAGE" -c "cp -n /defaults/config.yaml /config/config.yaml; $1"
}

# Usage: import_pass <name of the run>: what the pass runs, verbose; its output goes to $WORK/out/<name>
import_pass() { in_image "beet -c /singles/config.yaml -v import -q -s /downloads/*/" > "$WORK/out/$1" 2>&1; }

fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

# Usage: tags_of <file under $WORK>: prints its tags
tags_of() { in_image "python3 /out/tags.py '/$1'"; }

# Usage: expect_tag <tags> <name> <value>: the tag is there with this value (names compared without case)
expect_tag() {
  echo "$1" | grep -qixF "$2=$3" || fail "$file: expected $2=$3, got '$(echo "$1" | grep -iF "$2=" | tr '\n' ' ')'"
}

# Usage: expect_tag_present <tags> <name>
expect_tag_present() { echo "$1" | grep -qiE "^$2=.+" || fail "$file: $2 should be set"; }

# Usage: expect_no_tag <tags> <name>...: each tag is absent or empty
expect_no_tag() {
  all="$1"; shift
  for name; do
    found="$(echo "$all" | grep -iE "^$name=.+")" && fail "$file: $name should be cleared, got '$found'"
  done
}

# Usage: expect_not_tried_again <name of the run> <path in the container>: beets skipped the file as
# already tried, without looking it up
expect_not_tried_again() {
  grep -qF "Skipping previously-imported path: $2" "$WORK/out/$1" || fail "$1 should skip $2 as already tried"
  grep -F "$2" "$WORK/out/$1" | grep -qv "Skipping previously-imported path" && fail "$1 should not look $2 up again"
}

echo "== the configuration beet ends up with, on top of the image's own"
in_image "beet -c /singles/config.yaml config" > "$WORK/out/config" 2>&1
for line in "directory: /music" "plugins: musicbrainz zero scrub" "    move: yes" "    copy: no" "    write: yes" \
  "    quiet: yes" "    quiet_fallback: skip" "    incremental: yes" "    incremental_skip_later: no" \
  "    duplicate_action: skip" "    log: /config/import.log" '    singleton: Various Tracks/$artist - $title'; do
  grep -qxF -- "$line" "$WORK/out/config" || fail "beet config should print '$line'"
done

echo "== generating the files"
# Dirty album-level tags, as a file taken from an album or a compilation carries them
DIRTY="-metadata album=Greatest_Hits -metadata album_artist=Somebody_Else -metadata track=7/12 -metadata disc=2/3 -metadata date=1999-05-04 -metadata ALBUMARTISTS=Somebody_Else"
MBIDS="-metadata MUSICBRAINZ_ALBUMID=11111111-1111-4111-8111-111111111111 -metadata MUSICBRAINZ_ALBUMARTISTID=22222222-2222-4222-8222-222222222222"
ID3_MBIDS="-metadata 'MusicBrainz Album Id=11111111-1111-4111-8111-111111111111' -metadata 'MusicBrainz Album Artist Id=22222222-2222-4222-8222-222222222222'"
# Usage (in the image): $SILENCE <seconds> -i anullsrc <output options and file>
SILENCE="ffmpeg -loglevel error -f lavfi -t"
in_image "
  mkdir -p '/downloads/Greatest Hits' /downloads/Nevermind /downloads/unknown &&
  ffmpeg -loglevel error -f lavfi -i color=c=red:s=32x32 -frames:v 1 /out/cover.jpg &&
  $SILENCE 355 -i anullsrc -i /out/cover.jpg -map 0:a -map 1:v -c:v copy -disposition:v attached_pic \
    -b:a 64k -metadata artist=Queen -metadata title='Bohemian Rhapsody' $DIRTY $ID3_MBIDS \
    -metadata 'MusicBrainz Album Comment=deluxe' -metadata ALBUMVERSION=deluxe -metadata TDRL=2001-02-03 \
    -metadata TSO2=Else,_Somebody -metadata compilation=1 '/downloads/Greatest Hits/11 - Bohemian Rhapsody.mp3' &&
  $SILENCE 301 -i anullsrc -metadata artist=Nirvana -metadata title='Smells Like Teen Spirit' $DIRTY $MBIDS \
    -metadata MUSICBRAINZ_ALBUMCOMMENT=deluxe -metadata ALBUMVERSION=deluxe -metadata RELEASEDATE=2001-02-03 \
    -metadata YEAR=1999 -metadata ALBUMARTISTSORT=Else,_Somebody /downloads/Nevermind/01.flac &&
  $SILENCE 123 -i anullsrc -b:a 64k -metadata artist='Zqxjv Wkpfh' -metadata title='Plughxyzzy Qwvbn 83741' $DIRTY \
    /downloads/unknown/nonsense.mp3
" || fail "could not generate the files"
before="$(md5sum "$WORK/downloads/unknown/nonsense.mp3")"

echo "== first import"
import_pass run1

file="music/Various Tracks/Queen - Bohemian Rhapsody.mp3"
if [ -f "$WORK/$file" ]; then
  tags="$(tags_of "$file")"
  expect_tag "$tags" TPE2 "Various Artists"
  expect_tag "$tags" TALB "Various Tracks"
  expect_tag "$tags" TPE1 "Queen"
  expect_tag "$tags" TIT2 "Bohemian Rhapsody"
  expect_tag_present "$tags" "UFID:http://musicbrainz.org"
  expect_tag_present "$tags" "APIC:" # the embedded cover is kept
  expect_no_tag "$tags" "TXXX:MusicBrainz Album Id" "TXXX:MusicBrainz Album Artist Id" \
    "TXXX:MusicBrainz Album Comment" "TXXX:ALBUMVERSION" TDRC TDRL TYER TDAT "TXXX:RELEASEDATE" TRCK TPOS \
    "TXXX:ALBUMARTISTS" TSO2 "TXXX:ALBUMARTISTSORT"
else
  fail "$file should exist: $(cd "$WORK" && find music -type f | tr '\n' ' ')"
fi
[ ! -e "$WORK/downloads/Greatest Hits/11 - Bohemian Rhapsody.mp3" ] || fail "the filed mp3 should be gone from the downloads"

file="music/Various Tracks/Nirvana - Smells Like Teen Spirit.flac"
if [ -f "$WORK/$file" ]; then
  tags="$(tags_of "$file")"
  expect_tag "$tags" albumartist "Various Artists"
  expect_tag "$tags" album "Various Tracks"
  expect_tag "$tags" artist "Nirvana"
  expect_tag "$tags" title "Smells Like Teen Spirit"
  expect_tag_present "$tags" musicbrainz_trackid
  expect_no_tag "$tags" musicbrainz_albumid musicbrainz_albumartistid musicbrainz_albumcomment albumversion \
    date year releasedate tracknumber track discnumber disc \
    albumartists albumartistsort albumartist_sort albumartists_sort
else
  fail "$file should exist: $(cd "$WORK" && find music -type f | tr '\n' ' ')"
fi
[ ! -e "$WORK/downloads/Nevermind/01.flac" ] || fail "the filed flac should be gone from the downloads"

[ "$(md5sum "$WORK/downloads/unknown/nonsense.mp3")" = "$before" ] || fail "the unmatched file should be untouched"
grep -qF "Looking up: /downloads/unknown/nonsense.mp3" "$WORK/out/run1" || fail "the first import should have looked the unmatched file up"

echo "== second import: the unmatched file is not looked up again, a second copy of a filed track stays"
mkdir "$WORK/downloads/again"
cp "$WORK/music/Various Tracks/Queen - Bohemian Rhapsody.mp3" "$WORK/downloads/again/copy.mp3" 2>/dev/null \
  || fail "no filed track to copy"
copy_before="$(md5sum "$WORK/downloads/again/copy.mp3" 2>/dev/null)"
import_pass run2
expect_not_tried_again run2 /downloads/unknown/nonsense.mp3
[ "$(md5sum "$WORK/downloads/unknown/nonsense.mp3")" = "$before" ] || fail "the unmatched file should still be untouched"
[ "$(md5sum "$WORK/downloads/again/copy.mp3" 2>/dev/null)" = "$copy_before" ] || fail "the second copy should stay in the downloads"
[ "$(find "$WORK/music" -type f | wc -l)" -eq 2 ] || fail "the library should hold the 2 filed tracks: $(cd "$WORK" && find music -type f | tr '\n' ' ')"

echo "== third import: the second copy is not looked up again either"
import_pass run3
expect_not_tried_again run3 /downloads/again/copy.mp3
expect_not_tried_again run3 /downloads/unknown/nonsense.mp3
[ "$(md5sum "$WORK/downloads/again/copy.mp3" 2>/dev/null)" = "$copy_before" ] || fail "the second copy should still be in the downloads"

# A file skipped because MusicBrainz did not answer would pass for a file nobody can match
grep -lE "Error searching MusicBrainz|Error in 'MusicBrainz" "$WORK"/out/run* > /dev/null \
  && fail "MusicBrainz did not answer a lookup (see below): nothing is proven, run the check again later"

if [ "$failures" -gt 0 ]; then
  for run in run1 run2 run3; do echo "-- beet's output, $run"; sed 's/^/    /' "$WORK/out/$run"; done
  echo "$failures failure(s)"
  exit 1
fi
echo "OK: beets files and tags the singles"
