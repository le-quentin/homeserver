#!/usr/bin/env python3
# Genre tags: writes into the files of an artist, as genres, the artist's Lidarr tags that start with "genre-", and puts right the form of the genres of every file it handles (several genres joined by ";" in one value, genre numbers).
#
# Why: Lidarr's tags are internal labels, never written to files, and Navidrome reads genres from the files only. A genre declared on an artist in Lidarr (a tag) had to be written again by hand in Picard. And Lidarr writes several genres as one value joined by ";", sometimes with ID3v1 genre numbers: Navidrome splits a value at ";" only when the field has no other value, and shows a number as a genre. Every 5 minutes, a pass asks Lidarr which artists carry "genre-..." tags and what was imported or retagged since the previous pass, and writes the genre field of the files concerned, nothing else of them:
# - the rule, from a tag's label to a genre, is mechanical: no genre is known here. The prefix "genre-" is removed, the rest is cut at each "-", an empty word is dropped, a word that starts with "_" loses it and is written in capitals, any other word gets a capital first letter: "genre-_uk-garage" gives "UK Garage". Lidarr stores a label in lower case, hence the "_". The genres of an artist follow the alphabetical order of its labels.
# - the form of the genres of a file is put right first, in every format: each value of its genre field is cut at every ";", each piece trimmed, an empty piece dropped, a piece that is a genre number replaced by the name mutagen has for it (no table here), and of the genres equal whatever the case the first is kept, at its place, with its spelling. "/" and "," are never cut: "Hip Hop/Rap" is one genre. In an MP3 a piece is read as mutagen reads an ID3 genre frame that holds it ("17" and "(17)" are "Rock", "(137)(9)Speed Metal" gives three genres, "CR" is "Cover", "RX" is "Remix"); in the other formats only a piece made of digits is a number ("(Live)" and "CR" stay). A name mutagen gives is read again until it gives itself ("(17)80" is "Rock" and "Folk"), so that what is written is not changed by the next handling. A piece is kept whole, as it is, and logged once a pass, when one of its numbers is not known to mutagen, when its names do not settle within a few readings, or when it holds a line break in an MP3, where mutagen's reading would stop.
# - a genre of the artist is added, never removed: it goes at the end of the genres the file has, except when the file already has it whatever the case: the first such value takes the tag's spelling, at its place, and the others go. A file that is already right is not written.
# - a genre of an artist that the form rule would not leave as it is in a file's format is not written to the files of that format, which is logged once a pass: it would be turned into another genre at the next handling, and added again. In an MP3: "80", "CR", "RX"; in the other formats: a number mutagen knows ("80"). The artist's other genres are written.
# - Lidarr is asked first (GET tag/detail, GET history/since, with the API key of /config/config.xml). When it cannot be reached or answers anything unexpected, the pass does nothing at all and the state is not touched.
# - an artist whose set of "genre-..." labels is not the one last applied to it has all its files handled (GET trackfile?artistId=); the set is recorded only once every file is done. A set that is now empty is recorded and nothing is read: no genre is removed.
# - a history record of an import or a retag (trackFileImported, trackFileRetagged) leads to its album, whose files are all handled (GET trackfile?albumId=), with the genres of its artist or, for an artist that carries no "genre-..." tag, for their form alone. History is asked from the mark of the last complete pass moved back by 10 minutes, and a record is new when its id is above the last one handled: Lidarr dates a record before it inserts it.
# - a file modified less than 60 seconds ago waits for the next pass: Lidarr may still be writing it, and two writers on one file is what damages it. A date 60 seconds or more in the future is no sign of that, and does not wait.
# - a file mutagen does not open, or of a type not handled (handled: FLAC, MP3, M4A, Ogg Vorbis, Opus), is logged once as skipped. So is an MP3 whose tag is neither ID3v2.3 nor ID3v2.4: mutagen saves only these two, and writing it would rewrite the whole tag in another version.
# - an ID3 tag keeps its version, and several genres are separate values of the genre frame in both versions (in v2.3, separated by a null and not joined by "/", which would be read back as one genre). An MP3 is read without mutagen's translation to v2.4, so that a v2.3 tag is saved with the frames it had (TYER stays TYER). An MP3 with no ID3 tag gets a v2.4 tag that holds the genre only. An ID3v1 tag beside the ID3v2 one is neither read nor updated: its 128 bytes are put back after the save, so that it stays byte for byte what it was. An MP3 whose only tag is ID3v1 is skipped. So is one with "TAG" in its last 131 bytes anywhere but at the start of an ID3v1 tag or in "APETAGEX": mutagen would take these bytes for an ID3v1 tag and overwrite them. The genres of an MP3 are read as its frame holds them, not as mutagen names them, so that a number is seen and written as its name.
# - a file that fails is logged, does not stop the others, and keeps its artist out of the state or its album in the list to try again. The file being written is recorded in the state before the write and cleared after it: a pass that finds one says that this file may be damaged (mutagen writes in place) and tries its album again.
# - a stop (TERM, INT) is noticed between two files: the pass ends there, the mark in the history does not move, and what was finished is kept.
# - when at least one file was written, Navidrome is asked for a scan (startScan of the Subsonic API, with a salted token, never the password). A failed request changes nothing else.
# - the catch-up puts right the files Lidarr already has, which a pass reaches only through an import, a retag or a tag: "cleanup" asks Lidarr for its artists (GET artist) and, artist by artist in the order of their identifiers, for their files, and gives on stdout one line a file a catch-up would write, "<path><TAB><genres before><TAB><genres after>", the values of a field joined by " | ", a tab, a line break or a backslash of a path or of a genre shown escaped (\t, \n, \r, \\); it writes nothing, and what else it says (a file skipped or failed, a piece of a genre kept whole, its counts) goes to stderr. Its status is 1 when Lidarr did not answer, for the artists or for the files of one of them. A file modified less than 60 seconds ago is listed: the catch-up writes it once it is settled. "cleanup --write" writes no music file either: it leaves a request, the file /config/genre-tags.cleanup, and exits.
# - a pass that finds the request carries the catch-up out after its usual work: every file of every artist of Lidarr is handled as a tagged artist's is, with the genres of its artist or none, the same guards and the same state, but for the files that usual work just wrote, which are left alone. The loop is thus the only writer of the files and of the state, and a stop of the container waits for the file being written. The album of a file that fails or waits is kept to try again. The request is removed once the walk reached its last artist and the pass saved its state; it is kept, and the walk done again at the next pass (a file already right is read and not written), when a stop came, when Lidarr did not answer for the artists or for the files of one of them, or when the state could not be written. Removing the request cancels the catch-up, before the next artist when it runs.
# The library is never walked: the catch-up too asks Lidarr for its files. The log goes to stderr: one line for a pass that wrote, failed, skipped or left files waiting, one line a failed file when it is not the failure the previous pass logged for it, one line a genre of an artist that a format cannot hold and a piece of a genre kept whole, for a catch-up one line when it starts, one an artist that had a file written, failed, waiting or skipped, and one when it ends, with its counts, nothing for a pass with nothing to do.
#
# Usage: genre-tags.py [loop|once|cleanup [--write]]. Config through the environment, see Settings below.
# Python 3.11 and later, the standard library only; mutagen is imported by read_genres, write_genres, genre_names and what they call alone, so that the rest loads without it.

