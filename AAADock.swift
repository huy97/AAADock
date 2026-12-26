import Accelerate
import AppKit
import Combine
import ScreenCaptureKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Dữ liệu

struct DockItem: Identifiable {
    enum Kind { case app, folder, trash }

    var kind = Kind.app
    let id: String
    let name: String
    let url: URL
    let icon: NSImage
    let isRunning: Bool
    var isPinned = true
}

extension UTType {
    static let dockItem = UTType(exportedAs: "com.huylt.aaadock.item")
}

@MainActor
final class DockStore: ObservableObject {
    @Published var items: [DockItem] = []
    @Published var dragging: String?
    @Published var badges: [String: String] = [:]   // đường dẫn app -> nội dung chấm đỏ
    private var observers: [NSObjectProtocol] = []
    private var subscription: AnyCancellable?

    init() {
        reload()
        subscription = Appearance.shared.$options.map { [$0.order, $0.pinned, $0.unpinned, [$0.language.rawValue]] }
            .removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reload() }
        let names = [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification]
        for name in names {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            })
        }
    }

    func reload() {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }
        let runningIDs = Set(running.compactMap { $0.bundleIdentifier })
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

        let options = Appearance.shared.options
        let pins = [finder] + dockTiles("persistent-apps") + options.pinned.map { URL(fileURLWithPath: $0) }

        var seen = Set<String>()
        var result: [DockItem] = []
        for (index, url) in (pins + running.compactMap { $0.bundleURL }).enumerated() {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let id = Bundle(url: url)?.bundleIdentifier ?? url.path
            let isPinned = index < pins.count && !options.unpinned.contains(id)
            guard isPinned || runningIDs.contains(id), seen.insert(id).inserted else { continue }
            result.append(DockItem(
                id: id,
                name: url.deletingPathExtension().lastPathComponent,
                url: url,
                icon: NSWorkspace.shared.icon(forFile: url.path),
                isRunning: runningIDs.contains(id),
                isPinned: isPinned))
        }
        let position = Dictionary(uniqueKeysWithValues: options.order.enumerated().map { ($1, $0) })
        result = result.filter { position[$0.id] != nil }.sorted { position[$0.id]! < position[$1.id]! }
            + result.filter { position[$0.id] == nil }
        for url in dockTiles("persistent-others") where FileManager.default.fileExists(atPath: url.path) {
            guard seen.insert(url.path).inserted else { continue }
            result.append(DockItem(
                kind: .folder, id: url.path, name: url.lastPathComponent, url: url,
                icon: NSWorkspace.shared.icon(forFile: url.path), isRunning: false))
        }
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        result.append(DockItem(
            kind: .trash, id: "trash", name: tr("Trash", "Thùng rác"), url: trash,
            icon: NSImage(named: NSImage.trashEmptyName) ?? NSWorkspace.shared.icon(forFile: trash.path),
            isRunning: false))
        items = result
    }

    /// Đọc (không sửa) danh sách app và thư mục đang ghim trên Dock của macOS.
    private func dockTiles(_ key: String) -> [URL] {
        let tiles = UserDefaults(suiteName: "com.apple.dock")?
            .array(forKey: key) as? [[String: Any]] ?? []
        return tiles.compactMap { tile in
            guard let data = tile["tile-data"] as? [String: Any],
                  let file = data["file-data"] as? [String: Any],
                  let string = file["_CFURLString"] as? String else { return nil }
            return string.hasPrefix("file:") ? URL(string: string) : URL(fileURLWithPath: string)
        }
    }

    func open(_ item: DockItem) {
        if item.kind == .app {
            NSWorkspace.shared.openApplication(at: item.url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    // Sắp xếp và ghim

    var apps: [DockItem] { items.filter { $0.kind == .app } }

    func move(_ id: String, to index: Int) {
        var order = apps.map(\.id)
        guard let from = order.firstIndex(of: id) else { return }
        order.remove(at: from)
        order.insert(id, at: min(max(0, index), order.count))
        Appearance.shared.options.order = order
    }

    func pin(_ url: URL) {
        let id = Bundle(url: url)?.bundleIdentifier ?? url.path
        var options = Appearance.shared.options
        options.unpinned.removeAll { $0 == id }
        if !options.pinned.contains(url.path) { options.pinned.append(url.path) }
        Appearance.shared.options = options
    }

    func unpin(_ item: DockItem) {
        guard item.kind == .app, item.id != "com.apple.finder" else { return }
        var options = Appearance.shared.options
        options.pinned.removeAll { $0 == item.url.path }
        if !options.unpinned.contains(item.id) { options.unpinned.append(item.id) }
        Appearance.shared.options = options
    }

    /// Thả file lên icon: app thì ghim, Thùng rác thì bỏ vào rác, còn lại mở bằng app đó.
    func drop(_ files: [URL], on item: DockItem?) {
        guard !files.isEmpty else { return }
        if item?.kind == .trash {
            NSWorkspace.shared.recycle(files)
        } else if files.allSatisfy({ $0.pathExtension == "app" }) {
            files.forEach(pin)
        } else if let item, item.kind == .app {
            NSWorkspace.shared.open(files, withApplicationAt: item.url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func runningApp(_ item: DockItem) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: item.id).first
    }
}

// MARK: - Trợ năng: chấm đỏ và chừa chỗ cho cửa sổ

/// Cần quyền Accessibility. Gọi AX ở hàng đợi riêng vì app bị treo có thể trả lời chậm.
final class AccessibilityBridge: @unchecked Sendable {
    private static let fitKey = "fitWindows"
    private let queue = DispatchQueue(label: "mydock.accessibility")
    private var timer: Timer?
    private var fitTimer: Timer?
    private var fitUntil = Date.distantPast
    private var zones: (@MainActor () -> [Zone])?
    private var monitors: [Any?] = []
    // Chỉ dùng trên queue
    private var lastFrames: [CGWindowID: CGRect] = [:]
    private var refused: [CGWindowID: CGRect] = [:]

    /// Màn hình có dock (gốc toạ độ ở góc trên trái) và phần đáy phải chừa ra.
    struct Zone {
        let screen: CGRect
        let reserved: CGFloat
    }

    static var fitWindows: Bool {
        get { UserDefaults.standard.object(forKey: fitKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: fitKey) }
    }

    @MainActor func start(store: DockStore, zones: @escaping @MainActor () -> [Zone]) {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        self.zones = zones
        let slow = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self, weak store] _ in
            MainActor.assumeIsolated {
                guard let self, let store else { return }
                self.tick(store)
                self.fitOnce()
            }
        }
        slow.tolerance = 0.5
        timer = slow
        // Cửa sổ chỉ đổi cỡ sau khi nhả chuột, bấm phím tắt hoặc đổi app, nên chỉ dò dày ở những lúc đó.
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .flagsChanged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitSoon() }
        }]
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            monitors.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fitSoon() }
            })
        }
        fitSoon()
    }

    /// Dò mỗi 0,2 giây trong 1,5 giây tới.
    @MainActor private func fitSoon() {
        fitUntil = Date().addingTimeInterval(1.5)
        guard fitTimer == nil else { return }
        fitTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fitOnce()
                guard Date() > self.fitUntil else { return }
                self.fitTimer?.invalidate()
                self.fitTimer = nil
            }
        }
    }

    @MainActor private func fitOnce() {
        guard Self.fitWindows, Appearance.shared.options.autoHide == .off,
              NSEvent.pressedMouseButtons == 0, AXIsProcessTrusted(), let zones = zones?() else { return }
        queue.async {
            guard self.fitAll(zones) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.fitSoon() } }
        }
    }

    @MainActor private func tick(_ store: DockStore) {
        guard AXIsProcessTrusted() else { return }
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        let dockPID = dock?.processIdentifier

        queue.async { [weak self, weak store] in
            guard let self else { return }
            if let dockPID {
                let badges = self.readBadges(dockPID)
                DispatchQueue.main.async {
                    guard let store, store.badges != badges else { return }
                    store.badges = badges
                }
            }
        }
    }

    private func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    /// Dock gốc vẫn giữ nội dung chấm đỏ kể cả khi đang ẩn.
    private func readBadges(_ pid: pid_t) -> [String: String] {
        let lists = value(AXUIElementCreateApplication(pid), kAXChildrenAttribute) as? [AXUIElement] ?? []
        var badges: [String: String] = [:]
        for list in lists {
            for tile in value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard let label = value(tile, "AXStatusLabel") as? String, !label.isEmpty,
                      let url = value(tile, kAXURLAttribute) as? URL else { continue }
                badges[url.path] = label
            }
        }
        return badges
    }

    /// Thu ngắn mọi cửa sổ chạm đáy màn hình có dock (phóng to hoặc xếp cạnh).
    /// Trả về true nếu còn cửa sổ vừa đổi khung, cần dò lại.
    private func fitAll(_ zones: [Zone]) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var frames: [CGWindowID: CGRect] = [:]
        var moving = false
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  let zone = zones.first(where: { $0.screen.contains(CGPoint(x: frame.midX, y: frame.midY)) }),
                  abs(frame.maxY - zone.screen.maxY) <= 20 else { continue }
            frames[id] = frame
            let height = zone.screen.maxY - zone.reserved - frame.minY
            // Đợi cửa sổ đứng yên để không tranh với hiệu ứng phóng to.
            guard height > 200, refused[id] != frame else { continue }
            guard lastFrames[id] == frame else { moving = true; continue }
            if !fit(pid, frame, height: height) { refused[id] = frame }
        }
        lastFrames = frames
        refused = refused.filter { frames[$0.key] == $0.value }
        return moving
    }

    /// Trả về false nếu app không cho đổi cỡ, để không thử lại mãi.
    private func fit(_ pid: pid_t, _ frame: CGRect, height: CGFloat) -> Bool {
        let windows = value(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard let window = windows.first(where: { self.frame(of: $0).map { near($0, frame) } ?? false }),
              value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(window, "AXFullScreen") as? Bool != true else { return false }
        var size = CGSize(width: frame.width, height: height)
        guard let newSize = AXValueCreate(.cgSize, &size) else { return false }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, newSize)
        return self.frame(of: window).map { $0.maxY < frame.maxY - 1 } ?? false
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        guard let position = value(window, kAXPositionAttribute), let size = value(window, kAXSizeAttribute) else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    private func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }
}

