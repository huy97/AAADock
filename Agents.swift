import AppKit
import SwiftUI

// MARK: - Agent AI đang chạy

struct Agent: Identifiable, Equatable {
    enum Kind: String { case claude = "Claude", codex = "Codex", cursor = "Cursor" }
    enum State: Int { case working, waiting, idle }

    let id: String
    let kind: Kind
    let project: String
    let state: State
    let since: Date
}

/// Đọc trạng thái mà các agent tự ghi ra đĩa. Không giữ lại và không hiển thị nội dung chat.
@MainActor
final class AgentMonitor: ObservableObject {
    static let shared = AgentMonitor()
    @Published private(set) var agents: [Agent] = []
    private let reader = AgentReader()
    private var timer: Timer?

    var working: Int { agents.filter { $0.state == .working }.count }
    var waiting: Int { agents.filter { $0.state == .waiting }.count }

    /// Gọi lại mỗi khi tuỳ chọn đổi.
    func update() {
        let options = Appearance.shared.options
        var kinds: Set<Agent.Kind> = []
        if options.agents {
            if options.agentClaude { kinds.insert(.claude) }
            if options.agentCodex { kinds.insert(.codex) }
            if options.agentCursor { kinds.insert(.cursor) }
        }
        timer?.invalidate()
        timer = nil
        reader.watch(kinds) { [weak self] found in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.agents != found else { return }
                    self.agents = found
                }
            }
        }
        guard !kinds.isEmpty else { return }
        // Agent bị tắt ngang thì không ghi gì ra đĩa, nên vẫn cần dò thưa.
        let slow = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [reader] _ in reader.rescan() }
        slow.tolerance = 3
        timer = slow
    }
}

