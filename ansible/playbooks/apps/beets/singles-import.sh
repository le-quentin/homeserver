#!/bin/sh
# Singles import: files the single tracks downloaded with slskd into the singles library, with beets.
#
# Why: a track downloaded with slskd reached the library only by hand (copy over SSH, then Picard). Every
# 15 minutes, a pass looks at each direct subfolder of the downloads folder (slskd files a download
# under the last segment of its remote folder) and gives beets the ones that hold singles:
# - slskd is asked first for its downloads. When it cannot be reached or answers anything unexpected,
#   the pass does nothing at all: never import without knowing what is still to come.
# - a folder with a transfer that is not finished (queued, in progress...) waits: an album still
#   downloading holds 3 files at first, and would be scattered into singles.
# - a folder with an audio file written less than 2 minutes ago waits: slskd's incomplete folder is a
#   local disk and the downloads folder an NFS mount, so a finished file arrives by a copy, not by an
#   atomic rename.
# - a folder of more than 4 audio files is an album: left in place, for a manual import in Lidarr.
#   An album when either holds:
#   - the audio files on disk, plus the audio files slskd lists for the folder that never arrived
#     (no transfer of that file succeeded, whichever peer it was asked of), are more than 4: an
#     album of 12 where 9 transfers failed leaves 3 files with nothing pending;
#   - one peer's folder (one username and remote directory) lists more than 4 distinct audio files in
#     slskd, whatever the state of their transfers: an album that lost files after its download is
#     still one. Accepted: more than 4 singles taken over time from the same peer's same folder wait
#     until the transfers are cleared in slskd (or the folder is imported in Lidarr). Singles taken
#     from different peers' folders of the same name ("Music", "mp3") keep being imported.
#   A failed transfer of a file is cancelled by a success of the same file name from any peer.
# - the other folders are given to beets, which moves the tracks it matches with confidence to the
#   library and leaves the others where they are (see config.yaml). Audio files lying directly in the
#   downloads folder are not imported: slskd puts none there, and a loose file has no folder to count.
# - when at least one track was filed, Navidrome is asked for a scan: it scans by itself only once a
#   day, and cannot watch files over NFS. A failed request changes nothing else, the daily scan
#   catches up.
# - a MusicBrainz error in beet's output (it gives up after its retries, skips the file and records it
#   as tried all the same) sets a marker: the next pass runs beet with -I (not incremental), so that
#   those files are tried again; the marker is dropped after a pass without the error.
# Folders whose name starts with a dot are not looked at (the glob skips them).
# Nothing is ever deleted: covers, .nfo, unmatched tracks and emptied folders stay, cleaned by hand.
# A folder's verdict is logged when it changes, not at every pass.
#
# Usage: singles-import.sh [loop|once]. Config through the environment, see below.
set -u

SLSKD_URL="${SLSKD_URL:?URL of slskd, such as http://slskd-vpn-client-1:5030}"
SLSKD_API_KEY="${SLSKD_API_KEY:?API key of slskd}"
NAVIDROME_URL="${NAVIDROME_URL:?URL of Navidrome, such as http://navidrome:4533}"
NAVIDROME_USER="${NAVIDROME_USER:?Navidrome account that asks for the scan (an admin one)}"
NAVIDROME_PASSWORD="${NAVIDROME_PASSWORD:?password of that account}"
BEET_CONFIG="${BEET_CONFIG:?path of beets' configuration for the singles (config.yaml)}"
DOWNLOADS_DIR="${DOWNLOADS_DIR:-/downloads}"
MAX_SINGLES="${MAX_SINGLES:-4}"       # a folder of more audio files is an album
SETTLE_MINUTES="${SETTLE_MINUTES:-2}" # a file written more recently may still be arriving
INTERVAL="${INTERVAL:-900}"
# Lines "<folder><tab><verdict>": the verdicts of the previous pass, to log only the ones that change
VERDICTS_FILE="${VERDICTS_FILE:-/tmp/singles-import.verdicts}"
# Exists while the next pass must retry with -I, after a MusicBrainz error: set it where it survives
# a restart of the container (under /config)
RETRY_FILE="${RETRY_FILE:-$VERDICTS_FILE.retry}"
WORK_DIR="${TMPDIR:-/tmp}/singles-import"

