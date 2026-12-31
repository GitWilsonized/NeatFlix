import Foundation

struct RemuxOptions {
    var container = "mp4"            // "mp4", "mkv" or "same"
    var addCompatAudio = true        // add E-AC3/AAC copy of DTS/TrueHD/PCM audio
    var cleanMetadata = true         // drop global tags, track names, encoder tags, attachments
    var writeTags = true             // write title/show/season/episode from TMDB
    var keepChapters = true
    var extractImageSubs = true      // save PGS subtitles as .sup files when output is MP4
    var trashOriginal = false
    var trashMKV = false             // send .mkv sources to the Trash once their convert checks out
    var embedPoster = true
    var embedDescription = true
    var defaultAudioLang = "auto"    // "auto" = the track the file marks as default, else a 3-letter code
}

extension StreamInfo {
    /// Director/cast commentary, going by the track name (ffprobe has no reliable flag for it)
    var isCommentary: Bool {
        let t = title.lowercased()
        return ["commentary", "kommentar", "commentaire", "comentario", "commento", "director's", "directors"].contains { t.contains($0) }
    }
}

/// Artwork and text pulled from TMDB for this file
struct RemuxExtras {
    var poster: URL?
    var description = ""
    /// Re-encoding (Transcode tab); empty = copy video and audio as before
    var transcode = TranscodeJob()
    /// 3-letter language for audio tagged "und" (the film's original language; only set when it has one audio track)
    var untaggedAudioLang: String?
}

struct RemuxPlan {
    var args: [String]
    var output: URL
    var tempOutput: URL
    var sidecarJobs: [[String]]      // extra ffmpeg runs (PGS -> .sup)
    var droppedIncompatible: Bool
}

enum Remuxer {
    /// Audio codecs Apple players can't play inside MP4
    static let incompatibleAudio: Set<String> = ["dts", "truehd", "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_bluray", "mlp", "opus", "vorbis"]

    /// Streams kept by default: main video, audio in the chosen languages, subtitles in the chosen languages (+ forced)
    static func defaultSelection(_ info: MediaInfo, audioLangs: [String], subLangs: [String], dropCommentary: Bool = false,
                                 onePerLanguage: Bool = false, preferText: Bool = false,
                                 textElsewhere: Set<String> = [], keepUnknown: Bool = true) -> Set<Int> {
        var keep = Set<Int>()
        if let v = info.mainVideo { keep.insert(v.index) }
        let audio = info.streams.filter { $0.type == "audio" }
        let mainAudio = dropCommentary ? audio.filter { !$0.isCommentary } : audio
        let wantedAudio = mainAudio.filter { audioLangs.isEmpty || audioLangs.contains($0.language) || $0.language == "und" }
        let fallback = Array((mainAudio.isEmpty ? audio : mainAudio).prefix(1))
        for a in (wantedAudio.isEmpty ? fallback : wantedAudio) { keep.insert(a.index) }
        var wantedSubs: [StreamInfo] = []
        for s in info.streams where s.type == "subtitle" {
            if dropCommentary && s.isCommentary { continue }
            // Untagged subtitles follow the "Unknown language" tick in Carry Over
            if s.language == "und" {
                if keepUnknown && !subLangs.contains("none") { wantedSubs.append(s) }
                continue
            }
            if subLangs.isEmpty || subLangs.contains(s.language) || (s.isForced && audioLangs.contains(s.language)) {
                wantedSubs.append(s)
            }
        }
        guard onePerLanguage || preferText else {
            for s in wantedSubs { keep.insert(s.index) }
            return keep
        }
        // One track per language (forced tracks counted separately), best one wins:
        // text over pictures, then the file's default, then plain over SDH, then the first in the file
        func score(_ s: StreamInfo) -> Int {
            var n = 0
            if preferText {
                if s.isTextSubtitle { n += 100 } else if s.codec == "hdmv_pgs_subtitle" { n += 50 }
            }
            if s.isDefault { n += 10 }
            if !s.isHearingImpaired { n += 5 }
            if s.isCommentary { n -= 20 }
            return n
        }
        let groups = Dictionary(grouping: wantedSubs) { "\($0.language)|\($0.isForced)" }
        for (_, tracks) in groups {
            let ranked = tracks.sorted { score($0) != score($1) ? score($0) > score($1) : $0.index < $1.index }
            let chosen = onePerLanguage ? Array(ranked.prefix(1)) : ranked
            for s in chosen {
                // A text subtitle file beside the video already covers this language: skip the picture track
                if preferText && !s.isTextSubtitle && !s.isForced && textElsewhere.contains(s.language) { continue }
                // With every track kept, still drop picture tracks when a text one in the language is kept
                if !onePerLanguage && preferText && !s.isTextSubtitle && ranked.contains(where: { $0.isTextSubtitle }) { continue }
                keep.insert(s.index)
            }
        }
        return keep
    }

