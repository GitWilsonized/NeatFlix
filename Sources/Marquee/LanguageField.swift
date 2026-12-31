import SwiftUI

// MARK: Language catalog

/// One language: the 3-letter code files and ffmpeg use (ISO 639-2/B), its alternate form (639-2/T), the 2-letter code
/// (what OpenSubtitles uses) and the English name, plus other names people type.
struct LanguageEntry {
    let code: String
    let alt: String?
    let two: String
    let name: String
    var aliases: [String] = []
}

enum Languages {
    static let all: [LanguageEntry] = [
        .init(code: "eng", alt: nil, two: "en", name: "English"),
        .init(code: "spa", alt: nil, two: "es", name: "Spanish", aliases: ["castilian", "latino", "espanol", "español"]),
        .init(code: "fre", alt: "fra", two: "fr", name: "French", aliases: ["francais", "français", "canadian", "quebec"]),
        .init(code: "ger", alt: "deu", two: "de", name: "German", aliases: ["deutsch"]),
        .init(code: "ita", alt: nil, two: "it", name: "Italian", aliases: ["italiano"]),
        .init(code: "por", alt: nil, two: "pt", name: "Portuguese", aliases: ["brazilian", "portugues", "português"]),
        .init(code: "dut", alt: "nld", two: "nl", name: "Dutch", aliases: ["flemish", "nederlands"]),
        .init(code: "swe", alt: nil, two: "sv", name: "Swedish"),
        .init(code: "nor", alt: "nob", two: "no", name: "Norwegian", aliases: ["nb", "nn", "nno", "bokmal", "bokmål"]),
        .init(code: "dan", alt: nil, two: "da", name: "Danish"),
        .init(code: "fin", alt: nil, two: "fi", name: "Finnish"),
        .init(code: "ice", alt: "isl", two: "is", name: "Icelandic"),
        .init(code: "pol", alt: nil, two: "pl", name: "Polish"),
        .init(code: "rus", alt: nil, two: "ru", name: "Russian"),
        .init(code: "ukr", alt: nil, two: "uk", name: "Ukrainian"),
        .init(code: "bel", alt: nil, two: "be", name: "Belarusian"),
        .init(code: "cze", alt: "ces", two: "cs", name: "Czech"),
        .init(code: "slo", alt: "slk", two: "sk", name: "Slovak"),
        .init(code: "slv", alt: nil, two: "sl", name: "Slovenian", aliases: ["slovene"]),
        .init(code: "hun", alt: nil, two: "hu", name: "Hungarian"),
        .init(code: "rum", alt: "ron", two: "ro", name: "Romanian"),
        .init(code: "bul", alt: nil, two: "bg", name: "Bulgarian"),
        .init(code: "hrv", alt: nil, two: "hr", name: "Croatian"),
        .init(code: "srp", alt: nil, two: "sr", name: "Serbian"),
        .init(code: "bos", alt: nil, two: "bs", name: "Bosnian"),
        .init(code: "mac", alt: "mkd", two: "mk", name: "Macedonian"),
        .init(code: "alb", alt: "sqi", two: "sq", name: "Albanian"),
        .init(code: "gre", alt: "ell", two: "el", name: "Greek"),
        .init(code: "tur", alt: nil, two: "tr", name: "Turkish"),
        .init(code: "est", alt: nil, two: "et", name: "Estonian"),
        .init(code: "lav", alt: nil, two: "lv", name: "Latvian"),
        .init(code: "lit", alt: nil, two: "lt", name: "Lithuanian"),
        .init(code: "cat", alt: nil, two: "ca", name: "Catalan"),
        .init(code: "baq", alt: "eus", two: "eu", name: "Basque"),
        .init(code: "glg", alt: nil, two: "gl", name: "Galician"),
        .init(code: "wel", alt: "cym", two: "cy", name: "Welsh"),
        .init(code: "gle", alt: nil, two: "ga", name: "Irish", aliases: ["gaelic"]),
        .init(code: "lat", alt: nil, two: "la", name: "Latin"),
        .init(code: "epo", alt: nil, two: "eo", name: "Esperanto"),
        .init(code: "ara", alt: nil, two: "ar", name: "Arabic"),
        .init(code: "heb", alt: nil, two: "he", name: "Hebrew"),
        .init(code: "per", alt: "fas", two: "fa", name: "Persian", aliases: ["farsi"]),
        .init(code: "kur", alt: nil, two: "ku", name: "Kurdish"),
        .init(code: "arm", alt: "hye", two: "hy", name: "Armenian"),
        .init(code: "geo", alt: "kat", two: "ka", name: "Georgian"),
        .init(code: "aze", alt: nil, two: "az", name: "Azerbaijani"),
        .init(code: "kaz", alt: nil, two: "kk", name: "Kazakh"),
        .init(code: "uzb", alt: nil, two: "uz", name: "Uzbek"),
        .init(code: "mon", alt: nil, two: "mn", name: "Mongolian"),
        .init(code: "hin", alt: nil, two: "hi", name: "Hindi"),
        .init(code: "urd", alt: nil, two: "ur", name: "Urdu"),
        .init(code: "ben", alt: nil, two: "bn", name: "Bengali", aliases: ["bangla"]),
        .init(code: "pan", alt: nil, two: "pa", name: "Punjabi"),
        .init(code: "mar", alt: nil, two: "mr", name: "Marathi"),
        .init(code: "guj", alt: nil, two: "gu", name: "Gujarati"),
        .init(code: "tam", alt: nil, two: "ta", name: "Tamil"),
        .init(code: "tel", alt: nil, two: "te", name: "Telugu"),
        .init(code: "kan", alt: nil, two: "kn", name: "Kannada"),
        .init(code: "mal", alt: nil, two: "ml", name: "Malayalam"),
        .init(code: "sin", alt: nil, two: "si", name: "Sinhala", aliases: ["sinhalese"]),
        .init(code: "nep", alt: nil, two: "ne", name: "Nepali"),
        .init(code: "jpn", alt: nil, two: "ja", name: "Japanese"),
        .init(code: "kor", alt: nil, two: "ko", name: "Korean"),
        .init(code: "chi", alt: "zho", two: "zh", name: "Chinese", aliases: ["mandarin", "cantonese", "ze"]),
        .init(code: "tha", alt: nil, two: "th", name: "Thai"),
        .init(code: "vie", alt: nil, two: "vi", name: "Vietnamese"),
        .init(code: "ind", alt: nil, two: "id", name: "Indonesian"),
        .init(code: "may", alt: "msa", two: "ms", name: "Malay"),
        .init(code: "tgl", alt: "fil", two: "tl", name: "Filipino", aliases: ["tagalog"]),
        .init(code: "khm", alt: nil, two: "km", name: "Khmer"),
        .init(code: "lao", alt: nil, two: "lo", name: "Lao"),
        .init(code: "bur", alt: "mya", two: "my", name: "Burmese"),
        .init(code: "swa", alt: nil, two: "sw", name: "Swahili"),
        .init(code: "amh", alt: nil, two: "am", name: "Amharic"),
        .init(code: "afr", alt: nil, two: "af", name: "Afrikaans"),
    ]

