#!/bin/zsh
# The restore script restores the snapshot it is given, the latest one when it is given none, and
# leaves the volume as it is when the snapshot does not exist or is no identifier (roles/homelab-app). Runs Lidarr's backup
# and restore scripts rendered from the real playbook, with the restic version of the role, on a fake
# volume and a local repository holding two snapshots a day apart.
# Runs on the controller only (needs docker): nothing connects to the hosts nor to the real backups,
# and no docker volume is created nor removed (the fake docker below keeps them as directories).

SCRIPT_DIR="${0:A:h}"
cd "$SCRIPT_DIR/.." # ansible.cfg is read from the current directory

set -e
export RESTORE_TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$RESTORE_TEST_DIR"' EXIT
export RESTORE_TEST_APP=lidarr
export REAL_DOCKER="$(command -v docker)"
export RESTIC_IMAGE="$(sed -n 's/^homelab_restic_image: "\(.*\)"$/\1/p' roles/homelab-app/defaults/main.yml)"
VOLUME="$RESTORE_TEST_DIR/volumes/lidarr-config"
failures=0
mkdir -p "$RESTORE_TEST_DIR/"{bin,repos,volumes,scripts,expected}

ansible-playbook test/check_restore_snapshot.yaml > "$RESTORE_TEST_DIR/render.log" 2>&1 \
  || { cat "$RESTORE_TEST_DIR/render.log"; echo "FAIL: rendering the backup and restore scripts"; exit 1; }

# Fake docker: the only thing it hands to the real docker is restic, run from its upstream image on
# directories of $RESTORE_TEST_DIR/volumes (instead of docker volumes) and a local repository (instead
# of R2). Volumes are created, removed and copied as those directories, the app's container does not
# exist, and anything else is refused.

cat > "$RESTORE_TEST_DIR/bin/docker" <<'FAKE'
#!/bin/sh
all="$*"
refuse() { echo "fake docker: refused: docker $all" >&2; exit 1; }
volume_dir() {
  case "$1" in "" | *[!a-z0-9-]*) refuse ;; esac
  echo "$RESTORE_TEST_DIR/volumes/$1"
}

case "$1" in
  ps | stop | start) exit 0 ;;
  volume)
    [ $# -eq 3 ] || refuse
    dir="$(volume_dir "$3")" || exit 1
    case "$2" in
      create) mkdir -p "$dir" ;;
      rm)
        [ -d "$dir" ] || { echo "Error response from daemon: get $3: no such volume" >&2; exit 1; }
        rm -rf "$dir"
        ;;
      *) refuse ;;
    esac
    echo "$3"
    exit 0
    ;;
  run) shift ;;
  *) refuse ;;
esac

