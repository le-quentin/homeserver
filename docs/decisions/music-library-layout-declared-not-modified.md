# The music library's layout is declared, and never modified, by Ansible

Decided 2026-12-22, with the automatic import of singles (`ansible/playbooks/apps/beets/`).

The layout of `/mnt/media/Musique` (on the NAS, mounted over NFS on apps_vm) is written in `ansible/playbooks/setup_apps_host.yaml`:

- `Albums/`: the albums, Lidarr's root folder;
- `Singles/`: the single tracks, with `Singles/Various Tracks/` where beets files the ones it imports, beside playlist folders made by hand;
- `library/`, holding two relative symlinks, `Albums -> ../Albums/` and `Singles -> ../Singles/`: what Navidrome reads (`ND_MUSICFOLDER=/music/library`), so that it shows both halves as one library and nothing else of `Musique`.

Picard and slskd mount `Musique` whole.

Ansible creates what is missing (the three folders owned by uid and gid 1000, the two links) and never touches what exists: each path is looked at first (`stat`, without following a link), and only a path that does not exist is given to a module that creates it. No owner, mode, link target nor content of an existing path is ever changed, and nothing recurses.

Why declared: the layout was made by hand, and nothing in the repository said that Navidrome's library is two links, nor where the singles go. A host rebuilt from the repository against an empty share gets a library the apps can start on.

Why never modified: the folders hold the whole music collection, on the NAS, outside any backup this repository makes. A module that "ensures" a folder also puts back its owner and mode, and a recursive one walks the whole collection over NFS at each deployment; a link put back to its declared target would silently undo a change made on purpose. A layout that differs from the declared one is the user's to look at, not Ansible's to correct.

Cost accepted: a folder or a link that exists but is wrong (another owner, another target) is left wrong, and no task reports it.