    /// OpenSubtitles-only regional codes
    static let openSubtitlesExtras: [(code: String, name: String)] = [
        ("pt-br", "Portuguese (Brazil)"), ("pt-pt", "Portuguese (Portugal)"),
        ("zh-cn", "Chinese (Simplified)"), ("zh-tw", "Chinese (Traditional)"),
    ]

    private static let index: [String: LanguageEntry] = {
        var d: [String: LanguageEntry] = [:]
        for e in all {
            for k in [e.code, e.two, e.name.lowercased()] + [e.alt].compactMap({ $0 }) + e.aliases where d[k] == nil { d[k] = e }
        }
        d["pb"] = d["por"]
        return d
    }()

    static func entry(_ token: String) -> LanguageEntry? { index[token.lowercased()] }

    /// The 3-letter file code for any code or name, T forms folded into B ("fra" -> "fre"); unknown 3-letter codes pass through
    static func canonical(_ token: String) -> String {
        let t = token.lowercased().trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "und" }
        if t == "none" || t == "und" { return t }
        if let e = index[t] { return e.code }
        if t.hasPrefix("pt-") { return "por" }
        if t.hasPrefix("zh-") { return "chi" }
        return t.count == 3 ? t : "und"
    }

    static func name(_ code: String) -> String? { entry(code)?.name }
}