mounts="" from="" to=""
while [ $# -gt 0 ]; do
  case "$1" in
    --rm) shift ;;
    -e) shift 2 ;;
    -v)
      case "$2" in
        /*) ;; # a path of the host (rclone's configuration, restic's cache, the time zone): not needed
        *)
          dir="$(volume_dir "${2%%:*}")" || exit 1
          mkdir -p "$dir" # docker creates a named volume that does not exist
          mounts="$mounts -v $dir:${2#*:}"
          case "${2#*:}" in /from) from="$dir" ;; /to) to="$dir" ;; esac
          ;;
      esac
      shift 2
      ;;
    -*) refuse ;;
    *) break ;;
  esac
done
image="$1"
[ $# -gt 0 ] && shift

case "$image" in
  homelab-restic-rclone:latest)
    repository="$RESTORE_TEST_DIR/repos/$(echo "$RESTIC_REPOSITORY" | tr -c 'a-z0-9\n-' '_')"
    mkdir -p "$repository"
    # shellcheck disable=SC2086 # mounts is a list of arguments, or none
    exec "$REAL_DOCKER" run --rm --user "$(id -u):$(id -g)" $mounts -v "$repository:/repo" \
      -e RESTIC_REPOSITORY=/repo -e RESTIC_PASSWORD -e RESTIC_HOST -e RESTIC_CACHE_DIR=/tmp/cache \
      "$RESTIC_IMAGE" "$@"
    ;;
  alpine)
    # The restore script's copy of the restored data into the new volume, done here: no image is pulled
    [ $# -eq 3 ] && [ "$*" = "ash -c cd /from/data && cp -a . /to" ] && [ -n "$from" ] && [ -n "$to" ] || refuse
    cd "$from/data" && cp -a . "$to"
    ;;
  *) refuse ;;
esac
FAKE
chmod +x "$RESTORE_TEST_DIR/bin/docker"
fake_docker() { RESTIC_REPOSITORY="rclone:test:/backups/lidarr/config" RESTIC_PASSWORD=test "$RESTORE_TEST_DIR/bin/docker" "$@"; }
restic() { fake_docker run homelab-restic-rclone:latest "$@"; }

fail() {
  echo "FAIL: $1"
  failures=$((failures + 1))
}

# Usage: restore [<snapshot>], the restore script's output in restore.log
restore() {
  PATH="$RESTORE_TEST_DIR/bin:$PATH" "$RESTORE_TEST_DIR/scripts/restore-config.sh" "$@" > "$RESTORE_TEST_DIR/restore.log" 2>&1
}

# Usage: check_volume <expected content> <what was restored>
check_volume() {
  if diff -r "$RESTORE_TEST_DIR/expected/$1" "$VOLUME" > "$RESTORE_TEST_DIR/diff.log" 2>&1; then
    echo "OK: $2 leaves the volume with the $1 content"
  else
    cat "$RESTORE_TEST_DIR/restore.log" "$RESTORE_TEST_DIR/diff.log"
    fail "$2 does not leave the volume with the $1 content"
  fi
}

# First content, in a snapshot made the day before with the host the backup script sets: the retention
# keeps the last snapshot of each day, so two snapshots of the same day would leave only the last
mkdir -p "$VOLUME/plugins/TypNull"
echo "first database" > "$VOLUME/lidarr.db"
echo "first plugin" > "$VOLUME/plugins/TypNull/plugin.dll"
cp -a "$VOLUME" "$RESTORE_TEST_DIR/expected/first"
restic init > /dev/null
RESTIC_HOST=lidarr-config fake_docker run -v lidarr-config:/data:ro homelab-restic-rclone:latest \
  backup /data --time "$(date -u -d yesterday '+%Y-%m-%d %H:%M:%S')" > "$RESTORE_TEST_DIR/first.log" 2>&1 \
  || { cat "$RESTORE_TEST_DIR/first.log"; echo "FAIL: the first snapshot could not be made"; exit 1; }
first_snapshot="$(sed -n 's/^snapshot \([0-9a-f]*\) saved$/\1/p' "$RESTORE_TEST_DIR/first.log")"
[ -n "$first_snapshot" ] || { cat "$RESTORE_TEST_DIR/first.log"; echo "FAIL: no identifier for the first snapshot"; exit 1; }

# Second content, in a snapshot made by the backup script, whose retention then runs
echo "second database" > "$VOLUME/lidarr.db"
echo "added since the first snapshot" > "$VOLUME/added.txt"
cp -a "$VOLUME" "$RESTORE_TEST_DIR/expected/second"
PATH="$RESTORE_TEST_DIR/bin:$PATH" "$RESTORE_TEST_DIR/scripts/backup-config.sh" > "$RESTORE_TEST_DIR/backup.log" 2>&1 \
  || { cat "$RESTORE_TEST_DIR/backup.log"; echo "FAIL: the backup script failed"; exit 1; }
snapshots="$(restic snapshots --json | grep -o '"short_id"' | wc -l)"
[ "$snapshots" -eq 2 ] || { cat "$RESTORE_TEST_DIR/backup.log"; echo "FAIL: $snapshots snapshot(s) after the retention, expected 2"; exit 1; }

echo "== a named snapshot"
if restore "$first_snapshot"; then
  check_volume first "restoring the first snapshot by its identifier"
  grep -q "$first_snapshot" "$RESTORE_TEST_DIR/restore.log" || fail "the restore script does not say which snapshot it restores"
else
  cat "$RESTORE_TEST_DIR/restore.log"
  fail "the restore script failed on the first snapshot's identifier"
fi

echo "== no snapshot named"
if restore; then
  check_volume second "restoring with no argument"
else
  cat "$RESTORE_TEST_DIR/restore.log"
  fail "the restore script failed with no argument"
fi
# Written after the last backup, so in no snapshot: gone after a restore, still there when nothing was restored
echo "written since the last backup" > "$VOLUME/since.txt"
if restore ""; then
  check_volume second "restoring with an empty argument"
else
  cat "$RESTORE_TEST_DIR/restore.log"
  fail "the restore script failed with an empty argument"
fi

echo "== a snapshot that does not exist"
echo "written since the last backup" > "$VOLUME/since.txt"
cp -a "$VOLUME" "$RESTORE_TEST_DIR/expected/untouched"
if restore 0000000000000000; then
  cat "$RESTORE_TEST_DIR/restore.log"
  fail "the restore script succeeded on a snapshot that does not exist"
else
  echo "OK: the restore script fails"
fi
check_volume untouched "a restore that fails on its snapshot"

# Read by restic as an option, or as a folder of a snapshot, both end in a success that restores no
# /data: the script must refuse them before it replaces the volume
for invalid in --help latest:/data; do
  echo "== '$invalid' instead of a snapshot identifier"
  # A case that empties the volume must not decide the next one
  rm -rf "$VOLUME" "$VOLUME-restore"
  cp -a "$RESTORE_TEST_DIR/expected/untouched" "$VOLUME"
  if restore "$invalid"; then
    cat "$RESTORE_TEST_DIR/restore.log"
    fail "the restore script succeeded on '$invalid'"
  else
    echo "OK: the restore script fails"
  fi
  check_volume untouched "a restore refused on '$invalid'"
done

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures restore check(s) failed"
  exit 1
fi
echo "OK: the restore script restores the named snapshot, the latest one by default"
