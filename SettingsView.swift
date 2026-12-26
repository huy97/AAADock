import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(store: DockStore) {
        if window == nil {
            let new = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                               styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            new.titleVisibility = .hidden
            new.titlebarAppearsTransparent = true
            new.isMovableByWindowBackground = true
            new.isReleasedWhenClosed = false
            new.appearance = NSAppearance(named: .darkAqua)
            new.contentView = NSHostingView(rootView: SettingsView(store: store))
            new.center()
            window = new
        }
        window?.title = tr("AAADock Settings", tr("AAADock Settings", "Cài đặt AAADock"))
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static func pickImage() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = tr("Choose an image", "Chọn ảnh")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Appearance.shared.importImage(url)
    }
}

private enum Palette {
    static let window = RGB(0x20242a).color
    static let sidebar = RGB(0x191c21).color
    static let well = RGB(0x15181d).color
    static let selected = RGB(0x4a515c).color
    static let accent = RGB(0xffb27a).color
    static let toggle = RGB(0xc8642f).color
    static let secondary = RGB(0xa3abb6).color
}

// MARK: - Thành phần dùng chung

private struct Row<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 16) {
            Text(label).frame(width: 150, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 42)
    }
}

private struct Segments<Value: Hashable>: View {
    let label: String
    let values: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        Row(label: label) {
            HStack(spacing: 4) {
                ForEach(values, id: \.0) { value, name in
                    Button { selection = value } label: {
                        Text(name)
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .foregroundColor(value == selection ? .white : RGB(0xc3cad3).color)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 8).fill(value == selection ? Palette.selected : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(value == selection ? .isSelected : [])
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.well))
        }
    }
}

extension Segments where Value: Choice {
    init(_ label: String, _ selection: Binding<Value>) {
        self.init(label: label, values: Array(Value.allCases).map { ($0, $0.name) }, selection: selection)
    }
}

private struct SwitchRow: View {
    let label: String
    var hint: String?
    @Binding var isOn: Bool

    init(_ label: String, _ isOn: Binding<Bool>, hint: String? = nil) {
        self.label = label
        self.hint = hint
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let hint { Text(hint).font(.system(size: 12)).foregroundColor(Palette.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(Palette.toggle)
        .frame(minHeight: 42)
    }
}

private struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var percent = false

    var body: some View {
        Row(label: label) {
            HStack(spacing: 12) {
                Slider(value: $value, in: range).tint(Palette.accent).accessibilityLabel(label)
                Text(percent ? "\(Int((value * 100).rounded()))%" : "\(Int(value.rounded())) px")
                    .monospacedDigit()
                    .foregroundColor(RGB(0xc3cad3).color)
                    .frame(width: 48, alignment: .trailing)
            }
        }
    }
}

private struct ColorRow: View {
    let label: String
    let presets: [Int]
    @Binding var value: RGB

    var body: some View {
        Row(label: label) {
            HStack(spacing: 10) {
                ForEach(presets, id: \.self) { hex in
                    let color = RGB(hex)
                    Button { value = color } label: {
                        Circle().fill(color.color)
                            .overlay(Circle().stroke(Color.white.opacity(0.2)))
                            .frame(width: 26, height: 26)
                            .padding(3)
                            .overlay(Circle().stroke(value == color ? Palette.accent : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(format: tr("Color #%06X", "Màu #%06X"), hex))
                }
                ColorPicker("", selection: Binding(get: { value.color }, set: { value = RGB(NSColor($0)) }), supportsOpacity: false)
                    .labelsHidden()
            }
        }
    }
}

private struct PillButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13)).foregroundColor(.white)
                .padding(.horizontal, 14).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9).fill(Palette.selected))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Cửa sổ

struct SettingsView: View {
    private enum Tab: String, CaseIterable {
        case background, music, dock, widgets, icons, themes, system
        var title: String {
            switch self {
            case .background: return tr("Background", "Nền")
            case .music: return tr("Music", "Nhạc")
            case .dock: return tr("Dock", "Thanh dock")
            case .widgets: return tr("Widgets", "Tiện ích")
            case .icons: return tr("Icons", "Icon")
            case .themes: return tr("Themes", "Bộ giao diện")
            case .system: return tr("System", "Hệ thống")
            }
        }
    }