AUDIO_EXTENSIONS="mp3 flac m4a ogg opus wav aac wma aiff aif ape wv"

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*" >&2; }

# Usage: audio_files <folder> [minutes]: its audio files, at any depth; only the ones modified less
# than that many minutes ago when given
audio_files() {
  searched="$1"; minutes="${2:-}"
  set --
  for extension in $AUDIO_EXTENSIONS; do set -- "$@" -o -iname "*.$extension"; done
  shift
  if [ -n "$minutes" ]; then
    find "$searched" -type f \( "$@" \) -mmin "-$minutes"
  else
    find "$searched" -type f \( "$@" \)
  fi
}

# Usage: count_audio <folder>
count_audio() { audio_files "$1" | wc -l | tr -d ' '; }

# Fetches slskd's downloads into $WORK_DIR/transfers. Fails when slskd cannot be reached, or answers
# anything other than the expected list of {username, directories: [{directory, files: [{filename, state}]}]}.
fetch_transfers() {
  curl -sS -f -m 30 -H "X-API-Key: $SLSKD_API_KEY" "$SLSKD_URL/api/v0/transfers/downloads" \
    > "$WORK_DIR/transfers" 2> "$WORK_DIR/error" || return 1
  jq -e 'type == "array" and all(.[];
      (.directories | type) == "array" and all(.directories[];
        (.directory | type) == "string" and (.files | type) == "array" and all(.files[];
          (.filename | type) == "string" and (.state | type) == "string")))' \
    "$WORK_DIR/transfers" > /dev/null 2> "$WORK_DIR/error" && return 0
  [ -s "$WORK_DIR/error" ] || echo "not the expected list of transfers" > "$WORK_DIR/error"
  return 1
}