// MARK: - Sóng nhạc

/// Nghe âm thanh hệ thống (YouTube, Spotify...) và tách thành các dải tần.
/// Chỉ phân tích trong bộ nhớ: không ghi file, không gửi đi đâu.
final class AudioMeter: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    static let bandCount = 48
    private static let log2n: vDSP_Length = 10
    private static let fftSize = 1024

    // Chỉ dùng trên main thread
    @Published var levels = [CGFloat](repeating: 0, count: AudioMeter.bandCount)
    private var enabled = true
    private var stream: SCStream?
    private var starting = false
    private var active = false

    // Chỉ dùng trên audioQueue
    private let audioQueue = DispatchQueue(label: "mydock.audio")
    private var pending: [Float] = []
    private var smoothed = [Float](repeating: 0, count: AudioMeter.bandCount)
    private let fft = vDSP_create_fftsetup(AudioMeter.log2n, FFTRadix(kFFTRadix2))!
    private let window: [Float] = {
        var w = [Float](repeating: 0, count: AudioMeter.fftSize)
        vDSP_hann_window(&w, vDSP_Length(AudioMeter.fftSize), Int32(vDSP_HANN_DENORM))
        return w
    }()

    @MainActor func setEnabled(_ value: Bool) {
        enabled = value
        if value { start() } else { stop() }
    }

    /// Chỉ thu âm khi có nhạc đang phát.
    @MainActor func setActive(_ value: Bool) {
        guard value != active else { return }
        active = value
        if value { start() } else { stop() }
    }

    @MainActor private func start() {
        guard active, enabled, stream == nil, !starting else { return }
        starting = true
        Task { @MainActor in
            defer { starting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: false)
                guard let display = content.displays.first else { return }
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48_000
                config.channelCount = 1
                // API bắt buộc có phần hình, nên để nhỏ nhất và không đọc nó.
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

                let new = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                                   configuration: config, delegate: self)
                try new.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
                try await new.startCapture()
                stream = new
                if !enabled || !active { stop() }
            } catch {
                NSLog("AAADock: không bắt được âm thanh: \(error)")
            }
        }
    }

    @MainActor private func stop() {
        guard let old = stream else { return }
        stream = nil
        levels = [CGFloat](repeating: 0, count: Self.bandCount)
        Task { try? await old.stopCapture() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            guard self.stream === stream else { return }
            self.stream = nil
            self.levels = [CGFloat](repeating: 0, count: Self.bandCount)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let buffer = list.first, let data = buffer.mData else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
        }
        guard pending.count >= Self.fftSize * 2 else { return }
        let block = Array(pending.suffix(Self.fftSize))
        pending.removeAll(keepingCapacity: true)
        analyze(block)
    }

    private func analyze(_ block: [Float]) {
        let half = Self.fftSize / 2
        var input = [Float](repeating: 0, count: Self.fftSize)
        vDSP_vmul(block, 1, window, 1, &input, 1, vDSP_Length(Self.fftSize))

        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                input.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2,
                              &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(fft, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // Chia dải theo thang log: khoảng 47 Hz đến 16 kHz.
        let maxBin: Float = 340
        for band in 0..<Self.bandCount {
            let low = pow(maxBin, Float(band) / Float(Self.bandCount))
            let high = pow(maxBin, Float(band + 1) / Float(Self.bandCount))
            let first = Int(low)
            let last = min(half - 1, max(first, Int(high)))
            let peak = mags[first...last].max() ?? 0
            let decibels = 20 * log10(max(peak / Float(half), 1e-6))
            let level = min(1, max(0, (decibels + 60) / 55))
            // Lên nhanh, xuống từ từ cho mượt.
            let old = smoothed[band]
            let next = level > old ? old + (level - old) * 0.84 : old * 0.74
            smoothed[band] = next < 0.005 ? 0 : next
        }
        let output = smoothed.map { CGFloat($0) }
        DispatchQueue.main.async {
            guard self.stream != nil, self.levels != output else { return }
            self.levels = output
        }
    }
}

