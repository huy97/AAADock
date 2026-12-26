import AppKit
import AudioToolbox
import CoreWLAN
import IOKit.ps
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Tìm kiếm

extension String {
    /// Bỏ dấu tiếng Việt để gõ không dấu vẫn tìm ra.
    var searchKey: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).replacingOccurrences(of: "đ", with: "d")
    }
}

@MainActor
final class SearchModel: ObservableObject {
    struct Hit: Identifiable {
        let url: URL
        let name: String
        let icon: NSImage
        let isApp: Bool
        var id: String { url.path }
    }
    static let limit = 4

    @Published var text = "" { didSet { if text != oldValue { refresh() } } }
    @Published private(set) var hits: [Hit] = []
    @Published var selected = 0
    private var apps: [(url: URL, name: String, key: String)] = []
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?

    func open() {
        text = ""
        refresh()
        loadApps()
    }

    /// Đọc danh sách app ở nền để mở ô tìm kiếm không phải chờ.
    func loadApps() {
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.installedApps() }.value
            guard let self else { return }
            let isFirst = self.apps.isEmpty
            self.apps = found
            if isFirst, !self.text.isEmpty { self.refresh() }
        }
    }

    func close() {
        pending?.cancel()
        stopQuery()
        hits = []
    }

    func move(_ step: Int) {
        selected = min(max(0, selected + step), hits.count - (query(for: text) == nil ? 1 : 0))
    }

    func submit() {
        if hits.indices.contains(selected) { launch(hits[selected]) } else { searchInFinder() }
    }

    func launch(_ hit: Hit) { NSWorkspace.shared.open(hit.url) }

    func searchInFinder() {
        if let text = query(for: text) { NSWorkspace.shared.showSearchResults(forQueryString: text) }
    }

    private func query(for text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated private static func installedApps() -> [(URL, String, String)] {
        let manager = FileManager.default
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        return folders.flatMap { folder in
            (try? manager.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)) ?? []
        }
        .filter { $0.pathExtension == "app" }
        .map { url in
            let name = manager.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return (url, name, (name + " " + url.deletingPathExtension().lastPathComponent).searchKey)
        }
    }

    private func refresh() {
        selected = 0
        pending?.cancel()
        stopQuery()
        guard let query = query(for: text) else {
            hits = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleURL != nil }
                .prefix(Self.limit)
                .map { app($0.bundleURL!, $0.localizedName ?? "") }
            return
        }
        let key = query.searchKey
        hits = apps.filter { $0.key.contains(key) }
            .sorted { ($0.key.hasPrefix(key) ? 0 : 1, $0.name.count) < ($1.key.hasPrefix(key) ? 0 : 1, $1.name.count) }
            .prefix(Self.limit)
            .map { app($0.url, $0.name) }
        guard hits.count < Self.limit, query.count >= 2 else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            if !Task.isCancelled { self?.findFiles(query) }
        }
    }

    private func app(_ url: URL, _ name: String) -> Hit {
        Hit(url: url, name: name, icon: NSWorkspace.shared.icon(forFile: url.path), isApp: true)
    }

    private func findFiles(_ text: String) {
        let new = NSMetadataQuery()
        new.predicate = NSPredicate(format: "kMDItemDisplayName LIKE[cd] %@", "*\(text)*")
        new.searchScopes = [NSMetadataQueryUserHomeScope]
        new.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: new, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.showFiles() }
        }
        query = new
        new.start()
    }

    private func showFiles() {
        guard let query else { return }
        query.disableUpdates()
        let library = NSHomeDirectory() + "/Library/"
        for index in 0..<min(query.resultCount, 300) where hits.count < Self.limit {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !path.hasPrefix(library), !path.hasSuffix(".app"), !path.contains("/node_modules/") else { continue }
            let url = URL(fileURLWithPath: path)
            // Lấy icon theo loại file để không phải mở file, tránh macOS hỏi quyền từng thư mục.
            let folder = item.value(forAttribute: NSMetadataItemContentTypeKey) as? String == "public.folder"
            let type = folder ? UTType.folder : UTType(filenameExtension: url.pathExtension) ?? .data
            hits.append(Hit(url: url, name: url.lastPathComponent, icon: NSWorkspace.shared.icon(for: type), isApp: false))
        }
        stopQuery()
    }

    private func stopQuery() {
        query?.stop()
        query = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

struct SearchCard: View {
    static let height: CGFloat = 316

    @ObservedObject var look = Appearance.shared
    @ObservedObject var model: SearchModel
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium))
                TextField("", text: $model.text, prompt: Text(tr("Search apps or files", "Tìm app hoặc file")).foregroundColor(look.text.opacity(0.65)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                    .onSubmit { model.submit(); close() }
                Text("esc").font(.system(size: 12)).opacity(0.7)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 14).fill(look.soft))
            .padding(.bottom, 8)
            ForEach(Array(model.hits.enumerated()), id: \.element.id) { index, hit in
                row(index, title: hit.name, note: hit.isApp ? tr("App", "Ứng dụng") : "File") {
                    Image(nsImage: hit.icon).resizable().frame(width: 30, height: 30)
                } action: { model.launch(hit) }
            }
            if !model.text.trimmingCharacters(in: .whitespaces).isEmpty {
                row(model.hits.count, title: tr("Search \"\(model.text)\" in Finder", "Tìm \"\(model.text)\" trong Finder"), note: "") {
                    Image(systemName: "magnifyingglass").frame(width: 30)
                } action: { model.searchInFinder() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(width: DockLayout.cardWidth, height: Self.height)
        .onAppear {
            model.open()
            DispatchQueue.main.async { focused = true }
        }
        .onDisappear { model.close() }
    }

    private func row(_ index: Int, title: String, note: String, @ViewBuilder icon: () -> some View,
                     action: @escaping () -> Void) -> some View {
        Button { action(); close() } label: {
            HStack(spacing: 12) {
                icon()
                Text(title).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(note).font(.system(size: 12)).opacity(0.7)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12).fill(index == model.selected ? look.soft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { model.selected = index } }
    }
}

struct SearchTile: View {
    @ObservedObject var look = Appearance.shared
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        let wide = look.options.search == .field
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: wide ? 15 : size * 0.42, weight: .medium))
                if wide { Text(tr("Search", "Tìm kiếm")).font(.system(size: 13)).opacity(0.8) }
            }
            .frame(width: wide ? DockLayout.searchFieldWidth : size, height: wide ? min(40, size) : size)
            .background(RoundedRectangle(cornerRadius: wide ? 20 : size * 0.26, style: .continuous).fill(look.soft))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tr("Search", "Tìm kiếm"))
        .accessibilityLabel(tr("Search", "Tìm kiếm"))
    }
}

