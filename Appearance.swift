import AppKit
import SwiftUI

// MARK: - Ngôn ngữ

enum Language: String, Choice {
    case auto, en, vi
    var name: String { ["auto": tr("Automatic", "Tự động"), "en": "English", "vi": "Tiếng Việt"][rawValue]! }

    nonisolated(unsafe) static var isVietnamese = false
    static var locale: Locale { Locale(identifier: isVietnamese ? "vi_VN" : "en_US") }

    func apply() {
        Self.isVietnamese = self == .vi || self == .auto && Locale.preferredLanguages.first?.hasPrefix("vi") == true
    }
}

func tr(_ english: String, _ vietnamese: String) -> String { Language.isVietnamese ? vietnamese : english }

// MARK: - Lựa chọn

protocol Choice: CaseIterable, Hashable, Codable {
    var name: String { get }
}

enum BackgroundStyle: String, Choice {
    case solid, darkGlass, lightGlass, tint, cover, gradient, color, clear, image
    var name: String {
        switch self {
        case .solid: return tr("Solid Black", "Đen đặc")
        case .darkGlass: return tr("Dark Glass", "Kính tối")
        case .lightGlass: return tr("Light Glass", "Kính sáng")
        case .tint: return tr("Tinted Glass", "Kính màu")
        case .cover: return tr("Album Art", "Theo ảnh bìa")
        case .gradient: return tr("Gradient", "Chuyển màu")
        case .color: return tr("Custom Color", "Màu tự chọn")
        case .clear: return tr("Clear", "Trong suốt")
        case .image: return tr("Your Image", "Ảnh của bạn")
        }
    }
    var usesCustomColor: Bool { self == .tint || self == .gradient || self == .color }
}

enum WaveStyle: String, Choice {
    case bars, line, dots, off
    var name: String { ["bars": tr("Bars", "Cột"), "line": tr("Ribbon", "Dải sóng"), "dots": tr("Dots", "Chấm"), "off": tr("Off", "Tắt")][rawValue]! }
}

enum CardPosition: String, Choice {
    case left, center, right
    var name: String { ["left": tr("Left", "Trái"), "center": tr("Center", "Giữa"), "right": tr("Right", "Phải")][rawValue]! }
}

enum DockForm: String, Choice {
    case notch, floating, full
    var name: String { ["notch": "Notch", "floating": tr("Floating", "Nổi"), "full": tr("Full Width", "Tràn viền")][rawValue]! }
}

enum Indicator: String, Choice {
    case dot, line, off
    var name: String { ["dot": tr("Dot", "Chấm"), "line": tr("Line", "Vạch"), "off": tr("Off", "Tắt")][rawValue]! }
}

enum ImageFit: String, Choice {
    case cover, stretch, tile
    var name: String { ["cover": tr("Fill", "Phủ kín"), "stretch": tr("Stretch", "Kéo giãn"), "tile": tr("Tile", "Lặp lại")][rawValue]! }
}

enum SearchStyle: String, Choice {
    case off, icon, field
    var name: String { ["off": tr("Off", "Tắt"), "icon": "Icon", "field": tr("Wide Field", "Ô rộng")][rawValue]! }
}

enum IconShape: String, Choice {
    case original, square, round
    var name: String { ["original": tr("Original", "Gốc"), "square": tr("Rounded", "Bo vuông"), "round": tr("Circle", "Tròn")][rawValue]! }
}

enum AutoHide: String, Choice {
    case off, covered, always
    var name: String { ["off": tr("Never", "Luôn hiện"), "covered": tr("When Covered", "Khi bị che"), "always": tr("Always", "Luôn ẩn")][rawValue]! }
}

enum ScreenMode: String, Choice {
    case main, all, mouse
    var name: String { ["main": tr("Main", "Chính"), "all": tr("All", "Tất cả"), "mouse": tr("Follow Mouse", "Theo chuột")][rawValue]! }
}

struct RGB: Codable, Hashable {
    var r, g, b: Double

    init(_ hex: Int) {
        r = Double(hex >> 16 & 255) / 255
        g = Double(hex >> 8 & 255) / 255
        b = Double(hex & 255) / 255
    }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? .black
        (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
    }

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    var color: Color { Color(nsColor: nsColor) }
}

// MARK: - Cài đặt

/// Phần đổi theo bộ giao diện.
struct Look: Codable, Equatable {
    var style = BackgroundStyle.solid
    var opacity = 0.65
    var blur = 28.0
    var background = RGB(0x1f3b57)
    var border = true
    var image: String?
    var imageFit = ImageFit.cover
    var imageDim = 0.6
    var imageBlur = 0.0
    var wave = WaveStyle.bars
    var card = CardPosition.center
    var accentFollowsCover = true
    var accent = RGB(0xffb27a)
    var form = DockForm.notch
    var indicator = Indicator.dot
}

