import Foundation

// Built-in checks for the parts that are easy to break without noticing: file-name parsing, language codes,
// transcode sizes. build.sh runs them after every build (Contents/MacOS/Marquee --self-test); a failure is
// printed but doesn't stop the build. Add a case whenever a real file name gets parsed wrong.

enum SelfTest {
    struct NameCase {
        let name: String, title: String, year: Int?, season: Int?, episodes: [Int], hint: String
        init(_ name: String, title: String, year: Int?, season: Int?, episodes: [Int], hint: String) {
            self.name = name; self.title = title; self.year = year; self.season = season; self.episodes = episodes; self.hint = hint
        }
    }

    static let names: [NameCase] = [
        .init("Kill.Bill.Vol.1.2003.1080p.BluRay.x264-SPARKS", title: "Kill Bill Vol 1", year: 2003, season: nil, episodes: [], hint: ""),
        .init("Kill Bill Vol. 2 (2004) [2160p] [4K] [WEB] [5.1] [GRP.MX]", title: "Kill Bill Vol 2", year: 2004, season: nil, episodes: [], hint: ""),
        .init("1917.2019.2160p.UHD.BluRay.x265.10bit.HDR.TrueHD.7.1.Atmos", title: "1917", year: 2019, season: nil, episodes: [], hint: ""),
        .init("Blade.Runner.2049.2017.1080p.WEB-DL.DD5.1.H264", title: "Blade Runner 2049", year: 2017, season: nil, episodes: [], hint: ""),
        .init("2001.A.Space.Odyssey.1968.REMASTERED.1080p.BluRay", title: "2001 A Space Odyssey", year: 1968, season: nil, episodes: [], hint: ""),
        .init("The.Matrix.1999.REMUX.2160p.DV.HDR10.TrueHD", title: "The Matrix", year: 1999, season: nil, episodes: [], hint: ""),
        .init("Dune.Part.Two.2024.2160p.WEB-DL.DDP5.1.Atmos.DV.HDR.H.265-FLUX", title: "Dune Part Two", year: 2024, season: nil, episodes: [], hint: ""),
        .init("Alien (1979) Directors Cut 1080p", title: "Alien", year: 1979, season: nil, episodes: [], hint: ""),
        .init("The.Office.US.S04E21.Goodbye.Toby.720p.WEB.x264", title: "The Office US", year: nil, season: 4, episodes: [21], hint: "Goodbye Toby"),
        .init("Breaking.Bad.S05E14.Ozymandias.1080p.BluRay", title: "Breaking Bad", year: nil, season: 5, episodes: [14], hint: "Ozymandias"),
        .init("Game.of.Thrones.S08E01E02.1080p", title: "Game of Thrones", year: nil, season: 8, episodes: [1, 2], hint: ""),
        .init("The Simpsons - 3x05 - Homer Defined", title: "The Simpsons", year: nil, season: 3, episodes: [5], hint: "Homer Defined"),
        .init("Friends.S01E01-E02.DVDRip", title: "Friends", year: nil, season: 1, episodes: [1, 2], hint: ""),
        .init("[SubsPlease] Frieren - 12 (1080p) [ABCDEF]", title: "Frieren", year: nil, season: 1, episodes: [12], hint: ""),
        .init("Doctor.Who.2005.S01E01.Rose.720p", title: "Doctor Who", year: 2005, season: 1, episodes: [1], hint: "Rose"),
        .init("Se7en.1995.1080p.BluRay.DTS", title: "Se7en", year: 1995, season: nil, episodes: [], hint: ""),
        .init("Back.to.the.Future.Part.II.1989.BluRay.1080p", title: "Back to the Future Part II", year: 1989, season: nil, episodes: [], hint: ""),
        .init("The.Batman.2022.IMAX.2160p.WEB-DL", title: "The Batman", year: 2022, season: nil, episodes: [], hint: ""),
        .init("Arrival_2016_1080p_BluRay", title: "Arrival", year: 2016, season: nil, episodes: [], hint: ""),
        .init("Mission.Impossible.Dead.Reckoning.Part.One.2023.2160p", title: "Mission Impossible Dead Reckoning Part One", year: 2023, season: nil, episodes: [], hint: ""),
        .init("Sherlock S02E03 The Reichenbach Fall", title: "Sherlock", year: nil, season: 2, episodes: [3], hint: "The Reichenbach Fall"),
        .init("Twin Peaks Season 3 Episode 8", title: "Twin Peaks", year: nil, season: 3, episodes: [8], hint: ""),
        .init("Oppenheimer.2023.EXTENDED.1080p.WEB", title: "Oppenheimer", year: 2023, season: nil, episodes: [], hint: ""),
        .init("Wall-E.2008.720p.BRRip", title: "Wall-E", year: 2008, season: nil, episodes: [], hint: ""),
        .init("Spider-Man.No.Way.Home.2021.1080p.HDTV", title: "Spider-Man No Way Home", year: 2021, season: nil, episodes: [], hint: ""),
    ]

