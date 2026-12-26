#!/bin/sh
# Checks the singles import (playbooks/apps/beets/singles-import.sh): which folders of the downloads it
# gives to beets, which it leaves for a later pass or for Lidarr, and when it asks Navidrome for a scan.
# Runs on the controller only: curl (slskd, Navidrome) and beet are replaced by fakes, nothing connects
# to the hosts. Requires jq, the real one (/usr/bin/jq on the controller): the script's reading of
# slskd's answer is what is checked.
# POSIX sh, so that it also runs in the image of the import (which has jq):
#   docker run --rm -v "$PWD:/repo:ro" --entrypoint sh lscr.io/linuxserver/beets:2.15.0-ls366 /repo/test/check_singles_import.sh

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
IMPORT="$TEST_DIR/../playbooks/apps/beets/singles-import.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
NOW="$(date +%s)"
PASSWORD="fake-password"
failures=0

command -v jq > /dev/null || { echo "jq is required"; exit 1; }

mkdir -p "$WORK/bin"
# Fake curl. slskd answers the transfers of the case ($FAKE/transfers), Navidrome that the scan started;
# each can be down (curl fails to connect) or answer an HTTP error (curl -f fails).
cat > "$WORK/bin/curl" <<'EOF'
#!/bin/sh
for arg; do
  case "$arg" in http://*) url="$arg" ;; esac
done
case "$url" in
  http://slskd/api/v0/transfers/downloads)
    echo "$*" >> "$FAKE/slskd.calls"
    [ -f "$FAKE/slskd-down" ] && { echo "curl: (7) Failed to connect to slskd" >&2; exit 7; }
    if [ -f "$FAKE/slskd-http-error" ]; then
      # as curl does: -f fails on an HTTP error, otherwise the body of the error is printed
      case " $* " in *" -f "*|*" -sS -f "*) echo "curl: (22) The requested URL returned error: 401" >&2; exit 22 ;; esac
      echo '{"error":"unauthorized"}'; exit 0
    fi
    cat "$FAKE/transfers" ;;
  http://navidrome/rest/startScan)
    echo "$*" >> "$FAKE/navidrome.calls"
    [ -f "$FAKE/navidrome-down" ] && { echo "curl: (7) Failed to connect to navidrome" >&2; exit 7; }
    if [ -f "$FAKE/navidrome-answer" ]; then cat "$FAKE/navidrome-answer"; else
      echo '{"subsonic-response":{"status":"ok","version":"1.16.1","scanStatus":{"scanning":true,"count":0}}}'
    fi ;;
  *) echo "unexpected call: curl $*" >> "$FAKE/unexpected"; exit 1 ;;