// MARK: - Trạng thái máy

@MainActor
final class SystemStatus: ObservableObject {
    static let shared = SystemStatus()
    struct Battery: Equatable { var percent: Int; var charging: Bool; var minutes: Int }

    @Published private(set) var battery: Battery?
    @Published private(set) var signal: Int?          // dBm, nil khi chưa nối Wi-Fi
    @Published private(set) var volume: Double?       // nil khi loa không cho chỉnh
    @Published private(set) var output = ""
    @Published private(set) var cpu = 0.0
    @Published private(set) var memory = 0.0
    let totalMemory = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    private var timer: Timer?
    private var lastTicks: (busy: Double, total: Double)?
    private var watchedDevice: AudioDeviceID?
    private lazy var volumeChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { if Appearance.shared.options.volume { self?.readVolume() } }
    }

    /// Dock chỉ hiện biểu tượng, nên số liệu chi tiết chỉ đọc khi thẻ trạng thái đang mở.
    var detailed = false {
        didSet {
            guard detailed != oldValue else { return }
            schedule()
            lastTicks = nil
            refresh()
            guard detailed else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
        }
    }

    private init() {
        refresh()
        schedule()
        watchPower()
        watchVolume()
    }

    private func schedule() {
        timer?.invalidate()
        let interval: TimeInterval = detailed ? 2 : 15
        let next = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        next.tolerance = interval / 10
        timer = next
    }

    private func watchPower() {
        guard let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated {
                if Appearance.shared.options.battery { SystemStatus.shared.set(\.battery, SystemStatus.readBattery()) }
            }
        }, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func watchVolume() {
        var target = Self.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &target, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watchDevice() }
        }
        watchDevice()
    }

    private func watchDevice() {
        if let watchedDevice {
            AudioObjectRemovePropertyListenerBlock(watchedDevice, &Self.volumeAddress, .main, volumeChanged)
        }
        watchedDevice = Self.outputDevice
        if let watchedDevice {
            AudioObjectAddPropertyListenerBlock(watchedDevice, &Self.volumeAddress, .main, volumeChanged)
        }
        if Appearance.shared.options.volume { readVolume() }
    }

    func refresh() {
        let options = Appearance.shared.options
        if options.battery { set(\.battery, Self.readBattery()) }
        if options.wifi {
            let interface = CWWiFiClient.shared().interface()
            let rssi = interface?.rssiValue() ?? 0
            let value = interface?.powerOn() == true && rssi != 0 ? rssi : nil
            if detailed || (value == nil) != (signal == nil) { set(\.signal, value) }
        }
        if options.volume, detailed || volume == nil { readVolume() }
        if options.cpu, detailed { readLoad() }
    }

    private func set<T: Equatable>(_ path: ReferenceWritableKeyPath<SystemStatus, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private static func readBattery() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = data[kIOPSCurrentCapacityKey] as? Int, let maximum = data[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0 else { continue }
            let charging = data[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return Battery(percent: current * 100 / maximum, charging: charging,
                           minutes: data[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1)
        }
        return nil
    }

    // Âm lượng

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static var outputDevice: AudioDeviceID? {
        var target = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &target, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static var volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                               kAudioDevicePropertyScopeOutput)

    private func readVolume() {
        guard let device = Self.outputDevice else { return set(\.volume, nil) }
        var level = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var settable = DarwinBoolean(false)
        let ok = AudioObjectHasProperty(device, &Self.volumeAddress)
            && AudioObjectIsPropertySettable(device, &Self.volumeAddress, &settable) == noErr && settable.boolValue
            && AudioObjectGetPropertyData(device, &Self.volumeAddress, 0, nil, &size, &level) == noErr
        set(\.volume, ok ? Double(level) : nil)

        var nameAddress = Self.address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &size, &name) == noErr, let name {
            set(\.output, name.takeRetainedValue() as String)
        }
    }

    func setVolume(_ value: Double) {
        guard let device = Self.outputDevice else { return }
        var level = Float32(value)
        AudioObjectSetPropertyData(device, &Self.volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &level)
        volume = value
    }

    // CPU và RAM

    private func readLoad() {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let loadStatus = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        if loadStatus == KERN_SUCCESS {
            let (user, system, idle, nice) = load.cpu_ticks
            let busy = Double(user) + Double(system) + Double(nice), total = busy + Double(idle)
            if let last = lastTicks, total > last.total {
                set(\.cpu, min(1, max(0, ((busy - last.busy) / (total - last.total) * 100).rounded() / 100)))
            }
            lastTicks = (busy, total)
        }

        var memoryInfo = vm_statistics64()
        count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let memoryStatus = withUnsafeMutablePointer(to: &memoryInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if memoryStatus == KERN_SUCCESS {
            let app = Double(memoryInfo.internal_page_count) - Double(memoryInfo.purgeable_count)
            let pages = app + Double(memoryInfo.wire_count) + Double(memoryInfo.compressor_page_count)
            set(\.memory, (pages * Double(vm_kernel_page_size) / 1_073_741_824 * 10).rounded() / 10)
        }
    }

    // Phần hiển thị

    var parts: [StatusPart] {
        let options = Appearance.shared.options
        return StatusPart.allCases.filter {
            switch $0 {
            case .battery: return options.battery && battery != nil
            case .wifi: return options.wifi
            case .volume: return options.volume
            case .cpu: return options.cpu
            }
        }
    }

    func symbol(_ part: StatusPart) -> String {
        switch part {
        case .battery:
            guard let battery else { return "battery.0" }
            if battery.charging { return "battery.100.bolt" }
            return "battery.\([0, 25, 50, 75, 100].min { abs($0 - battery.percent) < abs($1 - battery.percent) }!)"
        case .wifi: return signal == nil ? "wifi.slash" : "wifi"
        case .volume: return volume == 0 ? "speaker.slash" : "speaker.wave.2"
        case .cpu: return "cpu"
        }
    }
}

enum StatusPart: CaseIterable { case battery, wifi, volume, cpu }

struct StatusTile: View {
    @ObservedObject var look = Appearance.shared
    @ObservedObject var status = SystemStatus.shared
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                ForEach(status.parts, id: \.self) { part in
                    Image(systemName: status.symbol(part)).font(.system(size: 13, weight: .medium)).frame(width: 26)
                }
            }
            .frame(width: DockLayout.statusWidth(status.parts.count), height: 38)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(look.soft))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tr("System status", "Trạng thái máy"))
        .accessibilityLabel(tr("System status", "Trạng thái máy"))
    }
}

