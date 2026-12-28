#!/usr/bin/env python3
# Checks the genre pass of Lidarr (playbooks/apps/lidarr/genre-tags.py): the rule from a tag to a genre, the form of the genres of a file (cut at ";", numbers named, duplicates removed), which files a pass handles, what it keeps in its state, what it logs and when it asks Navidrome for a scan, the catch-up (the list of cleanup, the request of cleanup --write, the pass that carries it out); and that the image the container runs is the one the playbook builds.
# Runs on the controller only, with the standard library: Lidarr and Navidrome are fakes served on 127.0.0.1, and the files are faked too (the two functions that read and write the genres of a path, and the one that names a genre number, are replaced, since mutagen is not on the controller): each is an empty real file, for its modification time. Real files are checked in the image, by check_lidarr_genre_tags_image.sh.
# That check reuses the fakes of this file, in its container:
#   check_lidarr_genre_tags.py serve <data.json> <Lidarr's port> <Navidrome's port> <file that gets one line a scan asked>
# where data.json holds {"tags": [...], "history": [...], "trackfiles": [...]} as Lidarr's API gives them. The artists it answers are those of the track files and of the tags, and one more that has no file.

import contextlib
import datetime
import hashlib
import http.server
import io
import json
import os
import pathlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

sys.dont_write_bytecode = True

TEST_DIR = pathlib.Path(__file__).resolve().parent
SCRIPT = TEST_DIR.parent / "playbooks/apps/lidarr/genre-tags.py"
API_KEY = "fake-api-key"
PASSWORD = "fake-password"
# Answers that break the HTTP exchange itself: a body shorter than announced, a status line that is none
CUT_SHORT = object()
GARBLED = object()
DATE_FORMAT = "%Y-%m-%dT%H:%M:%SZ"
# An artist the fake Lidarr always knows, and that has no file
IDLE_ARTIST = 9999


class Fakes:
    """A fake Lidarr (the three requests of the pass, and the artists the catch-up asks for) and a fake Navidrome (startScan), each on its own port."""

    def __init__(self, lidarr_port=0, navidrome_port=0, scans_file=None):
        self.scans_file = scans_file
        self.reset()
        self.lidarr = self.serve(lidarr_port, self.answer_lidarr)
        self.navidrome = self.serve(navidrome_port, self.answer_navidrome)
        self.lidarr_port = self.lidarr.server_address[1]
        self.navidrome_port = self.navidrome.server_address[1]

    def reset(self):
        self.tags = []  # {id, label, artistIds}
        self.history = []  # {id, date, eventType, artistId, albumId}
        self.trackfiles = []  # {id, path, artistId, albumId}
        self.url_base = ""
        self.lidarr_mode = "ok"  # or: 401, not json, not a list, bad tags, bad history
        self.broken = set()  # the trackfile queries answered 500, such as "albumId=3", and "artist" for the list of the artists
        self.unlisted = set()  # the trackfile queries answered by something that is not a list
        self.cut = set()  # the trackfile queries whose answer is cut short
        self.navidrome_mode = "ok"  # or: error, failed, garbled
        self.calls = []  # the paths asked of Lidarr, with their query
        self.scans = []  # the query of each scan asked of Navidrome

    def serve(self, port, answer):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                status, body = answer(self)
                if body is GARBLED:
                    self.wfile.write(b"not HTTP\r\n\r\n")
                    return
                if body is CUT_SHORT:
                    self.send_response(status)
                    self.send_header("Content-Length", "1000")
                    self.end_headers()
                    self.wfile.write(b"[")
                    return
                data = body if isinstance(body, bytes) else json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *arguments):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return server

    def answer_lidarr(self, request):
        url = urllib.parse.urlsplit(request.path)
        query = urllib.parse.parse_qs(url.query)
        prefix = f"{self.url_base}/api/v1/"
        if not url.path.startswith(prefix):
            return 404, {"message": "NotFound"}
        path = url.path[len(prefix):]
        self.calls.append(path + ("?" + url.query if url.query else ""))
        if request.headers.get("X-Api-Key") != API_KEY or self.lidarr_mode == "401":
            return 401, {"message": "Unauthorized"}
        if self.lidarr_mode == "not json":
            return 200, b"<html>Lidarr is starting</html>"
        if self.lidarr_mode == "not a list":
            return 200, {"records": []}
        if path == "tag/detail":
            if self.lidarr_mode == "bad tags":
                return 200, [{"id": 1, "label": "genre-x", "artistIds": "1"}]
            return 200, self.tags
        if path == "history/since":
            try:
                since = datetime.datetime.strptime(query["date"][0], DATE_FORMAT)
            except (KeyError, ValueError):
                return 400, {"message": "date is not a valid date"}
            if self.lidarr_mode == "bad history":
                return 200, [{"id": "7", "date": "x", "eventType": "trackFileImported", "artistId": 1, "albumId": 1}]
            return 200, [record for record in self.history if datetime.datetime.strptime(record["date"], DATE_FORMAT) >= since]
        if path == "artist":
            if "artist" in self.broken:
                return 500, {"message": "broken"}
            # The artists of the track files and of the tags, and one with no file; not in the order of their identifiers, which Lidarr does not promise
            artists = {file["artistId"] for file in self.trackfiles} | {artist for tag in self.tags for artist in tag["artistIds"]} | {IDLE_ARTIST}
            return 200, [{"id": artist, "artistName": f"Artist {artist}", "path": f"/music/Artist {artist}", "monitored": True} for artist in sorted(artists, reverse=True)]
        if path == "trackfile":
            if url.query in self.cut:
                return 200, CUT_SHORT
            if url.query in self.broken:
                return 500, {"message": "broken"}
            if url.query in self.unlisted:
                return 200, {"message": "not a list"}
            if "artistId" in query:
                return 200, [file for file in self.trackfiles if file["artistId"] == int(query["artistId"][0])]
            album = int(query["albumId"][0])
            files = [file for file in self.trackfiles if file["albumId"] == album]
            if not files:
                return 404, {"message": f"Album with ID {album} does not exist"}
            return 200, files
        return 404, {"message": "NotFound"}

    def answer_navidrome(self, request):
        url = urllib.parse.urlsplit(request.path)
        if url.path != "/rest/startScan":
            return 404, b"not found"
        self.scans.append({name: values[0] for name, values in urllib.parse.parse_qs(url.query).items()})
        if self.scans_file:
            with open(self.scans_file, "a") as file:
                file.write(url.query + "\n")
        if self.navidrome_mode == "garbled":
            return 200, GARBLED
        if self.navidrome_mode == "error":
            return 500, b"error"
        if self.navidrome_mode == "failed":
            return 200, {"subsonic-response": {"status": "failed", "error": {"code": 40, "message": "Wrong username or password"}}}
        return 200, {"subsonic-response": {"status": "ok", "version": "1.16.1", "scanStatus": {"scanning": True, "count": 0}}}


def serve(data_file, lidarr_port, navidrome_port, scans_file):
    fakes = Fakes(int(lidarr_port), int(navidrome_port), scans_file)
    with open(data_file) as file:
        data = json.load(file)
    fakes.tags, fakes.history, fakes.trackfiles = data["tags"], data["history"], data["trackfiles"]
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    while True:
        time.sleep(3600)


if len(sys.argv) > 1 and sys.argv[1] == "serve":
    serve(*sys.argv[2:])


# From here, the cases

import importlib.util

spec = importlib.util.spec_from_file_location("genre_tags", SCRIPT)
genre_tags = importlib.util.module_from_spec(spec)
spec.loader.exec_module(genre_tags)

fakes = Fakes()
failures = 0
cases = 0
current = None


def fail(message):
    global failures
    failures += 1
    print(f"FAIL: {current.name}: {message}")
    for line in current.log.splitlines():
        print(f"    {line}")


def expect(condition, message):
    if not condition:
        fail(message)


def expect_equal(got, expected, what):
    if got != expected:
        fail(f"{what}: expected {expected!r}, got {got!r}")


def closed_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def now(seconds=0):
    return (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=seconds)).strftime(DATE_FORMAT)