/// Mọi biến chỉ dùng trên `queue`.
private final class AgentReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "mydock.agents", qos: .utility)
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var kinds: Set<Agent.Kind> = []
    private var report: (([Agent]) -> Void)?
    private var stream: FSEventStreamRef?
    private var turns: [String: (modified: Date, size: UInt64, state: Agent.State, since: Date)] = [:]
    private var projects: [String: String] = [:]
    private var cursorFiles: Set<String> = []

    private var claudeFolder: URL { home.appendingPathComponent(".claude/sessions") }
    private var codexLocks: URL { home.appendingPathComponent(".codex/thread-writer-locks") }
    private var codexSessions: URL { home.appendingPathComponent(".codex/sessions") }
    private var cursorFolder: URL { home.appendingPathComponent(".cursor/projects") }

    /// Phiên Cursor xong quá lâu thì thôi hiện, vì Cursor không cho biết phiên nào còn mở.
    private static let cursorKeep: TimeInterval = 15 * 60
    /// Lượt đang dở mà lâu không ghi gì thì coi như đã bị ngắt.
    private static let stalled: TimeInterval = 20 * 60

    func watch(_ kinds: Set<Agent.Kind>, report: @escaping ([Agent]) -> Void) {
        queue.async {
            self.report = report
            if kinds != self.kinds {
                self.kinds = kinds
                self.restart()
            }
            self.scan()
        }
    }

    func rescan() { queue.async { self.scan() } }

    private func restart() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        cursorFiles = []
        var folders: [URL] = []
        if kinds.contains(.claude) { folders.append(claudeFolder) }
        if kinds.contains(.codex) { folders += [codexLocks, codexSessions] }
        if kinds.contains(.cursor) {
            folders.append(cursorFolder)
            findCursorFiles()
        }
        guard !folders.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        guard let new = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            Unmanaged<AgentReader>.fromOpaque(info).takeUnretainedValue().changed(paths)
        }, &context, folders.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
           FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(new, queue)
        FSEventStreamStart(new)
        stream = new
    }

    private func changed(_ paths: [String]) {
        let relevant = paths.filter { path in
            if path.hasPrefix(cursorFolder.path) {
                guard Self.isCursorSession(path) else { return false }
                cursorFiles.insert(path)
            }
            return true
        }
        if !relevant.isEmpty { scan() }
    }

    private func scan() {
        var found: [Agent] = []
        if kinds.contains(.claude) { found += claude() }
        if kinds.contains(.codex) { found += codex() }
        if kinds.contains(.cursor) { found += cursor() }
        report?(found.sorted { ($0.state.rawValue, $1.since, $0.id) < ($1.state.rawValue, $0.since, $1.id) })
    }

    // Claude Code: mỗi phiên một file JSON theo pid

    private struct ClaudeSession: Decodable {
        let pid: Int32
        let sessionId: String
        let cwd: String?
        let status: String?
        let statusUpdatedAt: Double?
        let startedAt: Double?
    }

    private func claude() -> [Agent] {
        files(in: claudeFolder).filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let session = try? JSONDecoder().decode(ClaudeSession.self, from: data),
                  kill(session.pid, 0) == 0 else { return nil }
            let state: Agent.State
            switch session.status {
            case "busy": state = .working
            case "waiting": state = .waiting
            default: state = .idle
            }
            let since = Date(timeIntervalSince1970: (session.statusUpdatedAt ?? session.startedAt ?? 0) / 1000)
            return Agent(id: "claude-\(session.pid)", kind: .claude, project: name(session.cwd), state: state, since: since)
        }
    }

    // Codex: mỗi phiên đang mở giữ một file khoá, lượt chạy ghi trong file phiên

    private func codex() -> [Agent] {
        let locks = files(in: codexLocks).filter { $0.pathExtension == "lock" }
        guard !locks.isEmpty, let started = Self.oldestProcess(named: "codex") else { return [] }
        return locks.compactMap { lock in
            guard let locked = modified(lock.path), locked >= started.addingTimeInterval(-5) else { return nil }
            let id = lock.deletingPathExtension().lastPathComponent
            guard let file = codexFile(id) else {
                return Agent(id: "codex-\(id)", kind: .codex, project: tr("New session", "Phiên mới"), state: .idle, since: locked)
            }
            let turn = turn(in: file, started: ["task_started"], ended: ["task_complete", "turn_aborted"])
            return Agent(id: "codex-\(id)", kind: .codex, project: codexProject(file), state: turn.state, since: turn.since)
        }
    }

    /// Mã phiên là UUIDv7, 48 bit đầu là giờ tạo, từ đó suy ra thư mục theo ngày.
    private func codexFile(_ id: String) -> String? {
        guard let stamp = UInt64(id.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else { return nil }
        let day = Calendar(identifier: .gregorian)
            .dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(stamp) / 1000))
        let folder = codexSessions.appendingPathComponent(
            String(format: "%04d/%02d/%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0))
        return files(in: folder).first { $0.lastPathComponent.hasSuffix("\(id).jsonl") }?.path
    }

    private func codexProject(_ path: String) -> String {
        if let known = projects[path] { return known }
        guard let handle = FileHandle(forReadingAtPath: path) else { return "Codex" }
        defer { try? handle.close() }
        // Dòng đầu chứa cả chỉ dẫn hệ thống nên có thể dài.
        guard let head = try? handle.read(upToCount: 1 << 20), let line = head.split(separator: 10).first,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = json["payload"] as? [String: Any] else { return "Codex" }
        let project = name(payload["cwd"] as? String)
        projects[path] = project
        return project
    }

    // Cursor: mỗi phiên một file, lượt nào xong thì có dòng turn_ended

    private static func isCursorSession(_ path: String) -> Bool {
        path.hasSuffix(".jsonl") && path.contains("/agent-transcripts/") && !path.contains("/subagents/")
    }

    private func findCursorFiles() {
        let recent = Date().addingTimeInterval(-Self.stalled)
        for project in files(in: cursorFolder) {
            for session in files(in: project.appendingPathComponent("agent-transcripts")) {
                let path = session.appendingPathComponent(session.lastPathComponent + ".jsonl").path
                if let time = modified(path), time > recent { cursorFiles.insert(path) }
            }
        }
    }

    private func cursor() -> [Agent] {
        cursorFiles.sorted().compactMap { path in
            guard let time = modified(path), time.timeIntervalSinceNow > -Self.stalled else {
                cursorFiles.remove(path)
                turns[path] = nil
                return nil
            }
            let turn = turn(in: path, started: [], ended: ["turn_ended"])
            if turn.state == .idle, time.timeIntervalSinceNow < -Self.cursorKeep { return nil }
            return Agent(id: "cursor-\(path)", kind: .cursor, project: cursorProject(path), state: turn.state, since: turn.since)
        }
    }

    /// Cursor đổi "/" thành "-" trong tên thư mục, nên phải dò lại đường dẫn thật.
    private func cursorProject(_ path: String) -> String {
        let slug = String(path.dropFirst(cursorFolder.path.count + 1).prefix { $0 != "/" })
        if let known = projects[slug] { return known }
        var folder = URL(fileURLWithPath: "/"), rest = Substring(slug)
        while !rest.isEmpty {
            let match = files(in: folder)
                .map { ($0, $0.lastPathComponent.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)) }
                .filter { rest == $0.1 || rest.hasPrefix($0.1 + "-") }
                .max { $0.1.count < $1.1.count }
            guard let match else { break }
            folder = match.0
            rest = rest.dropFirst(match.1.count + 1)
        }
        let project = rest.isEmpty ? folder.lastPathComponent : String(rest)
        projects[slug] = project
        return project
    }

    // Dùng chung

    /// Tìm mốc bắt đầu hoặc kết thúc lượt gần nhất ở cuối file.
    private func turn(in path: String, started: Set<String>, ended: Set<String>) -> (state: Agent.State, since: Date) {
        guard let time = modified(path) else { return (.idle, Date()) }
        let old = turns[path]
        if old?.modified != time {
            let (last, size) = lastMark(in: path, after: old?.size, marks: started.union(ended), anyLine: started.isEmpty)
            let state: Agent.State = last.map { ended.contains($0) ? .idle : .working } ?? old?.state ?? .working
            turns[path] = (time, size, state, old?.state == state ? old!.since : time)
        }
        guard let turn = turns[path] else { return (.idle, time) }
        if turn.state == .working, time.timeIntervalSinceNow < -Self.stalled { return (.idle, time) }
        return (turn.state, turn.since)
    }

    private func lastMark(in path: String, after read: UInt64?, marks: Set<String>, anyLine: Bool) -> (String?, UInt64) {
        guard let handle = FileHandle(forReadingAtPath: path), let size = try? handle.seekToEnd() else { return (nil, 0) }
        defer { try? handle.close() }
        // Đọc hết phần mới ghi (tối đa 8 MB), lùi thêm một đoạn để không cắt đôi dòng.
        let tail = size - min(size, 1 << 23), usual = size - min(size, 1 << 18)
        let fresh = read.map { $0 - min($0, 4096) } ?? tail
        try? handle.seek(toOffset: max(tail, min(usual, fresh)))
        guard let data = try? handle.readToEnd() else { return (nil, size) }
        for line in data.split(separator: 10).reversed() {
            if anyLine {
                let type = (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["type"] as? String
                return (type ?? "message", size)
            }
            // Lọc nhanh trước khi giải mã, vì đa số dòng không phải mốc.
            guard marks.contains(where: { line.prefix(400).range(of: Data("\"\($0)\"".utf8)) != nil }),
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  json["type"] as? String == "event_msg",
                  let type = (json["payload"] as? [String: Any])?["type"] as? String, marks.contains(type) else { continue }
            return (type, size)
        }
        return (nil, size)
    }

    private func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private func modified(_ path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private func name(_ folder: String?) -> String {
        guard let folder else { return tr("Unknown folder", "Không rõ thư mục") }
        return folder == home.path ? tr("Home folder", "Thư mục nhà") : (folder as NSString).lastPathComponent
    }

    private static func oldestProcess(named name: String) -> Date? {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var oldest: Date?
        for pid in pids.prefix(max(0, count)) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            let command = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard command == name else { continue }
            let start = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
            oldest = min(oldest ?? start, start)
        }
        return oldest
    }
}