    @ObservedObject var store: DockStore
    @ObservedObject var look = Appearance.shared
    @State private var tab = Tab.background
    @State private var selectedApp = "com.apple.finder"
    @State private var confirmsReset = false
    @State private var loginItem = LoginItem.isEnabled
    @State private var fitWindows = AccessibilityBridge.fitWindows
    @State private var dockHidden = SystemDock.isHidden

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 4) {
                Text(tab.title).font(.system(size: 17, weight: .semibold)).padding(.bottom, 8)
                switch tab {
                case .background: background
                case .music: music
                case .dock: dock
                case .widgets: widgets
                case .icons: icons
                case .themes: themes
                case .system: system
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 26)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.window)
        }
        .font(.system(size: 14))
        .foregroundColor(RGB(0xf1f3f5).color)
        .frame(width: 760, height: 540)
        .ignoresSafeArea()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tr("AAADock Settings", "Cài đặt AAADock")).font(.system(size: 15, weight: .semibold)).padding(.horizontal, 12).padding(.bottom, 12)
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    Text(item.title)
                        .foregroundColor(item == tab ? .white : RGB(0xc3cad3).color)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 9).fill(item == tab ? RGB(0x343a43).color : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button(tr("Restore Defaults", "Khôi phục mặc định")) { confirmsReset = true }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(RGB(0xc3cad3).color)
                .padding(12)
                .confirmationDialog(tr("Restore all settings to their defaults?", "Đưa mọi cài đặt về mặc định?"), isPresented: $confirmsReset) {
                    Button(tr("Restore Defaults", "Khôi phục mặc định"), role: .destructive) { look.reset() }
                    Button(tr("Cancel", "Huỷ"), role: .cancel) {}
                } message: {
                    Text(tr("Custom icons, pinned apps and app order are also reset. Your saved themes are kept.", "Icon riêng, app tự ghim và thứ tự app cũng về như cũ. Các bộ giao diện đã lưu vẫn giữ nguyên."))
                }
        }
        .padding(.horizontal, 10)
        .padding(.top, 44)
        .frame(width: 184)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
    }

    private var rule: some View { Rectangle().fill(RGB(0x343941).color).frame(height: 1).padding(.vertical, 2) }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundColor(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
    }

    // Nền

    @ViewBuilder private var background: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
            ForEach(BackgroundStyle.allCases, id: \.self) { style in
                Button { look.look.style = style } label: {
                    VStack(spacing: 6) {
                        thumbnail(look.fill(style, opacity: max(0.5, look.look.opacity)), floating: false,
                                  image: style == .image ? look.image(look.look.image) : nil)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.accent, lineWidth: 2).padding(-3)
                                .opacity(look.look.style == style ? 1 : 0))
                        Text(style.name).font(.system(size: 12)).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(look.look.style == style ? .isSelected : [])
            }
        }
        .padding(.bottom, 8)
        rule
        switch look.look.style {
        case .image:
            Row(label: tr("Background image", "Ảnh nền")) {
                HStack(spacing: 14) {
                    if let image = look.image(look.look.image) {
                        Image(nsImage: image).resizable().scaledToFill().frame(width: 72, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    PillButton(tr("Choose Image...", "Chọn ảnh...")) {
                        if let name = SettingsWindow.pickImage() { look.look.image = name }
                    }
                }
            }
            Segments(tr("Image fit", "Cách hiển thị"), $look.look.imageFit)
            SliderRow(label: tr("Dim image", "Làm tối ảnh"), value: $look.look.imageDim, range: 0.3...0.9, percent: true)
            SliderRow(label: tr("Blur image", "Làm mờ ảnh"), value: $look.look.imageBlur, range: 0...30)
        case .solid, .clear: EmptyView()
        default:
            if look.look.style != .color {
                SliderRow(label: tr("Opacity", "Độ đậm"), value: $look.look.opacity, range: 0.2...1, percent: true)
                SliderRow(label: tr("Glass blur", "Độ mờ kính"), value: $look.look.blur, range: 0...60)
            }
            if look.look.style.usesCustomColor {
                ColorRow(label: tr("Background color", "Màu nền"), presets: [0x1f3b57, 0x1f4a43, 0x4b2347, 0x6b2a1c, 0x3a3f47, 0xe7dccb],
                         value: $look.look.background)
            }
        }
        SwitchRow(tr("Light border around the dock", "Viền sáng quanh dock"), $look.look.border)
    }

    private func thumbnail(_ fill: AnyShapeStyle, floating: Bool, accent: Color? = nil, image: NSImage? = nil) -> some View {
        ZStack(alignment: .bottom) {
            RGB(0x6f93a8).color
            Ellipse().fill(RGB(0x45687e).color).frame(height: 60).padding(.horizontal, -10).offset(y: 30)
            ZStack {
                Rectangle().fill(fill)
                if let image { Image(nsImage: image).resizable().scaledToFill() }
                if let accent { Capsule().fill(accent).frame(width: 34, height: 4) }
            }
            .frame(height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 14)
            .offset(y: floating ? -8 : 4)
        }
        .frame(height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15)))
    }

    // Nhạc

    @ViewBuilder private var music: some View {
        Segments(tr("Waveform", "Kiểu sóng"), $look.look.wave)
        Segments(tr("Card position", "Vị trí thẻ"), $look.look.card)
        rule
        SwitchRow(tr("Match accent color to album art", "Lấy màu nhấn theo ảnh bìa"), $look.look.accentFollowsCover, hint: tr("Turn off to pick your own color", "Tắt để tự chọn màu"))
        if !look.look.accentFollowsCover {
            ColorRow(label: tr("Accent color", "Màu nhấn"), presets: [0xffb27a, 0x7cc7ff, 0x8fe0a8, 0xff8fa8, 0xe9d66b, 0xffffff],
                     value: $look.look.accent)
        }
        rule
        SwitchRow(tr("Show waveform in the small music tile", "Hiện sóng trong ô nhạc nhỏ"), $look.options.miniWave)
        SwitchRow(tr("Open the card when the track changes", "Tự mở thẻ khi chuyển bài"), $look.options.openCardOnNewTrack, hint: tr("Closes after 4 seconds", "Tự đóng sau 4 giây"))
    }

    // Thanh dock

    @ViewBuilder private var dock: some View {
        Segments(tr("Dock shape", "Dáng dock"), $look.look.form)
        Segments(tr("Auto-hide", "Tự ẩn"), $look.options.autoHide)
        Segments(tr("Running apps", "App đang mở"), $look.look.indicator)
        rule
        SliderRow(label: tr("Icon size", "Cỡ icon"), value: $look.options.iconSize, range: 32...64)
        SliderRow(label: tr("Spacing", "Khoảng cách"), value: $look.options.spacing, range: 4...18)
        SliderRow(label: tr("Hover zoom", "Phóng to khi rê"), value: $look.options.magnification, range: 1...1.6, percent: true)
        rule
        note(tr("When Covered: the dock slides away when a window touches it. Always: move the pointer to the bottom of the screen to show it.", "Khi bị che: có cửa sổ chạm vào dock thì dock trượt xuống. Luôn ẩn: đưa chuột xuống đáy màn hình để hiện lại."))
    }

    // Tiện ích

    @ViewBuilder private var widgets: some View {
        Segments(tr("Search box", "Ô tìm kiếm"), $look.options.search)
        rule
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36), count: 2), spacing: 4) {
            SwitchRow(tr("Clock", "Đồng hồ"), $look.options.clock)
            SwitchRow(tr("Date", "Thứ, ngày"), $look.options.date)
        }
        rule
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36), count: 2), spacing: 4) {
            SwitchRow(tr("Battery", "Pin"), $look.options.battery)
            SwitchRow("Wi-Fi", $look.options.wifi)
            SwitchRow(tr("Volume", "Âm lượng"), $look.options.volume)
            SwitchRow(tr("CPU and RAM", "CPU và RAM"), $look.options.cpu)
        }
        rule
        SwitchRow(tr("Working AI agents", "Số agent AI đang chạy"), $look.options.agents)
        if look.options.agents {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36), count: 2), spacing: 4) {
                SwitchRow(tr("Track Claude", "Theo dõi Claude"), $look.options.agentClaude)
                SwitchRow(tr("Track Codex", "Theo dõi Codex"), $look.options.agentCodex)
                SwitchRow(tr("Track Cursor", "Theo dõi Cursor"), $look.options.agentCursor)
            }
        }
    }

    // Icon

    @ViewBuilder private var icons: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 8) {
                ForEach(store.apps) { item in
                    Button { selectedApp = item.id } label: {
                        AppIcon(item: item, size: 40)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(RoundedRectangle(cornerRadius: 11).fill(item.id == selectedApp ? RGB(0x343a43).color : Palette.sidebar))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(item.id == selectedApp ? Palette.accent : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .help(item.name)
                    .accessibilityLabel(item.name)
                }
            }
            .padding(2)
        }
        .frame(height: 188)
        rule
        if let index = store.apps.firstIndex(where: { $0.id == selectedApp }) {
            let item = store.apps[index]
            Row(label: item.name) {
                HStack(spacing: 8) {
                    PillButton(tr("Choose Image...", "Chọn ảnh...")) {
                        if let name = SettingsWindow.pickImage() { look.options.icons[item.id] = name }
                    }
                    if look.options.icons[item.id] != nil {
                        PillButton(tr("Use Original Icon", "Về icon gốc")) { look.options.icons[item.id] = nil }
                    }
                }
            }
            Row(label: tr("Position", "Vị trí")) {
                HStack(spacing: 8) {
                    PillButton(tr("Move Left", "Sang trái")) { store.move(item.id, to: index - 1) }
                    PillButton(tr("Move Right", "Sang phải")) { store.move(item.id, to: index + 1) }
                    if item.id != "com.apple.finder" {
                        PillButton(item.isPinned ? tr("Unpin", "Bỏ ghim") : tr("Pin", "Ghim")) {
                            if item.isPinned { store.unpin(item) } else { store.pin(item.url) }
                        }
                    }
                }
            }
        }
        rule
        Segments(tr("Icon shape", "Hình dạng icon"), $look.options.iconShape)
        note(tr("Drag icons on the dock to reorder them, or onto the Trash to unpin. Drop an app from Finder onto the dock to pin it.", "Kéo icon ngay trên dock để đổi chỗ, kéo vào Thùng rác để bỏ ghim. Thả app từ Finder vào dock để ghim."))
    }

    // Bộ giao diện

    @ViewBuilder private var themes: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(look.themes) { theme in
                    Button { look.look = theme.look } label: {
                        VStack(spacing: 6) {
                            thumbnail(fill(theme.look), floating: theme.look.form == .floating,
                                      accent: theme.look.accent.color, image: theme.look.style == .image ? look.image(theme.look.image) : nil)
                            Text(theme.title).font(.system(size: 13)).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if look.options.themes.contains(theme) {
                            Button(tr("Delete Theme", "Xoá bộ này")) { look.options.themes.removeAll { $0.id == theme.id } }
                        }
                    }
                }
            }
            .padding(2)
        }
        .frame(height: look.options.themes.isEmpty ? 92 : 190)
        PillButton(tr("Save Current Look", "Lưu giao diện hiện tại")) { look.saveTheme() }.padding(.bottom, 6)
        rule
        SwitchRow(tr("Follow macOS light and dark mode", "Tự đổi theo sáng/tối của macOS"), $look.options.followsSystemTheme)
        if look.options.followsSystemTheme {
            themePicker(tr("In light mode", "Khi máy sáng"), $look.options.dayTheme)
            themePicker(tr("In dark mode", "Khi máy tối"), $look.options.nightTheme)
        }
        if !look.options.themes.isEmpty { note(tr("Right-click a saved theme to delete it.", "Chuột phải vào bộ bạn đã lưu để xoá.")) }
    }

    private func fill(_ look: Look) -> AnyShapeStyle {
        switch look.style {
        case .tint, .color: return AnyShapeStyle(look.background.color)
        case .gradient: return AnyShapeStyle(LinearGradient(colors: [look.background.color, RGB(0x7a2338).color],
                                                            startPoint: .leading, endPoint: .trailing))
        default: return self.look.fill(look.style, opacity: max(0.5, look.opacity))
        }
    }

    private func themePicker(_ label: String, _ selection: Binding<String>) -> some View {
        Row(label: label) {
            Picker("", selection: selection) {
                ForEach(look.themes) { Text($0.title).tag($0.name) }
            }
            .labelsHidden()
            .frame(width: 200)
        }
    }

    // Hệ thống

    @ViewBuilder private var system: some View {
        Segments(tr("Language", "Ngôn ngữ"), $look.options.language)
        Segments(tr("Show dock on", "Hiện dock trên"), $look.options.screens)
        Segments(label: tr("In Launchpad", "Khi mở Launchpad"), values: [(true, tr("Keep Visible", "Vẫn hiện")), (false, tr("Hide", "Ẩn đi"))], selection: $look.options.aboveLaunchpad)
        rule
        SwitchRow(tr("Hide the macOS Dock", "Ẩn Dock gốc của macOS"), $dockHidden, hint: tr("You can bring it back at any time", "Bật lại bất cứ lúc nào"))
            .onChange(of: dockHidden) { SystemDock.setHidden($0) }
        SwitchRow(tr("Open at login", "Mở khi đăng nhập"), $loginItem)
            .onChange(of: loginItem) { LoginItem.set($0) }
        SwitchRow(tr("Keep windows clear of the dock", "Không để cửa sổ bị che"), $fitWindows, hint: tr("Shrinks windows that reach the bottom of the screen. Works only when auto-hide is off", "Tự thu cửa sổ chạm đáy màn hình lên trên dock, chỉ khi dock luôn hiện"))
            .onChange(of: fitWindows) { AccessibilityBridge.fitWindows = $0 }
        SwitchRow(tr("Show notification badges", "Hiện chấm đỏ thông báo"), $look.options.badges, hint: tr("Needs Accessibility permission", "Cần quyền Accessibility"))
    }
}
