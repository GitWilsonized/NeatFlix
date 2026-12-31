#!/bin/bash
# Builds the app (named by APP_NAME below) next to this script.
# Needs Xcode or the Command Line Tools (xcode-select --install). ffmpeg: brew install ffmpeg
set -euo pipefail
cd "$(dirname "$0")"

# Options: --no-install (leave /Applications alone), --dmg (also make a disk image and archive this version)
# --bundle-ffmpeg: experimental, builds ffmpeg into the app (not working yet; users set it up in the Setup Assistant)
# The app's name as people see it (Finder, Dock, menu bar, About, the disk image). Change it here only:
# the bundle ID, settings, saved keys and log folders keep their original internal names, so nothing is lost on a rename.
APP_NAME="NeatFlix"
FILE_NAME=$(echo "$APP_NAME" | tr -cs 'A-Za-z0-9.' '-' | sed 's/-*$//')    # safe version of the name for file names
NO_INSTALL=0; MAKE_DMG=0; BUNDLE_FFMPEG=0; ARCH_NOTE="Runs on Apple Silicon and Intel Macs."
for arg in "$@"; do
    case "$arg" in
        --no-install) NO_INSTALL=1 ;;
        --dmg) MAKE_DMG=1 ;;
        --bundle-ffmpeg) MAKE_DMG=1; BUNDLE_FFMPEG=1 ;;   # experimental, not working yet
        *) echo "Unknown option: $arg (use --no-install, --dmg)"; exit 1 ;;
    esac
done

# A build cache made in another folder (e.g. before the project moved) can't be reused, so start fresh if it fails
if ! swift build -c release; then
    echo "Build failed; clearing the build cache and trying once more…"
    rm -rf .build
    swift build -c release
fi
BIN=".build/release/NeatFlix"

# --dmg builds for both Apple Silicon and Intel Macs so any tester can run it (falls back to this Mac's type if that fails)
if [ "$MAKE_DMG" = 1 ]; then
    echo "Building a universal binary (Apple Silicon + Intel) for the disk image…"
    # Each architecture is built on its own and joined with lipo (the one-step --arch arm64 --arch x86_64
    # build needs the full Xcode app; this works with just the Command Line Tools)
    UNI_LOG=".build/universal.log"
    mkdir -p .build
    if swift build -c release --arch arm64 > "$UNI_LOG" 2>&1 \
       && swift build -c release --arch x86_64 >> "$UNI_LOG" 2>&1 \
       && ARM_BIN=$(swift build -c release --arch arm64 --show-bin-path)/NeatFlix \
       && X86_BIN=$(swift build -c release --arch x86_64 --show-bin-path)/NeatFlix \
       && lipo -create "$ARM_BIN" "$X86_BIN" -output .build/NeatFlix-universal >> "$UNI_LOG" 2>&1; then
        BIN=".build/NeatFlix-universal"
        echo "Universal build OK ($(lipo -archs "$BIN"))."
    else
        echo "Universal build failed; the disk image will only run on $(uname -m) Macs."
        echo "Last lines of $UNI_LOG:"
        tail -n 15 "$UNI_LOG" | sed 's/^/    /'
        if [ "$(uname -m)" = "arm64" ]; then ARCH_NOTE="This build runs on Apple Silicon Macs (M1 or later) only, not Intel Macs."; fi
    fi
fi

