# NeatFlix

A Mac app that gets movies and TV episodes ready for Plex, Kodi, Jellyfin or any player: it identifies each file on
TMDB, renames it, remuxes it to a clean MP4 or MKV with only the tracks you want, embeds subtitles and artwork, and
files it into your library.

"Remux" always means the tracks are copied as they are: no re-encode, no quality loss. Re-encoding only happens in
the separate Transcode step, and only when you turn it on.

## What it does

- **Identify and rename:** smart TMDB matching (junk words stripped, folder names and episode titles used as clues,
  air-date episodes, TVmaze fallback, optional on-device Apple Intelligence). Drag-and-drop naming templates for
  movies and TV.
- **Remux:** keep the audio and subtitle languages you choose, set the default track, drop commentary, add an
  Apple TV-friendly audio copy for DTS/TrueHD, clean junk metadata, keep chapters. Every output's length is checked
  before the original is touched.
- **Subtitles:** embed subtitle files, keep one per language, fix timing automatically by listening to the
  dialogue (also for subtitles already inside the file), remove ads and credits, turn Blu-ray picture subtitles into
  text with on-device OCR, and fetch missing ones from OpenSubtitles (never without your say-so).
- **Transcode (optional):** Apple hardware HEVC/H.264 to a finished file size you choose, HDR kept or converted,
  black bars cropped, aspect ratio never changed, with a 30-second sample to check quality first.
- **Artwork and info:** poster as the Finder icon, cover art and description inside the file, `.nfo` for
  Kodi/Jellyfin, choose any TMDB poster or your own image.
- **Library:** organize into `Title (Year)/` and `Show (Year)/Season 01/`, move into your Movies and TV folders
  (across drives, with live progress), handle duplicates and multiple versions, sort extras, and ask Plex or Jellyfin
  to rescan.
- **Run All:** every step in order with a preview first. A watch folder can process new files on its own.
- **Safe by default:** everything removed goes to the Trash, multi-level Undo (Cmd+Z), a running log, and
  "Why did it fail?" explanations with one-click fixes.

## Requirements

- macOS 13 or later (Apple Intelligence matching needs macOS 26 on Apple silicon)
- Xcode Command Line Tools (`xcode-select --install`) to build
- ffmpeg: the Setup Assistant installs a standalone copy in one click, or use `brew install ffmpeg`
- A free TMDB API key (themoviedb.org > Settings > API)
- Optional: an OpenSubtitles.com API key and account for subtitle downloads

## Build

```bash
git clone https://github.com/GitWilsonized/NeatFlix.git
cd NeatFlix && ./build.sh
```

`build.sh` compiles a release build, signs it with a self-signed "Local App Signing" certificate it creates in your
login keychain (so rebuilds keep the same identity and the Keychain stops asking), runs a quick self-test and
installs the app in /Applications.

- `./build.sh --no-install` builds without touching /Applications
- `./build.sh --dmg` also makes a drag-to-Applications disk image

On first launch the Setup Assistant walks through the API keys, ffmpeg and your library folders. Keys and passwords
are stored in your Keychain and never leave your Mac except to talk to TMDB and OpenSubtitles.

## Please use it responsibly

NeatFlix is for organizing media you own or have the right to use. It doesn't download video.

## Credits

This product uses the TMDB API but is not endorsed or certified by TMDB. Subtitles from OpenSubtitles.com.
Remuxing and transcoding by FFmpeg (ffmpeg.org), used as a separate program under the LGPL/GPL.

## Support

NeatFlix is free. If it saves you time, you can buy me a coffee on [Ko-fi](https://ko-fi.com/wilsonized).

## License

Copyright © 2026. All rights reserved. The source is shared for reading and personal builds; please ask before
reusing or redistributing it.