struct SavedTheme: Codable, Equatable, Identifiable {
    var name: String
    var look: Look
    var id: String { name }

    /// Tên bộ có sẵn được lưu trong cài đặt nên giữ nguyên, chỉ dịch lúc hiện.
    var title: String {
        switch name {
        case "Notch đen": return tr("Black Notch", name)
        case "Kính sáng": return tr("Light Glass", name)
        case "Hoàng hôn": return tr("Sunset", name)
        case "Rừng đêm": return tr("Night Forest", name)
        default: return name
        }
    }
}

struct Options: Codable, Equatable {
    var language = Language.auto
    var iconSize = 46.0
    var spacing = 12.0
    var magnification = 1.2
    var iconShape = IconShape.original
    var search = SearchStyle.icon
    var clock = true
    var date = true
    var battery = true
    var wifi = true
    var volume = true
    var cpu = true
    var agents = true
    var agentClaude = true
    var agentCodex = true
    var agentCursor = true
    var miniWave = true
    var openCardOnNewTrack = false
    var badges = true
    var autoHide = AutoHide.off
    var screens = ScreenMode.main
    var aboveLaunchpad = true
    var order: [String] = []
    var pinned: [String] = []
    var unpinned: [String] = []
    var icons: [String: String] = [:]
    var themes: [SavedTheme] = []
    var followsSystemTheme = false
    var dayTheme = "Kính sáng"
    var nightTheme = "Notch đen"
}

@MainActor
final class Appearance: ObservableObject {
    static let shared = Appearance()
    static let builtInThemes: [SavedTheme] = {
        var light = Look(), sunset = Look(), forest = Look()
        light.style = .lightGlass
        light.form = .floating
        light.wave = .line
        light.opacity = 0.75
        sunset.style = .gradient
        sunset.opacity = 0.9
        sunset.form = .full
        sunset.indicator = .line
        forest.style = .tint
        forest.background = RGB(0x1f4a43)
        forest.opacity = 0.85
        forest.accentFollowsCover = false
        forest.accent = RGB(0x8fe0a8)
        forest.wave = .dots
        return [SavedTheme(name: "Notch đen", look: Look()), SavedTheme(name: "Kính sáng", look: light),
                SavedTheme(name: "Hoàng hôn", look: sunset), SavedTheme(name: "Rừng đêm", look: forest)]
    }()
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AAADock", isDirectory: true)

    @Published var look: Look { didSet { if look != oldValue { Self.save(look, "look") } } }
    @Published var options: Options {
        didSet {
            options.language.apply()
            if options != oldValue { Self.save(options, "options") }
        }
    }
    @Published private var coverColor: NSColor?
    private var images: [String: NSImage] = [:]

    private init() {
        look = Self.load("look", over: Look())
        options = Self.load("options", over: Options())
        options.language.apply()
    }