esac
EOF
# Fake beet: records its arguments, one per line. Files what the case names in $FAKE/matched (paths under
# the downloads folder), when it lies in a folder it was given: moved to $FAKE/music, as beets does.
# Says what beets 2.15 says of a folder where it had nothing new to try, and what $FAKE/beet-says holds.
cat > "$WORK/bin/beet" <<'EOF'
#!/bin/sh
echo "call" >> "$FAKE/beet.calls"
for arg; do echo "arg: $arg" >> "$FAKE/beet.calls"; done
[ -f "$FAKE/beet-says" ] && cat "$FAKE/beet-says"
for arg; do
  case "$arg" in "$FAKE/downloads/"*) ;; *) continue ;; esac
  filed=0
  while IFS= read -r file; do
    case "$FAKE/downloads/$file" in
      "$arg"/*)
        if [ -f "$FAKE/downloads/$file" ]; then
          mv "$FAKE/downloads/$file" "$FAKE/music/"; filed=1
          echo; echo "$FAKE/downloads/$file"; echo "  Match (100.0%):"
        fi ;;
    esac
  done < "$FAKE/matched"
  [ "$filed" -eq 1 ] || { echo "No files imported from $arg"; echo "Skipped 2 paths."; }
done
exit "$(cat "$FAKE/beet-exit" 2>/dev/null || echo 0)"
EOF
chmod +x "$WORK/bin/"*

new_case() {
  echo "== $1"
  FAKE="$WORK/case$((case_number = ${case_number:-0} + 1))"
  mkdir -p "$FAKE/downloads" "$FAKE/music"
  : > "$FAKE/transfers.tsv"
  : > "$FAKE/matched"
}

# Usage: downloaded <path under the downloads folder> [seconds ago, default 600]: a file that arrived then
downloaded() {
  mkdir -p "$(dirname "$FAKE/downloads/$1")"
  echo "content of $1" > "$FAKE/downloads/$1"
  touch -d "@$((NOW - ${2:-600}))" "$FAKE/downloads/$1"
}

# Usage: transfer <remote folder> <file> <state> [user]: a download as slskd lists it. The state is the
# one slskd 0.26.2 serialises (the flags of Soulseek.NET's TransferStates, joined by ", ").
transfer() { printf '%s\t%s\t%s\t%s\n' "${4:-somebody}" "$1" "$2" "$3" >> "$FAKE/transfers.tsv"; }

# Usage: matches <path under the downloads folder>...: the tracks beets will match and file
matches() { for file; do echo "$file" >> "$FAKE/matched"; done; }

# Usage: run_import: one pass. The answer of slskd is built from the transfers of the case, in the
# shape of GET /api/v0/transfers/downloads, unless the case wrote $FAKE/transfers itself.
run_import() {
  [ -f "$FAKE/transfers-raw" ] || jq -R -n '
    [inputs | split("\t") | {username: .[0], directory: .[1], filename: (.[1] + "\\" + .[2]), state: .[3]}]
    | group_by(.username) | map({username: .[0].username, directories: (group_by(.directory) | map({
        directory: .[0].directory, fileCount: length,
        files: map({username, direction: "Download", filename, size: 4000000, state})}))})' \
    "$FAKE/transfers.tsv" > "$FAKE/transfers"
  FAKE="$FAKE" PATH="$WORK/bin:$PATH" TMPDIR="$FAKE" DOWNLOADS_DIR="$FAKE/downloads" \
    SLSKD_URL=http://slskd SLSKD_API_KEY=fake-api-key \
    NAVIDROME_URL=http://navidrome NAVIDROME_USER=fake-user NAVIDROME_PASSWORD="$PASSWORD" \
    BEET_CONFIG=/singles/config.yaml VERDICTS_FILE="$FAKE/verdicts" RETRY_FILE="$FAKE/retry" \
    sh "$IMPORT" once >> "$FAKE/output" 2>&1
  status="$?"
  [ "$status" -eq 0 ] || fail "the pass should end normally, exit $status"
  [ ! -f "$FAKE/unexpected" ] || fail "$(cat "$FAKE/unexpected")"
}

fail() { echo "FAIL: $1"; sed 's/^/    /' "$FAKE/output" 2>/dev/null; failures=$((failures + 1)); }

# Usage: expect_given <folder>...: the last call of beet got exactly these folders of the downloads
expect_given() {
  expected="$(for folder; do echo "arg: $FAKE/downloads/$folder"; done)"
  given="$(awk '/^call$/ { last = "" ; next } { last = last $0 "\n" } END { printf "%s", last }' "$FAKE/beet.calls" 2>/dev/null \
    | grep -v -e '^arg: -c$' -e '^arg: /singles/config.yaml$' -e '^arg: import$' -e '^arg: -q$' -e '^arg: -s$' -e '^arg: -I$')"
  [ "$given" = "$expected" ] || fail "beet should have been given '$*', got: $(echo "$given" | tr '\n' ' ')"
}
# Usage: expect_incremental, expect_not_incremental: the last call of beet had no -I / had -I
expect_incremental() {
  awk '/^call$/ { last = "" ; next } { last = last $0 "\n" } END { printf "%s", last }' "$FAKE/beet.calls" | grep -qx 'arg: -I' \
    && fail "the last call of beet should not have had -I"
}
expect_not_incremental() {
  awk '/^call$/ { last = "" ; next } { last = last $0 "\n" } END { printf "%s", last }' "$FAKE/beet.calls" | grep -qx 'arg: -I' \
    || fail "the last call of beet should have had -I"
}
expect_beet_not_called() { [ ! -f "$FAKE/beet.calls" ] || fail "beet should not have been called: $(tr '\n' ' ' < "$FAKE/beet.calls")"; }
# Usage: expect_beet_calls <count>
expect_beet_calls() {
  [ "$(grep -cx call "$FAKE/beet.calls" 2>/dev/null)" = "$1" ] || fail "expected $1 call(s) of beet, got $(grep -cx call "$FAKE/beet.calls" 2>/dev/null)"
}

expect_scan() { [ -s "$FAKE/navidrome.calls" ] || fail "a scan should have been requested"; }
expect_no_scan() { [ ! -f "$FAKE/navidrome.calls" ] || fail "no scan should have been requested"; }

# Usage: expect_there <path under the downloads folder>...
expect_there() { for path; do [ -e "$FAKE/downloads/$path" ] || fail "$path should still be in the downloads"; done; }
expect_gone() { for path; do [ ! -e "$FAKE/downloads/$path" ] || fail "$path should have been filed"; done; }

# Usage: expect_log <text>, expect_log_count <count> <text>
expect_log() { grep -qF -- "$1" "$FAKE/output" || fail "no '$1' in the log"; }
expect_log_count() {
  [ "$(grep -cF -- "$2" "$FAKE/output")" = "$1" ] || fail "expected $1 line(s) with '$2', got $(grep -cF -- "$2" "$FAKE/output")"
}

new_case "a folder of 1 file, its transfer completed: given to beet, and a scan is requested"
downloaded "Greatest Hits/Queen - Bohemian Rhapsody.mp3"
transfer '@@abc\Music\Queen\Greatest Hits' "Queen - Bohemian Rhapsody.mp3" "Completed, Succeeded"
matches "Greatest Hits/Queen - Bohemian Rhapsody.mp3"
run_import
expect_given "Greatest Hits"
grep -qx "arg: -c" "$FAKE/beet.calls" && grep -qx "arg: /singles/config.yaml" "$FAKE/beet.calls" \
  && grep -qx "arg: import" "$FAKE/beet.calls" && grep -qx "arg: -q" "$FAKE/beet.calls" \
  && grep -qx "arg: -s" "$FAKE/beet.calls" || fail "beet should be called with -c <config> import -q -s"
expect_gone "Greatest Hits/Queen - Bohemian Rhapsody.mp3"
expect_there "Greatest Hits" # the emptied folder stays
expect_scan
grep -qF "X-API-Key: fake-api-key" "$FAKE/slskd.calls" || fail "slskd should be given the API key"
expect_log "Greatest Hits: filed: 1 track(s)"
expect_log "asked Navidrome for a scan"

new_case "the scan request carries u, t and s, never the password"
downloaded "x/a.mp3"
matches "x/a.mp3"
run_import
expect_scan
call="$(cat "$FAKE/navidrome.calls" 2>/dev/null)"
salt="$(echo "$call" | sed -n 's/.* s=\([0-9a-f]*\) .*/\1/p')"
token="$(printf '%s%s' "$PASSWORD" "$salt" | md5sum | cut -d ' ' -f 1)"
[ "${#salt}" -ge 12 ] || fail "the scan request should carry a salt of 6 characters or more: $call"
case "$call" in *"u=fake-user"*) ;; *) fail "the scan request should carry the user: $call" ;; esac
case "$call" in *" t=$token "*) ;; *) fail "the scan request should carry t = md5(password + salt): $call" ;; esac
case "$call" in *"v=1.16.1"*"c=singles-import"*"f=json"*) ;; *) fail "the scan request should carry v, c and f: $call" ;; esac
grep -rqF "$PASSWORD" "$FAKE/navidrome.calls" "$FAKE/output" && fail "the password should be neither sent nor logged"
grep -rqF "fake-api-key" "$FAKE/output" && fail "the API key should not be logged"