struct WaveView: View {
    @ObservedObject var meter: AudioMeter
    let style: WaveStyle
    let count: Int
    let color: Color

    var body: some View {
        Canvas { context, size in
            let group = max(1, meter.levels.count / count)
            let levels = stride(from: 0, to: meter.levels.count, by: group).map {
                meter.levels[$0..<min($0 + group, meter.levels.count)].max() ?? 0
            }
            switch style {
            case .bars: context.fill(bars(levels, size), with: .color(color))
            case .dots: context.fill(dots(levels, size), with: .color(color))
            case .line:
                let phase = Date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000) * 2.2
                for (index, width) in [2.4, 1.7, 1.1].enumerated() {
                    context.stroke(ribbon(levels, size, phase: phase + Double(index) * 1.6),
                                   with: .color(color.opacity(1 - Double(index) * 0.3)), lineWidth: width)
                }
            case .off: break
            }
        }
        .allowsHitTesting(false)
    }

    private func bars(_ levels: [CGFloat], _ size: CGSize) -> Path {
        let step = size.width / CGFloat(levels.count), radius = min(2, step * 0.3)
        var path = Path()
        for (i, level) in levels.enumerated() {
            let height = max(3, level * size.height)
            path.addRoundedRect(
                in: CGRect(x: (CGFloat(i) + 0.2) * step, y: (size.height - height) / 2, width: step * 0.6, height: height),
                cornerSize: CGSize(width: radius, height: radius))
        }
        return path
    }

    private func dots(_ levels: [CGFloat], _ size: CGSize) -> Path {
        let step = size.width / CGFloat(levels.count), side = min(5, step * 0.65)
        var path = Path()
        for (i, level) in levels.enumerated() {
            path.addEllipse(in: CGRect(x: (CGFloat(i) + 0.5) * step - side / 2,
                                       y: (size.height - side) * (0.75 - level * 0.7), width: side, height: side))
        }
        return path
    }

    private func ribbon(_ levels: [CGFloat], _ size: CGSize, phase: Double) -> Path {
        let small = size.width < 100, scale = small ? 6.0 : 22.0
        var path = Path()
        for x in stride(from: 0, through: size.width, by: small ? 1.5 : 4) {
            let part = x / size.width, at = part * CGFloat(levels.count - 1), low = Int(at)
            let level = levels[low] + (levels[min(low + 1, levels.count - 1)] - levels[low]) * (at - CGFloat(low))
            let wave = sin(x / scale + phase) * 0.7 + sin(x / scale * 1.9 - phase * 1.3) * 0.3
            let point = CGPoint(x: x, y: size.height * (0.5 + 0.48 * sin(.pi * part) * level * wave))
            if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

// MARK: - Bố cục

enum DockPanel { case music, search, status, agents }

/// Trạng thái riêng của dock trên từng màn hình.
@MainActor
final class DockScreen: ObservableObject {
    @Published var width: CGFloat = 1440
    @Published var mouseX: CGFloat?
    @Published var hidden = false
    @Published var panel: DockPanel?
    @Published var pressed: String?
}

@MainActor
struct DockLayout {
    nonisolated static let flare: CGFloat = 38
    nonisolated static let edge: CGFloat = 24
    nonisolated static let gap: CGFloat = 16
    nonisolated static let cardWidth: CGFloat = 560
    nonisolated static let clockWidth: CGFloat = 74
    nonisolated static let extrasGap: CGFloat = 10
    nonisolated static let searchFieldWidth: CGFloat = 130
    nonisolated static func margin(_ form: DockForm) -> CGFloat { form == .floating ? 8 : 0 }
    nonisolated static func statusWidth(_ count: Int) -> CGFloat { CGFloat(count) * 26 + 14 }

    let count: Int
    let screenWidth: CGFloat
    let hasTrack: Bool
    let options = Appearance.shared.options
    let look = Appearance.shared.look
    let statusCount = SystemStatus.shared.parts.count
    let agentCount = AgentMonitor.shared.agents.count

    private static let separator = gap * 2 + 1
    var hasMiniWave: Bool { options.miniWave && look.wave != .off }
    var musicWidth: CGFloat { iconSize + (hasMiniWave ? 51 : 0) }
    var searchWidth: CGFloat {
        switch options.search {
        case .off: return 0
        case .icon: return iconSize + options.spacing
        case .field: return Self.searchFieldWidth + options.spacing
        }
    }
    private var leading: CGFloat { Self.edge + (hasTrack ? musicWidth + Self.separator : 0) + searchWidth }
    private var statusWidth: CGFloat { statusCount > 0 ? Self.statusWidth(statusCount) : 0 }
    var hasExtras: Bool { options.agents || statusCount > 0 }
    /// Ô agent và ô trạng thái nằm chung một cụm.
    private var extrasWidth: CGFloat {
        statusWidth + (options.agents ? AgentTile.width : 0) + (options.agents && statusCount > 0 ? Self.extrasGap : 0)
    }
    private var trailing: CGFloat {
        Self.edge + (hasExtras ? extrasWidth + Self.separator : 0)
            + (options.clock ? Self.clockWidth + Self.separator : 0)
    }

    /// Tự thu nhỏ icon khi có quá nhiều app.
    var iconSize: CGFloat {
        let squares = CGFloat(count) + (hasTrack ? 1 : 0) + (options.search == .icon ? 1 : 0)
        var fixed = Self.flare * 2 + Self.edge * 2 + options.spacing * CGFloat(count)
        if hasTrack { fixed += (hasMiniWave ? 51 : 0) + Self.separator }
        if options.search == .field { fixed += Self.searchFieldWidth }
        if hasExtras { fixed += extrasWidth + Self.separator }
        if options.clock { fixed += Self.clockWidth + Self.separator }
        return max(16, min(options.iconSize, (screenWidth - fixed) / max(squares, 1)).rounded(.down))
    }
    var iconsWidth: CGFloat { CGFloat(count) * iconSize + CGFloat(max(0, count - 1)) * options.spacing }
    var barHeight: CGFloat { max(50, iconSize + 24) }
    var contentWidth: CGFloat { leading + iconsWidth + trailing }
    var windowWidth: CGFloat {
        look.form == .full ? screenWidth : max(contentWidth, Self.cardWidth + 120) + Self.flare * 2
    }
    var contentLeft: CGFloat { (windowWidth - contentWidth) / 2 }
    var iconsStart: CGFloat { contentLeft + leading }
    var margin: CGFloat { Self.margin(look.form) }
    var headroom: CGFloat { iconSize * (options.magnification - 1) }
    var cardLeft: CGFloat {
        let center = (windowWidth - Self.cardWidth) / 2
        switch look.card {
        case .left: return min(center, contentLeft + 60)
        case .center: return center
        case .right: return max(center, contentLeft + contentWidth - Self.cardWidth - 60)
        }
    }

    func rise(_ panel: DockPanel?) -> CGFloat {
        switch panel {
        case .music: return MusicCard.height
        case .search: return SearchCard.height
        case .status: return StatusCard.height(statusCount)
        case .agents: return AgentCard.height(agentCount)
        case nil: return 0
        }
    }

    /// Ô mở thẻ tại vị trí x.
    func tile(at x: CGFloat) -> DockPanel? {
        let right = contentLeft + contentWidth - Self.edge - (options.clock ? Self.clockWidth + Self.separator : 0)
        if hasTrack, x >= contentLeft + Self.edge, x < contentLeft + Self.edge + musicWidth { return .music }
        if options.search != .off, x >= iconsStart - searchWidth, x < iconsStart - options.spacing { return .search }
        if statusCount > 0, x >= right - statusWidth, x < right { return .status }
        if options.agents, x >= right - extrasWidth, x < right - extrasWidth + AgentTile.width { return .agents }
        return nil
    }

    /// Icon tại vị trí x, tính cả khoảng hở hai bên để không có chỗ chết giữa các icon.
    func index(at x: CGFloat, mouseX: CGFloat?) -> Int? {
        let widths = (0..<count).map { iconSize * scale(at: $0, mouseX: mouseX) + options.spacing }
        var edge = iconsStart + (iconsWidth + options.spacing - widths.reduce(0, +)) / 2 - options.spacing / 2
        guard x >= edge else { return nil }
        for (index, width) in widths.enumerated() {
            edge += width
            if x < edge { return index }
        }
        return nil
    }

    func scale(at index: Int, mouseX: CGFloat?) -> CGFloat {
        guard let mouseX else { return 1 }
        let center = iconsStart + CGFloat(index) * (iconSize + options.spacing) + iconSize / 2
        let distance = abs(mouseX - center), range: CGFloat = 100
        guard distance < range else { return 1 }
        return 1 + (options.magnification - 1) * (cos(distance / range * .pi) + 1) / 2
    }
}

// MARK: - Giao diện

struct AppIcon: View {
    @ObservedObject var look = Appearance.shared
    let item: DockItem
    let size: CGFloat

    var body: some View {
        let custom = item.kind == .app ? look.image(look.options.icons[item.id]) : nil
        let shape = item.kind == .app ? look.options.iconShape : .original
        let image = Image(nsImage: custom ?? item.icon).resizable()
        if custom == nil && shape == .original {
            image.frame(width: size, height: size).scaleEffect(Self.scale(of: item)).frame(width: size, height: size)
        } else {
            image.scaledToFill()
                .frame(width: size, height: size)
                .scaleEffect(custom == nil ? Self.margin : 1)
                .clipShape(RoundedRectangle(cornerRadius: size * (shape == .round ? 0.5 : 0.24), style: .continuous))
        }
    }

    /// Icon macOS chừa viền trong suốt quanh hình; phóng lên để hình lấp đúng cỡ đã chọn.
    private static let margin: CGFloat = 1.24
    private static var scales: [String: CGFloat] = [:]

    private static func scale(of item: DockItem) -> CGFloat {
        if let known = scales[item.url.path] { return known }
        let filled = filledPart(of: item.icon)
        let scale = item.kind == .app && filled <= 0.9 ? margin : min(margin, 1 / max(filled, 0.5))
        scales[item.url.path] = scale
        return scale
    }

    /// Phần hình thật chiếm bao nhiêu so với khung icon.
    private static func filledPart(of icon: NSImage) -> CGFloat {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
        }
        let solid = pixels.indices.filter { pixels[$0] > 128 }
        let columns = solid.map { $0 % side }, rows = solid.map { $0 / side }
        guard let left = columns.min(), let right = columns.max(), let top = rows.min(), let bottom = rows.max() else { return 1 }
        return CGFloat(max(right - left, bottom - top) + 1) / CGFloat(side)
    }
}

/// Vẽ sẵn thành một hình để số không rung so với chấm khi icon phóng to.
struct BadgeView: View {
    let text: String
    let side: CGFloat
    private static var cache: [String: NSImage] = [:]
    private static let margin: CGFloat = 4

    var body: some View {
        if let image = Self.image(text, side) {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: image.size.width, height: image.size.height)
                .padding(-Self.margin)
        }
    }

    private static func image(_ text: String, _ side: CGFloat) -> NSImage? {
        let key = "\(text)|\(side)"
        if let known = cache[key] { return known }
        let renderer = ImageRenderer(content: BadgeShape(text: text, side: side).padding(margin))
        renderer.scale = 4
        if cache.count > 100 { cache.removeAll() }
        cache[key] = renderer.nsImage
        return cache[key]
    }
}