    private static func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Đè bản đã lưu lên mặc định, để thêm tuỳ chọn mới không làm mất cài đặt cũ.
    private static func load<T: Codable>(_ key: String, over initial: T) -> T {
        guard let saved = UserDefaults.standard.data(forKey: key),
              let old = try? JSONSerialization.jsonObject(with: saved) as? [String: Any],
              let base = try? JSONEncoder().encode(initial),
              let all = try? JSONSerialization.jsonObject(with: base) as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: all.merging(old) { $1 }) else { return initial }
        return (try? JSONDecoder().decode(T.self, from: data)) ?? initial
    }

    func reset() {
        let themes = options.themes
        look = Look()
        options = Options()
        options.themes = themes
    }

    // Ảnh riêng: chép vào Application Support để xoá ảnh gốc vẫn dùng được.

    func importImage(_ url: URL) -> String? {
        guard NSImage(contentsOf: url) != nil else { return nil }
        let name = UUID().uuidString + "." + url.pathExtension
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: Self.folder.appendingPathComponent(name))
            return name
        } catch {
            NSLog("AAADock: không chép được ảnh: \(error)")
            return nil
        }
    }

    func image(_ name: String?) -> NSImage? {
        guard let name else { return nil }
        if let cached = images[name] { return cached }
        let image = NSImage(contentsOf: Self.folder.appendingPathComponent(name))
        images[name] = image
        return image
    }

    // Bộ giao diện

    var themes: [SavedTheme] { Self.builtInThemes + options.themes }

    func saveTheme() {
        var number = options.themes.count + 1
        func name() -> String { tr("My theme \(number)", "Bộ của tôi \(number)") }
        while themes.contains(where: { $0.name == name() }) { number += 1 }
        options.themes.append(SavedTheme(name: name(), look: look))
    }

    func applySystemTheme() {
        guard options.followsSystemTheme else { return }
        let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        let name = dark ? options.nightTheme : options.dayTheme
        if let theme = themes.first(where: { $0.name == name }) { look = theme.look }
    }

    // Màu suy ra từ cài đặt

    var blurRadius: Double {
        switch look.style {
        case .solid, .color, .clear, .image: return 0
        default: return look.blur
        }
    }
    var isDark: Bool {
        switch look.style {
        case .lightGlass: return false
        case .tint, .color: return look.background.nsColor.luminance < 0.3
        default: return true
        }
    }
    var text: Color { isDark ? .white : Color(red: 0.08, green: 0.13, blue: 0.17) }
    var soft: Color { text.opacity(isDark ? 0.12 : 0.1) }

    func fill(_ style: BackgroundStyle, opacity: Double) -> AnyShapeStyle {
        let black = RGB(0x090b0e).color
        switch style {
        case .solid, .image: return AnyShapeStyle(black)
        case .darkGlass: return AnyShapeStyle(black.opacity(opacity))
        case .lightGlass: return AnyShapeStyle(RGB(0xf2f7fa).color.opacity(opacity))
        case .tint: return AnyShapeStyle(look.background.color.opacity(opacity))
        case .cover:
            let base = (coverColor ?? RGB(0xe8643a).nsColor).adjusted(saturation: 0.7, brightness: 0.3)
            return AnyShapeStyle(Color(nsColor: base).opacity(opacity))
        case .gradient:
            return AnyShapeStyle(LinearGradient(
                colors: [look.background.color.opacity(opacity), RGB(0x7a2338).color.opacity(opacity)],
                startPoint: .leading, endPoint: .trailing))
        case .color: return AnyShapeStyle(look.background.color)
        case .clear: return AnyShapeStyle(black.opacity(0.16))
        }
    }

    private var accentColor: NSColor {
        guard look.accentFollowsCover else { return look.accent.nsColor }
        let color = coverColor ?? RGB(0xffb27a).nsColor
        return isDark ? color.adjusted(saturation: 0.55, brightness: 1) : color.adjusted(saturation: 0.85, brightness: 0.62)
    }
    var accent: Color { Color(nsColor: accentColor) }
    var onAccent: Color { accentColor.luminance > 0.3 ? .black : .white }

    func useCover(_ image: NSImage?) { coverColor = image?.dominantColor }
}

extension NSColor {
    var luminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    /// Giữ sắc độ, giới hạn độ rực và đặt lại độ sáng. Màu xám vẫn là xám.
    func adjusted(saturation: CGFloat, brightness: CGFloat) -> NSColor {
        guard let c = usingColorSpace(.sRGB) else { return self }
        let s = c.saturationComponent < 0.12 ? c.saturationComponent : saturation
        return NSColor(colorSpace: .sRGB, hue: c.hueComponent, saturation: s, brightness: brightness, alpha: 1)
    }
}

extension NSImage {
    /// Màu nổi nhất: trung bình có trọng số theo độ rực, trong sắc độ chiếm nhiều nhất.
    var dominantColor: NSColor? {
        let side = 24
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        var buckets = [(weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
        for x in 0..<side {
            for y in 0..<side {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let weight = c.saturationComponent * c.brightnessComponent + 0.001
                let i = min(11, Int(c.hueComponent * 12))
                buckets[i].weight += weight
                buckets[i].r += c.redComponent * weight
                buckets[i].g += c.greenComponent * weight
                buckets[i].b += c.blueComponent * weight
            }
        }
        guard let top = buckets.max(by: { $0.weight < $1.weight }), top.weight > 0 else { return nil }
        return NSColor(srgbRed: top.r / top.weight, green: top.g / top.weight, blue: top.b / top.weight, alpha: 1)
    }
}

// MARK: - Hình dock

/// `rise` là chiều cao phần thẻ mọc lên từ thanh dock.
struct DockShape: Shape {
    var rise: CGFloat
    var cardLeft: CGFloat
    let form: DockForm
    let barHeight: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(rise, cardLeft) }
        set { (rise, cardLeft) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let corner: CGFloat = 26
        let inset = form == .full ? 0 : DockLayout.flare
        let left = inset, right = rect.width - inset
        let bottom = rect.height - DockLayout.margin(form), top = bottom - barHeight
        var path = Path()
        func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ cx: CGFloat, _ cy: CGFloat) {
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
        }

        switch form {
        case .notch:
            path.move(to: CGPoint(x: 0, y: bottom))
            curve(left, bottom - 36, left, bottom)
        case .floating:
            path.move(to: CGPoint(x: left + corner, y: bottom))
            curve(left, bottom - corner, left, bottom)
        case .full:
            path.move(to: CGPoint(x: 0, y: bottom))
        }
        if form == .full { line(0, top) } else {
            line(left, top + corner)
            curve(left + corner, top, left, top)
        }

        if rise > 1 {
            let r = min(30, rise / 2), a = cardLeft, b = cardLeft + DockLayout.cardWidth, cardTop = top - rise
            line(a - r, top)
            curve(a, top - r, a, top)
            line(a, cardTop + r)
            curve(a + r, cardTop, a, cardTop)
            line(b - r, cardTop)
            curve(b, cardTop + r, b, cardTop)
            line(b, top - r)
            curve(b + r, top, b, top)
        }

        if form == .full {
            line(right, top)
            line(right, bottom)
        } else {
            line(right - corner, top)
            curve(right, top + corner, right, top)
            if form == .notch {
                line(right, bottom - 36)
                curve(rect.width, bottom, right, bottom)
            } else {
                line(right, bottom - corner)
                curve(right - corner, bottom, right, bottom)
            }
        }
        path.closeSubpath()
        return path
    }
}