new_case "4 files: imported; 5 files: an album, left for Lidarr"
for n in 1 2 3 4; do
  downloaded "EP/0$n.flac"; transfer '@@abc\EP' "0$n.flac" "Completed, Succeeded"; matches "EP/0$n.flac"
done
for n in 1 2 3 4 5; do
  downloaded "Album/0$n.flac"; transfer '@@abc\Album' "0$n.flac" "Completed, Succeeded"; matches "Album/0$n.flac"
done
run_import
expect_given "EP"
expect_gone "EP/01.flac" "EP/04.flac"
expect_there "Album/01.flac" "Album/05.flac"
expect_log "Album: left for Lidarr, an album: 5 audio file(s) on disk, 5 listed by slskd for one peer's folder"

new_case "audio files are counted at any depth and whatever the case of their extension"
downloaded "Box/CD1/01.MP3"; downloaded "Box/CD1/02.Flac"; downloaded "Box/CD2/01.m4a"
downloaded "Box/CD2/02.ogg"; downloaded "Box/CD2/bonus/03.opus"
run_import
expect_beet_not_called
expect_log "Box: left for Lidarr"

new_case "3 files on disk and 12 listed by one peer, 9 of them failed or cancelled: an album, left"
for n in 01 02 03; do downloaded "Album/$n.mp3"; transfer '@@abc\Stuff\Album' "$n.mp3" "Completed, Succeeded"; done
for n in 04 05 06 07; do transfer '@@abc\Stuff\Album' "$n.mp3" "Completed, Errored"; done
for n in 08 09 10; do transfer '@@abc\Stuff\Album' "$n.MP3" "Completed, Cancelled"; done
for n in 11 12; do transfer '@@abc\Stuff\Album' "$n.mp3" "Completed, TimedOut"; done
transfer '@@abc\Stuff\Album' "cover.jpg" "Completed, Rejected" # not an audio file: does not count
matches "Album/01.mp3"
run_import
expect_beet_not_called
expect_no_scan
expect_there "Album/01.mp3" "Album/02.mp3" "Album/03.mp3"
expect_log "Album: left for Lidarr, an album: 3 audio file(s) on disk, 12 listed by slskd for one peer's folder"
expect_log "clear its transfers in slskd"