private struct BadgeShape: View {
    let text: String
    let side: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: side * 0.66, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundColor(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, text.count > 1 ? side * 0.28 : 0)
            .frame(minWidth: side, minHeight: side, maxHeight: side)
            .background(Capsule().fill(LinearGradient(colors: [RGB(0xff5147).color, RGB(0xe8261c).color],
                                                      startPoint: .top, endPoint: .bottom)))
            .shadow(color: .black.opacity(0.35), radius: side * 0.08, y: side * 0.05)
    }
}

struct DockView: View {
    @ObservedObject var store: DockStore
    @ObservedObject var now: NowPlaying
    @ObservedObject var state: DockScreen
    @ObservedObject var look = Appearance.shared
    @ObservedObject var status = SystemStatus.shared
    @ObservedObject var agents = AgentMonitor.shared
    let search: SearchModel
    let meter: AudioMeter

    var body: some View {
        let layout = DockLayout(count: store.items.count, screenWidth: state.width, hasTrack: now.hasTrack)
        let rise = layout.rise(state.panel)
        ZStack(alignment: .bottom) {
            DockBackground(shape: DockShape(rise: rise, cardLeft: layout.cardLeft, form: look.look.form,
                                            barHeight: layout.barHeight))
            VStack(spacing: 0) {
                // Khung cao dần theo nền nên nội dung thẻ lộ ra cùng lúc với nền.
                Color.clear
                    .frame(width: DockLayout.cardWidth, height: rise)
                    .overlay(alignment: .top) {
                        if let panel = state.panel { card(panel).transition(.opacity) }
                    }
                    .clipped()
                    .padding(.leading, layout.cardLeft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                bar(layout)
            }
            .padding(.bottom, layout.margin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .foregroundColor(look.text)
        .offset(y: state.hidden ? layout.barHeight + layout.margin + layout.headroom + 10 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: state.panel)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: layout.agentCount)
        .animation(.easeOut(duration: 0.24), value: state.hidden)
    }

    @ViewBuilder private func card(_ panel: DockPanel) -> some View {
        switch panel {
        case .music: MusicCard(now: now, meter: meter)
        case .search: SearchCard(model: search) { state.panel = nil }
        case .status: StatusCard()
        case .agents: AgentCard()
        }
    }

    private func toggle(_ panel: DockPanel) { state.panel = state.panel == panel ? nil : panel }

    private func bar(_ layout: DockLayout) -> some View {
        HStack(spacing: DockLayout.gap) {
            if now.hasTrack {
                MusicTile(now: now, meter: meter, size: layout.iconSize, showsWave: layout.hasMiniWave) { toggle(.music) }
                    .frame(width: layout.musicWidth, alignment: .leading)
                    .contextMenu { menu }
                divider
            }
            HStack(spacing: look.options.spacing) {
                if look.options.search != .off { SearchTile(size: layout.iconSize) { toggle(.search) } }
                HStack(alignment: .bottom, spacing: look.options.spacing) {
                    ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                        icon(item, size: layout.iconSize, scale: layout.scale(at: index, mouseX: state.mouseX))
                    }
                }
                .frame(width: layout.iconsWidth, height: layout.iconSize, alignment: .bottom)
                .animation(.easeOut(duration: 0.12), value: state.mouseX)
                .animation(.easeOut(duration: 0.18), value: store.items.map(\.id))
            }
            if layout.hasExtras {
                divider
                HStack(spacing: DockLayout.extrasGap) {
                    if look.options.agents { AgentTile { toggle(.agents) } }
                    if layout.statusCount > 0 { StatusTile { toggle(.status) } }
                }
                .contextMenu { menu }
            }
            if look.options.clock {
                divider
                ClockView(showsDate: look.options.date)
                    .frame(width: DockLayout.clockWidth, alignment: .trailing)
                    .contextMenu { menu }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: layout.barHeight)
        .contentShape(Rectangle())
        .onTapGesture { state.panel = nil }
        .contextMenu { menu }
        .onDrop(of: [.fileURL], delegate: DockDrop(store: store, item: nil))
    }

    private var divider: some View {
        Rectangle().fill(look.text.opacity(0.18)).frame(width: 1, height: 30)
    }

    @ViewBuilder private func icon(_ item: DockItem, size: CGFloat, scale: CGFloat) -> some View {
        let view = AppIcon(item: item, size: size)
            .overlay(alignment: .topTrailing) {
                if look.options.badges, let badge = store.badges[item.url.path] {
                    BadgeView(text: badge, side: max(15, size * 0.38))
                        .offset(x: size * 0.13, y: -size * 0.13)
                }
            }
            // Phóng cả cụm một lần; không tính lại cỡ theo từng khung hình.
            .scaleEffect(scale, anchor: .bottom)
            .frame(width: size * scale, height: size * scale, alignment: .bottom)
            .overlay(alignment: .bottom) {
                if item.isRunning && look.look.indicator != .off {
                    Capsule().fill(look.accent)
                        .frame(width: look.look.indicator == .dot ? 4 : 14, height: 4)
                        .offset(y: 7)
                }
            }
            .contentShape(Rectangle())
            .opacity(store.dragging == item.id ? 0.35 : 1)
            .brightness(state.pressed == item.id ? -0.3 : 0)
            .accessibilityElement()
            .accessibilityLabel(item.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { store.open(item) }
            .help(item.name)
            .contextMenu {
                Button(tr("Open \(item.name)", "Mở \(item.name)")) { store.open(item) }
                if item.isRunning {
                    Button(tr("Hide", "Ẩn")) { store.runningApp(item)?.hide() }
                    Button(tr("Quit \(item.name)", "Thoát \(item.name)")) { store.runningApp(item)?.terminate() }
                }
                if item.kind == .app && item.id != "com.apple.finder" {
                    Button(item.isPinned ? tr("Unpin", "Bỏ ghim") : tr("Pin to Dock", "Ghim vào dock")) {
                        if item.isPinned { store.unpin(item) } else { store.pin(item.url) }
                    }
                }
                Divider()
                menu
            }
            .onDrop(of: [.dockItem, .fileURL], delegate: DockDrop(store: store, item: item))
        if item.kind == .app {
            view.onDrag {
                store.dragging = item.id
                return NSItemProvider(item: Data(item.id.utf8) as NSData, typeIdentifier: UTType.dockItem.identifier)
            }
        } else {
            view
        }
    }

    @ViewBuilder private var menu: some View {
        Button(tr("AAADock Settings...", "Cài đặt AAADock...")) { SettingsWindow.show(store: store) }
        Button(tr("Reload List", "Tải lại danh sách")) { store.reload() }
        Button(tr("Quit AAADock", "Tắt AAADock")) { NSApp.terminate(nil) }
    }
}

struct DockDrop: DropDelegate {
    let store: DockStore
    let item: DockItem?

    private func isInternal(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.dockItem]) }

    func dropEntered(info: DropInfo) {
        guard isInternal(info), let item, item.kind == .app, let dragging = store.dragging, dragging != item.id,
              let index = store.apps.firstIndex(where: { $0.id == item.id }) else { return }
        store.move(dragging, to: index)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isInternal(info) ? .move : .copy) }