APP="$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NeatFlix"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>NeatFlix</string>
    <key>CFBundleIdentifier</key><string>com.steveo.marquee</string>
    <key>CFBundleName</key><string>NeatFlix</string>
    <key>CFBundleDisplayName</key><string>NeatFlix</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.4</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <!-- Lets the app appear in Finder's "Open With" for videos (as an alternate, never the default player)
         and accept files or folders dropped on its Dock icon -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Video</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.movie</string>
                <string>public.video</string>
                <string>public.mpeg-4</string>
                <string>com.apple.m4v-video</string>
                <string>com.apple.quicktime-movie</string>
                <string>public.avi</string>
                <string>public.mpeg</string>
                <string>public.mpeg-2-video</string>
                <string>public.mpeg-2-transport-stream</string>
                <string>org.matroska.mkv</string>
                <string>org.webmproject.webm</string>
                <string>com.microsoft.windows-media-wmv</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>None</string>
            <key>LSItemContentTypes</key>
            <array><string>public.folder</string></array>
        </dict>
    </array>
    <!-- macOS has no built-in type for MKV/WebM, so declare them in case no other app (VLC, IINA…) has -->
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>org.matroska.mkv</string>
            <key>UTTypeDescription</key><string>Matroska Video</string>
            <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>mkv</string></array>
                <key>public.mime-type</key><array><string>video/x-matroska</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>org.webmproject.webm</string>
            <key>UTTypeDescription</key><string>WebM Video</string>
            <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>webm</string></array>
                <key>public.mime-type</key><array><string>video/webm</string></array>
            </dict>
        </dict>
    </array>
    <key>NSDesktopFolderUsageDescription</key><string>Rename and convert videos on your Desktop.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>Rename and convert videos in Documents.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Rename and convert videos in Downloads.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>Rename and convert videos on external drives.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>Rename and convert videos on network shares.</string>
    <key>NSLocalNetworkUsageDescription</key><string>Tell your Plex or Jellyfin server to scan new files after they're moved into your library.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key><true/>
    </dict>
</dict>
</plist>
PLIST

# Build number = build date and time, shown in About and in log reports, so a report says exactly which build made it
BUILD_NO=$(date +%Y%m%d.%H%M)
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NO" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" -c "Set :CFBundleDisplayName $APP_NAME" "$APP/Contents/Info.plist"
echo "$APP_NAME 1.4 (build $BUILD_NO)"