new_case "3 files on disk and 1 listed as failed: 4, still singles"
for n in 01 02 03; do downloaded "Few/$n.mp3"; transfer '@@abc\Few' "$n.mp3" "Completed, Succeeded"; done
transfer '@@abc\Few' "04.mp3" "Completed, Errored"
run_import
expect_given "Few"

new_case "8 transfers succeeded for an album, 3 files left on disk: still an album, left"
for n in 1 2 3; do downloaded "Album/0$n.mp3"; done
for n in 1 2 3 4 5 6 7 8; do transfer '@@abc\Artist\Album' "0$n.mp3" "Completed, Succeeded"; done
matches "Album/01.mp3"
run_import
expect_beet_not_called
expect_there "Album/01.mp3"
expect_log "Album: left for Lidarr, an album: 3 audio file(s) on disk, 8 listed by slskd for one peer's folder"

new_case "1 file on disk and 6 older transfers spread over 3 peers' folders of the same name, their files gone: imported"
downloaded "Music/new.mp3"
transfer '@@abc\Music' "new.mp3" "Completed, Succeeded"
for n in 1 2; do transfer '@@abc\Music' "old$n.mp3" "Completed, Succeeded"; done
for n in 3 4; do transfer 'D:\shared\Music' "old$n.mp3" "Completed, Succeeded" another; done
for n in 5 6; do transfer 'music/Music' "old$n.mp3" "Completed, Succeeded" third; done
matches "Music/new.mp3"
run_import
expect_given "Music"
expect_gone "Music/new.mp3"

new_case "a failure at one peer, a success of the same file at another: the retry cancels it"
downloaded "Music/song.mp3"
for n in 1 2 3; do transfer '@@abc\Music' "old$n.mp3" "Completed, Errored"; done
transfer 'D:\x\Music' "song.mp3" "Completed, Errored" peerb
transfer 'E:\y\Music' "song.mp3" "Completed, Succeeded" peerc
run_import
expect_given "Music"

new_case "a file that failed then succeeded on a retry counts once"
for n in 1 2 3 4; do
  downloaded "Retried/0$n.mp3"
  transfer '@@abc\Retried' "0$n.mp3" "Completed, Errored"
  transfer '@@abc\Retried' "0$n.mp3" "Completed, Succeeded"
done
run_import
expect_given "Retried"

new_case "a transfer in progress or queued for the folder: left, then taken once it has succeeded"
downloaded "Album/01.mp3"; downloaded "Album/02.mp3"; downloaded "Single/a.mp3"; downloaded "Other/b.mp3"
transfer '@@abc\Album' "01.mp3" "Completed, Succeeded"
transfer '@@abc\Album' "02.mp3" "Completed, Succeeded"
transfer '@@abc\Album' "03.mp3" "InProgress"
transfer 'music/Single' "a.mp3" "Completed, Succeeded" unixpeer
transfer 'music/Single' "b.mp3" "Queued, Remotely" unixpeer
transfer '@@abc\Other' "b.mp3" "Completed, Succeeded" # nothing pending for this one: not blocked by the others
run_import
expect_given "Other"
expect_log "Album: waiting: 1 transfer(s) not finished in slskd"
expect_log "Single: waiting: 1 transfer(s) not finished in slskd"
sed -i.bak -e 's/InProgress/Completed, Succeeded/' -e 's/Queued, Remotely/Completed, Succeeded/' "$FAKE/transfers.tsv"
downloaded "Album/03.mp3"; downloaded "Single/b.mp3"
run_import
expect_given "Album" "Other" "Single"