    func performDrop(info: DropInfo) -> Bool {
        if isInternal(info) {
            if item?.kind == .trash, let dragged = store.items.first(where: { $0.id == store.dragging }) {
                store.unpin(dragged)
            }
            store.dragging = nil
            return true
        }
        let providers = info.itemProviders(for: [.fileURL])
        let group = DispatchGroup()
        let lock = NSLock()
        var files: [URL] = []
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.withLock { files.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { store.drop(files, on: item) } }
        return !providers.isEmpty
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("AAADock: không đổi được mục tự mở: \(error)")
        }
    }
}

// MARK: - Cửa sổ

/// Chỉ nhận bàn phím khi ô tìm kiếm đang mở, để không cướp chỗ gõ của app khác.
final class DockWindow: NSPanel {
    var acceptsKeyboard = false
    override var canBecomeKey: Bool { acceptsKeyboard }

    weak var controller: DockController?
    private var press: (point: NSPoint, item: DockItem)?
    private var pressedTile = false

    /// Tự nhận cú bấm vào icon: SwiftUI bỏ mất cú bấm khi tay nhích vài px vì coi đó là kéo.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            press = nil
            pressedTile = false
            if let controller, !controller.isDrawn(at: event.locationInWindow) { controller.state.panel = nil }
            if !event.modifierFlags.contains(.control), let tile = controller?.tile(at: event.locationInWindow) {
                pressedTile = true
                controller?.toggle(tile)
                return
            }
            if !event.modifierFlags.contains(.control), let item = controller?.item(at: event.locationInWindow) {
                press = (event.locationInWindow, item)
                controller?.state.pressed = item.id
            }
        case .leftMouseDragged:
            if pressedTile { return }
            if let press {
                let point = event.locationInWindow
                if hypot(point.x - press.point.x, point.y - press.point.y) < 8 { return }
                release()
            }
        case .leftMouseUp:
            if pressedTile {
                pressedTile = false
                return
            }
            if let item = press?.item {
                release()
                super.sendEvent(event)
                controller?.click(item)
                return
            }
        default: break
        }
        super.sendEvent(event)
    }

    private func release() {
        press = nil
        controller?.state.pressed = nil
    }
}