/// 2-letter -> 3-letter map (kept for older call sites)
let languageCodes: [String: String] = {
    var d: [String: String] = [:]
    for e in Languages.all { d[e.two] = e.code }
    d["pb"] = "por"; d["ze"] = "chi"; d["nb"] = "nor"; d["nn"] = "nor"
    return d
}()

func threeLetter(_ code: String) -> String { Languages.canonical(code) }

// MARK: Language field

/// A list-of-languages box that turns what people type into codes as they go:
/// "Japanese", "ja", "jpn" and "jap" (then pick) all become a Japanese chip; commas, spaces and semicolons all separate;
/// alternate codes ("fra") are folded into the one files use ("fre"); duplicates are dropped.
struct LanguageField: View {
    enum Style { case fileCodes, openSubtitles }

    @Binding var text: String
    var style: Style = .fileCodes
    var allowNone = false
    /// Empty means every language: show it as an "All languages" chip, offer "all" while typing, and removing the
    /// chip brings back `restoreFromAll` (the list from before All was picked)
    var allowAll = false
    var restoreFromAll = "none"
    var emptyMeaning = "Empty = every language"
    var prompt = "Type a language, e.g. English"

    @State private var input = ""
    @FocusState private var focused: Bool

    private struct Suggestion: Identifiable { let code, name: String; var id: String { code } }

    /// Chips on screen: "all" stands in for an empty list when allowed
    private var shown: [String] { allowAll && codes.isEmpty ? ["all"] : codes }