import datetime
import hashlib
import http.client
import json
import os
import signal
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree

PREFIX = "genre-"
HISTORY_EVENTS = ("trackFileImported", "trackFileRetagged")
# History is asked from the mark moved back by this much
HISTORY_OVERLAP = datetime.timedelta(minutes=10)
DATE_FORMAT = "%Y-%m-%dT%H:%M:%SZ"
TIMEOUT = 30
# The times the names a piece of a genre gives are read again before the piece is taken as one that never settles
NAMING_ROUNDS = 5


def log(message):
    print(f"{datetime.datetime.now(datetime.timezone.utc).strftime(DATE_FORMAT)} {message}", file=sys.stderr, flush=True)


# The rule


def genre_of(label):
    """The genre a tag's label gives, None when it gives none."""
    if not label.startswith(PREFIX):
        return None
    words = []
    for word in label[len(PREFIX):].split("-"):
        word = word[1:].upper() if word.startswith("_") else word[:1].upper() + word[1:]
        if word:
            words.append(word)
    return " ".join(words) or None


def artist_genres(labels):
    """The genres of an artist that carries these labels: in the alphabetical order of the labels, two that give the same genre whatever the case giving one, the first."""
    genres = []
    for label in sorted(labels):
        genre = genre_of(label)
        if genre and genre.casefold() not in [known.casefold() for known in genres]:
            genres.append(genre)
    return genres


def merge(genres, wanted):
    """The genres a file must have, from the ones it has and the ones of its artist."""
    result = list(genres)
    for genre in wanted:
        same = [index for index, value in enumerate(result) if value.casefold() == genre.casefold()]
        if same:
            result[same[0]] = genre
            for index in reversed(same[1:]):
                del result[index]
        else:
            result.append(genre)
    return result


def settled_names(piece, kind):
    """The names of a piece, each read again until it gives itself: what is written is not changed by the next handling. None when a name is not one genre_names can give, or when the names do not settle."""
    names = [piece]
    for _ in range(NAMING_ROUNDS):
        again = []
        for name in names:
            given = genre_names(name, kind)
            if given is None:
                return None
            again.extend(part.strip() for part in given if part.strip())
        if again == names:
            return names
        names = again
    return None


def clean(values, kind, unknown=None):
    """The genres that the values of a file's genre field give, in a file of this kind: each value cut at every ";", a piece trimmed, an empty one dropped, a piece replaced by its names, and of the names equal whatever the case the first kept. A piece that cannot be named to its end is kept as it is, and added to unknown when given."""
    genres = []
    for value in values:
        for piece in value.split(";"):
            piece = piece.strip()
            if not piece:
                continue
            names = settled_names(piece, kind)
            if names is None:
                names = [piece]
                if unknown is not None:
                    unknown.append(piece)
            for name in names:
                if name.casefold() not in [known.casefold() for known in genres]:
                    genres.append(name)
    return genres


# The files: the only part that needs mutagen


class Skipped(Exception):
    """A file left alone: not opened by mutagen, of a type not handled, or with a tag that cannot be saved as it is."""