# --dmg: put ffmpeg and ffprobe inside the app (Contents/Helpers) so there's nothing to install.
# They're compiled once from the official ffmpeg.org source as an LGPL build (no GPL parts: the app
# never re-encodes video, and ffmpeg's own AAC/E-AC3 encoders are LGPL), for Apple Silicon and Intel,
# then cached in ~/Library/Caches/Marquee-build/ffmpeg/<version>/ so later builds reuse them.
# Set FFMPEG_VERSION=9.1 (etc.) to pin a version; otherwise the newest release is used.
FFMPEG_INCLUDED=0; FFV=""
build_ffmpeg() {
    local cache="$HOME/Library/Caches/Marquee-build/ffmpeg"
    FFV="${FFMPEG_VERSION:-}"
    if [ -z "$FFV" ]; then
        FFV=$(curl -fsSL https://ffmpeg.org/releases/ 2>/dev/null \
              | grep -oE 'ffmpeg-[0-9]+\.[0-9]+(\.[0-9]+)?\.tar\.xz' | sed -e 's/^ffmpeg-//' -e 's/\.tar\.xz$//' \
              | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1) || true
    fi
    [ -n "$FFV" ] || { echo "  Couldn't reach ffmpeg.org to find the latest version."; return 1; }
    local out="$cache/$FFV"
    if [ -x "$out/universal/ffmpeg" ] && [ -x "$out/universal/ffprobe" ]; then
        echo "Using ffmpeg $FFV built earlier ($out)."
        return 0
    fi
    echo "Building ffmpeg $FFV for the disk image (first time only, about 5–15 minutes)…"
    mkdir -p "$out"
    local work; work=$(mktemp -d)
    local log="$out/build.log"; : > "$log"
    curl -fL --progress-bar -o "$work/src.tar.xz" "https://ffmpeg.org/releases/ffmpeg-$FFV.tar.xz" || return 1
    tar -xf "$work/src.tar.xz" -C "$work" || return 1
    local src="$work/ffmpeg-$FFV"
    local jobs; jobs=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
    local built=()
    for arch in arm64 x86_64; do
        echo "  ffmpeg for ${arch}…"
        mkdir -p "$work/build-$arch"
        local asm=""
        if [ "$arch" = "x86_64" ] && ! command -v nasm >/dev/null 2>&1; then asm="--disable-x86asm"; fi
        # --disable-autodetect + PKG_CONFIG_LIBDIR: never link Homebrew libraries, which other Macs don't have;
        # only macOS's own zlib, bzip2, iconv and audio/video frameworks
        if ( cd "$work/build-$arch" && PKG_CONFIG_LIBDIR=/nonexistent "$src/configure" \
                --prefix="$out/$arch" --arch="$arch" --target-os=darwin --enable-cross-compile \
                --cc="clang -arch $arch" \
                --extra-cflags="-mmacosx-version-min=13.0" --extra-ldflags="-arch $arch -mmacosx-version-min=13.0" \
                --disable-autodetect --enable-zlib --enable-bzlib --enable-iconv \
                --enable-audiotoolbox --enable-videotoolbox \
                --disable-doc --disable-ffplay --disable-debug --disable-shared --enable-static $asm \
             && make -j"$jobs" && make install ) >> "$log" 2>&1; then
            built+=("$arch")
        else
            echo "  ffmpeg for $arch failed (details in $log)."
        fi
    done
    [ ${#built[@]} -gt 0 ] || { rm -rf "$work"; return 1; }
    mkdir -p "$out/universal"
    for tool in ffmpeg ffprobe; do
        local parts=()
        for arch in "${built[@]}"; do parts+=("$out/$arch/bin/$tool"); done
        lipo -create "${parts[@]}" -output "$out/universal/$tool" || { rm -rf "$work"; return 1; }
    done
    cp "$src/COPYING.LGPLv2.1" "$out/universal/LICENSE.txt"
    echo "--disable-autodetect --enable-zlib --enable-bzlib --enable-iconv --enable-audiotoolbox --enable-videotoolbox --disable-doc --disable-ffplay --enable-static (LGPL, no --enable-gpl)" > "$out/universal/CONFIGURE.txt"
    rm -rf "$work"
    echo "ffmpeg $FFV ready ($(lipo -archs "$out/universal/ffmpeg"))."
}
if [ "$BUNDLE_FFMPEG" = 1 ]; then
    if build_ffmpeg; then
        FF_DIR="$HOME/Library/Caches/Marquee-build/ffmpeg/$FFV/universal"
        # Refuse a copy that links anything outside macOS (it would crash on other Macs)
        if otool -L "$FF_DIR/ffmpeg" "$FF_DIR/ffprobe" | grep -qE '/opt/homebrew|/usr/local'; then
            echo "The ffmpeg build links Homebrew libraries, so it isn't included. (Delete $FF_DIR and try again.)"
        else
            mkdir -p "$APP/Contents/Helpers"
            cp "$FF_DIR/ffmpeg" "$FF_DIR/ffprobe" "$APP/Contents/Helpers/"
            chmod 755 "$APP/Contents/Helpers/ffmpeg" "$APP/Contents/Helpers/ffprobe"
            cp "$FF_DIR/LICENSE.txt" "$APP/Contents/Resources/ffmpeg-LICENSE.txt"
            cat > "$APP/Contents/Resources/ffmpeg-NOTICE.txt" <<NOTICE
$APP_NAME includes ffmpeg $FFV and ffprobe $FFV from the FFmpeg project (https://ffmpeg.org),
licensed under the GNU Lesser General Public License 2.1 (ffmpeg-LICENSE.txt).
Unmodified source: https://ffmpeg.org/releases/ffmpeg-$FFV.tar.xz
Built with: $(cat "$FF_DIR/CONFIGURE.txt")
They run as separate programs; you can replace them with your own build in Contents/Helpers.
NOTICE
            FFMPEG_INCLUDED=1
            echo "ffmpeg $FFV included in the app."
        fi
    else
        echo "Couldn't build ffmpeg, so the disk image won't include it (the app offers its one-click install instead)."
    fi
fi

# Sign with a self-signed certificate kept in your login keychain, created the first time you build.
# Every rebuild then has the same signature, so Keychain "Always Allow" sticks and the
# "wants to use your confidential information" prompt doesn't come back after each rebuild.
# Ad-hoc signing (--sign -) gives every build a new identity, which is what caused the prompts.
SIGN_ID="Local App Signing"
has_identity() { security find-identity -p codesigning 2>/dev/null > "$1" || true; grep -q "\"$SIGN_ID\"" "$1"; }
IDS_FILE=$(mktemp)
if ! has_identity "$IDS_FILE"; then
    echo "Creating the one-time signing certificate \"$SIGN_ID\" in your login keychain…"
    TMP=$(mktemp -d)
    cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGN_ID
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    P12PASS=$(/usr/bin/openssl rand -hex 12)
    if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
            -keyout "$TMP/key.pem" -out "$TMP/cert.pem" >/dev/null 2>&1 \
       && /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$SIGN_ID" \
            -out "$TMP/id.p12" -passout "pass:$P12PASS" >/dev/null 2>&1 \
       && security import "$TMP/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
            -P "$P12PASS" -T /usr/bin/codesign >/dev/null; then
        echo "Created. If macOS asks whether codesign may use the key, click Always Allow."
    else
        echo "Couldn't create the certificate; falling back to ad-hoc signing (Keychain will ask again after rebuilds)."
    fi
    rm -rf "$TMP"
fi

# Programs inside the app (bundled ffmpeg) are signed first, then the app around them
sign_with() {
    local id="$1"
    if [ -d "$APP/Contents/Helpers" ]; then
        for h in "$APP/Contents/Helpers/"*; do codesign --force --sign "$id" "$h" 2>/dev/null || return 1; done
    fi
    codesign --force --sign "$id" "$APP" 2>/dev/null
}
if has_identity "$IDS_FILE" && sign_with "$SIGN_ID"; then
    echo "Signed with \"$SIGN_ID\"."
else
    sign_with -
    echo "Signed ad hoc."
fi
rm -f "$IDS_FILE"
echo ""
echo "Built: $(pwd)/$APP"
# Built-in checks (file-name parsing, language codes, transcode sizes). A failure is reported, not fatal.
"$APP/Contents/MacOS/NeatFlix" --self-test &
TEST_PID=$!
( sleep 20; kill "$TEST_PID" 2>/dev/null ) &
KILLER_PID=$!
if wait "$TEST_PID"; then :; else echo "Self-test reported problems (listed above). The app was still built; paste the lines into the chat."; fi
kill "$KILLER_PID" 2>/dev/null || true
wait "$KILLER_PID" 2>/dev/null || true      # reaps the timer quietly (no "Terminated" line)
if ! command -v ffmpeg >/dev/null 2>&1 && [ ! -x /opt/homebrew/bin/ffmpeg ]; then
    echo "Note: ffmpeg isn't installed yet. Run: brew install ffmpeg"
fi

# --dmg: a drag-to-Applications disk image, plus an archive of this exact version in ~/Documents/App Archive/<app name>/
if [ "$MAKE_DMG" = 1 ]; then
    VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
    ARCHIVE="$HOME/Documents/App Archive/$APP_NAME/$VERSION (build $BUILD_NO)"
    mkdir -p "$ARCHIVE"
    STAGE=$(mktemp -d)
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    # Testers' first launch: the app isn't notarized (no paid Apple Developer ID), so macOS blocks it once
    cat > "$STAGE/Read Me First.txt" <<README
$APP_NAME $VERSION (build $BUILD_NO) — test build

INSTALL
1. Drag $APP_NAME onto the Applications folder in this window.
2. Eject this disk image.

FIRST LAUNCH (one time only)
$APP_NAME isn't from the App Store or a registered Apple developer yet, so macOS
blocks it the first time:

1. Open $APP_NAME from Applications. macOS says it was "Not Opened". Click Done.
2. Open System Settings > Privacy & Security and scroll down.
3. Next to "$APP_NAME was blocked to protect your Mac", click Open Anyway,
   then enter your Mac password.
4. Click Open. From now on it opens normally.

(Terminal alternative: xattr -dr com.apple.quarantine "/Applications/$APP")

SETUP
A Setup Assistant opens on first launch. It walks you through:
- a free TMDB key (needed for names, posters and the library),
- an optional free OpenSubtitles account (subtitle downloads; sign in with
  your username, not your email),
$( [ "$FFMPEG_INCLUDED" = 1 ] && echo "- nothing for ffmpeg: it's built in," || echo "- ffmpeg, which installs with one click," )
- your Movies / TV folders (optional; without them files are processed in place).

SAFETY
$APP_NAME renames, converts and moves your real files. Almost everything can be
undone (Cmd+Z, Edit > Undo History) and originals go to the Trash, not away.
Try it on a few copies first, and keep backups of anything you can't replace.

FEEDBACK
Actions > Generate Log Report (Shift+Cmd+L) makes a report without your keys or
passwords. Send it along with what you were doing.

Requires macOS 13 Ventura or later. $ARCH_NOTE
Apple Intelligence features need macOS 26 on Apple Silicon.
$( [ "$FFMPEG_INCLUDED" = 1 ] && printf '\nINCLUDED SOFTWARE\nffmpeg %s (LGPL 2.1, https://ffmpeg.org). Licence and source link:\n$APP/Contents/Resources/ffmpeg-NOTICE.txt and ffmpeg-LICENSE.txt\n' "$FFV" )
README
    # The all-in-one image says so in its name; without ffmpeg inside it's the plain name
    if [ "$FFMPEG_INCLUDED" = 1 ]; then DMG_NAME="$FILE_NAME-$VERSION-ffmpeg-included"; else DMG_NAME="$FILE_NAME-$VERSION"; fi
    hdiutil create -quiet -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$ARCHIVE/$DMG_NAME.dmg"
    rm -rf "$STAGE"
    ditto -c -k --keepParent "$APP" "$ARCHIVE/$FILE_NAME-$VERSION-app.zip"
    zip -qr "$ARCHIVE/$FILE_NAME-$VERSION-source.zip" . -x '.build/*' -x "$APP/*" -x '.git/*' -x 'dist/*'
    # A copy next to the project, easy to find and share
    mkdir -p dist
    cp "$ARCHIVE/$DMG_NAME.dmg" "dist/$DMG_NAME-build-$BUILD_NO.dmg"
    echo "Archived: $ARCHIVE"
    echo "  $DMG_NAME.dmg (drag to Applications), $FILE_NAME-$VERSION-app.zip, $FILE_NAME-$VERSION-source.zip"
    echo "Share this one: $(pwd)/dist/$DMG_NAME-build-$BUILD_NO.dmg ($(du -h "dist/$DMG_NAME-build-$BUILD_NO.dmg" | cut -f1))"
fi

# Install: quit the running copy, replace the one in Applications, and refresh Finder's "Open With"
# (skip with: ./build.sh --no-install)
if [ "$NO_INSTALL" = 0 ]; then
    # Quit by bundle ID, so it works whatever the app is called
    osascript -e 'quit app id "com.steveo.marquee"' >/dev/null 2>&1 || true
    sleep 1
    rm -rf "/Applications/$APP"
    # After a rename, the copy under the old name goes (same app, so Launchpad and Open With show it once)
    # Any app in Applications or this folder with the same bundle ID but another name is an earlier name of this app
    for OLD in /Applications/*.app "$PWD"/*.app; do
        if [ "$OLD" != "/Applications/$APP" ] && [ "$OLD" != "$PWD/$APP" ] && [ -d "$OLD" ] \
           && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$OLD/Contents/Info.plist" 2>/dev/null)" = "com.steveo.marquee" ]; then
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" -u "$OLD" >/dev/null 2>&1 || true
            rm -rf "$OLD"
            echo "Removed the old copy under its previous name: $OLD"
        fi
    done
    cp -R "$APP" /Applications/
    LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    # Only the Applications copy should show up in Launchpad, Spotlight and Open With, so the build copy here goes
    "$LSREG" -u "$PWD/$APP" >/dev/null 2>&1 || true
    rm -rf "$APP"
    "$LSREG" -f "/Applications/$APP" || true
    echo "Installed: /Applications/$APP"
fi