class Case:
    """One case: its own temporary folder, state and files, and the fakes emptied."""

    def __init__(self, name):
        global current, cases
        cases += 1
        current = self
        print(f"== {name}")
        self.name = name
        self.folder = pathlib.Path(tempfile.mkdtemp(dir=WORK))
        self.music = self.folder / "music"
        self.music.mkdir()
        self.state_file = self.folder / "genre-tags.json"
        self.request = self.folder / "genre-tags.cleanup"
        self.genres = {}  # path: the values of its genre field, or the exception that reading it raises
        self.on_write = {}  # path: what to call, or the exception to raise, when it is written
        self.read = []
        self.written = []
        self.log = ""
        self.last_log = ""
        fakes.reset()
        self.configure()
        self.passes = self.new_passes()

    def configure(self, port=None, url_base=""):
        (self.folder / "config.xml").write_text(f"<Config>\n  <BindAddress>*</BindAddress>\n  <Port>{port or fakes.lidarr_port}</Port>\n  <UrlBase>{url_base}</UrlBase>\n  <ApiKey>{API_KEY}</ApiKey>\n</Config>\n")

    def new_passes(self, **environment):
        return genre_tags.GenreTags(genre_tags.Settings({
            "NAVIDROME_URL": f"http://127.0.0.1:{fakes.navidrome_port}", "NAVIDROME_USER": "fake-user", "NAVIDROME_PASSWORD": PASSWORD,
            "LIDARR_CONFIG": str(self.folder / "config.xml"), "MUSIC_DIR": str(self.music), "STATE_FILE": str(self.state_file), "CLEANUP_REQUEST": str(self.request), **environment,
        }))

    def tag(self, label, *artists):
        """Puts a tag on these artists, and no longer on the others."""
        for tag in fakes.tags:
            if tag["label"] == label:
                tag["artistIds"] = list(artists)
                return
        fakes.tags.append({"id": len(fakes.tags) + 1, "label": label, "delayProfileIds": [], "artistIds": list(artists)})

    def file(self, artist, album, name, genres, age=600, path=None):
        """A file Lidarr lists for this artist and album, modified that many seconds ago."""
        path = path or str(self.music / f"artist{artist}" / f"album{album}" / name)
        if path.startswith(str(self.folder)):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            pathlib.Path(path).touch()
            self.age(path, age)
        self.genres[path] = genres
        fakes.trackfiles.append({"id": len(fakes.trackfiles) + 1, "artistId": artist, "albumId": album, "path": path, "size": 4000000, "quality": {}})
        return path

    def age(self, path, seconds):
        os.utime(path, (time.time() - seconds, time.time() - seconds))

    def record(self, identifier, event, artist, album, date=None):
        fakes.history.append({"id": identifier, "date": date or now(), "eventType": event, "artistId": artist, "albumId": album, "trackId": 1, "sourceTitle": "x", "data": {}})

    def run(self):
        """One pass. Returns what it logged."""
        # Time passes between two passes: what an earlier one wrote is settled by now
        for path in set(self.written):
            if os.path.exists(path) and time.time() - os.stat(path).st_mtime < 60:
                self.age(path, 600)
        stderr, sys.stderr = sys.stderr, io.StringIO()
        raised = None
        try:
            self.passes.run_pass()
        except Exception as error:
            raised = error
        finally:
            self.last_log = sys.stderr.getvalue()
            sys.stderr = stderr
        self.log += self.last_log
        if raised is not None:
            fail(f"the pass raised {type(raised).__name__}: {raised}")
        return self.last_log

    def cleanup(self):
        """The list of the catch-up, as cleanup gives it. Returns its status, its lines on stdout, and what it said on stderr."""
        stdout, stderr, sys.stdout, sys.stderr = sys.stdout, sys.stderr, io.StringIO(), io.StringIO()
        status = raised = None
        try:
            status = self.passes.list_cleanup()
        except Exception as error:
            raised = error
        finally:
            lines, self.last_log = sys.stdout.getvalue().splitlines(keepends=True), sys.stderr.getvalue()
            sys.stdout, sys.stderr = stdout, stderr
        self.log += self.last_log
        if raised is not None:
            fail(f"the list raised {type(raised).__name__}: {raised}")
        return status, lines, self.last_log

    def first_pass(self):
        """The first pass ever, before anything is tagged: it leaves a state."""
        tags, fakes.tags = fakes.tags, []
        self.run()
        fakes.tags = tags
        expect(self.state_file.exists(), "the first pass should leave a state")
        fakes.calls.clear()

    def state(self):
        return json.loads(self.state_file.read_text())

    def write_state(self, **changes):
        state = {"version": 1, "history": {"since": now(-60), "last_id": 0}, "artists": {}, "retry_albums": [], "writing": None, **changes}
        self.state_file.write_text(json.dumps(state))
        return state

    def expect_written(self, *paths):
        expect_equal(self.written, list(paths), "the files written")

    def expect_logged(self, text, times=1, log=None):
        log = self.log if log is None else log
        expect_equal(log.count(text), times, f"the number of log lines with '{text}'")


def fake_read(path):
    """The values of the genre field of a faked file, and its kind, from its name."""
    current.read.append(path)
    genres = current.genres[path]
    if isinstance(genres, Exception):
        raise genres
    return list(genres), {".mp3": "id3", ".m4a": "mp4"}.get(os.path.splitext(path)[1], "vorbis")


# The genre numbers the fake knows: those of the cases below, with the names mutagen 1.47.0 gives them
NUMBERS = {
    1: "Classic Rock", 3: "Dance", 8: "Jazz", 9: "Metal", 13: "Pop", 17: "Rock", 26: "Ambient", 32: "Classical", 40: "Alt. Rock", 67: "Psychedelic",
    79: "Hard Rock", 80: "Folk", 92: "Progressive Rock", 93: "Psychedelic Rock", 137: "Heavy Metal", 144: "Thrash Metal",
}
REFERENCES = {"CR": "Cover", "RX": "Remix"}


def fake_names(piece, kind):
    """What genre_names gives, without mutagen: a number alone in every kind; in an MP3 also the (n) prefixes, the CR and RX references and a doubled opening bracket, read as one. None for a number not known. A piece with a line break is given to genre_names itself, which answers before it needs mutagen."""
    if piece.isdigit():
        return [NUMBERS[int(piece)]] if int(piece) in NUMBERS else None
    if kind != "id3":
        return [piece]
    if "\n" in piece:
        return real_genre_names(piece, kind)
    if piece.startswith("(("):
        return [piece[1:]]
    if piece in REFERENCES:
        return [REFERENCES[piece]]
    prefixes, rest = re.fullmatch(r"((?:\((?:[0-9]+|RX|CR)\))*)(.*)", piece).groups()
    names = []
    for reference in re.findall(r"\(([^)]*)\)", prefixes):
        if reference in REFERENCES:
            names.append(REFERENCES[reference])
        elif int(reference) in NUMBERS:
            names.append(NUMBERS[int(reference)])
        else:
            return None
    return names + ([rest] if rest and rest not in names else [])


def fake_write(path, genres):
    action = current.on_write.get(path)
    if isinstance(action, Exception):
        raise action
    current.written.append(path)
    current.genres[path] = list(genres)
    # As a real write does: the file is then one modified just now
    os.utime(path)
    if action:
        action()


genre_tags.read_genres = fake_read
genre_tags.write_genres = fake_write
real_genre_names = genre_tags.genre_names
genre_tags.genre_names = fake_names
WORK = tempfile.mkdtemp()