def _open(path):
    import mutagen
    from mutagen.flac import FLAC
    from mutagen.mp3 import MP3
    from mutagen.mp4 import MP4
    from mutagen.oggopus import OggOpus
    from mutagen.oggvorbis import OggVorbis

    try:
        audio = mutagen.File(path)
        if isinstance(audio, MP3):
            # Read again without the translation to v2.4 (a v2.3 tag is then saved with the frames it had) and without the ID3v1 tag, whose fields mutagen would copy into the ID3v2 one
            audio = MP3(path, translate=False, load_v1=False)
    except mutagen.MutagenError as error:
        # mutagen wraps what the system refuses (a file that is gone, no permission): that is a failure, tried again
        if error.args and isinstance(error.args[0], OSError):
            raise error.args[0]
        raise Skipped(f"mutagen does not open it ({error})")
    if audio is None:
        raise Skipped("mutagen does not open it")
    if isinstance(audio, MP3):
        if _false_id3v1(path):
            raise Skipped("bytes at its end would be taken for an ID3v1 tag and overwritten")
        if audio.tags is None and _id3v1(path) is not None:
            raise Skipped("its only tag is ID3v1: writing it would add an ID3v2 tag")
        if audio.tags is not None and tuple(audio.tags.version[:2]) not in ((2, 3), (2, 4)):
            version = ".".join(str(number) for number in audio.tags.version[:2])
            raise Skipped(f"its tag is ID3v{version}, neither v2.3 nor v2.4: writing it would rewrite the whole tag")
        return audio, "id3"
    if isinstance(audio, (FLAC, OggVorbis, OggOpus)):
        return audio, "vorbis"
    if isinstance(audio, MP4):
        return audio, "mp4"
    raise Skipped(f"its type has no genre field handled ({type(audio).__name__})")


def _id3v1(path):
    """The ID3v1 tag at the end of a file, its 128 bytes, None when there is none."""
    with open(path, "rb") as file:
        if file.seek(0, os.SEEK_END) < 128:
            return None
        file.seek(-128, os.SEEK_END)
        end = file.read(128)
    return end if end.startswith(b"TAG") else None


def _false_id3v1(path):
    """Whether a save by mutagen could take bytes at the end of a file for an ID3v1 tag that is not there."""
    # mutagen's save (v1=1) takes the first "TAG" of the last 131 bytes, wherever it is, except the one of "APETAGEX", accepts a tag that is too short and writes 128 bytes there: the end of the file would be overwritten and lengthened
    with open(path, "rb") as file:
        file.seek(max(file.seek(0, os.SEEK_END) - 131, 0))
        end = file.read()
    at = end.find(b"TAG")
    if at == -1 or at == len(end) - 128:
        return False
    return not (b"APETAGEX" in end and end.index(b"APETAGEX") + b"APETAGEX".index(b"TAG") == at)


def _put_back_id3v1(path, tag):
    """Writes these 128 bytes over the ID3v1 tag a save left at the end of the file."""
    with open(path, "r+b") as file:
        file.seek(-128, os.SEEK_END)
        if file.read(3) != b"TAG":
            raise ValueError("no ID3v1 tag at its end after the save: the one it had is not put back")
        file.seek(-128, os.SEEK_END)
        file.write(tag)


def read_genres(path):
    """The values of the genre field of a file, as the file holds them, and the kind of the file (id3, vorbis, mp4). Raises Skipped for a file to leave alone."""
    audio, kind = _open(path)
    if audio.tags is None:
        return [], kind
    if kind == "id3":
        # The text of the frame, not mutagen's reading of it (genres), which names the numbers: a frame that holds "(17)" must be seen as other than "Rock"
        frame = audio.tags.get("TCON")
        return ([] if frame is None else list(frame.text)), kind
    # A numeric genre atom of an M4A (gnre) is given by mutagen as its name, under the key of the text atom
    return list(audio.tags.get("genre" if kind == "vorbis" else "\xa9gen", [])), kind


def genre_names(piece, kind):
    """The names a piece of a genre value gives in a file of this kind, None when it holds a number mutagen does not know or, in an MP3, a line break."""
    # The (n) prefix and the CR and RX references are notations of ID3: elsewhere only a piece made of digits is a number
    if kind != "id3" and not (piece.isascii() and piece.isdigit()):
        return [piece]
    # mutagen's reading of an ID3 genre stops at a line break: what follows it would be lost
    if "\n" in piece:
        return None
    from mutagen.id3 import TCON

    try:
        names = TCON(encoding=3, text=[piece]).genres
    except ValueError:
        # A digit that is not a decimal one, such as an exponent: mutagen takes it for a number and cannot read it
        return None
    if names == [piece]:
        return names
    if not names or "Unknown" in names:
        return None
    return names