// MARK: - Giao diện

struct AgentTile: View {
    @ObservedObject var look = Appearance.shared
    @ObservedObject var monitor = AgentMonitor.shared
    let action: () -> Void
    static let width: CGFloat = 56

    var body: some View {
        let count = monitor.working
        let label = tr("\(count) agent\(count == 1 ? "" : "s") working", "\(count) agent đang chạy")
            + (monitor.waiting > 0 ? tr(", \(monitor.waiting) waiting for you", ", \(monitor.waiting) đang chờ bạn") : "")
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .medium))
                Text("\(count)").font(.system(size: 14, weight: .semibold).monospacedDigit())
            }
            .opacity(count + monitor.waiting > 0 ? 1 : 0.45)
            .frame(width: Self.width, height: 38)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(look.soft))
            .overlay(alignment: .topTrailing) {
                if monitor.waiting > 0 { Circle().fill(look.accent).frame(width: 9, height: 9).offset(x: 2, y: -2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct AgentCard: View {
    @ObservedObject var look = Appearance.shared
    @ObservedObject var monitor = AgentMonitor.shared
    static let maxRows = 6

    static func height(_ count: Int) -> CGFloat { CGFloat(min(max(count, 1), maxRows)) * 44 + 24 }

    var body: some View {
        let agents = monitor.agents
        let shown = agents.count > Self.maxRows ? Self.maxRows - 1 : agents.count
        VStack(spacing: 0) {
            if agents.isEmpty {
                Text(tr("No agents open", "Không có agent nào đang mở")).font(.system(size: 13)).opacity(0.75).frame(height: 44)
            }
            ForEach(agents.prefix(shown)) { row($0) }
            if agents.count > shown {
                Text(tr("and \(agents.count - shown) more", "và \(agents.count - shown) agent khác")).font(.system(size: 12)).opacity(0.75).frame(height: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(width: DockLayout.cardWidth, height: Self.height(agents.count), alignment: .top)
    }

    private func row(_ agent: Agent) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(agent.state == .idle ? look.text.opacity(0.3) : look.accent)
                .frame(width: 8, height: 8)
            Text(agent.project).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(agent.kind.rawValue).font(.system(size: 12)).opacity(0.7)
            Spacer()
            TimelineView(.everyMinute) { context in
                Text("\(Self.text(agent.state)) \(Self.age(context.date.timeIntervalSince(agent.since)))")
                    .font(.system(size: 12).monospacedDigit())
                    .opacity(agent.state == .idle ? 0.6 : 1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(look.soft))
        .frame(height: 44)
        .accessibilityElement(children: .combine)
    }

    private static func text(_ state: Agent.State) -> String {
        switch state {
        case .working: return tr("Working", "Đang chạy")
        case .waiting: return tr("Waiting for you", "Chờ bạn")
        case .idle: return tr("Idle", "Đang nghỉ")
        }
    }

    private static func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return tr("under 1 min", "dưới 1 phút") }
        if minutes < 60 { return tr("\(minutes) min", "\(minutes) phút") }
        return minutes < 1440 ? tr("\(minutes / 60) hr", "\(minutes / 60) giờ")
            : tr("\(minutes / 1440) d", "\(minutes / 1440) ngày")
    }
}
