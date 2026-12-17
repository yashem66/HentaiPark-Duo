import Foundation

public enum AppleDebugScope: Sendable { case off, currentLaunch, nextLaunch }
public struct AppleRuntimeReport: Sendable {
    public let active, scheduled, persistent, redacted: Bool
    public let text: String
    public var presentedText:String{
        #if os(macOS)
        let platform="macOS"
        #elseif os(iOS)
        let platform="iOS"
        #else
        let platform="Swift host"
        #endif
        // 非脱敏模式也不输出账号、设备名、路径、请求参数或任意错误原文。
        let header=redacted ? platform : platform+" "+String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        return text.isEmpty ? header : header+"\n"+text
    }
}
/// 采集、落盘和导出共用同一个内置站点白名单。第三方标识可能含有用户输入。
enum AppleDiagnosticSite {
    static let versions: [String: String] = {
        struct Entry: Decodable { let key, version: String }
        struct Index: Decodable { let sources: [Entry] }
        guard let directory = Bundle.main.url(forResource: "ParkSources", withExtension: nil),
              let data = try? Data(contentsOf: directory.appendingPathComponent("index.json")),
              let index = try? JSONDecoder().decode(Index.self, from: data) else { return [:] }
        var result = [String: String]()
        for entry in index.sources where entry.key.range(of: #"\A[A-Za-z][A-Za-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil {
            result[entry.key] = entry.version
        }
        return result
    }()
}

enum AppleReadAction: String, Sendable {
    case feed, feedNext, search, searchNext, detail, videoLines, browser, verify, player, mediaDocument, source
}