/// Tự theo dõi chuột vì dock không bao giờ là cửa sổ đang active.
final class DockHostingView: NSHostingView<DockView> {
    weak var controller: DockController?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = tracking { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        controller?.mouseMoved(to: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.state.mouseX = nil
    }
}

/// Một dock trên một màn hình.
@MainActor
final class DockController: NSObject, NSWindowDelegate {
    let state = DockScreen()
    private(set) var screen: NSScreen
    private let store: DockStore
    private let now: NowPlaying
    private let search = SearchModel()
    private let window = DockWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
    private var subscription: AnyCancellable?
    private var lastInside = Date()
    private var lastMouse = NSEvent.mouseLocation
    private var acceptedAt = Date.distantPast

    init(screen: NSScreen, store: DockStore, now: NowPlaying, meter: AudioMeter) {
        self.screen = screen
        self.store = store
        self.now = now
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        search.loadApps()
        window.delegate = self
        window.controller = self
        let host = DockHostingView(rootView: DockView(store: store, now: now, state: state, search: search, meter: meter))
        host.controller = self
        host.sizingOptions = []
        window.contentView = host
        place()
        window.orderFrontRegardless()
        place()
        // @Published báo trước khi đổi; đụng tới cửa sổ lúc đó sẽ vẽ ra hình cũ.
        subscription = state.$panel.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.panelChanged(to: $0) }
    }

    func close() {
        subscription = nil
        window.orderOut(nil)
        window.contentView = nil
    }

    var layout: DockLayout {
        DockLayout(count: store.items.count, screenWidth: screen.frame.width, hasTrack: now.hasTrack)
    }

    func move(to new: NSScreen) {
        screen = new
        place()
    }

    /// Cửa sổ luôn chừa sẵn chỗ cho thẻ cao nhất: đổi cỡ lúc mở sẽ làm hiệu ứng bị giật.
    /// Phần trong suốt vẫn nuốt cú bấm, nên `trackMouse` tắt nhận chuột khi con trỏ ở đó.
    func place() {
        if state.width != screen.frame.width { state.width = screen.frame.width }
        let layout = layout
        let rise = max(MusicCard.height, SearchCard.height, StatusCard.height(4), AgentCard.height(AgentCard.maxRows), layout.headroom)
        window.level = Appearance.shared.options.aboveLaunchpad ? Self.aboveLaunchpad : Self.normal
        let frame = NSRect(x: (screen.frame.midX - layout.windowWidth / 2).rounded(), y: screen.frame.minY,
                           width: layout.windowWidth, height: layout.barHeight + layout.margin + rise + 4)
        if frame != window.frame { window.setFrame(frame, display: true) }
        WindowBlur.set(Appearance.shared.blurRadius, on: window)
    }
    // Đo trên macOS 15: Launchpad ở lớp 27, Dock gốc nhảy lên 29 khi Launchpad mở.
    private static let normal = NSWindow.Level(25)
    private static let aboveLaunchpad = NSWindow.Level(30)