struct DockBackground: View {
    @ObservedObject var look = Appearance.shared
    let shape: DockShape

    var body: some View {
        ZStack {
            shape.fill(look.fill(look.look.style, opacity: look.look.opacity))
            if look.look.style == .image {
                GeometryReader { geo in
                    picture(geo.size)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: look.look.imageBlur, opaque: true)
                        .overlay(Color.black.opacity(look.look.imageDim))
                }
                .clipShape(shape)
            }
            if look.look.border {
                shape.stroke(Color.white.opacity(look.isDark ? 0.16 : 0.7), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func picture(_ size: CGSize) -> some View {
        if let image = look.image(look.look.image) {
            switch look.look.imageFit {
            case .cover: Image(nsImage: image).resizable().scaledToFill()
            case .stretch: Image(nsImage: image).resizable()
            case .tile: Rectangle().fill(ImagePaint(image: Image(nsImage: image), scale: 160 / max(image.size.width, 1)))
            }
        } else {
            LinearGradient(colors: [RGB(0xe8643a).color, RGB(0x7a2338).color], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Làm mờ phía sau cửa sổ theo từng px. NSVisualEffectView không cho chỉnh bán kính
/// nên phải dùng API riêng của WindowServer; thiếu API thì chỉ mất phần mờ.
enum WindowBlur {
    private typealias Connection = @convention(c) () -> UInt32
    private typealias SetRadius = @convention(c) (UInt32, UInt32, Int32) -> Int32

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }

    static func set(_ radius: Double, on window: NSWindow) {
        guard window.windowNumber > 0,
              let connection = symbol("CGSMainConnectionID", as: Connection.self),
              let setRadius = symbol("CGSSetWindowBackgroundBlurRadius", as: SetRadius.self) else { return }
        _ = setRadius(connection(), UInt32(window.windowNumber), Int32(radius))
    }
}

// MARK: - Dock gốc

enum SystemDock {
    static var isHidden: Bool {
        (CFPreferencesCopyAppValue("autohide-delay" as CFString, "com.apple.dock" as CFString) as? Double ?? 0) >= 1000
    }

    static func setHidden(_ hidden: Bool) {
        let domain = "com.apple.dock" as CFString
        CFPreferencesSetAppValue("autohide" as CFString, hidden ? kCFBooleanTrue : nil, domain)
        CFPreferencesSetAppValue("autohide-delay" as CFString, hidden ? 1000 as CFNumber : nil, domain)
        resize(hidden, domain)
        CFPreferencesAppSynchronize(domain)
        restart()
    }

    /// Launchpad luôn ép Dock gốc hiện lại, nên thu nhỏ để nó nằm gọn sau AAADock.
    private static func resize(_ hidden: Bool, _ domain: CFString) {
        let defaults = UserDefaults.standard
        if hidden {
            guard defaults.object(forKey: savedSizeKey) == nil else { return }
            defaults.set(CFPreferencesCopyAppValue("tilesize" as CFString, domain) as? Double ?? 0, forKey: savedSizeKey)
            CFPreferencesSetAppValue("tilesize" as CFString, 16 as CFNumber, domain)
        } else if let size = defaults.object(forKey: savedSizeKey) as? Double {
            CFPreferencesSetAppValue("tilesize" as CFString, size > 0 ? size as CFNumber : nil, domain)
            defaults.removeObject(forKey: savedSizeKey)
        }
    }
    private static let savedSizeKey = "nativeDockSize"

    /// Khớp lại cỡ Dock gốc nếu nó được ẩn hoặc hiện từ ngoài AAADock.
    static func reconcile() {
        if isHidden != (UserDefaults.standard.object(forKey: savedSizeKey) != nil) { setHidden(isHidden) }
    }

    private static func restart() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["Dock"]
        try? task.run()
    }
}