new_case "the other states of a transfer that is not finished: left too"
for state in "None" "Requested" "Queued, Locally" "Initializing"; do
  downloaded "$state/a.mp3"; transfer "@@abc\\$state" "b.mp3" "$state"
done
run_import
expect_beet_not_called

new_case "a file modified a minute ago: left for the next pass"
downloaded "Fresh/a.mp3" 60
downloaded "Settled/a.mp3" 180
transfer '@@abc\Fresh' "a.mp3" "Completed, Succeeded"
run_import
expect_given "Settled"
expect_log "Fresh: waiting: a file was written less than 2 minutes ago"

new_case "slskd unreachable: beet is not called, nothing moves"
downloaded "Single/a.mp3"; matches "Single/a.mp3"
touch "$FAKE/slskd-down"
run_import
expect_beet_not_called; expect_no_scan; expect_there "Single/a.mp3"
expect_log "cannot read slskd's downloads at http://slskd, nothing imported: curl: (7)"

new_case "slskd answering an HTTP error (wrong API key): beet is not called"
downloaded "Single/a.mp3"; matches "Single/a.mp3"
touch "$FAKE/slskd-http-error"
run_import
expect_beet_not_called; expect_no_scan; expect_there "Single/a.mp3"
expect_log "nothing imported"

for answer in '<html>login</html>' '' '{"error": "nope"}' '[{"username": "abc"}]' \
  '[{"username": "abc", "directories": [{"directory": "x", "files": [{"filename": "a.mp3"}]}]}]'; do
  new_case "slskd answering something unexpected ($answer): beet is not called"
  downloaded "Single/a.mp3"; matches "Single/a.mp3"
  touch "$FAKE/transfers-raw"; echo "$answer" > "$FAKE/transfers"
  run_import
  expect_beet_not_called; expect_no_scan; expect_there "Single/a.mp3"
  expect_log "nothing imported"
done

new_case "beet files nothing (everything skipped): no scan, and the tracks are said left for Picard"
downloaded "Obscure/a.mp3"; downloaded "Obscure/b.mp3"
run_import
expect_given "Obscure"
expect_no_scan
expect_there "Obscure/a.mp3" "Obscure/b.mp3"
expect_log "Obscure: filed: 0 track(s); 2 left for Picard"
grep -q "beet: " "$FAKE/output" && fail "what beet says of files it already tried should not be logged"

new_case "one track filed out of two: a scan, and beet's output is logged"
downloaded "Mixed/a.mp3"; downloaded "Mixed/b.mp3"; matches "Mixed/a.mp3"
run_import
expect_scan
expect_gone "Mixed/a.mp3"; expect_there "Mixed/b.mp3"
expect_log "Mixed: filed: 1 track(s); 1 left for Picard"
expect_log "beet:   Match (100.0%):"

new_case "what else beet says is logged, even when nothing is filed; a failure of beet too"
downloaded "Obscure/a.mp3"
echo "musicbrainz: Error searching MusicBrainz: too many 503 error responses" > "$FAKE/beet-says"
echo 1 > "$FAKE/beet-exit"
run_import
expect_no_scan
expect_log "beet: musicbrainz: Error searching MusicBrainz"
expect_log "beet failed (exit 1)"

new_case "Navidrome unreachable: the pass still ends normally"
downloaded "Single/a.mp3"; matches "Single/a.mp3"
touch "$FAKE/navidrome-down"
run_import
expect_gone "Single/a.mp3"
expect_log "could not ask Navidrome for a scan"

new_case "Navidrome refusing the scan (not an admin account): logged, the pass still ends normally"
downloaded "Single/a.mp3"; matches "Single/a.mp3"
echo '{"subsonic-response":{"status":"failed","error":{"code":50,"message":"User is not authorized"}}}' > "$FAKE/navidrome-answer"
run_import
expect_gone "Single/a.mp3"
expect_log "could not ask Navidrome for a scan"
expect_log "User is not authorized"