    private func panelChanged(to panel: DockPanel?) {
        SystemStatus.shared.detailed = panel == .status
        trackMouse()
        if panel == .search {
            window.acceptsKeyboard = true
            window.makeKey()
        } else if window.acceptsKeyboard {
            window.acceptsKeyboard = false
            // Trả bàn phím lại cho app đang dùng.
            if window.isKeyWindow {
                window.orderOut(nil)
                window.orderFrontRegardless()
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if state.panel == .search { state.panel = nil }
    }

    /// Trả về true nếu phím đã được ô tìm kiếm dùng.
    func handleKey(_ event: NSEvent) -> Bool {
        guard state.panel == .search, event.window === window else { return false }
        switch event.keyCode {
        case 53: state.panel = nil
        case 125: search.move(1)
        case 126: search.move(-1)
        default: return false
        }
        return true
    }

    /// Khi icon đang phóng to thì phần nhô lên khỏi thanh vẫn tính là dock, để không co giãn liên tục ở mép.
    private func top(_ layout: DockLayout) -> CGFloat {
        layout.margin + layout.barHeight + (state.mouseX == nil ? 0 : layout.headroom)
    }

    func item(at point: NSPoint) -> DockItem? {
        let layout = layout
        guard !state.hidden, point.y >= 0, point.y <= top(layout),
              let index = layout.index(at: point.x, mouseX: state.mouseX), store.items.indices.contains(index) else { return nil }
        return store.items[index]
    }

    /// Chỉ nhận chuột khi con trỏ nằm trên thanh dock hoặc trên thẻ đang mở.
    func trackMouse() {
        guard store.dragging == nil else { return }
        let mouse = NSEvent.mouseLocation
        let point = NSPoint(x: mouse.x - window.frame.minX, y: mouse.y - window.frame.minY)
        let step = NSPoint(x: mouse.x - lastMouse.x, y: mouse.y - lastMouse.y)
        lastMouse = mouse
        if window.ignoresMouseEvents, point.y + min(0, step.y * 4) > window.frame.height { return }
        // Chuột đang lao về phía dock thì nhận sớm vài nhịp, để không hụt cú bấm ngay khi tới nơi.
        let here = isDrawn(at: point)
        let coming = !here && step != .zero
            && (1...4).contains { isDrawn(at: NSPoint(x: point.x + step.x * CGFloat($0), y: point.y + step.y * CGFloat($0))) }
        if coming {
            // Chuột có thể dừng lại trước khi tới dock: dò lại để trả chuột cho app phía sau.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.trackMouse() }
        }
        let inside = here || coming
        guard window.ignoresMouseEvents == inside else { return }
        window.ignoresMouseEvents = !inside
        if inside { acceptedAt = Date() }
        if inside { mouseMoved(to: point) } else { state.mouseX = nil }
    }

    /// Cú bấm vào dock nhưng đã lọt xuống app phía sau vì chuột tới quá nhanh.
    func recoverClick() -> Bool {
        let mouse = NSEvent.mouseLocation
        let point = NSPoint(x: mouse.x - window.frame.minX, y: mouse.y - window.frame.minY)
        guard isDrawn(at: point), window.ignoresMouseEvents || Date().timeIntervalSince(acceptedAt) < 0.1,
              window.isOnActiveSpace, !isCovered(at: mouse) else { return false }
        trackMouse()
        if let tile = tile(at: point) { toggle(tile) } else if let item = item(at: point) { click(item) }
        return true
    }

    /// Có cửa sổ khác (menu, app toàn màn hình) nằm trên dock tại điểm này không.
    private func isCovered(at mouse: NSPoint) -> Bool {
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mouse.y)
        let id = CGWindowID(window.windowNumber)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let own = list.firstIndex(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }) else { return true }
        return list[..<own].contains { info in
            guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05, info[kCGWindowOwnerName as String] as? String != "Window Server",
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.contains(point)
        }
    }

    func isDrawn(at point: NSPoint) -> Bool {
        let layout = layout, inset = layout.look.form == .full ? 0 : DockLayout.flare
        guard !state.hidden, point.y >= 0, point.x >= inset, point.x <= layout.windowWidth - inset else { return false }
        if point.y <= top(layout) { return true }
        return point.x >= layout.cardLeft && point.x <= layout.cardLeft + DockLayout.cardWidth
            && point.y <= layout.margin + layout.barHeight + layout.rise(state.panel)
    }

    func tile(at point: NSPoint) -> DockPanel? {
        let layout = layout
        guard !state.hidden, point.y >= 0, point.y <= layout.margin + layout.barHeight else { return nil }
        return layout.tile(at: point.x)
    }

    func toggle(_ panel: DockPanel) { state.panel = state.panel == panel ? nil : panel }

    func click(_ item: DockItem) {
        state.panel = nil
        store.open(item)
    }

    func mouseMoved(to point: NSPoint) {
        if store.dragging != nil { store.dragging = nil }
        let layout = layout
        let inside = point.y >= layout.margin && point.y <= top(layout)
            && point.x >= layout.iconsStart && point.x <= layout.iconsStart + layout.iconsWidth
        let next: CGFloat? = inside ? point.x : nil
        if next != state.mouseX { state.mouseX = next }
    }

    // Tự ẩn

    private var barFrame: NSRect {
        let layout = layout, inset = layout.look.form == .full ? 0 : DockLayout.flare
        return NSRect(x: screen.frame.midX - layout.windowWidth / 2 + inset, y: screen.frame.minY,
                      width: layout.windowWidth - inset * 2, height: layout.barHeight + layout.margin)
    }