def write_genres(path, genres):
    """Writes the genres of a file, each a value of its own, and nothing else of it."""
    audio, kind = _open(path)
    if audio.tags is None:
        audio.add_tags()
    if kind == "vorbis":
        audio.tags["genre"] = list(genres)
        audio.save()
    elif kind == "mp4":
        audio.tags["\xa9gen"] = list(genres)
        audio.save()
    else:
        from mutagen.id3 import TCON, Encoding

        # The version read, and never v2.4 for "anything that is not v2.3" (a new tag is v2.4)
        version = tuple(audio.tags.version[:2])
        if version not in ((2, 3), (2, 4)):
            raise Skipped("its tag is neither ID3v2.3 nor ID3v2.4")
        frame = audio.tags.get("TCON")
        if frame is None:
            audio.tags.add(TCON(encoding=Encoding.UTF8, text=list(genres)))
        else:
            frame.text = list(genres)
            if frame.encoding == Encoding.LATIN1:
                try:
                    "".join(genres).encode("latin-1")
                except UnicodeEncodeError:
                    frame.encoding = Encoding.UTF8
        # v1=1: no ID3v1 tag is created or removed; mutagen rewrites the one that exists from the ID3v2 frames, hence its bytes put back. v23_sep=None: the values of a v2.3 tag are separated by a null, not joined by "/"
        v1 = _id3v1(path)
        audio.save(v1=1, v2_version=version[1], v23_sep=None)
        if v1 is not None:
            _put_back_id3v1(path, v1)


# Lidarr


class LidarrError(Exception):
    """Lidarr cannot be reached, or its answer is not the expected one."""


class NotFound(LidarrError):
    pass


class Lidarr:
    def __init__(self, config_path, url):
        try:
            root = xml.etree.ElementTree.parse(config_path).getroot()
        except (OSError, xml.etree.ElementTree.ParseError) as error:
            raise LidarrError(f"cannot read {config_path}: {error}")
        self.key = (root.findtext("ApiKey") or "").strip()
        if not self.key:
            raise LidarrError(f"no ApiKey in {config_path}")
        if url:
            self.base = url.rstrip("/")
        else:
            port = (root.findtext("Port") or "").strip()
            if not port.isdigit():
                raise LidarrError(f"no Port in {config_path}")
            url_base = (root.findtext("UrlBase") or "").strip().strip("/")
            self.base = f"http://localhost:{port}" + (f"/{url_base}" if url_base else "")
        # No proxy, whatever the environment says: Lidarr is in the same container
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def get(self, path):
        request = urllib.request.Request(f"{self.base}/api/v1/{path}", headers={"X-Api-Key": self.key})
        try:
            with self.opener.open(request, timeout=TIMEOUT) as answer:
                body = answer.read()
        except urllib.error.HTTPError as error:
            if error.code == 404:
                raise NotFound(f"{path}: HTTP 404")
            raise LidarrError(f"{path}: HTTP {error.code}")
        except (OSError, http.client.HTTPException) as error:
            raise LidarrError(f"{path} at {self.base}: {error}")
        try:
            return json.loads(body)
        except ValueError:
            raise LidarrError(f"{path}: not JSON")

    def get_list(self, path, fields):
        """A list of objects that each have these fields with these types, or LidarrError."""
        answer = self.get(path)
        if not isinstance(answer, list):
            raise LidarrError(f"{path}: not a list")
        for item in answer:
            if not isinstance(item, dict):
                raise LidarrError(f"{path}: an item is not an object")
            for name, kind in fields.items():
                if not _is(item.get(name), kind):
                    raise LidarrError(f"{path}: '{name}' is missing or not the expected type")
        return answer

    def labels_by_artist(self):
        """{artistId: the set of its "genre-..." labels}, for the artists that have one."""
        labels = {}
        for tag in self.get_list("tag/detail", {"id": int, "label": str, "artistIds": list}):
            if not all(_is(artist, int) for artist in tag["artistIds"]):
                raise LidarrError("tag/detail: 'artistIds' is not a list of numbers")
            if tag["label"].startswith(PREFIX):
                for artist in tag["artistIds"]:
                    labels.setdefault(artist, set()).add(tag["label"])
        return labels

    def history_since(self, date):
        path = "history/since?" + urllib.parse.urlencode({"date": date.strftime(DATE_FORMAT)})
        return self.get_list(path, {"id": int, "date": str, "eventType": str, "artistId": int, "albumId": int})

    def artists(self):
        """The artists of Lidarr, in the order of their identifiers."""
        return sorted(self.get_list("artist", {"id": int, "artistName": str}), key=lambda artist: artist["id"])

    def track_files(self, name, identifier):
        return self.get_list(f"trackfile?{name}={identifier}", {"path": str, "albumId": int})


def _is(value, kind):
    # A boolean is not a number here, though it is one for Python
    return isinstance(value, kind) and not (kind is int and isinstance(value, bool))


# The state


class StateError(Exception):
    pass


def load_state(path):
    """The state, None when there is none yet. Raises StateError for a file that is not a state: never guess one."""
    try:
        with open(path, encoding="utf-8") as file:
            state = json.load(file)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise StateError(str(error))

    def album(value):
        return isinstance(value, dict) and _is(value.get("artistId"), int) and _is(value.get("albumId"), int)

    try:
        history = state["history"]
        parse_date(history["since"])
        writing = state["writing"]
        right = (
            state["version"] == 1
            and _is(history["last_id"], int)
            and isinstance(state["artists"], dict)
            and all(
                artist.isascii() and artist.isdigit() and isinstance(labels, list) and all(isinstance(label, str) for label in labels)
                for artist, labels in state["artists"].items()
            )
            and isinstance(state["retry_albums"], list)
            and all(album(value) for value in state["retry_albums"])
            and (writing is None or (album(writing) and isinstance(writing.get("path"), str)))
        )
    except (KeyError, TypeError, ValueError, AttributeError) as error:
        raise StateError(f"not the expected state ({type(error).__name__}: {error})")
    if not right:
        raise StateError("not the expected state")
    return state