try:
    case = Case("the rule, from a label to a genre")
    for label, genre in [
        ("genre-soundtrack", "Soundtrack"), ("genre-_ost", "OST"), ("genre-hip-hop", "Hip Hop"), ("genre-_uk-garage", "UK Garage"),
        ("genre-lo_fi", "Lo_fi"), ("genre-trip--hop-", "Trip Hop"), ("genre-", None), ("genre--", None),
        ("ost", None), ("genres-x", None), ("mygenre-x", None), ("genre-_", None), ("genre-drum-_n-bass", "Drum N Bass"),
    ]:
        expect_equal(genre_tags.genre_of(label), genre, f"the genre of {label}")

    case = Case("the genres of an artist: the order of the labels, two labels giving one genre")
    expect_equal(genre_tags.artist_genres({"genre-soundtrack", "genre-_ost", "ost", "genre-"}), ["OST", "Soundtrack"], "the genres")
    expect_equal(genre_tags.artist_genres({"genre-ost", "genre-_ost", "genre-hip-hop"}), ["OST", "Hip Hop"], "two labels, one genre: the first")
    expect_equal(genre_tags.artist_genres(set()), [], "no label")

    case = Case("the merge: added at the end, replaced in place, duplicates collapsed, the rest kept")
    for genres, wanted, result in [
        (["Rock"], ["OST", "Soundtrack"], ["Rock", "OST", "Soundtrack"]),
        (["soundtrack", "Rock"], ["OST", "Soundtrack"], ["Soundtrack", "Rock", "OST"]),
        (["Rock", "SOUNDTRACK", "Pop", "soundtrack", "Soundtrack"], ["Soundtrack"], ["Rock", "Soundtrack", "Pop"]),
        (["Rock", "", "Hip Hop/Rap"], ["OST"], ["Rock", "", "Hip Hop/Rap", "OST"]),
        ([], ["OST"], ["OST"]),
        (["Rock", "OST", "Soundtrack"], ["OST", "Soundtrack"], ["Rock", "OST", "Soundtrack"]),
        (["Rock"], [], ["Rock"]),
    ]:
        expect_equal(genre_tags.merge(genres, wanted), result, f"{genres} with {wanted}")

    case = Case("the form of the genres: cut at every ';', numbers named, duplicates removed whatever the case, '/' and ',' never cut")
    # Every row of the table of docs/work/genre-form-cleanup/notes.md, in an MP3 unless the row names a format. The same rows are handled on real files, with the real mutagen, by check_lidarr_genre_tags_image.sh
    for kind, values, result in [
        ("id3", ["Arena Rock;Art Rock;1;Glam Rock;79;13;Pop Rock;92;17;Music Hall;Baroque Pop"],
         ["Arena Rock", "Art Rock", "Classic Rock", "Glam Rock", "Hard Rock", "Pop", "Pop Rock", "Progressive Rock", "Rock", "Music Hall", "Baroque Pop"]),
        ("id3", ["(137)(9)(17)Speed Metal;144"], ["Heavy Metal", "Metal", "Rock", "Speed Metal", "Thrash Metal"]),
        ("id3", ["(40)Art Rock;17"], ["Alt. Rock", "Art Rock", "Rock"]),
        ("id3", ["(26)Art Rock;1;3;8;13;Pop Rock;67;Psychedelic Pop;93;17;Art Pop;Progressive Pop;32;Merseybeat"],
         ["Ambient", "Art Rock", "Classic Rock", "Dance", "Jazz", "Pop", "Pop Rock", "Psychedelic", "Psychedelic Pop", "Psychedelic Rock", "Rock", "Art Pop", "Progressive Pop", "Classical", "Merseybeat"]),
        ("id3", ["Electronic;Metal;Rock", "OST", "Soundtrack"], ["Electronic", "Metal", "Rock", "OST", "Soundtrack"]),
        ("id3", ["Classical", "OST", "Soundtrack"], ["Classical", "OST", "Soundtrack"]),
        ("vorbis", ["Contemporary Folk;Folk Rock;Progressive Folk;Progressive Rock;Rock"], ["Contemporary Folk", "Folk Rock", "Progressive Folk", "Progressive Rock", "Rock"]),
        ("mp4", ["Glam Rock;Rock"], ["Glam Rock", "Rock"]),
        ("id3", ["Rock; rock ;;Hip Hop/Rap", "ROCK"], ["Rock", "Hip Hop/Rap"]),
        ("id3", ["Rock;250"], ["Rock", "250"]),
        ("vorbis", ["(Live);17;CR"], ["(Live)", "Rock", "CR"]),
    ]:
        for other in ("id3", "vorbis", "mp4") if values[0][0] != "(" else (kind,):
            unknown = []
            expect_equal(genre_tags.clean(values, other, unknown), result, f"{values} in a file of kind {other}")
            expect_equal(unknown, ["250"] if "Rock;250" in values else [], f"the numbers not known of {values}")
            expect_equal(genre_tags.clean(result, other), result, f"{result} in a file of kind {other}, once clean")
    for kind, values, result in [
        ("id3", ["Rock", "", "Pop"], ["Rock", "Pop"]), ("id3", ["(17)"], ["Rock"]), ("id3", ["CR", "RX"], ["Cover", "Remix"]), ("mp4", ["(17)"], ["(17)"]),
        ("id3", ["(300)Foo"], ["(300)Foo"]), ("vorbis", ["Hip Hop/Rap, Soul"], ["Hip Hop/Rap, Soul"]), ("vorbis", [], []), ("vorbis", [" ; "], []),
    ]:
        expect_equal(genre_tags.clean(values, kind), result, f"{values} in a file of kind {kind}")

    case = Case("a notation that gives another at each reading is read to its end in one go; a piece that does not settle, or holds a line break, is kept whole")
    for values, result, kept in [
        (["(17)80"], ["Rock", "Folk"], []), (["(17)CR"], ["Rock", "Cover"], []), (["((17)"], ["Rock"], []), (["(17)(CR)RX"], ["Rock", "Cover", "Remix"], []),
        (["((((((((a)"], ["((((((((a)"], ["((((((((a)"]), (["Jazz;((((((((a)"], ["Jazz", "((((((((a)"], ["((((((((a)"]), (["(17)250"], ["(17)250"], ["(17)250"]),
        (["Rock\nPop"], ["Rock\nPop"], ["Rock\nPop"]), (["(17)\nPop;Jazz"], ["(17)\nPop", "Jazz"], ["(17)\nPop"]),
    ]:
        unknown = []
        expect_equal(genre_tags.clean(values, "id3", unknown), result, f"{values!r} in an MP3")
        expect_equal(unknown, kept, f"the pieces of {values!r} kept whole")
        expect_equal(genre_tags.clean(result, "id3"), result, f"{result!r} in an MP3, once clean")

    case = Case("a piece kept whole is logged on one line with its reason, and its file is not written for it")
    case.first_pass()
    paths = [case.file(2, 20, "1.mp3", ["Rock\nPop"]), case.file(2, 20, "2.mp3", ["((((((((a)"])]
    case.record(1, "trackFileImported", 2, 20)
    log = case.run()
    case.expect_written()
    case.expect_logged(f"{paths[0]}: 'Rock\\nPop' holds a line break, it is kept as it is")
    case.expect_logged(f"{paths[1]}: '((((((((a)' is read by mutagen as another genre at each reading, it is kept as it is")
    expect_equal(len(log.splitlines()), 2, "the lines of the log")

    case = Case("the first pass sets the mark and handles no record")
    case.tag("genre-_ost", 1)
    case.tag("ost", 2)
    one = case.file(1, 10, "1.flac", ["Rock"])
    other = case.file(3, 30, "1.flac", ["Rock"])
    case.record(41, "trackFileImported", 3, 30)
    case.record(42, "grabbed", 3, 30)
    before = now()
    case.run()
    state = case.state()
    expect(before <= state["history"]["since"] <= now(), f"the mark should be the time of the pass, got {state['history']}")
    expect_equal(state["history"]["last_id"], 42, "last_id, the highest id of the history")
    case.expect_written(one)  # the tagged artist is handled, as any artist whose set changed
    expect_equal(state["artists"], {"1": ["genre-_ost"]}, "the artists of the state")
    expect_equal(state["retry_albums"], [], "the albums to try again")
    expect_equal(state["writing"], None, "the file being written")
    expect("history/since?date=" in " ".join(fakes.calls), "the first pass should still ask for the history")
    expect(not any(call.startswith("trackfile?albumId") for call in fakes.calls), f"no album should be asked: {fakes.calls}")

    case = Case("a first pass with an empty history leaves last_id at 0")
    case.run()
    expect_equal(case.state()["history"]["last_id"], 0, "last_id")
    expect_equal(case.log, "", "the log")

    case = Case("a new tag on an artist writes all its files and records its set; a second pass writes nothing")
    case.first_pass()
    case.tag("genre-soundtrack", 1)
    case.tag("genre-_ost", 1)
    case.tag("soundtrack", 1)
    first = case.file(1, 10, "1.flac", ["Rock", "soundtrack"])
    second = case.file(1, 11, "1.mp3", [])
    right = case.file(1, 11, "2.mp3", ["OST", "Pop", "Soundtrack"])
    stranger = case.file(2, 20, "1.flac", ["Rock"])
    case.run()
    case.expect_written(first, second)
    expect_equal(case.genres[first], ["Rock", "Soundtrack", "OST"], "the genres of the first file")
    expect_equal(case.genres[second], ["OST", "Soundtrack"], "the genres of a file that had none")
    expect_equal(case.genres[stranger], ["Rock"], "the genres of another artist's file")
    expect_equal(case.state()["artists"], {"1": ["genre-_ost", "genre-soundtrack"]}, "the artists of the state")
    expect_equal(case.state()["writing"], None, "the file being written, after the pass")
    case.expect_logged("1 artist(s), 0 album(s): 2 file(s) written, 0 failed, 0 waiting")
    expect(case.log.split(" ")[0].endswith("Z") and len(case.log.split(" ")[0]) == 20, f"a log line should start with a UTC timestamp: {case.log}")
    expect_equal(len(fakes.scans), 1, "the scans asked")
    fakes.calls.clear()
    log = case.run()
    case.expect_written(first, second)
    expect_equal(log, "", "the log of a pass with nothing to do")
    expect_equal(len(fakes.scans), 1, "the scans asked, after a pass that wrote nothing")
    expect(not any(call.startswith("trackfile") for call in fakes.calls), f"no file list should be asked: {fakes.calls}")

    case = Case("a changed set does it again; a set emptied is recorded and nothing is read")
    case.first_pass()
    case.tag("genre-_ost", 1, 2)
    first = case.file(1, 10, "1.flac", ["Rock"])
    second = case.file(2, 20, "1.flac", ["Rock"])
    case.run()
    case.expect_written(first, second)
    case.tag("genre-hip-hop", 1)
    case.tag("genre-_ost", 1)
    fakes.calls.clear()
    case.run()
    case.expect_written(first, second, first)
    expect_equal(case.genres[first], ["Rock", "OST", "Hip Hop"], "the genres after a second tag")
    expect_equal(case.genres[second], ["Rock", "OST"], "the genres of the artist that lost its tag: nothing is removed")
    expect_equal(case.state()["artists"], {"1": ["genre-_ost", "genre-hip-hop"]}, "the artists of the state")
    expect_equal([call for call in fakes.calls if call.startswith("trackfile")], ["trackfile?artistId=1"], "the file lists asked")

    case = Case("a label that gives no genre is recorded and nothing is read")
    case.first_pass()
    case.tag("genre-", 1)
    case.file(1, 10, "1.flac", ["Rock"])
    case.run()
    case.expect_written()
    expect_equal(case.state()["artists"], {"1": ["genre-"]}, "the artists of the state")
    expect(not any(call.startswith("trackfile") for call in fakes.calls), f"no file list should be asked: {fakes.calls}")

    case = Case("an import and a retag write their album, with the genres of its artist or, for an untagged artist, for their form alone; another event does not")
    case.tag("genre-_ost", 1)
    files = {album: case.file(1, album, "1.flac", ["OST"]) for album in (10, 11, 12, 13)}
    untagged = case.file(2, 20, "1.flac", ["Electronic;Rock"])
    unseen = case.file(2, 21, "1.flac", ["Electronic;Rock"])
    case.run()
    case.expect_written()
    for path in list(files.values()):
        case.genres[path] = ["Rock"]  # as a retag by Lidarr leaves them
    sibling = case.file(1, 10, "2.flac", ["Rock"])
    case.record(1, "trackFileImported", 1, 10)
    case.record(2, "trackFileImported", 1, 10)
    case.record(3, "trackFileRetagged", 1, 11)
    case.record(4, "grabbed", 1, 12)
    case.record(5, "downloadImported", 1, 13)
    case.record(6, "trackFileImported", 2, 20)
    case.record(7, "grabbed", 2, 21)
    fakes.calls.clear()
    case.run()
    case.expect_written(files[10], sibling, files[11], untagged)
    expect_equal(case.genres[untagged], ["Electronic", "Rock"], "the genres of the untagged artist's file")
    expect_equal(case.genres[unseen], ["Electronic;Rock"], "the genres of a file of an album that was not imported")
    expect_equal([call for call in fakes.calls if call.startswith("trackfile")], ["trackfile?albumId=10", "trackfile?albumId=11", "trackfile?albumId=20"], "the file lists asked")
    expect_equal(case.state()["history"]["last_id"], 7, "last_id")
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"]}, "the artists of the state: an untagged artist is not recorded")
    case.expect_logged("0 artist(s), 3 album(s): 4 file(s) written, 0 failed, 0 waiting")
    expect_equal(len(fakes.scans), 1, "the scans asked")
    case.run()
    case.expect_written(files[10], sibling, files[11], untagged)

    case = Case("an import of an untagged artist whose files are already clean writes nothing and logs nothing")
    case.first_pass()
    clean = [case.file(2, 20, "1.flac", ["Electronic", "Rock"]), case.file(2, 20, "2.mp3", ["Hip Hop/Rap"]), case.file(2, 20, "3.m4a", []), case.file(2, 20, "4.mp3", [""])]
    case.record(1, "trackFileImported", 2, 20)
    log = case.run()
    expect_equal(case.read, clean, "the files read")
    case.expect_written()
    expect_equal(log, "", "the log")
    expect_equal(len(fakes.scans), 0, "the scans asked")
    expect_equal(case.state()["history"]["last_id"], 1, "last_id")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again")

    case = Case("a file with a ';' of a tagged artist is cleaned and gets the artist's genres in one write; a second pass writes nothing")
    case.first_pass()
    case.tag("genre-_ost", 1)
    case.tag("genre-soundtrack", 1)
    joined = case.file(1, 10, "1.mp3", ["Electronic;Metal;Rock", "OST", "Soundtrack"])
    numbered = case.file(1, 10, "2.mp3", ["(40)Art Rock;17;soundtrack"])
    right = case.file(1, 10, "3.mp3", ["Classical", "OST", "Soundtrack"])
    flac = case.file(1, 10, "4.flac", ["(Live);17;CR", "ost"])
    case.run()
    case.expect_written(joined, numbered, flac)
    expect_equal(case.genres[joined], ["Electronic", "Metal", "Rock", "OST", "Soundtrack"], "the genres of the file with a ';'")
    expect_equal(case.genres[numbered], ["Alt. Rock", "Art Rock", "Rock", "Soundtrack", "OST"], "the genres of the file with numbers")
    expect_equal(case.genres[flac], ["(Live)", "Rock", "CR", "OST", "Soundtrack"], "the genres of the FLAC")
    case.record(1, "trackFileRetagged", 1, 10)
    log = case.run()
    case.expect_written(joined, numbered, flac)
    expect_equal(log, "", "the log of the second pass")
    expect_equal(len(fakes.scans), 1, "the scans asked")

    case = Case("a genre number that is not known is kept as it is and logged once a pass")
    case.first_pass()
    first = case.file(2, 20, "1.mp3", ["Rock;250"])
    second = case.file(2, 20, "2.flac", ["250", "Rock"])
    case.record(1, "trackFileImported", 2, 20)
    case.run()
    case.expect_written(first)
    expect_equal(case.genres[first], ["Rock", "250"], "the genres of the MP3")
    case.expect_logged(f"{first}: '250' holds a genre number mutagen does not know, it is kept as it is")
    case.expect_logged("'250' holds a genre number")
    case.record(2, "trackFileRetagged", 2, 20)
    case.run()
    case.expect_written(first)
    case.expect_logged("'250' holds a genre number", 2)

    case = Case("a record already handled is not handled again though the fetch returns it; the fetch asks from the mark minus 10 minutes")
    case.tag("genre-_ost", 1)
    old = case.file(1, 10, "1.flac", ["Rock"])
    new = case.file(1, 11, "1.flac", ["Rock"])
    case.write_state(history={"since": "2026-01-02T03:04:05Z", "last_id": 5}, artists={"1": ["genre-_ost"]})
    case.record(5, "trackFileImported", 1, 10, "2026-01-02T03:04:00Z")
    case.record(6, "trackFileImported", 1, 11, "2026-01-02T03:04:04Z")
    case.record(4, "trackFileImported", 1, 10, "2026-01-02T02:54:04Z")
    case.run()
    asked = [urllib.parse.parse_qs(call.partition("?")[2])["date"][0] for call in fakes.calls if call.startswith("history/since")]
    expect_equal(asked, ["2026-01-02T02:54:05Z"], "the date the history is asked from")
    case.expect_written(new)
    expect_equal(case.state()["history"]["last_id"], 6, "last_id")
    expect(case.state()["history"]["since"] > "2026-12", f"the mark should have moved: {case.state()['history']}")

    case = Case("last_id never goes back when the history holds nothing new")
    case.write_state(history={"since": now(-60), "last_id": 9})
    case.run()
    expect_equal(case.state()["history"]["last_id"], 9, "last_id")

    case = Case("an album of an artist handled as a whole in the same pass is not asked twice")
    case.first_pass()
    case.tag("genre-_ost", 1)
    path = case.file(1, 10, "1.flac", ["Rock"])
    case.record(1, "trackFileImported", 1, 10)
    case.run()
    case.expect_written(path)
    expect_equal([call for call in fakes.calls if call.startswith("trackfile")], ["trackfile?artistId=1"], "the file lists asked")

    case = Case("an album imported while its artist's handling waits is kept to try again")
    case.tag("genre-_ost", 1)
    case.tag("genre-hip-hop", 1)
    case.write_state(artists={"1": ["genre-_ost"]})
    fresh = case.file(1, 10, "1.flac", ["Rock"], age=5)
    case.record(1, "trackFileImported", 1, 10)
    case.run()
    case.expect_written()
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": 10}], "the albums to try again")
    case.tag("genre-hip-hop")  # removed again: the artist's set is the one recorded
    case.age(fresh, 61)
    case.run()
    case.expect_written(fresh)
    expect_equal(case.genres[fresh], ["Rock", "OST"], "the genres of the imported file")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again, once written")

    case = Case("a file dated in the future by SETTLE_SECONDS or more does not wait")
    case.first_pass()
    case.tag("genre-_ost", 1)
    far = case.file(1, 10, "1.flac", ["Rock"], age=-3600)
    near = case.file(1, 10, "2.flac", ["Rock"], age=-5)
    case.run()
    case.expect_written(far)
    case.expect_logged("1 file(s) written, 0 failed, 1 waiting")

    case = Case("a genre a file cannot hold is not written to it, and is logged once a pass")
    case.first_pass()
    case.tag("genre-80", 1)
    case.tag("genre-_ost", 1)
    case.tag("genre-_cr", 1)
    first = case.file(1, 10, "1.mp3", ["Rock"])
    second = case.file(1, 10, "2.mp3", ["OST"])
    flac = case.file(1, 10, "3.flac", ["Rock"])
    other = case.file(1, 10, "4.flac", ["Pop"])
    case.run()
    case.expect_written(first, flac, other)
    expect_equal(case.genres[first], ["Rock", "OST"], "the genres of the MP3: neither the number nor the reference")
    expect_equal(case.genres[flac], ["Rock", "CR", "OST"], "the genres of the FLAC: the reference, not the number")
    case.expect_logged("80: an MP3 genre frame cannot hold this genre")
    case.expect_logged("CR: an MP3 genre frame cannot hold this genre")
    case.expect_logged("80: a genre number is turned into the genre's name, it is not written to the files that are not MP3")
    case.expect_logged("CR: a genre number", 0)
    case.tag("genre-hip-hop", 1)
    case.run()
    case.expect_logged("80: an MP3 genre frame cannot hold this genre", 2)
    case.expect_logged("80: a genre number is turned into the genre's name", 2)

    case = Case("an answer of Lidarr cut short fails its artist alone")
    case.first_pass()
    case.tag("genre-_ost", 1, 2)
    case.file(1, 10, "1.flac", ["Rock"])
    other = case.file(2, 20, "1.flac", ["Rock"])
    fakes.cut = {"artistId=1"}
    case.run()
    case.expect_written(other)
    case.expect_logged("artist 1: failed")
    expect_equal(case.state()["artists"], {"2": ["genre-_ost"]}, "the artists of the state")

    case = Case("a file modified less than SETTLE_SECONDS ago waits, and is written at the next pass")
    case.first_pass()
    case.tag("genre-_ost", 1)
    settled = case.file(1, 10, "1.flac", ["Rock"], age=61)
    fresh = case.file(1, 10, "2.flac", ["Rock"], age=5)
    log = case.run()
    case.expect_written(settled)
    expect_equal(case.state()["artists"], {}, "the artists of the state, while a file waits")
    case.expect_logged("1 artist(s), 0 album(s): 1 file(s) written, 0 failed, 1 waiting")
    case.age(fresh, 61)
    case.run()
    case.expect_written(settled, fresh)
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"]}, "the artists of the state, once no file waits")

    case = Case("a file of an album that waits keeps the album to try again")
    case.tag("genre-_ost", 1)
    fresh = case.file(1, 10, "1.flac", ["OST"], age=600)
    case.run()
    case.genres[fresh] = ["Rock"]
    case.age(fresh, 5)
    case.record(1, "trackFileRetagged", 1, 10)
    case.run()
    case.expect_written()
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": 10}], "the albums to try again")
    expect_equal(case.state()["history"]["last_id"], 1, "last_id: the mark moves, the album is kept apart")
    case.age(fresh, 61)
    case.run()
    case.expect_written(fresh)
    expect_equal(case.state()["retry_albums"], [], "the albums to try again, once written")

    case = Case("a failing file does not stop the others, keeps its artist out of the state, and is logged once for two identical failures")
    case.first_pass()
    case.tag("genre-_ost", 1)
    first = case.file(1, 10, "1.flac", ["Rock"])
    broken = case.file(1, 10, "2.flac", OSError("Input/output error"))
    unwritable = case.file(1, 10, "3.flac", ["Rock"])
    case.on_write[unwritable] = PermissionError("Permission denied")
    last = case.file(1, 10, "4.flac", ["Rock"])
    case.run()
    case.expect_written(first, last)
    expect_equal(case.state()["artists"], {}, "the artists of the state")
    expect_equal(case.state()["writing"], None, "the file being written, after a write that failed")
    case.expect_logged(f"{broken}: failed")
    case.expect_logged("Input/output error")
    case.expect_logged(f"{unwritable}: failed")
    case.expect_logged("1 artist(s), 0 album(s): 2 file(s) written, 2 failed, 0 waiting")
    case.run()
    case.expect_logged(f"{broken}: failed")
    case.expect_logged("1 artist(s), 0 album(s): 0 file(s) written, 2 failed, 0 waiting")
    case.genres[broken] = OSError("Stale file handle")
    case.run()
    case.expect_logged(f"{broken}: failed", 2)  # another failure of the same file is logged
    case.genres[broken] = ["Rock"]
    del case.on_write[unwritable]
    case.run()
    case.expect_written(first, last, broken, unwritable)
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"]}, "the artists of the state, once nothing fails")

    case = Case("a failing file of an album keeps the album to try again")
    case.tag("genre-_ost", 1)
    good = case.file(1, 10, "1.flac", ["OST"])
    broken = case.file(1, 10, "2.flac", ["OST"])
    case.run()
    case.genres[good] = ["Rock"]
    case.genres[broken] = OSError("Input/output error")
    case.record(1, "trackFileImported", 1, 10)
    case.run()
    case.expect_written(good)
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": 10}], "the albums to try again")
    case.genres[broken] = ["Rock"]
    fakes.history.clear()
    case.run()
    case.expect_written(good, broken)
    expect_equal(case.state()["retry_albums"], [], "the albums to try again, once written")

    case = Case("a path outside MUSIC_DIR fails; a file that is gone fails")
    case.first_pass()
    case.tag("genre-_ost", 1)
    outside = str(case.folder / "elsewhere.flac")
    pathlib.Path(outside).touch()
    case.age(outside, 600)
    case.file(1, 10, "elsewhere.flac", ["Rock"], path=outside)
    climbing = case.file(1, 10, "x", ["Rock"], path=f"{case.music}/../elsewhere.flac")
    gone = case.file(1, 10, "gone.flac", ["Rock"], path=str(case.music / "gone.flac"))
    os.remove(gone)
    sibling = case.file(1, 10, "sibling.flac", ["Rock"], path=str(case.folder / "music2" / "sibling.flac"))
    link = str(case.music / "link.flac")
    os.symlink(outside, link)
    case.file(1, 10, "link.flac", ["Rock"], path=link)
    case.run()
    case.expect_written()
    expect_equal(case.read, [], "the files read")
    case.expect_logged(f"{outside}: failed")
    case.expect_logged(f"{climbing}: failed")
    case.expect_logged(f"{gone}: failed")
    case.expect_logged(f"{sibling}: failed")
    case.expect_logged(f"{link}: failed")
    expect_equal(case.state()["artists"], {}, "the artists of the state")

    case = Case("an unsupported file is skipped, logged once, and not tried again")
    case.first_pass()
    case.tag("genre-_ost", 1)
    wav = case.file(1, 10, "1.wav", genre_tags.Skipped("its type has no genre field handled (WAVE)"))
    flac = case.file(1, 10, "1.flac", ["Rock"])
    case.run()
    case.expect_written(flac)
    case.expect_logged(f"{wav}: skipped, its type has no genre field handled (WAVE)")
    case.expect_logged("1 artist(s), 0 album(s): 1 file(s) written, 0 failed, 0 waiting, 1 skipped")
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"]}, "the artists of the state: a skipped file does not hold its artist")
    case.record(1, "trackFileRetagged", 1, 10)
    case.run()
    case.expect_logged(f"{wav}: skipped")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again")
    log = case.run()
    expect_equal(log, "", "the log of the pass after")

    case = Case("an album answered 404 is dropped")
    case.tag("genre-_ost", 1)
    case.write_state(artists={"1": ["genre-_ost"]}, retry_albums=[{"artistId": 1, "albumId": 77}])
    case.record(1, "trackFileImported", 1, 78)
    log = case.run()
    expect_equal(sorted(call for call in fakes.calls if call.startswith("trackfile")), ["trackfile?albumId=77", "trackfile?albumId=78"], "the file lists asked")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again")
    expect_equal(log, "", "the log")

    case = Case("an album kept to try again is handled though its artist has no genre any more")
    case.write_state(retry_albums=[{"artistId": 1, "albumId": 10}])
    fresh = case.file(1, 10, "1.flac", ["Rock;Pop"], age=5)
    case.run()
    case.expect_written()
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": 10}], "the albums to try again, while its file waits")
    case.age(fresh, 61)
    case.run()
    case.expect_written(fresh)
    expect_equal(case.genres[fresh], ["Rock", "Pop"], "the genres of its file")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again, once written")

    case = Case("an unexpected answer for one album or one artist fails it alone, and the pass goes on")
    case.tag("genre-_ost", 1, 2, 3)
    case.write_state(artists={"1": ["genre-_ost"]})
    case.file(1, 10, "1.flac", ["Rock"])
    case.file(1, 11, "1.flac", ["Rock"])
    fine = case.file(1, 12, "1.flac", ["Rock"])
    case.file(2, 20, "1.flac", ["Rock"])
    other = case.file(3, 30, "1.flac", ["Rock"])
    fakes.trackfiles.append({"id": 99, "artistId": 1, "albumId": 13})  # no path
    for album in (10, 11, 12, 13):
        case.record(album, "trackFileImported", 1, album)
    fakes.broken = {"albumId=10", "artistId=2"}
    fakes.unlisted = {"albumId=11"}
    case.run()
    case.expect_written(other, fine)
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": album} for album in (10, 11, 13)], "the albums to try again")
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"], "3": ["genre-_ost"]}, "the artists of the state")
    expect(case.state()["history"]["last_id"] == 13, "the mark should move: the albums are kept apart")
    for text in ("album 10: failed", "album 11: failed", "album 13: failed", "artist 2: failed"):
        case.expect_logged(text)
    case.run()
    for text in ("album 10: failed", "album 11: failed", "album 13: failed", "artist 2: failed"):
        case.expect_logged(text)

    for mode, text in [("401", "HTTP 401"), ("not json", "not JSON"), ("not a list", "not a list"), ("bad tags", "'artistIds'"), ("bad history", "'id'"), ("down", "Connection refused"), ("no config", "cannot read"), ("wrong key", "HTTP 401")]:
        case = Case(f"Lidarr unexpected ({mode}): nothing written, the state untouched")
        case.tag("genre-_ost", 1)
        path = case.file(1, 10, "1.flac", ["Rock"])
        case.record(1, "trackFileImported", 1, 10)
        for with_state in (False, True):
            if with_state:
                case.write_state(retry_albums=[{"artistId": 1, "albumId": 10}], writing={"path": path, "artistId": 1, "albumId": 10})
                before = case.state_file.read_bytes()
            if mode == "down":
                case.configure(port=closed_port())
            elif mode == "no config":
                (case.folder / "config.xml").unlink(missing_ok=True)
            elif mode == "wrong key":
                (case.folder / "config.xml").write_text("<Config><Port>%d</Port><UrlBase></UrlBase><ApiKey>another-fake-key</ApiKey></Config>" % fakes.lidarr_port)
            else:
                fakes.lidarr_mode = mode
            log = case.run()
            case.expect_written()
            expect_equal(case.read, [], "the files read")
            expect_equal(len(fakes.scans), 0, "the scans asked")
            expect("Lidarr unreachable or unexpected, nothing done" in log and text in log, f"the log should say why ({text}): {log!r}")
            if with_state:
                expect_equal(case.state_file.read_bytes(), before, "the state file")
            else:
                expect(not case.state_file.exists(), "no state file should be written")
            case.passes = case.new_passes()

    case = Case("Lidarr down is logged when it starts and when it ends, not at every pass")
    case.first_pass()
    case.configure(port=closed_port())
    case.run()
    case.run()
    case.run()
    case.expect_logged("Lidarr unreachable or unexpected")
    case.configure()
    log = case.run()
    case.expect_logged("Lidarr answers and the state is read again", log=log)
    log = case.run()
    expect_equal(log, "", "the log of the pass after")

    case = Case("the address of Lidarr: UrlBase of config.xml, or LIDARR_URL")
    case.tag("genre-_ost", 1)
    path = case.file(1, 10, "1.flac", ["Rock"])
    fakes.url_base = "/lidarr"
    case.configure(url_base="/lidarr")
    case.run()
    case.expect_written(path)
    case.genres[path] = ["Rock"]
    case.state_file.unlink()
    case.configure(port=closed_port())
    case.passes = case.new_passes(LIDARR_URL=f"http://127.0.0.1:{fakes.lidarr_port}/lidarr/")
    case.run()
    case.expect_written(path, path)

    for content in ["", "not json", "[]", '{"version": 2, "history": {"since": "2026-01-02T03:04:05Z", "last_id": 0}, "artists": {}, "retry_albums": [], "writing": null}',
                    '{"version": 1, "history": {"since": "yesterday", "last_id": 0}, "artists": {}, "retry_albums": [], "writing": null}',
                    '{"version": 1, "history": {"since": "2026-01-02T03:04:05Z", "last_id": 0}, "artists": {}, "retry_albums": [{"albumId": 1}], "writing": null}',
                    '{"version": 1, "history": {"since": "2026-01-02T03:04:05Z", "last_id": 0}, "artists": {}, "retry_albums": []}',
                    '{"version": 1, "history": {"since": "2026-01-02T03:04:05Z", "last_id": 0}, "artists": {"1": "genre-x"}, "retry_albums": [], "writing": null}',
                    '{"version": 1, "history": {"since": "2026-01-02T03:04:05Z", "last_id": 0}, "artists": {"\\u00b2": []}, "retry_albums": [], "writing": null}']:
        case = Case(f"an unreadable state file: nothing done ({content[-90:] or 'empty'})")
        case.tag("genre-_ost", 1)
        case.file(1, 10, "1.flac", ["Rock"])
        case.state_file.write_text(content)
        case.run()
        case.run()
        case.expect_written()
        expect_equal(fakes.calls, [], "the requests to Lidarr")
        expect_equal(case.state_file.read_text(), content, "the state file")
        case.expect_logged("as the state of the previous passes, nothing done")

    case = Case("a file found as being written is logged as possibly damaged, and its album is tried again")
    case.tag("genre-_ost", 1)
    damaged = case.file(1, 10, "1.flac", ["Rock"])
    sibling = case.file(1, 10, "2.flac", ["Rock"])
    case.file(1, 11, "1.flac", ["Rock"])
    case.write_state(artists={"1": ["genre-_ost"]}, writing={"path": damaged, "artistId": 1, "albumId": 10})
    case.run()
    case.expect_logged(f"{damaged} may be damaged")
    case.expect_written(damaged, sibling)
    expect_equal(case.state()["writing"], None, "the file being written")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again")
    log = case.run()
    expect_equal(log, "", "the log of the pass after")

    case = Case("the file being written is in the state during the write, and only then")
    case.first_pass()
    case.tag("genre-_ost", 1)
    path = case.file(1, 10, "1.flac", ["Rock"])
    seen = []
    case.on_write[path] = lambda: seen.append(case.state()["writing"])
    case.run()
    expect_equal(seen, [{"path": path, "artistId": 1, "albumId": 10}], "the file being written, during the write")
    expect_equal(case.state()["writing"], None, "the file being written, after the write")

    case = Case("a stop between two files ends the pass, leaves the mark, and keeps what was finished")
    case.first_pass()
    case.write_state(history={"since": "2026-01-02T03:04:05Z", "last_id": 3}, retry_albums=[{"artistId": 3, "albumId": 30}])
    case.tag("genre-_ost", 1, 2, 3)
    done = case.file(1, 10, "1.flac", ["Rock"])
    cut = case.file(2, 20, "1.flac", ["Rock"])
    left = case.file(2, 20, "2.flac", ["Rock"])
    later = case.file(3, 30, "1.flac", ["Rock"])
    case.record(4, "trackFileImported", 1, 10)
    case.on_write[cut] = case.passes.stop.set
    case.run()
    case.expect_written(done, cut)
    state = case.state()
    expect_equal(state["history"], {"since": "2026-01-02T03:04:05Z", "last_id": 3}, "the mark")
    expect_equal(state["artists"], {"1": ["genre-_ost"]}, "the artists of the state")
    expect({"artistId": 3, "albumId": 30} in state["retry_albums"], f"the album to try again should be kept: {state['retry_albums']}")
    expect_equal(len(fakes.scans), 1, "the scans asked, after a stop")
    case.expect_logged("2 file(s) written, 0 failed, 0 waiting (stopped before the end)")
    case.passes = case.new_passes()
    case.run()
    case.expect_written(done, cut, left, later)
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"], "2": ["genre-_ost"], "3": ["genre-_ost"]}, "the artists of the state, after the next pass")
    expect_equal(case.state()["history"]["last_id"], 4, "last_id, after the next pass")

    case = Case("the scan is asked once, with a salted token and never the password")
    case.first_pass()
    case.tag("genre-_ost", 1)
    case.file(1, 10, "1.flac", ["Rock"])
    case.file(1, 10, "2.flac", ["Rock"])
    case.run()
    expect_equal(len(fakes.scans), 1, "the scans asked")
    scan = fakes.scans[0] if fakes.scans else {}
    expect_equal({name: scan.get(name) for name in ("u", "v", "c", "f")}, {"u": "fake-user", "v": "1.16.1", "c": "genre-tags", "f": "json"}, "the scan's parameters")
    expect_equal(scan.get("t"), hashlib.md5((PASSWORD + scan.get("s", "")).encode()).hexdigest(), "the token, md5 of the password and the salt")
    expect(len(scan.get("s", "")) >= 12, f"the salt should be long enough: {scan.get('s')}")
    expect(PASSWORD not in json.dumps(scan) and "p" not in scan, f"the password should never be sent: {scan}")
    expect(PASSWORD not in case.log, "the password should never be logged")

    for mode in ("down", "error", "failed", "garbled"):
        case = Case(f"Navidrome {mode}: logged, and nothing else changes")
        case.first_pass()
        case.tag("genre-_ost", 1)
        path = case.file(1, 10, "1.flac", ["Rock"])
        if mode == "down":
            case.passes = case.new_passes(NAVIDROME_URL=f"http://127.0.0.1:{closed_port()}")
        else:
            fakes.navidrome_mode = mode
        case.run()
        case.expect_written(path)
        case.expect_logged("could not ask Navidrome for a scan")
        expect("t=" not in case.log and PASSWORD not in case.log, f"neither the token nor the password should be logged: {case.log}")
        expect_equal(case.state()["artists"], {"1": ["genre-_ost"]}, "the artists of the state")
        log = case.run()
        expect_equal(log, "", "the log of the pass after")

    case = Case("a pass with nothing to do logs nothing")
    case.tag("genre-_ost", 1)
    case.tag("ost", 2)
    case.file(1, 10, "1.flac", ["OST"])
    case.file(2, 20, "1.flac", ["Rock"])
    case.run()
    case.record(1, "trackFileImported", 1, 10)
    case.record(2, "trackFileImported", 2, 20)
    case.run()
    case.run()
    expect_equal(case.log, "", "the log")
    expect_equal(len(fakes.scans), 0, "the scans asked")
    case.expect_written()

    case = Case("cleanup lists the files a catch-up would write, of a tagged and of an untagged artist, one line a file, and writes nothing")
    case.tag("genre-_ost", 1)
    case.write_state(artists={"1": ["genre-_ost"]})
    state = case.state_file.read_bytes()
    joined = case.file(1, 10, "1.mp3", ["Electronic;Metal;Rock", "soundtrack"])
    case.file(1, 10, "2.mp3", ["Rock", "OST"])
    untagged = case.file(2, 20, "1.flac", ["Rock;Pop"])
    case.file(2, 20, "2.flac", ["Rock", "Pop"])
    # A field that would be left with nothing is not written: no line
    case.file(2, 20, "3.flac", [" ; "])
    case.file(2, 20, "4.m4a", [])
    # A file Lidarr may still be writing is one the catch-up will write, later
    fresh = case.file(2, 21, "1.flac", ["Jazz;Rock"], age=5)
    kept = case.file(2, 21, "2.mp3", ["Rock;250"])
    odd = case.file(2, 21, "a\tb\nc.flac", ["Rock\tn\\Roll;Pop\nSoul"])
    wav = case.file(3, 30, "1.wav", genre_tags.Skipped("its type has no genre field handled (WAVE)"))
    broken = case.file(3, 30, "2.flac", OSError("Input/output error"))
    outside = case.file(3, 30, "x", ["Rock;Pop"], path=f"{case.music}/../elsewhere.flac")
    status, lines, errors = case.cleanup()
    expect_equal(status, 0, "the status")
    expect_equal(lines, [
        f"{joined}\tElectronic;Metal;Rock | soundtrack\tElectronic | Metal | Rock | soundtrack | OST\n",
        f"{untagged}\tRock;Pop\tRock | Pop\n",
        f"{fresh}\tJazz;Rock\tJazz | Rock\n",
        f"{kept}\tRock;250\tRock | 250\n",
        odd.replace("\t", "\\t").replace("\n", "\\n") + "\tRock\\tn\\\\Roll;Pop\\nSoul\tRock\\tn\\\\Roll | Pop\\nSoul\n",
    ], "the list")
    expect(all(line.count("\t") == 2 for line in lines), f"each line should have three fields: {lines}")
    case.expect_logged(f"{wav}: skipped, its type has no genre field handled (WAVE)")
    case.expect_logged(f"{broken}: failed: OSError: Input/output error")
    case.expect_logged(f"{outside}: failed: ValueError: not under")
    case.expect_logged(f"{kept}: '250' holds a genre number mutagen does not know, it is kept as it is")
    case.expect_logged("4 artist(s), 12 file(s) read: 5 to write, 1 skipped, 2 failed")
    expect_equal(len(errors.splitlines()), 5, "the lines on stderr")
    case.expect_written()
    expect_equal(case.state_file.read_bytes(), state, "the state file")
    expect(not case.request.exists(), "no request should be left")
    expect_equal(len(fakes.scans), 0, "the scans asked")
    expect_equal([call for call in fakes.calls if not call.startswith("tag/")], ["artist", "trackfile?artistId=1", "trackfile?artistId=2", "trackfile?artistId=3", f"trackfile?artistId={IDLE_ARTIST}"], "the requests to Lidarr, the artists in the order of their identifiers")
    expect_equal(sorted(path.name for path in case.folder.iterdir()), ["config.xml", "elsewhere.flac", "genre-tags.json", "music"], "the files of the folder: the state, the music and the file outside of it, and nothing new")

    case = Case("cleanup with no state lists as well, and leaves none; files already right give an empty list")
    case.tag("genre-_ost", 1)
    path = case.file(1, 10, "1.flac", ["Rock"])
    case.file(2, 20, "1.flac", ["Rock"])
    status, lines, errors = case.cleanup()
    expect_equal((status, lines), (0, [f"{path}\tRock\tRock | OST\n"]), "the status and the list")
    expect(not case.state_file.exists(), "no state should be written")
    case.genres[path] = ["Rock", "OST"]
    status, lines, errors = case.cleanup()
    expect_equal((status, lines), (0, []), "the status and the list, once the files are right")
    case.expect_logged("3 artist(s), 2 file(s) read: 0 to write, 0 skipped, 0 failed", log=errors)

    case = Case("cleanup, Lidarr down: status 1 and no line; an artist whose files Lidarr does not give: the others are listed, status 1")
    case.tag("genre-_ost", 1)
    case.file(1, 10, "1.flac", ["Rock"])
    other = case.file(2, 20, "1.flac", ["Rock;Pop"])
    for mode in ("down", "artist", "not json"):
        if mode == "down":
            case.configure(port=closed_port())
        elif mode == "artist":
            fakes.broken = {"artist"}
        else:
            fakes.lidarr_mode = mode
        status, lines, errors = case.cleanup()
        expect_equal((status, lines), (1, []), f"the status and the list ({mode})")
        expect("Lidarr unreachable or unexpected, nothing listed" in errors, f"stderr should say why ({mode}): {errors!r}")
        case.configure()
        fakes.broken = set()
        fakes.lidarr_mode = "ok"
    fakes.broken = {"artistId=1"}
    status, lines, errors = case.cleanup()
    expect_equal((status, lines), (1, [f"{other}\tRock;Pop\tRock | Pop\n"]), "the status and the list, without the files of one artist")
    case.expect_logged("artist 1: failed: trackfile?artistId=1: HTTP 500", log=errors)
    case.expect_logged("the list is not whole", log=errors)
    case.expect_written()
    expect(not case.state_file.exists() and not case.request.exists(), "neither a state nor a request should be written")

    def ask(case):
        """Leaves the request of a catch-up, as cleanup --write does."""
        case.request.write_text("asked\n")

    def catch_up_calls():
        return [call for call in fakes.calls if call == "artist" or call.startswith("trackfile")]

    case = Case("a request makes the next pass clean the files of tagged and untagged artists, merge the genres of the tagged one, ask one scan and remove the request; a second pass does no catch-up")
    case.tag("genre-_ost", 1)
    case.write_state(artists={"1": ["genre-_ost"]})
    joined = case.file(1, 10, "1.mp3", ["Electronic;Metal;Rock", "soundtrack"])
    bare = case.file(1, 11, "1.flac", ["Rock"])
    right = case.file(1, 11, "2.flac", ["Rock", "OST"])
    untagged = case.file(2, 20, "1.flac", ["Rock;Pop"])
    clean = case.file(2, 20, "2.flac", ["Rock", "Pop"])
    lone = case.file(2, 20, "3.flac", [";"])
    case.file(3, 30, "1.flac", ["Hip Hop/Rap"])
    log = case.run()
    expect_equal((log, case.written, catch_up_calls()), ("", [], []), "with no request: the log, the files written, and no artist asked of Lidarr")
    ask(case)
    status, listed, _ = case.cleanup()
    fakes.calls.clear()
    log = case.run()
    case.expect_written(joined, bare, untagged)
    expect_equal([line.split("\t")[0] for line in listed], case.written, "the files the list gave, against the files written")
    expect_equal(case.genres[joined], ["Electronic", "Metal", "Rock", "soundtrack", "OST"], "the genres of the tagged artist's file")
    expect_equal(case.genres[bare], ["Rock", "OST"], "the genres of a file of the tagged artist that was clean but lacked the artist's genre")
    expect_equal(case.genres[untagged], ["Rock", "Pop"], "the genres of the untagged artist's file")
    expect_equal(case.genres[lone], [";"], "the genres of a file that would be left with none")
    expect_equal(catch_up_calls(), ["artist", "trackfile?artistId=1", "trackfile?artistId=2", "trackfile?artistId=3", f"trackfile?artistId={IDLE_ARTIST}"], "the artists asked, in the order of their identifiers")
    expect_equal([line.split(" ", 1)[1] for line in log.splitlines()], [
        "catch-up: starts, 4 artist(s)",
        "catch-up: Artist 1 (artist 1): 2 file(s) written, 0 failed, 0 waiting",
        "catch-up: Artist 2 (artist 2): 1 file(s) written, 0 failed, 0 waiting",
        "catch-up: done, 4 artist(s), 7 file(s) read: 3 written, 0 failed, 0 waiting",
    ], "the log")
    expect_equal(len(fakes.scans), 1, "the scans asked")
    expect(not case.request.exists(), "the request should be removed")
    expect_equal(case.state()["artists"], {"1": ["genre-_ost"]}, "the artists of the state")
    expect_equal((case.state()["retry_albums"], case.state()["writing"]), ([], None), "the albums to try again and the file being written")
    fakes.calls.clear()
    log = case.run()
    case.expect_written(joined, bare, untagged)
    expect_equal((log, catch_up_calls(), len(fakes.scans)), ("", [], 1), "the pass after: its log, what it asks of Lidarr, the scans asked")
    expect_equal(case.cleanup()[1], [], "the list, after the catch-up")

    case = Case("a catch-up comes after the usual work of its pass, and the first pass ever carries one out too")
    case.tag("genre-_ost", 1)
    tagged = case.file(1, 10, "1.flac", ["Rock;Pop"])
    untagged = case.file(2, 20, "1.flac", ["Rock;Pop"])
    ask(case)
    log = case.run()
    case.expect_written(tagged, untagged)
    expect_equal(catch_up_calls(), ["trackfile?artistId=1", "artist", "trackfile?artistId=1", "trackfile?artistId=2", f"trackfile?artistId={IDLE_ARTIST}"], "the file lists asked")
    expect_equal(case.genres[tagged], ["Rock", "Pop", "OST"], "the genres of the tagged artist's file, written once")
    case.expect_logged("1 artist(s), 0 album(s): 1 file(s) written, 0 failed, 0 waiting")
    case.expect_logged("catch-up: done, 3 artist(s), 2 file(s) read: 1 written, 0 failed, 0 waiting")
    expect_equal(len(fakes.scans), 1, "the scans asked")
    expect(not case.request.exists(), "the request should be removed")

    case = Case("a stop in the middle of a catch-up keeps the request and what was written, and the next pass ends the work without rewriting")
    case.write_state(history={"since": "2026-01-02T03:04:05Z", "last_id": 3})
    done = case.file(1, 10, "1.flac", ["Rock;Pop"])
    cut = case.file(2, 20, "1.flac", ["Rock;Pop"])
    left = case.file(2, 20, "2.flac", ["Rock;Pop"])
    later = case.file(3, 30, "1.flac", ["Rock;Pop"])
    case.on_write[cut] = case.passes.stop.set
    ask(case)
    log = case.run()
    case.expect_written(done, cut)
    expect(case.request.exists(), "the request should be kept")
    expect_equal(case.state()["history"], {"since": "2026-01-02T03:04:05Z", "last_id": 3}, "the mark")
    expect_equal(len(fakes.scans), 1, "the scans asked, after a stop")
    case.expect_logged("catch-up: stopped before the end, it starts again at the next pass: 2 artist(s), 2 file(s) read: 2 written, 0 failed, 0 waiting")
    case.expect_logged("catch-up: done", 0)
    case.passes = case.new_passes()
    del case.on_write[cut]
    case.run()
    case.expect_written(done, cut, left, later)
    case.expect_logged("catch-up: done, 4 artist(s), 4 file(s) read: 2 written, 0 failed, 0 waiting")
    expect(not case.request.exists(), "the request should be removed, once the walk reached its last artist")
    case.request.write_text("asked\n")
    case.passes.stop.set()
    fakes.calls.clear()
    case.run()
    expect_equal(catch_up_calls(), [], "a pass stopped before its catch-up asks Lidarr for no artist")
    expect(case.request.exists(), "the request should be kept by a pass stopped before its catch-up")

    case = Case("a file that fails or waits during a catch-up puts its album in the list to try again, and the request is still removed")
    case.first_pass()
    good = case.file(1, 10, "1.flac", ["Rock;Pop"])
    broken = case.file(1, 10, "2.flac", OSError("Input/output error"))
    unwritable = case.file(1, 11, "1.flac", ["Rock;Pop"])
    case.on_write[unwritable] = PermissionError("Permission denied")
    fresh = case.file(2, 20, "1.flac", ["Rock;Pop"], age=5)
    wav = case.file(2, 21, "1.wav", genre_tags.Skipped("its type has no genre field handled (WAVE)"))
    ask(case)
    case.run()
    case.expect_written(good)
    expect(not case.request.exists(), "the request should be removed")
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": 10}, {"artistId": 1, "albumId": 11}, {"artistId": 2, "albumId": 20}], "the albums to try again")
    expect_equal(case.state()["writing"], None, "the file being written, after a write that failed")
    case.expect_logged(f"{broken}: failed")
    case.expect_logged(f"{unwritable}: failed")
    case.expect_logged(f"{wav}: skipped")
    case.expect_logged("catch-up: Artist 1 (artist 1): 1 file(s) written, 2 failed, 0 waiting")
    case.expect_logged("catch-up: Artist 2 (artist 2): 0 file(s) written, 0 failed, 1 waiting, 1 skipped")
    case.expect_logged("catch-up: done, 3 artist(s), 5 file(s) read: 1 written, 2 failed, 1 waiting, 1 skipped")
    case.genres[broken] = ["Rock;Pop"]
    del case.on_write[unwritable]
    case.age(fresh, 61)
    fakes.calls.clear()
    case.run()
    case.expect_written(good, broken, unwritable, fresh)
    expect_equal(catch_up_calls(), ["trackfile?albumId=10", "trackfile?albumId=11", "trackfile?albumId=20"], "the file lists asked by the pass after: the albums, and no artist")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again, once written")

    case = Case("the file being written is in the state during a write of the catch-up, and only then")
    case.first_pass()
    path = case.file(2, 20, "1.flac", ["Rock;Pop"])
    seen = []
    case.on_write[path] = lambda: seen.append(case.state()["writing"])
    ask(case)
    case.run()
    expect_equal(seen, [{"path": path, "artistId": 2, "albumId": 20}], "the file being written, during the write")
    expect_equal(case.state()["writing"], None, "the file being written, after the write")

    case = Case("Lidarr failing for the artists, or for the files of one of them, keeps the request: the walk is done again at the next pass")
    case.first_pass()
    first = case.file(1, 10, "1.flac", ["Rock;Pop"])
    second = case.file(2, 20, "1.flac", ["Rock;Pop"])
    ask(case)
    fakes.broken = {"artist"}
    case.run()
    case.expect_written()
    expect(case.request.exists(), "the request should be kept when Lidarr does not give its artists")
    case.expect_logged("the catch-up: failed, tried again at the next pass: artist: HTTP 500")
    case.expect_logged("catch-up: starts", 0)
    fakes.broken = {"artistId=1"}
    case.run()
    case.expect_written(second)
    expect(case.request.exists(), "the request should be kept when Lidarr does not give the files of an artist")
    case.expect_logged("artist 1: failed, tried again at the next pass: trackfile?artistId=1: HTTP 500")
    case.expect_logged("catch-up: not done for 1 artist(s) whose files Lidarr did not give, it starts again at the next pass: 3 artist(s), 1 file(s) read: 1 written, 0 failed, 0 waiting")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again")
    fakes.broken = set()
    case.run()
    case.expect_written(second, first)
    case.expect_logged("catch-up: done, 3 artist(s), 2 file(s) read: 1 written, 0 failed, 0 waiting")
    expect(not case.request.exists(), "the request should be removed")

    case = Case("a request removed while its catch-up runs ends it before the next artist")
    case.first_pass()
    first = case.file(1, 10, "1.flac", ["Rock;Pop"])
    second = case.file(1, 10, "2.flac", ["Rock;Pop"])
    other = case.file(2, 20, "1.flac", ["Rock;Pop"])
    case.on_write[first] = case.request.unlink
    ask(case)
    case.run()
    case.expect_written(first, second)
    expect_equal(case.genres[other], ["Rock;Pop"], "the genres of the next artist's file")
    case.expect_logged("catch-up: cancelled, its request is gone: 1 artist(s), 2 file(s) read: 2 written, 0 failed, 0 waiting")
    expect_equal(len(fakes.scans), 1, "the scans asked")
    log = case.run()
    expect_equal(log, "", "the log of the pass after")
    case.expect_written(first, second)

    case = Case("a state that cannot be written at the end of the pass, or before a write, keeps the request of a catch-up: the walk is done again at the next pass")
    case.first_pass()
    broken = case.file(1, 10, "1.flac", OSError("Input/output error"))
    ask(case)
    real_save = genre_tags.save_state

    def full_disk(path, state):
        raise OSError(28, "No space left on device")

    genre_tags.save_state = full_disk
    try:
        case.run()
        case.expect_logged("catch-up: done, 2 artist(s), 1 file(s) read: 0 written, 1 failed, 0 waiting")
        case.expect_logged(f"cannot write {case.state_file}: ")
        expect(case.request.exists(), "the request should be kept when the final save fails")
        expect_equal(case.state()["retry_albums"], [], "the albums to try again, on disk")
        case.genres[broken] = ["Rock;Pop"]
        case.run()
        case.expect_logged(f"cannot write {case.state_file}, the pass ends there")
        expect(case.request.exists(), "the request should be kept when the save before a write fails")
    finally:
        genre_tags.save_state = real_save
    case.genres[broken] = OSError("Input/output error")
    fakes.calls.clear()
    case.run()
    expect_equal(catch_up_calls(), ["artist", "trackfile?artistId=1", f"trackfile?artistId={IDLE_ARTIST}"], "the walk, done again")
    expect_equal(case.state()["retry_albums"], [{"artistId": 1, "albumId": 10}], "the albums to try again, saved")
    expect(not case.request.exists(), "the request should be removed, once the state is saved")

    case = Case("a request the loop cannot remove is said, and nothing else changes")
    case.first_pass()
    path = case.file(1, 10, "1.flac", ["Rock;Pop"])
    case.request.mkdir()
    (case.request / "kept").touch()
    case.run()
    case.expect_written(path)
    case.expect_logged(f"cannot remove {case.request}")
    case.expect_logged("catch-up: done, 2 artist(s), 1 file(s) read: 1 written, 0 failed, 0 waiting")
    expect_equal(case.state()["retry_albums"], [], "the albums to try again")

    def script(case, *arguments, timeout=20, stop_after=None, apart=False, **environment):
        """Runs the script itself, as the container does. Returns its status and its output; with apart, its status, what it wrote on stdout and what it wrote on stderr."""
        process = subprocess.Popen(
            [sys.executable, "-B", str(SCRIPT), *arguments], stdout=subprocess.PIPE, stderr=subprocess.PIPE if apart else subprocess.STDOUT, text=True,
            env={"PATH": os.environ.get("PATH", ""), "LIDARR_CONFIG": str(case.folder / "config.xml"), "MUSIC_DIR": str(case.music), "STATE_FILE": str(case.state_file),
                 "CLEANUP_REQUEST": str(case.request), **environment},
        )
        if stop_after is not None:
            deadline = time.time() + timeout
            while not stop_after() and time.time() < deadline:
                time.sleep(0.05)
            process.send_signal(signal.SIGTERM)
        try:
            output, errors = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            output, errors = process.communicate()
            return ("timeout", output, errors) if apart else ("timeout", output)
        case.log += output + (errors or "")
        return (process.returncode, output, errors) if apart else (process.returncode, output)

    navidrome = {"NAVIDROME_URL": f"http://127.0.0.1:{fakes.navidrome_port}", "NAVIDROME_USER": "fake-user", "NAVIDROME_PASSWORD": PASSWORD}

    case = Case("the script: its usage, the variables it requires")
    expect_equal(script(case, "twice", **navidrome)[0], 2, "the status with a wrong argument")
    expect_equal(script(case, "once", "more", **navidrome)[0], 2, "the status with two arguments")
    for arguments in (("cleanup", "--wrong"), ("cleanup", "--write", "more"), ("once", "--write"), ("loop", "--write"), ("--write",)):
        status, output, errors = script(case, *arguments, apart=True, **navidrome)
        expect_equal((status, output), (2, ""), f"the status and stdout with {' '.join(arguments)}")
        expect("[loop|once|cleanup [--write]]" in errors, f"the usage should be given with {' '.join(arguments)}: {errors!r}")
    expect(not case.request.exists(), "no request should be left")
    expect_equal(fakes.calls, [], "the requests to Lidarr")
    for name in navidrome:
        status, output = script(case, "once", **{other: value for other, value in navidrome.items() if other != name})
        expect(status == 2 and name in output, f"without {name} the script should stop and name it: {status}, {output!r}")
    expect(not case.state_file.exists(), "nothing should have run")

    case = Case("the script, once: one pass, the state written, status 0")
    status, output = script(case, "once", **navidrome)
    expect_equal((status, output), (0, ""), "the status and the output")
    expect(case.state_file.exists(), "the state should be written")
    expect_equal(len([call for call in fakes.calls if call == "tag/detail"]), 1, "the passes run")

    case = Case("the script, loop: a pass after STARTUP_WAIT, then one every INTERVAL; a stop during a wait exits at once, status 0")
    status, output = script(case, "loop", STARTUP_WAIT="0.3", INTERVAL="0.2", stop_after=lambda: fakes.calls.count("tag/detail") >= 3, **navidrome)
    expect_equal((status, output), (0, ""), "the status and the output")
    expect(fakes.calls.count("tag/detail") >= 3, f"several passes should have run: {fakes.calls}")
    fakes.calls.clear()
    started = time.time()
    status, output = script(case, stop_after=lambda: time.time() > started + 0.5, **navidrome)
    expect_equal((status, output), (0, ""), "with no argument, stopped during its first wait: the status and the output")
    expect(time.time() - started < 10, "a stop during the wait before the first pass (60 seconds) should exit at once")
    expect_equal(fakes.calls, [], "the requests to Lidarr before the first pass")

    case = Case("the script, cleanup: the list alone on stdout, the rest on stderr; Lidarr down: status 1 and nothing on stdout")
    status, output, errors = script(case, "cleanup", apart=True, **navidrome)
    expect_equal((status, output), (0, ""), "the status and stdout, with no file to write")
    expect("1 artist(s), 0 file(s) read: 0 to write, 0 skipped, 0 failed" in errors, f"stderr should hold the summary: {errors!r}")
    case.configure(port=closed_port())
    status, output, errors = script(case, "cleanup", apart=True, **navidrome)
    expect_equal((status, output), (1, ""), "the status and stdout, Lidarr down")
    expect("Lidarr unreachable or unexpected, nothing listed" in errors and "Connection refused" in errors, f"stderr should say why: {errors!r}")
    expect(not case.state_file.exists() and not case.request.exists(), "neither a state nor a request should be written")
    expect_equal(len(fakes.scans), 0, "the scans asked")

    case = Case("the script, cleanup --write: leaves the request and nothing else; a second call says it is there and leaves it")
    status, output, errors = script(case, "cleanup", "--write", apart=True, **navidrome)
    expect_equal((status, output), (0, ""), "the status and stdout")
    expect(case.request.is_file(), "the request should be created")
    expect(str(case.request) in errors and "next pass" in errors and "docker logs" in errors, f"stderr should say what happens next: {errors!r}")
    expect_equal(sorted(path.name for path in case.folder.iterdir()), ["config.xml", "genre-tags.cleanup", "music"], "the files of the folder")
    expect_equal((fakes.calls, len(fakes.scans)), ([], 0), "the requests to Lidarr and the scans asked")
    case.age(str(case.request), 600)
    before = (case.request.read_bytes(), case.request.stat().st_mtime)
    status, output, errors = script(case, "cleanup", "--write", apart=True, **navidrome)
    expect_equal((status, output), (0, ""), "the status and stdout of a second call")
    expect("already" in errors, f"stderr should say the request is already there: {errors!r}")
    expect_equal((case.request.read_bytes(), case.request.stat().st_mtime), before, "the request, after a second call")
    status, output, errors = script(case, "cleanup", "--write", apart=True, CLEANUP_REQUEST=str(case.folder / "nowhere" / "genre-tags.cleanup"), **navidrome)
    expect(status == 1 and "nowhere" in errors, f"a request that cannot be left should be said, status 1: {status}, {errors!r}")

    case = Case("cleanup --write, a request created and then not written: it is removed; one that cannot be removed is said, with how to remove it")

    def unwritten(path, *arguments, **options):
        file = open(path, *arguments, **options)

        def write(text):
            raise OSError(28, "No space left on device")

        file.write = write
        return file

    def kept(path):
        raise PermissionError("Permission denied")

    def ask_unwritten():
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            status = genre_tags.request_cleanup(case.passes.settings)
        return status, errors.getvalue()

    real_remove = os.remove
    genre_tags.open = unwritten
    try:
        status, errors = ask_unwritten()
        expect_equal((status, case.request.exists()), (1, False), "the status, and whether a request is left")
        expect("cannot leave the request" in errors and "No space left" in errors, f"stderr should say why: {errors!r}")
        os.remove = kept
        status, errors = ask_unwritten()
        expect_equal((status, case.request.exists()), (1, True), "the status, and whether a request is left, when it cannot be removed")
        expect("may be there" in errors and f"docker exec lidarr rm {case.request}" in errors, f"stderr should say the request may be there and how to remove it: {errors!r}")
    finally:
        os.remove = real_remove
        del genre_tags.open

    case = Case("the script, once: a request left by cleanup --write is carried out and removed")
    script(case, "cleanup", "--write", **navidrome)
    status, output = script(case, "once", **navidrome)
    expect_equal(status, 0, "the status")
    case.expect_logged("catch-up: starts, 1 artist(s)", log=output)
    case.expect_logged("catch-up: done, 1 artist(s), 0 file(s) read: 0 written, 0 failed, 0 waiting", log=output)
    expect(not case.request.exists(), "the request should be removed")

    case = Case("the image: compose.yml.j2 names the version of the Dockerfile's FROM line")
    # The playbook builds homelab-lidarr:<the version of the FROM line>, and the container runs what the image line names
    lidarr = SCRIPT.parent
    built = re.findall(r"^FROM +[^\s:]+:(\S+)", (lidarr / "Dockerfile").read_text(), re.MULTILINE)
    images = re.findall(r"^ +image: *(\S+)", (lidarr / "compose.yml.j2").read_text(), re.MULTILINE)
    expect_equal(len(built), 1, "the FROM lines of the Dockerfile that name a version")
    expect_equal(len(images), 1, "the image lines of compose.yml.j2")
    # Another image on that line is not built here
    # The quotes YAML allows around the value are not part of the image's name
    image = images[0].strip("\"'") if images else ""
    if built and image.startswith("homelab-lidarr"):
        expect_equal(image, f"homelab-lidarr:{built[0]}", "the image line of compose.yml.j2")
finally:
    shutil.rmtree(WORK, ignore_errors=True)

if failures:
    print(f"{failures} failure(s) in {cases} case(s)")
    sys.exit(1)
print(f"OK: genre pass of Lidarr, {cases} cases")
