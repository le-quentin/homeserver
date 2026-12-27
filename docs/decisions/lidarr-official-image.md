# Lidarr on the official image

Decided 2026-12-27.

Lidarr runs `lscr.io/linuxserver/lidarr:3.1.6.5079-ls54`, the official stable release in the LinuxServer image, pinned by its version as every image of the repository is.

Since the genre pass (2026-12-27), Lidarr's container runs an image derived from that one, `homelab-lidarr:3.1.6.5079-ls54` (the official image plus `py3-mutagen`, built on the host): `docs/decisions/lidarr-genres-from-artist-tags.md`. What is decided here holds for the image it is built from.

Why the fork was there: in 2025 Lidarr's metadata server broke, and `blampe/lidarr:lidarr-plugins-2.13.1.4678` was taken as a quick fix: the LinuxServer image of Lidarr's old `plugins` branch plus an nginx proxy that sent the metadata queries to `api.musicinfo.pro`. It was never updated, and searching for and adding an artist stopped working there.

Why it is no longer needed: 3.1.6.5079 is the first stable release with plugin support, and the LinuxServer image is the one the fork is built on (same `PUID`/`PGID`, same `/config` layout).

Why not the 4.0 pre-releases: they move to .NET 10, and nothing read says what that does to plugins.

The migration: the new image migrates Lidarr's database one way. It is done by the user, directly on the main instance, not rehearsed on another instance on the host. The way back is ready first: a fresh restic backup made on demand, whose snapshot is restored by its identifier (`docs/decisions/restore-a-named-snapshot.md`), after the previous image is put back; and a backup zip made by Lidarr itself as the second net, since the restic backup leaves `Backups` out. The procedure, its checks and the way back are in `ansible/playbooks/apps/lidarr/README.md`. Whether a database of the old `plugins` branch migrates is said by no official page: it was rehearsed once, on a fresh database, in throwaway containers; the result is in that README, and it does not prove the real database migrates.

`lidarr-plugins`, a second instance on the same fork, is removed from the repository, and from the host by a one-off play (`ansible/playbooks/lidarr_plugins.yaml`). Its Docker volume, `lidarr-plugins-config`, is kept, for the user to delete by hand: this is why the play is not the role's removal, which deletes the volumes. The play leaves the fork's image on the host too: the way back needs it.

The metadata server: Lidarr uses the official one again. The Tubifarry plugin is kept through the migration as a safety net only: it can point Lidarr at `api.musicinfo.pro` if the official server fails, a setting made in the UI, with nothing of it in the repository. It can be uninstalled once adding an artist works on the official server, unless its other features are used.

What the next step needs kept: plugin support in Lidarr, and its `plugins/` folder in the backup of the `config` volume. The next step is slskd as a download source inside Lidarr, through a plugin that is not chosen yet.