def save_state(path, state):
    temporary = f"{path}.tmp"
    with open(temporary, "w", encoding="utf-8") as file:
        json.dump(state, file)
        file.write("\n")
        file.flush()
        os.fsync(file.fileno())
    os.replace(temporary, path)


def parse_date(text):
    return datetime.datetime.strptime(text, DATE_FORMAT).replace(tzinfo=datetime.timezone.utc)


# The pass


class Settings:
    def __init__(self, environment):
        def required(name, what):
            value = environment.get(name, "")
            if not value:
                raise ValueError(f"{name} is required: {what}")
            return value

        self.navidrome_url = required("NAVIDROME_URL", "URL of Navidrome, such as http://navidrome:4533").rstrip("/")
        self.navidrome_user = required("NAVIDROME_USER", "Navidrome account that asks for the scan (an admin one)")
        self.navidrome_password = required("NAVIDROME_PASSWORD", "password of that account")
        self.lidarr_config = environment.get("LIDARR_CONFIG") or "/config/config.xml"
        # Empty: built from config.xml (http://localhost:<Port><UrlBase>)
        self.lidarr_url = environment.get("LIDARR_URL", "")
        self.music_dir = environment.get("MUSIC_DIR") or "/music"
        self.state_file = environment.get("STATE_FILE") or "/config/genre-tags.json"
        # The request of a catch-up: left by "cleanup --write", carried out and removed by a pass
        self.cleanup_request = environment.get("CLEANUP_REQUEST") or "/config/genre-tags.cleanup"
        self.interval = float(environment.get("INTERVAL") or 300)
        # A file modified more recently may still be written by Lidarr
        self.settle_seconds = float(environment.get("SETTLE_SECONDS") or 60)
        # In loop mode, before the first pass: the service starts with the container, before Lidarr answers
        self.startup_wait = float(environment.get("STARTUP_WAIT") or 60)


class StateNotWritten(Exception):
    pass