struct StatusCard: View {
    @ObservedObject var look = Appearance.shared
    @ObservedObject var status = SystemStatus.shared

    static func height(_ count: Int) -> CGFloat { CGFloat((count + 1) / 2) * 86 + 12 }

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach(status.parts, id: \.self) { part in
                switch part {
                case .battery: battery
                case .wifi: wifi
                case .volume: volume
                case .cpu:
                    card(part, "CPU", percent(status.cpu),
                         String(format: "RAM %.1f / %.0f GB", locale: Language.locale,
                                status.memory, status.totalMemory)) { bar(status.cpu) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(width: DockLayout.cardWidth, height: Self.height(status.parts.count), alignment: .top)
        .onAppear { DispatchQueue.main.async { status.refresh() } }
    }

    private var battery: some View {
        let value = status.battery ?? .init(percent: 0, charging: false, minutes: -1)
        let time = value.minutes > 0
            ? (value.minutes >= 60 ? "\(value.minutes / 60) \(tr("hr", "giờ")) " : "") + "\(value.minutes % 60) \(tr("min", "phút"))" : nil
        let note = value.charging ? (time.map { tr("Full in about \($0)", "Đầy sau khoảng \($0)") } ?? tr("Plugged in", "Đang cắm sạc"))
                                  : (time.map { tr("About \($0) left", "Còn khoảng \($0)") } ?? tr("On battery", "Đang dùng pin"))
        return card(.battery, tr("Battery", "Pin"), "\(value.percent)%", note) { bar(Double(value.percent) / 100) }
    }

    private var wifi: some View {
        let level = status.signal.map { min(1, max(0.05, Double($0 + 90) / 50)) } ?? 0
        let text = status.signal == nil ? tr("Off", "Tắt") : level > 0.6 ? tr("Good", "Tốt") : level > 0.3 ? tr("Fair", "Vừa") : tr("Weak", "Yếu")
        return card(.wifi, "Wi-Fi", text, status.signal.map { tr("Signal \($0) dBm", "Tín hiệu \($0) dBm") } ?? tr("Not connected", "Chưa kết nối")) { bar(level) }
    }

    private var volume: some View {
        card(.volume, tr("Volume", "Âm lượng"), status.volume.map(percent) ?? "", status.output) {
            if let value = status.volume {
                GeometryReader { geo in
                    bar(value)
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .leading) {
                            Circle().fill(look.accent).frame(width: 12, height: 12)
                                .offset(x: (geo.size.width - 12) * value)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged {
                            status.setVolume(min(1, max(0, $0.location.x / geo.size.width)))
                        })
                }
                .frame(height: 14)
                .accessibilityElement()
                .accessibilityLabel(tr("Volume", "Âm lượng"))
                .accessibilityValue(percent(value))
                .accessibilityAdjustableAction { status.setVolume(min(1, max(0, value + ($0 == .increment ? 0.05 : -0.05)))) }
            } else {
                Text(tr("This output can't be adjusted from your Mac", "Loa này không cho chỉnh từ máy")).font(.system(size: 12))
            }
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    private func bar(_ value: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(look.text.opacity(0.2))
                Capsule().fill(look.accent).frame(width: geo.size.width * value)
            }
        }
        .frame(height: 4)
    }

    private func card(_ part: StatusPart, _ name: String, _ value: String, _ note: String,
                      @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: status.symbol(part)).font(.system(size: 13)).frame(width: 20)
                Text(name)
                Spacer()
                Text(value).monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            content()
            Spacer(minLength: 0)
            Text(note).font(.system(size: 11)).opacity(0.75).lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(height: 76)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(look.soft))
    }
}