enum AppleReadStage: String, Sendable { case read, retry }
enum AppleReadOutcome: String, Sendable {
    case started, success, network, timeout, blocked, parse, storage, unavailable, confirmation, login, cancelled, configuration
    case dns, limit, connection, receiveTimeout, unsupported, empty, filtered, ready, waiting, challenge
    init(error: Error) {
        switch error {
        case is CancellationError, SourceFailure.Cancelled: self = .cancelled
        case SourceFailure.Network: self = .network
        case SourceFailure.Connection: self = .connection
        case SourceFailure.Unsupported: self = .unsupported
        case SourceFailure.Dns: self = .dns
        case SourceFailure.Limit: self = .limit
        case SourceFailure.Timeout: self = .timeout
        case let e as URLError where e.code == .timedOut: self = .timeout
        case SourceFailure.ReceiveTimeout: self = .receiveTimeout
        case SourceFailure.FirewallBlocked, SourceFailure.AccessDenied, SourceFailure.RateLimited: self = .blocked
        case SourceFailure.Parse, SiteReadError.malformed, is DecodingError: self = .parse
        case SourceFailure.Storage: self = .storage
        case SourceFailure.Configuration: self = .configuration
        case SourceFailure.ConfirmationRequired, SiteReadError.confirmation, is PlaybackPageError: self = .confirmation
        case SourceFailure.LoginRequired: self = .login
        default: self = .unavailable
        }
    }
}
actor AppleRuntimeDiagnostics {
    static let shared = AppleRuntimeDiagnostics()
    private struct State {
        var active = false
        var scheduled = false
        var persistent = false
        var lines: [String] = []
        var archiveFailed = false
        var incognito = false
        var serial = 0
    }
    private let clock = ISO8601DateFormatter()
    private var states: [URL: State] = [:]
    private func prefs(_ root: URL) -> URL { root.appendingPathComponent("park/log_preferences.json") }
    private func read(_ root: URL) throws -> [String:Any] {
        let file = prefs(root)
        do {
            let info = try file.resourceValues(forKeys:[.fileSizeKey,.isSymbolicLinkKey,.isRegularFileKey])
            guard info.isSymbolicLink != true, info.isRegularFile == true, (info.fileSize ?? Int.max) <= 16384,
                  let value = try JSONSerialization.jsonObject(with: Data(contentsOf:file)) as? [String:Any] else { throw CocoaError(.fileReadCorruptFile) }
            return value
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
    }
    private func setNext(_ root: URL, _ enabled: Bool) throws {
        var current = try read(root)
        current["debugNextLaunch"] = enabled
        try JSONSerialization.data(withJSONObject:current).write(to:prefs(root),options:.atomic)
    }
    func retain(_ root:URL,_ enabled:Bool) throws {
        try start(root)
        var current=try read(root)
        let archive=AppleDigestArchive(root)
        if !enabled {try archive.clear()}
        else if states[root]?.persistent == false {
            try archive.clear()
            for line in states[root]?.lines ?? [] {try archive.append(line)}
        }
        current["persistent"]=enabled
        try JSONSerialization.data(withJSONObject:current).write(to:prefs(root),options:.atomic)
        states[root]!.persistent=enabled;states[root]!.archiveFailed=false
    }
    func start(_ root: URL) throws {
        guard states[root] == nil else { return }
        var state=State()
        let preferences=try read(root)
        struct Privacy: Decodable { let incognito: Bool? }
        let settings = root.appendingPathComponent("park/settings.json")
        if FileManager.default.fileExists(atPath: settings.path) {
            do { state.incognito = try JSONDecoder().decode(Privacy.self, from: Data(contentsOf: settings)).incognito == true }
            catch { state.incognito = true }
        }
        state.persistent=preferences["persistent"] as? Bool == true
        if !state.persistent {try AppleDigestArchive(root).clear()}
        if preferences["debugNextLaunch"] as? Bool == true {
            try setNext(root,false);state.active=true
        }
        states[root]=state
    }
    func set(_ root: URL, scope: AppleDebugScope) throws {
        try start(root)
        try setNext(root,scope == .nextLaunch)
        states[root]?.scheduled = scope == .nextLaunch
        states[root]?.active = scope == .currentLaunch
    }
    func setIncognito(_ root: URL, enabled: Bool) {
        states[root]?.incognito = enabled
    }

    struct Trace: Sendable {
        let action: AppleReadAction
        let site: String
        let stage: AppleReadStage
        let id: Int?
        var start = DispatchTime.now()
    }

    func challenge(_ root: URL, site: String) {
        guard states[root]?.active == true else { return }
        record(root, begin(root, site: site, action: .verify, announce: false), .challenge)
    }

    func browser(_ root: URL, site: String, started: DispatchTime, outcome: AppleReadOutcome) {
        guard states[root]?.active == true || outcome != .success,
              var trace = begin(root, site: site, action: .browser, announce: false) else { return }
        trace.start = started
        record(root, trace, outcome)
    }

    func begin(_ root: URL, site: String, action: AppleReadAction, retry: Bool = false, announce: Bool = true) -> Trace? {
        guard let state = states[root], !state.incognito else { return nil }
        let trace = Trace(action: action, site: AppleDiagnosticSite.versions[site] == nil ? "-" : site,
                          stage: retry ? .retry : .read, id: state.active ? state.serial + 1 : nil)
        if let id = trace.id {
            states[root]?.serial = id % 99999999
            if announce { record(root, trace, .started) }
        }
        return trace
    }

    func record(_ root: URL, _ trace: Trace?, _ outcome: AppleReadOutcome) {
        guard let trace, states[root]?.incognito == false else { return }
        let debug = states[root]?.active == true
        if !debug && (outcome == .cancelled || outcome == .waiting || outcome == .ready) { return }
        let stamp = clock.string(from: Date())
        var line = "\(stamp) stage=\(trace.stage.rawValue) outcome=\(outcome.rawValue)"
        line += " site=\(trace.site) action=\(trace.action.rawValue)"
        if debug, let id = trace.id {
            let ms = (DispatchTime.now().uptimeNanoseconds - trace.start.uptimeNanoseconds) / 1_000_000
            line += " requestId=\(id) elapsedMs=\(min(ms, 99999999))"
        }
        if states[root]!.lines.count >= 2000 { states[root]!.lines.removeFirst() }
        states[root]!.lines.append(line)
        if states[root]?.persistent == true {
            do {try AppleDigestArchive(root).append(line);states[root]!.archiveFailed=false}
            catch {states[root]!.archiveFailed=true}
        }
    }
    func report(_ root: URL,redacted:Bool) throws -> AppleRuntimeReport {
        try start(root)
        let s=states[root]!
        let lines: [String]
        if s.persistent && !s.archiveFailed {
            lines = (try? AppleDigestArchive(root).recent()) ?? s.lines
        } else {
            lines = s.lines
        }
        return AppleRuntimeReport(active:s.active,scheduled:s.scheduled,persistent:s.persistent,redacted:redacted,text:lines.reversed().joined(separator:"\n"))
    }
}
public extension ProgressSession {
    internal func measured<T: Sendable>(_ site: String, _ action: AppleReadAction, retry: Bool = false,
                                         _ perform: () async throws -> T) async rethrows -> T {
        let trace = await AppleRuntimeDiagnostics.shared.begin(directory, site: site, action: action, retry: retry)
        do {
            let result = try await perform()
            var outcome = AppleReadOutcome.success
            if let page = result as? SiteWorkPage, page.items.isEmpty {
                outcome = page.receivedCount > 0 ? .filtered : .empty
            }
            await AppleRuntimeDiagnostics.shared.record(directory, trace, outcome)
            return result
        } catch {
            await AppleRuntimeDiagnostics.shared.record(directory, trace, AppleReadOutcome(error: error))
            throw error
        }
    }

    func runtimeReport(_ library: SourceLibrary? = nil) async throws -> AppleRuntimeReport {
        struct Mode: Decodable, Sendable { let logMode: String? }
        let redacted = (try? await preferences(Mode.self).logMode) != "full"
        let report = try await AppleRuntimeDiagnostics.shared.report(directory, redacted: redacted)
        guard let library, !report.text.isEmpty else { return report }
        // Report the currently installed and bundled versions, never user-provided names or URLs.
        let sites = Set(report.text.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(separator: " ")
            return fields.count >= 5 ? String(fields[3].dropFirst(5)) : nil
        })
        let root = directory
        let versions: [String]? = try? await run { _, request in
            struct Plugin: Decodable { let key, version: String; let origin: String? }
            struct Registry: Decodable { let sources: [Plugin] }
            let raw = try library.service(directory: root, request: request).pluginRegistry(request: request)
            let entries = try JSONDecoder().decode(Registry.self, from: Data(raw.utf8)).sources
            return entries.compactMap { entry -> String? in
                guard sites.contains(entry.key), let packaged = AppleDiagnosticSite.versions[entry.key],
                      ["builtin", "official"].contains(entry.origin ?? "builtin"),
                      entry.version.range(of: #"\A[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}\z"#, options: .regularExpression) != nil
                else { return nil }
                return "site=\(entry.key) installed=\(entry.version) bundled=\(packaged)"
            }.sorted()
        }
        return AppleRuntimeReport(active: report.active, scheduled: report.scheduled, persistent: report.persistent,
                                  redacted: redacted, text: ((versions ?? []) + [report.text]).joined(separator: "\n"))
    }
    func setRedactedLogs(_ enabled:Bool) async throws{
        try await run{store,_ in try store.savePreference(name:"logMode",json:enabled ? "\"redacted\"" : "\"full\"")}
    }
    func setDebugScope(_ scope: AppleDebugScope) async throws { try await AppleRuntimeDiagnostics.shared.set(directory,scope:scope) }
    func setLogRetention(_ enabled:Bool) async throws {try await AppleRuntimeDiagnostics.shared.retain(directory,enabled)}
}

/// A playback handle keeps only the approved operation and the diagnostics destination.
public struct PlaybackDiagnostics: Sendable {
    public enum Event: Sendable { case ready, waiting, playing, timeout, failed }
    fileprivate let root: URL
    fileprivate let trace: AppleRuntimeDiagnostics.Trace

    public func record(_ event: Event, error: Error? = nil) {
        let outcome: AppleReadOutcome
        switch event {
        case .ready: outcome = .ready
        case .waiting: outcome = .waiting
        case .playing: outcome = .success
        case .timeout: outcome = .timeout
        case .failed: outcome = error.map { AppleReadOutcome(error: $0) } ?? .unavailable
        }
        Task { await AppleRuntimeDiagnostics.shared.record(root, trace, outcome) }
    }
}

public extension ProgressSession {
    func playbackDiagnostics(site: String, web: Bool) async -> PlaybackDiagnostics? {
        guard let trace = await AppleRuntimeDiagnostics.shared.begin(directory, site: site,
                                                                     action: web ? .mediaDocument : .player)
        else { return nil }
        return PlaybackDiagnostics(root: directory, trace: trace)
    }
}