class GenreTags:
    def __init__(self, settings):
        self.settings = settings
        self.stop = threading.Event()
        # Kept in memory only, to log a thing when it changes and not at every pass: after a restart each is logged once more
        self.trouble = None  # what kept the previous pass from doing anything
        self.failures = {}  # what failed in the previous pass, and how
        self.skipped = set()  # the files already logged as skipped
        self.unheld = set()  # the genres logged in this pass as ones a format cannot hold, each with whether the format is an MP3
        self.unknown = set()  # the genre numbers logged in this pass as ones mutagen does not know
        self.wrote = set()  # the files this pass wrote

    def run_pass(self):
        settings = self.settings
        self.unheld = set()
        self.unknown = set()
        self.wrote = set()
        started = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
        try:
            state = load_state(settings.state_file)
        except StateError as error:
            self.in_trouble(f"cannot read {settings.state_file} as the state of the previous passes, nothing done: {error}")
            return
        first = state is None
        try:
            lidarr = Lidarr(settings.lidarr_config, settings.lidarr_url)
            labels = lidarr.labels_by_artist()
            mark = started if first else parse_date(state["history"]["since"])
            records = lidarr.history_since(mark - HISTORY_OVERLAP)
        except LidarrError as error:
            self.in_trouble(f"Lidarr unreachable or unexpected, nothing done: {error}")
            return
        if self.trouble is not None:
            log("Lidarr answers and the state is read again: the passes resume")
            self.trouble = None

        # From here the state may be written
        highest = max((record["id"] for record in records), default=0)
        if first:
            # No record is handled: what was imported before is reached only through its artist's tags
            state = {"version": 1, "history": {"since": started.strftime(DATE_FORMAT), "last_id": highest}, "artists": {}, "retry_albums": [], "writing": None}
            records = []
        last_id = state["history"]["last_id"]
        genres = {artist: artist_genres(artist_labels) for artist, artist_labels in labels.items()}
        counts = {"artists": 0, "albums": 0, "written": 0, "failed": 0, "waiting": 0, "skipped": 0}
        caught_up = {"artists": 0, "files": 0, "written": 0, "failed": 0, "waiting": 0, "skipped": 0}
        failures = {}
        walked = False  # a catch-up reached its last artist: its request is to be removed

        albums = [(album["artistId"], album["albumId"]) for album in state["retry_albums"]]
        writing = state["writing"]
        if writing is not None:
            log(f"{writing['path']} may be damaged: a pass was stopped while writing it. Its album is tried again")
            albums.append((writing["artistId"], writing["albumId"]))
            state["writing"] = None
        for record in records:
            if record["id"] > last_id and record["eventType"] in HISTORY_EVENTS:
                albums.append((record["artistId"], record["albumId"]))
        albums = list(dict.fromkeys(albums))
        retry = []

        try:
            # Artist-wide: the artists whose set of labels is not the one last applied
            completed = {}  # artist handled in this pass: True when all its files are done
            for artist in sorted(set(labels) | {int(identifier) for identifier in state["artists"]}):
                if self.stop.is_set():
                    break
                current = sorted(labels.get(artist, ()))
                if current == sorted(state["artists"].get(str(artist), [])):
                    continue
                if genres.get(artist):
                    counts["artists"] += 1
                    completed[artist] = self.handle(state, lidarr, "artistId", artist, artist, genres[artist], counts, failures)
                    if not completed[artist]:
                        continue
                if current:
                    state["artists"][str(artist)] = current
                else:
                    state["artists"].pop(str(artist), None)

            # Albums: the ones imported or retagged, and the ones to try again
            for position, (artist, album) in enumerate(albums):
                if self.stop.is_set():
                    retry.extend(albums[position:])
                    break
                if completed.get(artist):
                    continue
                if artist in completed:
                    # Its files were just asked and not all done: the album is kept, the artist's set may be the recorded one again at the next pass
                    retry.append((artist, album))
                    continue
                counts["albums"] += 1
                try:
                    if not self.handle(state, lidarr, "albumId", album, artist, genres.get(artist, []), counts, failures):
                        retry.append((artist, album))
                except NotFound:
                    pass  # an album Lidarr no longer knows is dropped

            # The catch-up, when it is asked: every file of every artist
            if os.path.exists(settings.cleanup_request) and not self.stop.is_set():
                walked = self.catch_up(state, lidarr, genres, caught_up, failures, retry)
        except StateNotWritten as error:
            log(f"cannot write {settings.state_file}, the pass ends there: {error}")
            self.failures = failures
            if counts["written"] or caught_up["written"]:
                self.request_scan()
            return

        stopped = self.stop.is_set()
        self.failures = failures
        if counts["written"] or counts["failed"] or counts["waiting"] or counts["skipped"]:
            log(
                f"{counts['artists']} artist(s), {counts['albums']} album(s): {counts['written']} file(s) written, {counts['failed']} failed, {counts['waiting']} waiting"
                + (f", {counts['skipped']} skipped" if counts["skipped"] else "")
                + (" (stopped before the end)" if stopped else "")
            )
        if counts["written"] or caught_up["written"]:
            self.request_scan()
        state["retry_albums"] = [{"artistId": artist, "albumId": album} for artist, album in dict.fromkeys(retry)]
        if not stopped:
            state["history"] = {"since": started.strftime(DATE_FORMAT), "last_id": max(last_id, highest)}
        try:
            save_state(settings.state_file, state)
        except OSError as error:
            log(f"cannot write {settings.state_file}: {error}")
            return
        # Only now: until the state is saved, the albums the catch-up leaves to try again are in memory alone
        if walked:
            try:
                os.remove(settings.cleanup_request)
            except FileNotFoundError:
                pass
            except OSError as error:
                log(f"cannot remove {settings.cleanup_request}, the catch-up is done again at every pass until it is removed by hand: {error}")

    def in_trouble(self, message):
        if message != self.trouble:
            log(message)
        self.trouble = message

    def fail(self, failures, what, error):
        """Logs a failure, unless the previous pass logged the same for the same thing."""
        message = f"{type(error).__name__}: {error}" if not isinstance(error, LidarrError) else str(error)
        failures[what] = message
        if self.failures.get(what) != message:
            log(f"{what}: failed, tried again at the next pass: {message}")

    def handle(self, state, lidarr, name, identifier, artist, genres, counts, failures):
        """Puts right the form of the genres of every file of an artist or of an album, and adds these genres, the artist's. True when all of them are done: none failed, none waits, and no stop came."""
        try:
            files = lidarr.track_files(name, identifier)
        except NotFound:
            if name == "albumId":
                raise
            self.fail(failures, f"artist {identifier}", LidarrError("Lidarr does not know it (HTTP 404)"))
            return False
        except LidarrError as error:
            self.fail(failures, f"{'artist' if name == 'artistId' else 'album'} {identifier}", error)
            return False
        return self.handle_files(state, files, artist, genres, counts, failures)

    def handle_files(self, state, files, artist, genres, counts, failures, unfinished=None, leave=()):
        """Handles these files of an artist, as handle says. The album of a file that failed or waits is added to unfinished when given. A file whose path is in leave is counted as read, and nothing more."""
        done = True
        for file in files:
            if self.stop.is_set():
                return False
            path = file["path"]
            if "files" in counts:
                counts["files"] += 1
            if path in leave:
                continue
            try:
                outcome = self.handle_file(state, path, genres, artist, file["albumId"])
            except Skipped as reason:
                outcome = "skipped"
                if path not in self.skipped:
                    self.skipped.add(path)
                    log(f"{path}: skipped, {reason}")
            except StateNotWritten:
                raise
            except Exception as error:
                outcome = "failed"
                self.fail(failures, path, error)
            if outcome is not None:
                counts[outcome] += 1
            if outcome in ("failed", "waiting"):
                done = False
                if unfinished is not None:
                    unfinished.append((artist, file["albumId"]))
        return done

    def catch_up(self, state, lidarr, genres, totals, failures, retry):
        """The catch-up a request asks for: handles every file of every artist of Lidarr, with the genres of its artist or none. The albums of the files that failed or wait are added to retry. True when the walk is complete: it reached the last artist and Lidarr gave the files of each, and the request is then to be removed once retry is saved."""
        request = self.settings.cleanup_request
        try:
            artists = lidarr.artists()
        except LidarrError as error:
            self.fail(failures, "the catch-up", error)
            return False
        log(f"catch-up: starts, {len(artists)} artist(s)")

        def tally(counts):
            return f"written, {counts['failed']} failed, {counts['waiting']} waiting" + (f", {counts['skipped']} skipped" if counts["skipped"] else "")

        missed = 0  # the artists whose files Lidarr did not give
        cancelled = False
        for artist in artists:
            if self.stop.is_set():
                break
            # Removing the request is how a catch-up is cancelled
            if not os.path.exists(request):
                cancelled = True
                break
            identifier = artist["id"]
            totals["artists"] += 1
            try:
                files = lidarr.track_files("artistId", identifier)
            except LidarrError as error:
                self.fail(failures, f"artist {identifier}", error)
                missed += 1
                continue
            counts = {"files": 0, "written": 0, "failed": 0, "waiting": 0, "skipped": 0}
            unfinished = []
            try:
                # A file the usual work of this pass wrote is right, and would wait as one just modified
                self.handle_files(state, files, identifier, genres.get(identifier, []), counts, failures, unfinished, leave=self.wrote)
            finally:
                # Also when the state can no longer be written: what was written before counts for the scan
                for name, count in counts.items():
                    totals[name] += count
            retry.extend(unfinished)
            if counts["written"] or counts["failed"] or counts["waiting"] or counts["skipped"]:
                log(f"catch-up: {artist['artistName']} (artist {identifier}): {counts['written']} file(s) {tally(counts)}")

        result = f"{totals['artists']} artist(s), {totals['files']} file(s) read: {totals['written']} {tally(totals)}"
        if cancelled:
            log(f"catch-up: cancelled, its request is gone: {result}")
        elif self.stop.is_set():
            log(f"catch-up: stopped before the end, it starts again at the next pass: {result}")
        elif missed:
            log(f"catch-up: not done for {missed} artist(s) whose files Lidarr did not give, it starts again at the next pass: {result}")
        else:
            log(f"catch-up: done, {result}")
            return True
        return False

    def list_cleanup(self):
        """The list of the files a catch-up would write, on stdout: one line a file, its path, its genres as they are and as they would be written. Writes nothing. Returns the status: 1 when Lidarr did not answer, for the artists or for the files of one of them."""
        settings = self.settings
        self.unheld = set()
        self.unknown = set()
        try:
            lidarr = Lidarr(settings.lidarr_config, settings.lidarr_url)
            genres = {artist: artist_genres(labels) for artist, labels in lidarr.labels_by_artist().items()}
            artists = lidarr.artists()
        except LidarrError as error:
            log(f"Lidarr unreachable or unexpected, nothing listed: {error}")
            return 1
        counts = {"files": 0, "to write": 0, "skipped": 0, "failed": 0}
        missed = 0
        for artist in artists:
            try:
                files = lidarr.track_files("artistId", artist["id"])
            except LidarrError as error:
                log(f"artist {artist['id']}: failed: {error}")
                missed += 1
                continue
            for file in files:
                path = file["path"]
                counts["files"] += 1
                try:
                    self.check_path(path)
                    change = self.change_of(path, genres.get(artist["id"], []))
                except Skipped as reason:
                    counts["skipped"] += 1
                    log(f"{path}: skipped, {reason}")
                except Exception as error:
                    counts["failed"] += 1
                    log(f"{path}: failed: {type(error).__name__}: {error}")
                else:
                    if change is not None:
                        counts["to write"] += 1
                        print("\t".join([shown(path), *(" | ".join(shown(genre) for genre in side) for side in change)]))
        log(
            f"{len(artists)} artist(s), {counts['files']} file(s) read: {counts['to write']} to write, {counts['skipped']} skipped, {counts['failed']} failed"
            + (f"; the list is not whole: Lidarr did not give the files of {missed} artist(s)" if missed else "")
        )
        return 1 if missed else 0

    def check_path(self, path):
        root = os.path.realpath(self.settings.music_dir)
        if not os.path.isabs(path) or os.path.commonpath([os.path.realpath(path), root]) != root:
            raise ValueError(f"not under {self.settings.music_dir}")

    def handle_file(self, state, path, genres, artist, album):
        settings = self.settings
        self.check_path(path)
        if -settings.settle_seconds < time.time() - os.stat(path).st_mtime < settings.settle_seconds:
            return "waiting"
        change = self.change_of(path, genres)
        if change is None:
            return None
        # Recorded before the write, cleared after it: a pass killed in between is seen by the next one
        state["writing"] = {"path": path, "artistId": artist, "albumId": album}
        self.save(state)
        try:
            write_genres(path, change[1])
        finally:
            state["writing"] = None
            self.save(state)
        self.wrote.add(path)
        return "written"

    def change_of(self, path, genres):
        """What a file whose artist has these genres is to be written with: the values of its genre field and the genres it must have, None when it is not to be written."""
        values, kind = read_genres(path)
        unknown = []
        current = clean(values, kind, unknown)
        for piece in unknown:
            if piece not in self.unknown:
                self.unknown.add(piece)
                if "\n" in piece:
                    reason = "holds a line break"
                elif genre_names(piece, kind) is None:
                    reason = "holds a genre number mutagen does not know"
                else:
                    reason = "is read by mutagen as another genre at each reading"
                # repr: a line break in the piece stays on the line
                log(f"{path}: {piece!r} {reason}, it is kept as it is")
        # The genres of the artist that this format holds: those the form rule leaves as they are
        held = []
        for genre in genres:
            if clean([genre], kind) == [genre]:
                held.append(genre)
            elif (genre, kind == "id3") not in self.unheld:
                self.unheld.add((genre, kind == "id3"))
                if kind == "id3":
                    log(f"{genre}: an MP3 genre frame cannot hold this genre, it is not written to MP3 files")
                else:
                    log(f"{genre}: a genre number is turned into the genre's name, it is not written to the files that are not MP3")
        wanted = merge(current, held)
        # A field with nothing left (it held empty pieces only) is left as it is: no genre is not written
        if wanted == values or not wanted:
            return None
        return values, wanted

    def save(self, state):
        try:
            save_state(self.settings.state_file, state)
        except OSError as error:
            raise StateNotWritten(str(error))

    def request_scan(self):
        """Asks Navidrome for a scan (startScan of the Subsonic API). The password is not sent: a token made of its md5 with a random salt is."""
        settings = self.settings
        salt = os.urandom(8).hex()
        token = hashlib.md5((settings.navidrome_password + salt).encode()).hexdigest()
        query = urllib.parse.urlencode({"u": settings.navidrome_user, "t": token, "s": salt, "v": "1.16.1", "c": "genre-tags", "f": "json"})
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(f"{settings.navidrome_url}/rest/startScan?{query}", timeout=TIMEOUT) as answer:
                body = answer.read()
            status = json.loads(body)["subsonic-response"]["status"]
            if status != "ok":
                raise ValueError(f"status {status}: {body[:300]!r}")
        except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError) as error:
            # str() of an HTTPError or URLError holds the code or the reason, never the URL and its token
            log(f"could not ask Navidrome for a scan (its own next scan will catch up): {type(error).__name__}: {error}")

    def loop(self):
        settings = self.settings
        if self.stop.wait(settings.startup_wait):
            return
        while True:
            try:
                self.run_pass()
            except Exception as error:
                log(f"the pass ended on an error: {type(error).__name__}: {error}")
            if self.stop.wait(settings.interval):
                return