    static func outputExtension(for src: URL, container: String) -> String {
        guard container == "same" else { return container }
        let ext = src.pathExtension.lowercased()
        return ["mp4", "m4v", "mkv"].contains(ext) ? ext : "mp4"
    }

    static func plan(item: MediaItem, info: MediaInfo, selection: Set<Int>, options o: RemuxOptions,
                     extras: RemuxExtras, dropIncompatible: Bool) -> RemuxPlan {
        let src = item.url
        let base = src.deletingPathExtension()
        let outExt = outputExtension(for: src, container: o.container)
        var output = base.appendingPathExtension(outExt)
        let sameFile = output.path == src.path
        if !sameFile && FileManager.default.fileExists(atPath: output.path) {
            output = base.deletingLastPathComponent()
                .appendingPathComponent(base.lastPathComponent + " (remux)")
                .appendingPathExtension(outExt)
        }
        let temp = base.deletingLastPathComponent()
            .appendingPathComponent(".\(base.lastPathComponent).marquee-tmp.\(outExt)")

        let mp4 = outExt != "mkv"
        // Hardware decoding (Transcode) goes before the input it applies to
        var a = ["-hide_banner", "-nostdin", "-y"] + extras.transcode.inputArgs + ["-i", src.path]
        let ext = item.externalSubs.filter(\.include)
        for s in ext { a += ["-i", s.path] }
        let posterInput = ext.count + 1
        if mp4, let poster = extras.poster { a += ["-i", poster.path] }

        var perStream: [String] = []
        var out = 0
        var dropped = false
        var needsStrict = false

        func addLang(_ lang: String) {
            perStream += ["-metadata:s:\(out)", "language=\(lang.isEmpty ? "und" : lang)"]
        }
        func clearTitle(_ newTitle: String = "") {
            if o.cleanMetadata || !newTitle.isEmpty {
                perStream += ["-metadata:s:\(out)", "title=\(newTitle)"]
                if mp4 { perStream += ["-metadata:s:\(out)", "handler_name=\(newTitle)"] }
            }
        }

        let selected = info.streams.filter { selection.contains($0.index) }

        // Video
        var videoEncoded = false
        for v in selected where v.type == "video" && !v.isCoverArt {
            a += ["-map", "0:\(v.index)"]
            if !videoEncoded && !extras.transcode.videoArgs.isEmpty && v.index == info.mainVideo?.index {
                // Re-encode the main video (Transcode tab); the args carry their own codec, filter, rate and tag
                perStream += extras.transcode.videoArgs.map { $0.replacingOccurrences(of: "%o", with: "\(out)") }
                videoEncoded = true
            } else if mp4 && v.codec == "hevc" { perStream += ["-tag:\(out)", "hvc1"] }
            addLang(v.language)
            clearTitle()
            perStream += ["-disposition:\(out)", out == 0 ? "default" : "0"]
            out += 1
        }

        // Audio: the default track goes first (Apple players and Plex start with it), commentary never leads
        var audioTracks = selected.filter { $0.type == "audio" }
        let main = audioTracks.filter { !$0.isCommentary }
        let lead: StreamInfo? = {
            if o.defaultAudioLang != "auto", let t = main.first(where: { $0.language == o.defaultAudioLang }) { return t }
            return main.first(where: \.isDefault) ?? main.first
        }()
        if let lead, let i = audioTracks.firstIndex(where: { $0.index == lead.index }) {
            audioTracks.remove(at: i)
            audioTracks.insert(lead, at: 0)
        }
        var firstAudio = true
        let tj = extras.transcode
        for au in audioTracks {
            // Re-encode audio (Transcode tab): lossless/DTS (or every track) becomes E-AC3 5.1 or AAC stereo,
            // which plays everywhere, so no compatibility copy is needed for it
            let reencode = tj.reencodeAudio && !(tj.keepAtmos && au.isAtmos)
                && (tj.audioOnlyLossless ? au.isLosslessOrHugeAudio : au.codec != tj.audioCodec)
            if reencode {
                a += ["-map", "0:\(au.index)"]
                if tj.audioCodec == "eac3" && au.channels > 2 {
                    perStream += ["-c:\(out)", "eac3", "-b:\(out)", "640k", "-ac:\(out)", "6"]
                } else if tj.audioCodec == "eac3" {
                    perStream += ["-c:\(out)", "eac3", "-b:\(out)", "256k"]
                } else {
                    perStream += ["-c:\(out)", "aac", "-b:\(out)", "256k", "-ac:\(out)", "2"]
                }
                addLang(au.language == "und" || au.language.isEmpty ? (extras.untaggedAudioLang ?? au.language) : au.language)
                let kind = tj.audioCodec == "eac3" ? (au.channels > 2 ? "E-AC3 5.1" : "E-AC3") : "AAC"
                clearTitle(au.isCommentary ? "Commentary" : kind)
                perStream += ["-disposition:\(out)", firstAudio ? "default" : "0"]
                firstAudio = false
                out += 1
                continue
            }
            let incompatible = mp4 && incompatibleAudio.contains(au.codec)
            if !(incompatible && dropIncompatible) {
                a += ["-map", "0:\(au.index)"]
                addLang(au.language == "und" || au.language.isEmpty ? (extras.untaggedAudioLang ?? au.language) : au.language)
                clearTitle(au.isCommentary ? "Commentary" : "")
                perStream += ["-disposition:\(out)", firstAudio ? "default" : "0"]
                if incompatible { needsStrict = true }
                firstAudio = false
                out += 1
            } else {
                dropped = true
            }
            if incompatible && (o.addCompatAudio || dropIncompatible) {
                a += ["-map", "0:\(au.index)"]
                if au.channels > 2 {
                    perStream += ["-c:\(out)", "eac3", "-b:\(out)", "640k", "-ac:\(out)", "6"]
                } else {
                    perStream += ["-c:\(out)", "aac", "-b:\(out)", "256k"]
                }
                addLang(au.language == "und" || au.language.isEmpty ? (extras.untaggedAudioLang ?? au.language) : au.language)
                clearTitle((au.isCommentary ? "Commentary " : "") + (au.channels > 2 ? "E-AC3 5.1" : "AAC"))
                perStream += ["-disposition:\(out)", firstAudio ? "default" : "0"]
                firstAudio = false
                out += 1
            }
        }

        // Subtitles
        var sidecars: [[String]] = []
        for s in selected where s.type == "subtitle" {
            if mp4 && !s.isTextSubtitle {
                if o.extractImageSubs && s.codec == "hdmv_pgs_subtitle" {
                    var tag = s.language
                    if s.isForced { tag += ".forced" }
                    let sup = base.appendingPathExtension("\(tag).sup").path
                    sidecars.append(["-hide_banner", "-nostdin", "-y", "-i", src.path, "-map", "0:\(s.index)", "-c", "copy", sup])
                }
                continue
            }
            a += ["-map", "0:\(s.index)"]
            if mp4 { perStream += ["-c:\(out)", "mov_text"] }
            // MKV can't hold MP4's mov_text subtitles, so they become SRT (same text, no styling lost in practice)
            else if s.codec == "mov_text" || s.codec == "tx3g" { perStream += ["-c:\(out)", "srt"] }
            addLang(s.language)
            clearTitle(s.isCommentary ? "Commentary" : (s.isForced ? "Forced" : (s.isHearingImpaired ? "SDH" : "")))
            perStream += ["-disposition:\(out)", s.isForced ? "forced" : "0"]
            out += 1
        }
        for (i, s) in ext.enumerated() {
            let name = s.name.lowercased()
            let isASS = name.hasSuffix(".ass") || name.hasSuffix(".ssa")
            let forced = s.forced
            let sdh = s.sdh
            a += ["-map", "\(i + 1):0"]
            // MP4 only holds mov_text; MKV keeps ASS styling and stores the rest as SRT
            perStream += ["-c:\(out)", mp4 ? "mov_text" : (isASS ? "copy" : "srt")]
            addLang(threeLetter(s.language))
            clearTitle([s.label, forced ? "Forced" : nil, sdh ? "SDH" : nil].compactMap { $0 }.joined(separator: " "))
            perStream += ["-disposition:\(out)", forced ? "forced" : (sdh ? "hearing_impaired" : "0")]
            out += 1
        }

        // Fonts for ASS subtitles in MKV
        if !mp4 && selected.contains(where: { $0.codec == "ass" || $0.codec == "ssa" }) {
            for f in info.streams where f.isFontAttachment {
                a += ["-map", "0:\(f.index)"]
                // MKV attachments must carry a file name and type, which -map_metadata -1 would drop
                let mime = f.mimetype.isEmpty ? "application/x-truetype-font" : f.mimetype
                let name = f.filename.isEmpty ? "font\(out).ttf" : f.filename
                perStream += ["-metadata:s:\(out)", "filename=\(name)", "-metadata:s:\(out)", "mimetype=\(mime)"]
                out += 1
            }
        }

        // Poster: cover-art stream in MP4, cover.jpg attachment in MKV
        if let poster = extras.poster {
            if mp4 {
                a += ["-map", "\(posterInput):0"]
                perStream += ["-c:\(out)", "copy", "-disposition:\(out)", "attached_pic"]
                out += 1
            } else {
                a += ["-attach", poster.path]
                perStream += ["-metadata:s:\(out)", "mimetype=image/jpeg", "-metadata:s:\(out)", "filename=cover.jpg"]
                out += 1
            }
        }

        a += ["-c", "copy"]
        a += perStream

        if o.cleanMetadata {
            a += ["-map_metadata", "-1", "-fflags", "+bitexact", "-flags:v", "+bitexact", "-flags:a", "+bitexact"]
        }
        a += ["-map_chapters", o.keepChapters ? "0" : "-1"]

        if o.writeTags, let m = item.match {
            if m.kind == .tv {
                let ep = Naming.value(.episodeTitle, for: item)
                a += ["-metadata", "title=\(ep.isEmpty ? m.title : ep)"]
                a += ["-metadata", "show=\(m.title)"]
                if let s = item.parsed.season { a += ["-metadata", "season_number=\(s)"] }
                if let e = item.parsed.episodes.first {
                    a += ["-metadata", "episode_sort=\(e)"]
                    a += ["-metadata", "episode_id=\(Naming.value(.sxxexx, for: item))"]
                }
                if mp4 { a += ["-metadata", "media_type=10"] }
            } else {
                a += ["-metadata", "title=\(m.title)"]
                if mp4 { a += ["-metadata", "media_type=9"] }
            }
            if let y = m.year { a += ["-metadata", "date=\(y)"] }
        }
        if !extras.description.isEmpty {
            if mp4 {
                a += ["-metadata", "description=\(extras.description)", "-metadata", "synopsis=\(extras.description)"]
            } else {
                a += ["-metadata", "DESCRIPTION=\(extras.description)", "-metadata", "SUMMARY=\(extras.description)"]
            }
        }

        if mp4 {
            a += ["-movflags", "+faststart"]
            if needsStrict { a += ["-strict", "-2"] }
        }
        a += ["-progress", "pipe:1", "-nostats", temp.path]

        return RemuxPlan(args: a, output: sameFile ? src : output, tempOutput: temp, sidecarJobs: sidecars, droppedIncompatible: dropped)
    }
}
