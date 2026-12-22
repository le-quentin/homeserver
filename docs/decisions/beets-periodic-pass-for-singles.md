# beets, in a periodic pass, to import the singles

Decided 2026-12-22, with the automatic import of singles (`ansible/playbooks/apps/beets/`).

Single tracks downloaded with slskd are imported by beets (singleton mode, quiet, files moved, tagged from MusicBrainz), in a container of its own, by a pass that runs every 15 minutes inside that container.

Why beets, and not the tools already there:

- Lidarr manages albums it monitors: it has no notion of a loose track, and would look for the album of each one.
- Picard is a desktop application behind a web page: it tags well, by hand. It stays the tool for what beets does not file (no sure match, already in the library), and mounts the same downloads folder for that.
- beets imports without anyone, skips what it is not sure of, and holds the tagging rule in a configuration file.

Why a periodic pass, and not an slskd hook:

- A script run by slskd runs inside slskd's container, which has neither beets nor the library.
- A webhook needs an HTTP receiver to write and to run.
- A pass is a loop in the beets container (a custom service of the linuxserver image, no second image), reads slskd's API to know what is still downloading, and catches up by itself after an outage. Cost accepted: up to 15 minutes before a track is filed, and a Navidrome scan asked for after each pass that filed something, since Navidrome scans by itself only once a day and cannot watch files over NFS.
