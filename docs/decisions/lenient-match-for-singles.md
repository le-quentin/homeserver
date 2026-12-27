# A lenient match for the singles

Decided 2026-12-27, after the first real imports (`ansible/playbooks/apps/beets/config.yaml`).

beets asks MusicBrainz for 40 candidates instead of its default 5 (`musicbrainz.search_limit`), and files a single as soon as the best one reaches 70 % of similarity instead of 96 % (`match.strong_rec_thresh: 0.30` instead of 0.04).

Why:

- A track filed under an imperfect entry is easy to put right in Picard; a track left in the downloads folder has to be found, tagged and moved by hand. A wrong copy is preferred to no copy.
- Five candidates were not enough: MusicBrainz holds several entries of one song (remasters, reissues, live takes), and the one carrying the file's own title was not among the first five. Measured: "New-York avec toi" by Téléphone matched at 92.9 % against a "remasterisé en 2015" entry, while the entry of the exact title, at 100 %, existed.
- The default threshold refused titles written otherwise than in MusicBrainz: "Ça c'est vraiment toi - Remasterisé en 2006" matched "Ça (c'est vraiment toi)" at 78.6 %, on the title alone. Stripping such suffixes before the lookup was considered and left out, to keep the import simple.
- Asking for more candidates is still one request: it does not weigh on MusicBrainz's rate limit.

Accepted: for a single, beets weighs the title 3, the artist 2 and the length 2 (`match.distance_weights`), so at 70 % an entirely different artist passes when the title and the length agree (2/7, 28.6 points). The best candidate wins, so this happens only when MusicBrainz does not hold the recording. Such a track is filed under a wrong artist without a word, and its original tags are replaced: `docker logs beets` shows each match with its percentage.