new_case "non-audio files do not count, and stay; nothing is deleted"
for n in 1 2 3 4; do downloaded "EP/0$n.mp3"; matches "EP/0$n.mp3"; done
downloaded "EP/cover.jpg"; downloaded "EP/info.nfo"; downloaded "EP/scans/back.png"; downloaded "EP/list.m3u"
downloaded "Covers only/cover.jpg"
run_import
expect_given "EP"
expect_gone "EP/01.mp3"
expect_there "EP" "EP/cover.jpg" "EP/info.nfo" "EP/scans/back.png" "EP/list.m3u" "Covers only/cover.jpg"

new_case "a loose audio file at the root of the downloads is not given to beet"
downloaded "loose.mp3"; matches "loose.mp3"
run_import
expect_beet_not_called
expect_there "loose.mp3"

new_case "a folder name with spaces, an apostrophe and non-ASCII characters"
name="L'Été à Paris (Édition spéciale) [2019] & co"
downloaded "$name/Chanson d'été.mp3"; downloaded "$name/02 - Über.flac"
transfer "@@abc\\Musique\\$name" "Chanson d'été.mp3" "Completed, Succeeded"
transfer "@@abc\\Musique\\$name" "02 - Über.flac" "Completed, Succeeded"
downloaded "Other \"quoted\" \$name/a.mp3"
matches "$name/Chanson d'été.mp3"
run_import
expect_given "$name" "Other \"quoted\" \$name"
expect_gone "$name/Chanson d'été.mp3"; expect_there "$name/02 - Über.flac"
transfer "@@abc\\Musique\\$name" "03.flac" "Queued, Remotely"
run_import
expect_given "Other \"quoted\" \$name" # the pending transfer is found under that name
expect_log "$name: waiting: 1 transfer(s) not finished in slskd"

new_case "a verdict is logged when it changes, not at every pass"
for n in 1 2 3 4 5; do downloaded "Album/0$n.flac"; transfer '@@abc\Album' "0$n.flac" "Completed, Succeeded"; done
downloaded "Obscure/a.mp3"
run_import; run_import; run_import
expect_log_count 1 "Album: left for Lidarr"
expect_log_count 1 "Obscure: filed: 0 track(s); 1 left for Picard"
expect_beet_calls 3
rm "$FAKE/downloads/Album/05.flac" # a file taken away: slskd still lists the 5, so it is still an album
run_import
expect_given "Obscure"
expect_log_count 2 "Album: left for Lidarr" # logged again: its numbers changed

new_case "MusicBrainz errors: the next pass retries without the history, and stops once a pass has none"
downloaded "Obscure/a.mp3"
echo "Error searching MusicBrainz: connection failed" > "$FAKE/beet-says"
run_import
expect_incremental
expect_log "MusicBrainz did not answer"
run_import
expect_not_incremental
expect_log "retrying without the history of tried files"
rm "$FAKE/beet-says"
run_import # the retry pass, without error
expect_not_incremental
run_import
expect_incremental
expect_log_count 2 "retrying without the history of tried files"
echo "Error in 'MusicBrainz': lookup failed" > "$FAKE/beet-says" # the ID lookup's wording
run_import
run_import
expect_not_incremental

new_case "an empty downloads folder: nothing to do"
run_import
expect_beet_not_called; expect_no_scan

new_case "loop mode goes on after a failed pass"
downloaded "Single/a.mp3"
touch "$FAKE/slskd-down"
FAKE="$FAKE" PATH="$WORK/bin:$PATH" TMPDIR="$FAKE" DOWNLOADS_DIR="$FAKE/downloads" INTERVAL=1 \
  SLSKD_URL=http://slskd SLSKD_API_KEY=fake-api-key \
  NAVIDROME_URL=http://navidrome NAVIDROME_USER=fake-user NAVIDROME_PASSWORD="$PASSWORD" \
  BEET_CONFIG=/singles/config.yaml VERDICTS_FILE="$FAKE/verdicts" \
  timeout 4 sh "$IMPORT" > "$FAKE/output" 2>&1
[ "$?" -eq 124 ] || fail "with no argument the import should loop until it is stopped"
[ "$(grep -c "nothing imported" "$FAKE/output")" -ge 2 ] || fail "the loop should have run several passes"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "OK: singles import"
