import AppKit
import SwiftUI

// MARK: - Bài đang phát

@MainActor
final class NowPlaying: ObservableObject {
    struct Track: Decodable, Equatable {
        var title = "", artist = "", bundle = ""
        var duration = 0.0, elapsed = 0.0, rate = 0.0, timestamp = 0.0
        var artwork: String?
    }

    @Published private(set) var track = Track()
    @Published private(set) var artwork: NSImage?

    private var process: Process?
    private var input: FileHandle?

    var hasTrack: Bool { !track.title.isEmpty }
    var isPlaying: Bool { hasTrack && track.rate > 0 }
    var sourceApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: track.bundle) }

    func elapsed(at date: Date) -> Double {
        let moved = track.timestamp > 0 ? (date.timeIntervalSince1970 - track.timestamp) * track.rate : 0
        return min(max(0, track.elapsed + moved), max(track.duration, 0))
    }

    func send(_ command: String) {
        try? input?.write(contentsOf: Data((command + "\n").utf8))
    }

    func openSource() {
        guard let url = sourceApp else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func start() {
        guard let library = Bundle.main.privateFrameworksURL?
            .appendingPathComponent("NowPlayingHelper.dylib").path else { return }
        let script = """
        require DynaLoader;
        my $l = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $s = DynaLoader::dl_find_symbol($l, "mydock_stream") or die "symbol";
        DynaLoader::dl_install_xsub("main::go", $s); go();
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        task.arguments = ["-e", script, library]
        let output = Pipe(), commands = Pipe()
        task.standardOutput = output
        task.standardInput = commands
        task.terminationHandler = { _ in
            Task { @MainActor [weak self] in
                self?.update(Track())
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.start()
            }
        }
        do { try task.run() } catch {
            NSLog("AAADock: không chạy được helper nhạc: \(error)")
            return
        }
        process = task
        input = commands.fileHandleForWriting
        let reader = output.fileHandleForReading
        Task.detached { [weak self] in
            do {
                for try await line in reader.bytes.lines {
                    guard let track = try? JSONDecoder().decode(Track.self, from: Data(line.utf8)) else { continue }
                    await self?.update(track)
                }
            } catch {}
        }
    }

    private func update(_ new: Track) {
        if let encoded = new.artwork {
            artwork = Data(base64Encoded: encoded).flatMap { NSImage(data: $0) }
        }
        var plain = new
        plain.artwork = nil
        if plain != track { track = plain }
        if !hasTrack { artwork = nil }
    }
}

// MARK: - Ô nhạc

struct ArtworkView: View {
    @ObservedObject var now: NowPlaying
    @ObservedObject var look = Appearance.shared
    let size: CGFloat

    var body: some View {
        ZStack {
            if let artwork = now.artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                look.accent.opacity(0.25)
                Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundColor(look.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 80 ? 18 : size * 0.25, style: .continuous))
    }
}

/// Ô nhỏ trong thanh dock. Bấm để mở hoặc đóng thẻ nhạc.
struct MusicTile: View {
    @ObservedObject var now: NowPlaying
    @ObservedObject var look = Appearance.shared
    let meter: AudioMeter
    let size: CGFloat
    let showsWave: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ArtworkView(now: now, size: size)
                if showsWave {
                    WaveView(meter: meter, style: look.look.wave, count: 6, color: look.accent)
                        .frame(width: 39, height: size * 0.65)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(now.track.title)\n\(now.track.artist)")
    }
}

/// Phần mọc lên từ thanh dock: ảnh bìa, tên bài, nút điều khiển, sóng, thanh tua.
struct MusicCard: View {
    static let height: CGFloat = 172

    @ObservedObject var now: NowPlaying
    @ObservedObject var look = Appearance.shared
    let meter: AudioMeter
    @State private var dragging: Double?

    var body: some View {
        HStack(spacing: 20) {
            ArtworkView(now: now, size: 130)
                .onTapGesture { now.openSource() }
                .help(tr("Open the playing app", "Mở app đang phát"))
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(now.track.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Text(now.track.artist).font(.system(size: 13)).opacity(0.7).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(now.track.title)
                    controls
                }
                if look.look.wave != .off {
                    WaveView(meter: meter, style: look.look.wave, count: AudioMeter.bandCount, color: look.accent)
                        .frame(height: 44)
                }
                if now.track.duration > 0 { progress }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .frame(width: DockLayout.cardWidth, height: Self.height)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            button("backward.end.fill", tr("Previous", "Bài trước"), size: 15) { now.send("previous") }
            button(now.isPlaying ? "pause.fill" : "play.fill", tr("Play or pause", "Phát hoặc dừng"), size: 18, filled: true) {
                now.send("toggle")
            }
            button("forward.end.fill", tr("Next", "Bài sau"), size: 15) { now.send("next") }
        }
    }

    private func button(_ symbol: String, _ label: String, size: CGFloat, filled: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundColor(filled ? look.onAccent : look.text)
                .frame(width: filled ? 44 : 38, height: filled ? 44 : 38)
                .background { if filled { Circle().fill(look.accent) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let total = now.track.duration
            let current = dragging ?? now.elapsed(at: context.date)
            HStack(spacing: 10) {
                Text(clock(current))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(look.text.opacity(0.2))
                        Capsule().fill(look.accent).frame(width: geo.size.width * current / total)
                    }
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { dragging = min(max(0, $0.location.x / geo.size.width), 1) * total }
                        .onEnded { _ in
                            if let target = dragging { now.send("seek \(target)") }
                            dragging = nil
                        })
                }
                Text(clock(total))
            }
            .font(.system(size: 11).monospacedDigit())
            .opacity(0.85)
            .frame(height: 14)
        }
    }

    private func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Đồng hồ

struct ClockView: View {
    let showsDate: Bool
    private static func formatter(_ format: String, _ locale: String = "vi_VN") -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        return formatter
    }
    private static let time = formatter("HH:mm")
    private static let vietnameseDate = formatter("EEEEE, dd/MM")
    private static let englishDate = formatter("EEE, MMM d", "en_US")
    private static var date: DateFormatter { Language.isVietnamese ? vietnameseDate : englishDate }

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .trailing, spacing: 1) {
                Text(Self.time.string(from: context.date)).font(.system(size: 16, weight: .semibold).monospacedDigit())
                if showsDate { Text(Self.date.string(from: context.date)).font(.system(size: 12)).opacity(0.7) }
            }
            .fixedSize()
        }
    }
}