    func updateHiding(mouse: NSPoint, windows: [CGRect]) {
        let mode = Appearance.shared.options.autoHide
        let bar = barFrame
        let atEdge = mouse.x >= screen.frame.minX && mouse.x <= screen.frame.maxX
            && mouse.y >= screen.frame.minY - 1 && mouse.y <= screen.frame.minY + 2
        if atEdge || bar.contains(mouse) && !state.hidden || state.panel != nil || store.dragging != nil {
            lastInside = Date()
        }
        let wantsHiding = mode == .always || mode == .covered && windows.contains { $0.intersects(bar.insetBy(dx: 2, dy: 2)) }
        let hide = wantsHiding && Date().timeIntervalSince(lastInside) > 0.7
        if hide != state.hidden { state.hidden = hide }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = DockStore()
    private let meter = AudioMeter()
    private let accessibility = AccessibilityBridge()
    private let now = NowPlaying()
    private var controllers: [DockController] = []
    private var subscriptions = Set<AnyCancellable>()
    private var hidingTimer: Timer?
    private var keyMonitor: Any?
    private var clickMonitors: [Any?] = []
    private var mouseTimer: Timer?
    // Không để macOS cho app ngủ (App Nap), nếu không cú bấm đầu tiên sau lúc nghỉ sẽ bị trễ.
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Dock phải phản hồi ngay")

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        let look = Appearance.shared
        SystemDock.reconcile()
        look.applySystemTheme()
        refresh()
        NSLog("AAADock: quyền Accessibility \(AXIsProcessTrusted()), tự mở khi đăng nhập \(LoginItem.isEnabled)")
        now.start()
        accessibility.start(store: store) { [weak self] in
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            return self?.controllers.map {
                let frame = $0.screen.frame, layout = $0.layout
                return .init(screen: CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height),
                             reserved: layout.barHeight + layout.margin + 6)
            } ?? []
        }

        now.$track.map { !$0.title.isEmpty && $0.rate > 0 }.removeDuplicates()
            .sink { [meter] playing in meter.setActive(playing) }
            .store(in: &subscriptions)
        look.$look.map { $0.wave != .off }.removeDuplicates()
            .sink { [meter] in meter.setEnabled($0) }
            .store(in: &subscriptions)
        now.$artwork.sink { look.useCover($0) }.store(in: &subscriptions)
        now.$track.map(\.title).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.trackChanged($0) }
            .store(in: &subscriptions)

        Publishers.MergeMany(
            store.$items.map(\.count).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            look.$look.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            look.$options.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            SystemStatus.shared.$battery.map { $0 == nil }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .map { _ in () }.eraseToAnyPublisher())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &subscriptions)
        look.$options.map { [$0.battery, $0.wifi, $0.volume, $0.cpu] }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in SystemStatus.shared.refresh() }
            .store(in: &subscriptions)
        look.$options.map { [$0.agents, $0.agentClaude, $0.agentCodex, $0.agentCursor] }.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { _ in AgentMonitor.shared.update() }
            .store(in: &subscriptions)
        look.$options.map { [String($0.followsSystemTheme), $0.dayTheme, $0.nightTheme] }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in look.applySystemTheme() }
            .store(in: &subscriptions)
        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .delay(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { _ in look.applySystemTheme() }
            .store(in: &subscriptions)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let used = MainActor.assumeIsolated { self?.controllers.contains { $0.handleKey(event) } ?? false }
            return used ? nil : event
        }

        // Bấm ra ngoài thì đóng thẻ: monitor global cho app khác, local cho cửa sổ của AAADock.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        clickMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
                let left = event.type == .leftMouseDown
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !left || !self.controllers.contains(where: { $0.recoverClick() }) { self.closePanels() }
                    self.trackDrag()
                }
            },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                MainActor.assumeIsolated { if !(event.window is DockWindow) { self?.closePanels() }; self?.trackDrag() }
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackMouse() }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                MainActor.assumeIsolated { self?.trackMouse() }
                return event
            },
        ]
    }

    /// Đang kéo file từ app khác thì không có sự kiện di chuột, nên phải tự dò tới khi nhả.
    private func trackDrag() {
        guard mouseTimer == nil else { return }
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.trackMouse()
                guard NSEvent.pressedMouseButtons == 0 else { return }
                self?.mouseTimer?.invalidate()
                self?.mouseTimer = nil
            }
        }
    }

    private func trackMouse() { controllers.forEach { $0.trackMouse() } }

    private func closePanels() {
        controllers.filter { $0.state.panel != nil }.forEach { $0.state.panel = nil }
    }

    private func screens() -> [NSScreen] {
        guard let main = NSScreen.screens.first else { return [] }
        switch Appearance.shared.options.screens {
        case .main: return [main]
        case .all: return NSScreen.screens
        case .mouse:
            let current = controllers.first.flatMap { old in NSScreen.screens.first { $0.displayID == old.screen.displayID } }
            return [current ?? main]
        }
    }

    /// Khớp số dock với số màn hình cần hiện, rồi đặt lại vị trí.
    private func refresh() {
        let wanted = screens()
        while controllers.count > wanted.count { controllers.removeLast().close() }
        for (index, screen) in wanted.enumerated() {
            if index < controllers.count { controllers[index].move(to: screen) } else {
                controllers.append(DockController(screen: screen, store: store, now: now, meter: meter))
            }
        }
        let options = Appearance.shared.options
        let needsTimer = options.autoHide != .off || options.screens == .mouse
        if needsTimer, hidingTimer == nil {
            hidingTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.followMouse() }
            }
        } else if !needsTimer {
            hidingTimer?.invalidate()
            hidingTimer = nil
            controllers.forEach { $0.state.hidden = false }
        }
    }

    private func followMouse() {
        let mouse = NSEvent.mouseLocation
        let options = Appearance.shared.options
        if options.screens == .mouse, let dock = controllers.first, dock.state.panel == nil,
           let target = NSScreen.screens.first(where: { $0.frame.insetBy(dx: 0, dy: -1).contains(mouse) }),
           mouse.y <= target.frame.minY + 2, target.displayID != dock.screen.displayID {
            dock.move(to: target)
        }
        let windows = options.autoHide == .covered ? Self.visibleWindows() : []
        controllers.forEach { $0.updateHiding(mouse: mouse, windows: windows) }
        trackMouse()
    }

    /// Khung các cửa sổ thường đang hiện, theo hệ toạ độ của AppKit.
    private static func visibleWindows() -> [CGRect] {
        guard let height = NSScreen.screens.first?.frame.height,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    private func trackChanged(_ title: String) {
        if title.isEmpty {
            controllers.filter { $0.state.panel == .music }.forEach { $0.state.panel = nil }
            refresh()
            return
        }
        refresh()
        guard Appearance.shared.options.openCardOnNewTrack,
              let state = controllers.first?.state, state.panel == nil else { return }
        state.panel = .music
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if state.panel == .music { state.panel = nil }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }
}

@main
struct Main {
    @MainActor static let delegate = AppDelegate()

    @MainActor static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