    private var codes: [String] {
        text.split(whereSeparator: { ",; ".contains($0) }).map { $0.lowercased() }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LangFlowLayout(spacing: 4) {
                ForEach(shown, id: \.self) { code in chip(code) }
                TextField(shown.isEmpty ? prompt : "Add…", text: $input)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 110)
                    .focused($focused)
                    .onSubmit { commit(final: true) }
                    .onChange(of: input) { _ in commit(final: false) }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.accentColor : Color.secondary.opacity(0.35)))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }

            let typed = input.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty {
                let list = suggestions(for: typed)
                if list.isEmpty {
                    Label("No language matches “\(typed)”", systemImage: "questionmark.circle")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                            Button { add(s.code) } label: {
                                HStack {
                                    Text(s.name)
                                    Spacer()
                                    Text(s.code).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    if i == 0 { Text("↩").font(.caption).foregroundStyle(.secondary) }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(i == 0 ? Color.accentColor.opacity(0.18) : Color.clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    .frame(maxWidth: 280)
                }
            } else if shown.isEmpty {
                Text(emptyMeaning).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: tidyStored)
    }

    private func chip(_ code: String) -> some View {
        HStack(spacing: 3) {
            Text(label(code)).font(.caption)
            Button { remove(code) } label: { Image(systemName: "xmark.circle.fill").font(.caption) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Remove")
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
        .help(code)
    }

    private func label(_ code: String) -> String {
        if code == "none" { return "No subtitles" }
        if code == "all" { return "All languages" }
        if let x = Languages.openSubtitlesExtras.first(where: { $0.code == code }) { return x.name }
        if let n = Languages.name(code) { return n }
        return code.uppercased()
    }

    // MARK: Matching

    private func suggestions(for typed: String) -> [Suggestion] {
        let q = typed.lowercased()
        var out: [Suggestion] = []
        func push(_ code: String, _ name: String) {
            if !out.contains(where: { $0.code == code }) && !codes.contains(code) { out.append(Suggestion(code: code, name: name)) }
        }
        if allowAll && "all".hasPrefix(q) && !codes.isEmpty { push("all", "All languages") }
        if allowNone && "none".hasPrefix(q) { push("none", "No subtitles") }
        if style == .openSubtitles {
            for x in Languages.openSubtitlesExtras where x.code.hasPrefix(q) || x.name.lowercased().hasPrefix(q) { push(x.code, x.name) }
        }
        // Exact code first, then names and codes that start with it, then names that contain it
        let ranked = Languages.all.map { e -> (Int, LanguageEntry) in
            let n = e.name.lowercased()
            let keys = [e.code, e.two] + [e.alt].compactMap { $0 }
            if keys.contains(q) || n == q || e.aliases.contains(q) { return (0, e) }
            if n.hasPrefix(q) || e.aliases.contains(where: { $0.hasPrefix(q) }) { return (1, e) }
            if q.count >= 2 && keys.contains(where: { $0.hasPrefix(q) }) { return (2, e) }
            if q.count >= 3 && n.contains(q) { return (3, e) }
            return (9, e)
        }.filter { $0.0 < 9 }.sorted { ($0.0, $0.1.name) < ($1.0, $1.1.name) }
        for (_, e) in ranked { push(style == .openSubtitles ? e.two : e.code, e.name) }
        // An unknown but well-formed code still goes in (there are hundreds of rarer ones)
        if out.isEmpty && style == .fileCodes && q.count == 3 && q.allSatisfy({ $0.isLetter }) { push(q, "\(q.uppercased()) (code)") }
        return Array(out.prefix(6))
    }

    /// The one code a finished token means, or nil if it's ambiguous or unknown
    private func resolve(_ token: String) -> String? {
        let q = token.lowercased()
        if allowNone && q == "none" { return "none" }
        if allowAll && q == "all" { return "all" }
        if style == .openSubtitles {
            if Languages.openSubtitlesExtras.contains(where: { $0.code == q }) { return q }
            if q == "pb" { return "pt-br" }
            return Languages.entry(q)?.two
        }
        if let e = Languages.entry(q) { return e.code }
        let s = suggestions(for: q)
        if s.count == 1 { return s[0].code }
        return nil
    }

    // MARK: Editing

    /// Separators finish a token. Finished tokens that mean one language become chips; the rest stay in the box.
    private func commit(final: Bool) {
        let seps: (Character) -> Bool = { ",; ".contains($0) }
        guard final || input.contains(where: seps) else { return }
        var parts = input.split(whereSeparator: seps).map(String.init)
        var pending = ""
        if !final, let last = input.last, !seps(last), !parts.isEmpty { pending = parts.removeLast() }
        var leftover: [String] = []
        for p in parts {
            if let c = resolve(p) { add(c, clear: false) }
            else if final, let first = suggestions(for: p).first { add(first.code, clear: false) }
            else { leftover.append(p) }
        }
        let rest = (leftover + (pending.isEmpty ? [] : [pending])).joined(separator: " ")
        if rest != input { input = rest }
    }

    private func add(_ code: String, clear: Bool = true) {
        var l = codes
        if code == "all" { l = [] }
        else if code == "none" { l = ["none"] }
        else {
            l.removeAll { $0 == "none" }
            if !l.contains(code) { l.append(code) }
        }
        text = l.joined(separator: ", ")
        if clear { input = "" }
        focused = true
    }

    private func remove(_ code: String) {
        if code == "all" { text = restoreFromAll; return }
        // With an All chip, an empty box would silently mean every language: removing "No subtitles" brings the
        // remembered list back, and removing the last language means no subtitles
        if allowAll && code == "none" { text = restoreFromAll == "none" ? "" : restoreFromAll; return }
        let rest = codes.filter { $0 != code }.joined(separator: ", ")
        text = allowAll && allowNone && rest.isEmpty ? "none" : rest
    }

    /// Fix what's already saved: "eng jpn" -> "eng, jpn", "fra" -> "fre", "Japanese" -> "jpn", duplicates out
    private func tidyStored() {
        var out: [String] = []
        for t in codes {
            let c = resolve(t) ?? t
            if !out.contains(c) { out.append(c) }
        }
        let tidy = out.joined(separator: ", ")
        if tidy != text { text = tidy }
    }
}

/// Wraps chips onto as many lines as they need
struct LangFlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for (i, s) in subviews.enumerated() {
            var sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            // The text box (last) takes the rest of its line
            if i == subviews.count - 1 { sz.width = max(sz.width, bounds.maxX - x) }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: sz.width, height: sz.height))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
