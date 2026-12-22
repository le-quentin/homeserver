# Telling an album from singles in the Soulseek downloads

Decided 2026-12-22, with the automatic import of singles (`ansible/playbooks/apps/beets/`).

A direct subfolder of `downloads/soulseek` is an album, left for a manual import in Lidarr, when it counts more than 4 audio files; otherwise its tracks are singles, imported by beets. It is also an album when one peer's folder (one username and remote directory) lists more than 4 distinct audio files in slskd, whatever the state of their transfers. The count is the audio files on disk plus the audio files slskd lists for the folder that never arrived (no transfer of that file name succeeded, from any peer). A folder is not judged while slskd has a transfer for it that is not finished, nor while one of its audio files was written less than 2 minutes ago, and nothing is imported at all when slskd cannot be asked.

Why:

- A threshold on the files is the only signal available: slskd files a download under the last segment of its remote folder, whatever was asked for. Accepted: an EP of 4 tracks or fewer goes to the singles.
- Pending transfers must block: an album still downloading holds 3 files at first.
- The files that never arrived must count: an album of 12 where 9 transfers failed leaves 3 files with nothing pending. The transfers that succeeded and whose file is gone must not count in that sum: slskd keeps its history, and singles taken over time from peers' folders of the same name ("Music", "mp3") must keep being imported.
- Per peer: an album that lost files after its download (3 files left of 8 succeeded) would fall under the threshold. Counting every listed file of one peer's folder, whatever its state, keeps it an album, while singles from different peers' folders of the same name are still imported. Accepted: more than 4 singles taken over time from the same peer's same remote folder wait until the transfers are cleared in slskd, or the folder is imported in Lidarr.
- The 2 minutes: slskd's incomplete folder is a local disk and the downloads folder an NFS mount, so a finished file arrives by a copy, not by an atomic rename.

To keep: slskd as a download source inside Lidarr would put the albums Lidarr asks for into the same folder. The threshold and the pending-transfers rule are what keeps the import away from them; `ansible/test/check_singles_import.sh` covers both.