# Usage: folder_transfers <folder name>: prints "<pending> <missing> <listed>" for the transfers slskd
# lists for the folder, the ones whose remote directory ends with that name:
# - pending: the transfers that are not finished (their state does not start with Completed);
# - missing: the audio files that never arrived (no transfer of that file name is "Completed,
#   Succeeded", from any peer: a file that failed and then succeeded on a retry arrived);
# - listed: the most distinct audio files listed for one peer's folder (username and directory).
folder_transfers() {
  jq -r --arg name "$1" --arg extensions "$(echo "$AUDIO_EXTENSIONS" | tr ' ' '|')" '
    def last: sub(".*[\\\\/]"; "");
    [.[] | .username as $user | .directories[] | select((.directory | last) == $name)
      | .directory as $directory | .files[] | . + {user: $user, directory: $directory}] as $files
    | ($files | map(select(.state | startswith("Completed") | not)) | length) as $pending
    | ($files | map(select(.filename | test("\\.(" + $extensions + ")$"; "i"))) | group_by(.filename | last)
        | map(select(all(.[]; .state != "Completed, Succeeded"))) | length) as $missing
    | ($files | map(select(.filename | test("\\.(" + $extensions + ")$"; "i"))) | group_by([.user, .directory])
        | map(map(.filename | last) | unique | length) | max // 0) as $listed
    | "\($pending) \($missing) \($listed)"' "$WORK_DIR/transfers"
}

# Usage: verdict <folder name> <verdict>: recorded, and logged if it is not the one of the previous pass
verdict() {
  line="$(printf '%s\t%s' "$1" "$2")"
  grep -qxF -- "$line" "$VERDICTS_FILE" 2> /dev/null || log "$1: $2"
  echo "$line" >> "$VERDICTS_FILE.new"
}

# Asks Navidrome for a scan (startScan of the Subsonic API). The password is not sent: a token made
# of its md5 with a random salt is.
request_scan() {
  salt="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  token="$(printf '%s%s' "$NAVIDROME_PASSWORD" "$salt" | md5sum | cut -d ' ' -f 1)"
  if answer="$(curl -sS -f -m 30 -G --data-urlencode "u=$NAVIDROME_USER" -d "t=$token" -d "s=$salt" \
      -d v=1.16.1 -d c=singles-import -d f=json "$NAVIDROME_URL/rest/startScan" 2>&1)" \
    && echo "$answer" | jq -e '."subsonic-response".status == "ok"' > /dev/null 2>&1; then
    log "asked Navidrome for a scan"
  else
    log "could not ask Navidrome for a scan (its daily scan will catch up): $(echo "$answer" | tr '\n' ' ' | cut -c 1-300)"
  fi
}

run_once() {
  if ! mkdir -p "$WORK_DIR"; then
    log "cannot create $WORK_DIR, nothing imported"
    return
  fi
  if ! fetch_transfers; then
    log "cannot read slskd's downloads at $SLSKD_URL, nothing imported: $(tr '\n' ' ' < "$WORK_DIR/error" | cut -c 1-300)"
    return
  fi
  : > "$VERDICTS_FILE.new"
  : > "$WORK_DIR/before"

  # The folders to import become the positional parameters, given to beet as they are
  set --
  for folder in "$DOWNLOADS_DIR"/*/; do
    [ -d "$folder" ] || continue
    folder="${folder%/}"
    name="${folder##*/}"
    on_disk="$(count_audio "$folder")"
    [ "$on_disk" -gt 0 ] || continue
    if ! counts="$(folder_transfers "$name")" || [ -z "$counts" ]; then
      verdict "$name" "waiting: cannot tell its transfers from slskd's answer"
      continue
    fi
    pending="${counts%% *}"; rest="${counts#* }"; missing="${rest% *}"; listed="${rest#* }"
    if [ "$pending" -gt 0 ]; then
      verdict "$name" "waiting: $pending transfer(s) not finished in slskd"
    elif [ -n "$(audio_files "$folder" "$SETTLE_MINUTES")" ]; then
      verdict "$name" "waiting: a file was written less than $SETTLE_MINUTES minutes ago"
    elif [ "$((on_disk + missing))" -gt "$MAX_SINGLES" ] || [ "$listed" -gt "$MAX_SINGLES" ]; then
      verdict "$name" "left for Lidarr, an album: $on_disk audio file(s) on disk, $listed listed by slskd for one peer's folder, $missing never arrived (singles: up to $MAX_SINGLES); to have it taken as singles, clear its transfers in slskd"
    else
      echo "$on_disk" >> "$WORK_DIR/before"
      set -- "$@" "$folder"
    fi
  done

  if [ "$#" -gt 0 ]; then
    if [ -f "$RETRY_FILE" ]; then
      log "retrying without the history of tried files (-I), after a MusicBrainz error"
      beet -c "$BEET_CONFIG" import -q -s -I "$@" > "$WORK_DIR/beet" 2>&1
    else
      beet -c "$BEET_CONFIG" import -q -s "$@" > "$WORK_DIR/beet" 2>&1
    fi
    beet_status="$?"
    if grep -qe 'Error searching ' -e "Error in 'MusicBrainz" "$WORK_DIR/beet"; then
      log "MusicBrainz did not answer: the next pass will try the files again (-I)"
      : > "$RETRY_FILE" || log "cannot write $RETRY_FILE"
    else
      rm -f "$RETRY_FILE"
    fi
    [ "$beet_status" -eq 0 ] || log "beet failed (exit $beet_status)"
    # A folder of tracks left for Picard is given to beet at every pass: it skips at once the files it
    # already tried, and what it says then is not worth a line every 15 minutes
    grep -v -e '^No files imported from ' -e '^Skipped [0-9]* paths\.$' -e '^[[:space:]]*$' "$WORK_DIR/beet" \
      | sed 's/^/  beet: /' >&2
    filed=0; index=0
    for folder; do
      index=$((index + 1))
      before="$(sed -n "${index}p" "$WORK_DIR/before")"
      left="$(count_audio "$folder")"
      filed=$((filed + before - left))
      if [ "$left" -eq 0 ]; then
        verdict "${folder##*/}" "filed: $before track(s)"
      else
        verdict "${folder##*/}" "filed: $((before - left)) track(s); $left left for Picard (no sure match, or already in the library)"
      fi
    done
    [ "$filed" -gt 0 ] && request_scan
  fi
  mv "$VERDICTS_FILE.new" "$VERDICTS_FILE" || log "cannot write $VERDICTS_FILE"
}

case "${1:-loop}" in
  once) run_once ;;
  loop)
    while true; do
      run_once
      sleep "$INTERVAL"
    done
    ;;
  *) echo "Usage: $0 [loop|once]" >&2; exit 2 ;;
esac
