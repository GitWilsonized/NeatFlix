import SwiftUI
import AppKit
import CryptoKit

/// One-click ffmpeg: downloads standalone ffmpeg + ffprobe builds (Martin Riedl's build server, SHA-256 checked)
/// into ~/Library/Application Support/Marquee/bin. No Homebrew, no password, nothing system-wide.
/// "Use Homebrew instead" opens Terminal with Homebrew's own installer.
@MainActor
final class FFmpegInstaller: ObservableObject {
    static let shared = FFmpegInstaller()

    enum State: Equatable {
        case idle
        case working(String, Double?)   // message, 0…1 when known
        case failed(String)
        case done
    }
    @Published var state: State = .idle

    static var binDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marquee/bin", isDirectory: true)
    }

    private var arch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }

    var isWorking: Bool { if case .working = state { return true }; return false }

    func install(into model: AppModel) {
        guard !isWorking else { return }
        Task {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: Self.binDir, withIntermediateDirectories: true)
                for (n, tool) in ["ffmpeg", "ffprobe"].enumerated() {
                    state = .working("Downloading \(tool) (\(n + 1) of 2)…", nil)
                    try await fetch(tool, step: n)
                }
                state = .working("Checking it runs…", nil)
                let ffmpeg = Self.binDir.appendingPathComponent("ffmpeg").path
                let ffprobe = Self.binDir.appendingPathComponent("ffprobe").path
                guard await AppModel.toolVersion(ffmpeg) != nil, await AppModel.toolVersion(ffprobe) != nil else {
                    throw InstallError("The download finished but ffmpeg wouldn't start on this Mac.")
                }
                model.ffmpegPath = ffmpeg
                model.ffprobePath = ffprobe
                AppLog.write("Installed standalone ffmpeg into \(Self.binDir.path)")
                state = .done
            } catch {
                state = .failed(error.localizedDescription)
                AppLog.write("ffmpeg install failed: \(error.localizedDescription)")
            }
        }
    }

    private struct InstallError: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private func fetch(_ tool: String, step: Int) async throws {
        let url = URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(arch)/release/\(tool).zip")!
        let (tmp, resp) = try await URLSession.shared.download(from: url)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw InstallError("The download server answered \((resp as? HTTPURLResponse)?.statusCode ?? 0). Try again later or use Homebrew.")
        }
        // The redirect lands on the versioned file; its checksum sits beside it as .sha256
        let final = http.url ?? url
        let (sumData, sumResp) = try await URLSession.shared.data(from: URL(string: final.absoluteString + ".sha256")!)
        guard (sumResp as? HTTPURLResponse)?.statusCode == 200,
              let expected = String(data: sumData, encoding: .utf8)?.split(whereSeparator: { $0 == " " || $0.isNewline }).first?.lowercased() else {
            throw InstallError("Couldn't get the checksum for \(tool), so it wasn't installed.")
        }
        let data = try Data(contentsOf: tmp)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw InstallError("\(tool) didn't match its checksum, so it wasn't installed.") }

        state = .working("Installing \(tool)…", nil)
        let unzipDir = FileManager.default.temporaryDirectory.appendingPathComponent("marquee-ffmpeg-\(UUID().uuidString)")
        let r = await Shell.run("/usr/bin/ditto", ["-x", "-k", tmp.path, unzipDir.path])
        guard r.status == 0 else { throw InstallError("Couldn't unpack \(tool): \(r.stderr)") }
        let found = FileManager.default.enumerator(at: unzipDir, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == tool }
        guard let bin = found else { throw InstallError("\(tool) wasn't in the download.") }
        let dest = Self.binDir.appendingPathComponent(tool)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: bin, to: dest)
        try? FileManager.default.removeItem(at: unzipDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        _ = await Shell.run("/usr/bin/xattr", ["-d", "com.apple.quarantine", dest.path])
        // Apple Silicon only runs signed code; an ad-hoc signature is enough for a local tool
        _ = await Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", dest.path])
    }

    /// Opens Terminal with Homebrew's official installer (asks for the Mac password), then brew install ffmpeg
    func openHomebrewInTerminal() {
        let hasBrew = !Shell.find("brew").isEmpty
        var script = "#!/bin/zsh\nclear\necho '\(appName): installing ffmpeg with Homebrew'\necho\n"
        if !hasBrew {
            script += "echo 'Homebrew will ask for your Mac password (nothing shows while you type).'\n"
            script += "/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"\n"
        }
        script += "eval \"$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv)\"\n"
        script += "brew install ffmpeg && echo && echo 'Done. Switch back to \(appName) and press Check Again.'\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Install ffmpeg (Marquee).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            state = .failed("Couldn't open Terminal: \(error.localizedDescription)")
        }
    }
}

/// The ffmpeg step of the Setup Assistant (and Settings > Tools): a plain "ready" card, or a one-click install
struct FFmpegSetupCard: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var installer = FFmpegInstaller.shared
    @State private var version: String?
    @State private var checked = false

    private var ready: Bool { version != nil && m.ffmpegFound && FileManager.default.isExecutableFile(atPath: m.ffprobePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !checked {
                HStack { ProgressView().controlSize(.small); Text("Checking for ffmpeg…") }
            } else if ready {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 38)).foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ready to go").font(.title3.bold())
                        Text("ffmpeg is installed. Nothing else to do here.").foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.12)))
                Text("Version \(version ?? "") · \(m.ffmpegPath)").font(.caption).foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 14) {
                    Image(systemName: "shippingbox").font(.system(size: 34)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("ffmpeg isn't installed yet").font(.title3.bold())
                        Text("One click downloads it into \(appName)'s own folder. No password, nothing else on your Mac changes, and you can remove it anytime.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.cardRaised.opacity(0.6)))

                switch installer.state {
                case .working(let msg, _):
                    HStack { ProgressView().controlSize(.small); Text(msg) }
                case .failed(let why):
                    Label(why, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    installButton("Try Again")
                default:
                    installButton("Install ffmpeg")
                }
                HStack(spacing: 16) {
                    Button("Use Homebrew instead") { installer.openHomebrewInTerminal() }
                        .buttonStyle(.link)
                    Button("Check Again") { recheck(findAgain: true) }
                        .buttonStyle(.link)
                }
                .font(.caption)
                Text("Without ffmpeg, \(appName) can still identify, rename, add artwork and move files, but can't remux, transcode, embed subtitles, read Blu-ray subtitles or sync subtitle timing.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: m.ffmpegPath) { await check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from Terminal after a Homebrew install
            if !ready { recheck(findAgain: true) }
        }
    }

    private func installButton(_ title: String) -> some View {
        Button {
            installer.install(into: m)
        } label: {
            Label(title, systemImage: "arrow.down.circle.fill").padding(.horizontal, 8).padding(.vertical, 3)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private func recheck(findAgain: Bool) {
        if findAgain {
            let f = Shell.find("ffmpeg"), p = Shell.find("ffprobe")
            if !f.isEmpty { m.ffmpegPath = f }
            if !p.isEmpty { m.ffprobePath = p }
        }
        Task { await check() }
    }

    private func check() async {
        version = await AppModel.toolVersion(m.ffmpegPath)
        checked = true
    }
}
