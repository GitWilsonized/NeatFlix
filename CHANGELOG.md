# NeatFlix Changelog

NeatFlix (formerly Marquee) renames, tidies, remuxes and organizes movies and TV episodes for Plex, Kodi and Jellyfin.
Dates are build dates. "Remux" always means tracks are copied with no re-encode and no quality loss.

---

## 1.4 (December 31, 2026)

### Added
- **Progress bar for the 30-second sample** in the Transcode tab, with percent, time left and a Stop button.
- **Sync Subtitles works on embedded subtitles**: text subtitle tracks already inside the video are read out, lined up with the dialogue, and put back in place of the old track if they were off (same position, language, title and flags; everything else copied, no re-encode). Cmd+Z restores the original.
- **Second opinion on subtitle timing**: when the dialogue match is weaker than usual, the first and second half of the subtitles are each lined up on their own. If both land on the same shift, it's applied instead of being left as "sync not verified" (fixes downloaded subtitles that were embedded ~10 s early).

### Changed
- **Settings tidy-up.** Tabs hold what you change per batch; Settings holds what you set once.
  - Subtitles tab: "Fetch missing subtitles" is now one picker (Off / Ask me first / Download without asking) instead of a toggle and a separate "Before downloading" picker. Off means nothing is downloaded automatically, including text versions of picture subtitles.
  - "Embed subtitle files" and "Trash them once embedded" are one switch: embedded then trashed, or left alone.
  - Moved to Settings > Subtitles: one subtitle per language, automatic timing fix, ad removal, and the picture-subtitle steps. The OpenSubtitles account lives only in Settings.
  - Moved to Settings > General > Performance: transcode encoder, hardware decoding and faster encoding. "Transcode two at once" only shows on Macs with two video encoders (Max/Ultra).
  - Moved to Settings > Library: the Leftovers options. The Logs tab is folded into General, which also shows the total space freed.
  - Files tab (was File Management) has one Extras section: sort, remux to MP4, and what happens to extras left behind.
  - The watch folder's piece-by-piece check is now called the checksum-file check. Ad removal's built-in list is summarised instead of listed.
- The source code, package and app executable are now named NeatFlix too. Settings, saved keys, logs and the bundle ID keep their original internal names, so nothing needs setting up again. Exported settings files from older versions still import.
- Header is tidier: the "space freed" chip is gone, and the OpenSubtitles "downloads left today" chip moved to the Subtitles tab next to Languages to Fetch (click it to refresh).

### Fixed
- Downloaded subtitles that were found to be off by several seconds were embedded unshifted when the dialogue match was weaker than usual (the new second opinion catches these).

## 1.3 (December 20–28, 2026)

### Added
- **Transcode tab**: re-encode with Apple's hardware encoder (HEVC/H.264, or x265/x264 if installed) to a finished file size you choose. Shows the expected size range (±5%) and a quality meter, runs a 30-second test sample first, and throws away the result if it would be bigger than the original. You can downscale (aspect ratio is never changed), keep HDR or convert to SDR, convert lossless audio only, and keep Atmos.
- **Faster transcodes**: hardware decoding and scaling, auto-retry without the GPU if it fails, Crop Black Bars (⌃⌘B), and fps, speed and time left shown in the status.
- **File Management tab**: all tidy, move and trash options in one place, with separate **After Remux** and **After Transcode** sections.
- **Space saved** chip in the header (this session and all time). Run All preview shows how much space it will free.
- **Resume**: an interrupted batch is offered again at the next launch.
- **Quit guard**: quitting during a job asks whether to quit when finished, stop now, or keep working.
- **Batch time left** in the status bar and the menu bar.
- **Built-in self-test** that runs after every build.
- **Player presets** for Plex, Kodi, Jellyfin and Universal in the toolbar. Exactly one preset is highlighted (the last one clicked), with "(edited)" once you change a setting.
- **Untagged audio** is tagged with the film's original language (from TMDB) when the file has a single audio track.
- **Choose Poster…** (⌥⌘P): pick any TMDB poster by language, **Use My Own Image…**, **Fix It on TMDB**, and **Back to TMDB's Default**.
- **Subtitle downloads embed themselves**: manual downloads and Find Subtitles are embedded and the .srt is trashed straight away, replacing that language's old track.
- **Forced subtitles that aren't flagged** are recognised (a "Forced" name, or very few lines for the runtime). They're kept as forced next to the full subtitle, and that language still counts as missing.
- **List view columns**: right-click a column header to show or hide columns. New **Original Name** column (the name before any rename), plus optional Match, Type, Year, Size, Length, Resolution, Video, Audio, Subtitles, Format and Folder columns. Order and widths are remembered.
- **Checksum-file check** for the watch folder: matches each download to its checksum file and checks every piece, so only complete downloads are picked up, plus an optional strict mode ("Only pick up downloads that have a checksum file").
- **OpenSubtitles downloads left** is shown from launch. Click the chip to refresh it.

