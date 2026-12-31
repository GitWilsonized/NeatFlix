# Marquee

Renames movies and TV episodes from TMDB, remuxes MKV to MP4 with the tracks you choose, finds subtitles on
OpenSubtitles, and strips junk metadata. Made for Plex and Kodi libraries.

## Setup

```bash
brew install ffmpeg
cd ~/Downloads/Marquee && ./build.sh
```

The first build creates a self-signed certificate called "Local App Signing" in your login keychain and signs with it, so
rebuilds keep the same identity and the Keychain doesn't ask for your password again after each one. If macOS asks
whether `codesign` may use that key, click Always Allow.

Marquee shows up in Finder's **Open With** menu for videos (it never becomes the default player), and you can drop
files or folders on its Dock icon. Opened files are added to the list.

Drag `Marquee.app` to Applications (first launch: right-click > Open), then open **Settings (Cmd+,)**:

- **TMDB:** free API key from themoviedb.org > Settings > API. The v3 key or the read access token both work.
- **OpenSubtitles:** create an API consumer at opensubtitles.com/en/consumers and paste its key. Adding your
  username and password raises the daily download limit. Everything is stored in your Keychain.

## Workflow

1. **Add** files or folders (drop them on the list or press Cmd+O). Samples and trailers are skipped.
2. **Identify:** looks up every file (or just the selected ones) on TMDB. It doesn't search the name literally: it
   strips junk words and site names ("Watch", "Download", "www.site.com"), tries shorter versions of the title and the
   folder names, scores every candidate, and for TV checks that the season/episode exists and that the episode title
   in the file name fits (finding the right S/E by title if the numbers are off). Shows TMDB can't find go through
   TVmaze, and on macOS 26+ Apple Intelligence reads the file name as a last resort (on-device; toggle in Settings). Double-click a row to fix a wrong match
   or season/episode numbers.
3. **Naming tab:** drag attributes into the template, separately for movies and TV. The preview uses the selected file.
4. **Rename:** renames in place. Matching `.srt`, `.sup`, `.nfo` and poster files follow along. **Undo Rename**
   (Option+Cmd+Z) reverts the last batch; repeat it to step further back.
5. **Artwork:** sets the TMDB poster as each file's Finder icon (season poster for episodes), and optionally saves
   a Plex or Kodi image file and a Kodi `.nfo` with the description. The **Info & Art** tab shows the poster and
   description of the selected file.
6. **Find Subtitles:** grabs the best match per file (exact file-hash matches first) and saves `Name.en.srt` beside it.
7. **Convert:** MKV to MP4, a clean MKV, or the same format with new tags and art, with the tracks checked under **Tracks & Clean**.

**Run All** (Shift+Cmd+R) does it all in one go: Identify → Clean Up → Rename → Convert → Artwork, using your
current settings. Subtitles are left out. Files that already have a match (including ones you fixed by hand) keep it,
files that don't match are left untouched, and Stop works between files. Convert runs before Artwork so the Finder
icon, image file and `.nfo` land on the final file.

The **List / Thumbnails** switch in the toolbar swaps the file list for large cards showing each file's Finder icon as
it is now. The icon updates to the poster as soon as Artwork sets it. Click, Cmd-click and Shift-click select;
double-click changes the match.

**Clean Up** moves release junk beside the videos to the Trash: `.txt` and release `.nfo` files, branding images,
links, checksums, `.par2`/`.sfv`, sample clips and Sample/Screens/Proof folders. Videos, subtitles, separate audio tracks,
Kodi `.nfo` files and Plex/Kodi artwork (`Name.jpg`, `Name-poster.jpg`, `poster.jpg`, `fanart.jpg`…) are kept. A folder
is skipped entirely if it's a general folder (Downloads, Desktop, Documents, a drive's root…) or holds any file type
Marquee doesn't recognise, so personal files are never swept up. The button asks first and lists what will go; Run All
does it without asking (toggle in Tracks & Clean).

**Analysis pane** (toolbar button or Option+Cmd+I to show/hide): for one selected file, a full breakdown: container,
size, runtime, bitrate and chapters; video codec/profile, resolution, aspect ratio, frame rate, bit depth, HDR and
scan type; every audio track (language, DTS-HD MA / TrueHD Atmos / E-AC3, channel layout, sample rate, bitrate);
every subtitle track and sidecar file; attachments; and insights such as Apple/Plex Direct Play compatibility, image
subtitles, untagged languages, junk title tags and low bitrate. With several or no files selected it summarises
the list instead (total size and runtime, resolution, codecs, HDR, audio formats, languages, files worth a look).
It refreshes after every convert.

**Logs:** Marquee keeps a running log in `~/Library/Logs/Marquee/Marquee.log`. **Generate Log Report** (toolbar, Shift+Cmd+L,
Actions menu, Settings > Logs, or right-click for just the selected files) writes a report with settings (never keys),
tool versions, every file's tracks and last failure, and recent log lines. If a step fails, right-click the file and
choose **Why Did … Fail?** for a plain-English reason, what to try, and the technical detail.

Toolbar actions apply to the selected rows, or to every file when nothing is selected.

## Naming attributes

Title, Year, (Year), S01E01 (multi-episode aware), 1x01, Season, Episode, Episode Title, Resolution, Video Codec,
HDR, Audio, Source, Edition, `{edition-…}` (Plex editions), `{tmdb-ID}`. Resolution, codec, HDR and audio come
from the file itself via ffprobe, not the old name.

## Convert & clean

- With MP4 output, files that are already MP4/M4V are skipped. Use "Same as source" to re-tag or clean them.
- Video and audio are copied, never re-encoded.
- DTS, TrueHD and PCM in MP4: the original is kept and an E-AC3 5.1 (or AAC stereo) copy is added. If the original
  can't be stored in MP4 at all, the convert retries with only the compatible copy and says so.
- Subtitle files next to the video (`Name.en.srt`, `.ass`, `.vtt`) are embedded as subtitle tracks, with the language
  from the file name and `.forced`/`.sdh` respected. MP4s with subtitle files to embed are processed even when MP4 output
  would otherwise skip them. The files go to the Trash afterwards (toggle in Tracks & Clean).
- Text subtitles (SRT/ASS) become MP4 text subtitles. PGS image subtitles can't go in MP4, so they're saved as
  `.sup` files beside it. VobSub is skipped.
- Strip metadata removes the global title/comment/encoder tags, track names, and MKV attachments. Fonts are kept
  only when ASS subtitles stay in an MKV.
- Embeds the poster as cover art and the TMDB description (MP4 description/synopsis, MKV DESCRIPTION tag).
- **Send MKVs to the Trash after converting** (Tracks & Clean) trashes only `.mkv` sources, once the new file checks out.
- Every output's length is checked against the original before anything is replaced. Originals only ever go to the Trash.