def shown(text):
    """A path or a genre as a line of the catch-up's list shows it: on one line, and with no tab."""
    return text.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")


def request_cleanup(settings):
    """Leaves the request of a catch-up, for the loop to carry out. Returns the status."""
    request = settings.cleanup_request
    try:
        file = open(request, "x", encoding="utf-8")
    except FileExistsError:
        print(f"{request} is already there: a catch-up is asked or runs, nothing changed. Follow it in the container's log (docker logs), remove the file to cancel it.", file=sys.stderr)
        return 0
    except OSError as error:
        print(f"cannot leave the request {request}: {error}", file=sys.stderr)
        return 1
    try:
        with file:
            file.write(f"catch-up asked {datetime.datetime.now(datetime.timezone.utc).strftime(DATE_FORMAT)}\n")
    except OSError as error:
        message = f"cannot leave the request {request}: {error}"
        # The file is there, and its presence alone asks for the catch-up
        try:
            os.remove(request)
        except FileNotFoundError:
            pass
        except OSError as removal:
            message += f". It may be there all the same, since it could not be removed ({removal}), and a catch-up would then run: remove it by hand (docker exec lidarr rm {request})"
        print(message, file=sys.stderr)
        return 1
    print(
        f"Catch-up asked ({request}): the loop carries it out at its next pass, within {settings.interval:g} seconds, and writes the files that cleanup lists. "
        "Follow it in the container's log (docker logs), from 'catch-up: starts' to 'catch-up: done'. Remove the file to cancel it.",
        file=sys.stderr,
    )
    return 0


def main(arguments):
    mode = arguments[0] if arguments else "loop"
    options = arguments[1:]
    if mode not in ("loop", "once", "cleanup") or options not in ([], ["--write"]) or (options and mode != "cleanup"):
        print(f"Usage: {sys.argv[0]} [loop|once|cleanup [--write]]", file=sys.stderr)
        return 2
    try:
        settings = Settings(os.environ)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 2
    if mode == "cleanup":
        # No handler of a stop: neither writes a music file, and the list is to be interrupted as any command
        if options:
            return request_cleanup(settings)
        # A character the output cannot encode is shown escaped, and does not end the list
        sys.stdout.reconfigure(errors="backslashreplace")
        return GenreTags(settings).list_cleanup()
    passes = GenreTags(settings)
    for number in (signal.SIGTERM, signal.SIGINT):
        signal.signal(number, lambda *_: passes.stop.set())
    if mode == "once":
        passes.run_pass()
    else:
        passes.loop()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