### Changed
- "Convert" is now **Remux** everywhere ("Remux (No Re-encode)" in Actions), with a green "No re-encode, no quality loss" badge. Transcode has an orange badge.
- Inspector tabs: **Info & Art | Naming | Subtitles | Remux | Transcode | File Management**.
- **Subtitles tab reorganized**:
  - Languages to Keep (now with an "All languages" chip; your list comes back when you switch All off).
  - Languages to Fetch ("Fetch subtitles only when a file doesn't already have them", Same as Keep, Before downloading).
  - Subtitle Files.
  - Picture Subtitles (numbered in the order they're tried).
  - Carry Over.
  - Search.
- OpenSubtitles downloads are **never spent automatically**. NeatFlix asks once per batch (or follows your Ask / Without asking / Never setting). The watch folder never downloads when set to ask.
- Remux progress covers MP4's final pass. The label switches from "Remuxing (copying tracks)" to "Remuxing (optimizing MP4)" and uses real disk-write progress.
- Notifications moved to General, and Apple Intelligence matching to Naming. Undo and Log were removed from the toolbar.
- Transcode size is the finished file size only (the per-hour sizing option was removed).
- Text versions of picture subtitles are only downloaded for languages in **Languages to Fetch**. The download prompt says why each file needs one.
- File Management > **Extras when films go flat**: hide them from Kodi (.nomedia, default), leave them, or trash them, plus a button to apply it to films already in the library. Stops Kodi scanning "Trailer" as a movie.
- File Management > **Leftovers**: switches for the leftover sweep and the broken-copy cleanup below.
- Release folders are tidied once every video in them has gone to the library: leftover subtitle files, junk and art go to the Trash. Folders holding a failed file are left alone.
- The watch folder sweeps out release folders that only hold leftovers or empty placeholder files a download app recreated (untouched for 6 hours).
- When a download finishes in full in a "Name-1" folder, the broken earlier copy in "Name" goes to the Trash.
- **Unknown language** in Carry Over can be unticked. Untagged subtitles, inside the file or beside it, follow that tick.

### Fixed
- Beach ball at 50–65% during remux on a busy USB drive.
- Progress bar stuck at 97–99%.
- Crash when pressing Delete on the list.
- The watch folder's end-of-file check could keep ffmpeg running at full CPU after quitting. Every ffmpeg job now stops on quit, and leftovers are cleaned up at launch.
- The watch folder picked up unfinished downloads when its end-of-file check timed out or a renamed partial file stopped changing.
- Run All cleanup could trash the checksum folder or tidy the watch folder itself. Both are now protected.
- Loose .sup files beside a video were carried into the library.
- The "Check Now" button skipped the finished-download checks.
- Subtitle sync message wrongly blamed "too little dialogue".
- **Support NeatFlix…** in the NeatFlix menu, a Ko-fi link in the About window, and a Support button in Settings > General (ko-fi.com/wilsonized).
- TV episodes with a real episode marker (S01E02, 10x08) are never matched as a film. Air dates in the name ("2008.06.22", "12.02.2008") find the right episode, a "(auto)" prefix and dates are left out of the title, and when TMDB only has "Episode 9" the name in the file ("[24hr enduro]") is used instead. If TMDB doesn't list the episode at all, the show is kept with the file's numbering.
- Episodes named with only an episode number ("Planet Earth E04") were matched as a film. They're now read as episodes, with the season taken from a Season N folder, and a sequel series in a pack's Season 2 folder (Planet Earth II) is matched as that show's season 1.
- Watch folder seemed stuck on "checking against checksum file": a finished film waited behind slow re-checks of broken files. Now the first file that passes is processed right away, failed checks are remembered across launches (re-checked only if the file changes), and the checksum check shows a percentage.
- Subtitles in per-episode Subs folders (TV packs) were missed when the episode names didn't match the folder names exactly.
- Inspector tab names wrapped onto two lines when the pane was narrow.
- The download prompt said a file had no subtitle when it only lacked one language.

### Removed
- Simple/Advanced mode.

---

## 1.2 (December 19, 2026)

### Added
- **Text subtitles win everywhere**: one subtitle per language (text over PGS over VobSub, non-SDH preferred), picture subtitles swapped for text versions, OCR only as a fallback, and unreadable picture subtitles left out so the original can be trashed.
- **Subtitle language detection** for files with no language in the name.
- **Watch folder settings**: check interval, quiet time, minimum size, open-for-writing check, .sfv checksums, end-of-file check, Run All or Add only, and Forget Processed Downloads.
- **Needs attention** system: an Issues column, card badges, an Info-tab card and a filterable stat card.
- **Retry** for failed remuxes, with one-click fixes (use MKV, drop picture subtitles, and more).
- **Setup Assistant**, one-click ffmpeg install, Export/Import settings, and a universal (Apple Silicon + Intel) build with a DMG option.
- Chip-style language fields with suggestions.

### Changed
- Renamed the app to **NeatFlix** (internal ID and folders stay "Marquee").
- Subtitles are embedded and their files trashed, never carried into the library.
- Conflicting toggles untick each other.

### Fixed
- Cmd-click and Shift-click selection in the list and grid.
- Sidecar subtitle ticks are kept through renames and moves.
- Remux length check no longer fails when dropped tracks run longer than the video.

---

## 1.1 (December 18–19, 2026)

### Added
- **Dark dashboard redesign** with stat cards and a match ring.
- **Analysis pane** (⌥⌘I) with per-file breakdown, library summary and insights.
- **Run All preview**, **duplicate check** against the library (Keep Better / Both / Skip), and **Plex/Jellyfin rescan**.
- **Organize into Folders**, **Rename Folder**, **Move to Library** (with cross-drive copy progress and conflict handling), and **Move Up Out of Folder**.
- **Multi-level Undo** (30 steps, Edit > Undo History), saved between launches.
- **Watch folder** with automatic Run All, **Extras sorting**, **multi-version naming**, **episode gap finder**, **parallel remux** on different drives, drag-out, and menu bar progress.
- **Subtitles**: auto-embed sidecars, ad removal, PGS OCR, OpenSubtitles search and release ranking, audio-based auto-sync, Embed Subtitles (⌥⌘S) and Sync Subtitles (⌃⌘S).
- **Search, filter and sort** above the list, finish notifications, default audio picker, and drop commentary.
- **Presets** (6 toolbar slots).
- **Smart matching**: junk-word cleanup, folder context, episode-title checks, a TVmaze fallback, and Apple Intelligence guesses on macOS 26.
- Finder **Open With** support, a thumbnail size slider, and a log with reports (⇧⌘L).

---

## 1.0 (December 17, 2026)

### Added
- TMDB matching and Plex-style renaming in place.
- ffmpeg remux to MP4/MKV with DTS/TrueHD kept plus a compatible E-AC3 copy.
- OpenSubtitles downloads.
- Run All (Identify, Rename, Remux, Artwork).
- Finder icon artwork, poster and description embedded in the file.
- List and Thumbnails views.
- Clean Up (release junk to the Trash).
- Keychain storage for keys, with self-signed signing so it stops asking after rebuilds.