    /// Names that need their folders to make sense
    static let paths: [(path: String, title: String, year: Int?, season: Int?, episodes: [Int])] = [
        ("/Volumes/Media/Severance (2022)/Season 2/05.mkv", "Severance", 2022, 2, [5]),
        ("/Volumes/Media/Andor/S01E03.mkv", "Andor", nil, 1, [3]),
    ]

    static let languages: [(input: String, code: String)] = [
        ("English", "eng"), ("en", "eng"), ("eng", "eng"), ("fra", "fre"), ("de", "ger"), ("pt-BR", "por"), ("", "und"),
    ]

    private static func show(_ v: Int?) -> String { v.map(String.init) ?? "none" }

    /// Returns true when everything passed; prints one line per failure
    static func run() -> Bool {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { failures.append(what()) } }

        for c in names {
            let p = FilenameParser.parse(name: c.name)
            check(p.title == c.title, "\(c.name): title \"\(p.title)\", expected \"\(c.title)\"")
            check(p.year == c.year, "\(c.name): year \(show(p.year)), expected \(show(c.year))")
            check(p.season == c.season, "\(c.name): season \(show(p.season)), expected \(show(c.season))")
            check(p.episodes == c.episodes, "\(c.name): episodes \(p.episodes), expected \(c.episodes)")
            check(p.episodeHint == c.hint, "\(c.name): episode title \"\(p.episodeHint)\", expected \"\(c.hint)\"")
        }
        for c in paths {
            let p = FilenameParser.parse(URL(fileURLWithPath: c.path))
            check(p.title == c.title && p.year == c.year && p.season == c.season && p.episodes == c.episodes,
                  "\(c.path): got \(p.title) / \(show(p.year)) / season \(show(p.season)) episodes \(p.episodes)")
        }
        for c in languages {
            let got = Languages.canonical(c.input)
            check(got == c.code, "language \"\(c.input)\" gave \(got), expected \(c.code)")
        }

        // Transcode size: the target is the finished file, whatever its length or resolution
        var t = TranscodeSettings()
        t.targetGB = 8
        check(t.targetBytes(duration: 1800, width: 1280) == 8_000_000_000, "8 GB target: got \(t.targetBytes(duration: 1800, width: 1280))")
        check(t.targetBytes(duration: 10800, width: 3840) == 8_000_000_000, "8 GB target, 3 h 4K: got \(t.targetBytes(duration: 10800, width: 3840))")
        check(t.sizeRange == "7.6–8.4 GB", "size range: got \(t.sizeRange)")
        check(formatDuration(4800) == "1 h 20 min", "formatDuration(4800) gave \(formatDuration(4800))")

        let total = names.count * 5 + paths.count + languages.count + 4
        if failures.isEmpty {
            print("Self-test: all \(total) checks passed.")
        } else {
            print("Self-test: \(failures.count) of \(total) checks FAILED:")
            for f in failures { print("  ✗ " + f) }
        }
        return failures.isEmpty
    }
}
