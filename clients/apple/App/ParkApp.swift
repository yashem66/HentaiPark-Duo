import SwiftUI
import UniformTypeIdentifiers
import ParkCore
import ImageIO
import LocalAuthentication
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private struct PrivacyObscuredKey: EnvironmentKey { static let defaultValue = false }
private struct CoverBlurKey: EnvironmentKey { static let defaultValue = false }
private struct DataSavingModeKey: EnvironmentKey { static let defaultValue = DataSavingMode.off }
#if os(iOS)
private struct WindowSceneIdentifierKey: EnvironmentKey { static let defaultValue: String? = nil }
private extension EnvironmentValues {
    var windowSceneIdentifier: String? {
        get { self[WindowSceneIdentifierKey.self] }
        set { self[WindowSceneIdentifierKey.self] = newValue }
    }
}
#endif
extension EnvironmentValues {
    var dataSavingMode: DataSavingMode {
        get { self[DataSavingModeKey.self] }
        set { self[DataSavingModeKey.self] = newValue }
    }
    var blurCovers: Bool {
        get { self[CoverBlurKey.self] }
        set { self[CoverBlurKey.self] = newValue }
    }
    var privacyObscured: Bool {
        get { self[PrivacyObscuredKey.self] }
        set { self[PrivacyObscuredKey.self] = newValue }
    }
}

@main
@MainActor
struct ParkApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ParkAppDelegate.self) private var delegate
    #else
    @NSApplicationDelegateAdaptor(DesktopActivation.self) private var desktop
    #endif
    @StateObject private var access = LibraryAccess()
    @StateObject private var downloads = DownloadQueue()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ProtectedWindow(access: access).environmentObject(downloads).environmentObject(downloads.recordings)
                .preferredColorScheme(access.colorScheme)
            #if os(iOS)
                .accentColor(access.usesDefaultAccent ? DuoBrand.accent : access.privacy?.seedColor.map { Color(parkRGB: $0) })
                .environment(\.usesDuoBrand, access.usesDefaultAccent)
            #else
                .accentColor(access.privacy?.seedColor.map { Color(parkRGB: $0) })
                .environmentObject(desktop)
            #endif
        }
            .onChange(of: phase) { downloads.transition($0) }
            #if os(macOS)
            .onChange(of: desktop.active) { access.transition($0 ? .active : .inactive) }
            .commands { LibraryCommands(access: access) }
            #else
            .onChange(of: phase) { access.transition($0) }
            #endif
    }
}

#if os(macOS)
@MainActor private final class DesktopActivation: NSObject, NSApplicationDelegate, ObservableObject {
    @Published private(set) var active = false

    func applicationDidBecomeActive(_ notification: Notification) { active = true }
    func applicationWillResignActive(_ notification: Notification) { active = false }
}

@MainActor private struct DesktopWindowActivity: NSViewRepresentable {
    @Binding var main: Bool

    func makeNSView(context: Context) -> Monitor {
        let monitor = Monitor()
        monitor.changed = { main = $0 }
        return monitor
    }

    func updateNSView(_ view: Monitor, context: Context) {}

    final class Monitor: NSView {
        var changed: ((Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
                center.addObserver(self, selector: #selector(updateActivity(_:)), name: name, object: window)
            }
            // 等 SwiftUI 安装好观察视图后同步初始状态，再以原生窗口通知更新。
            Task { @MainActor [weak self] in self?.updateActivity() }
        }

        @objc private func updateActivity(_ notification: Notification? = nil) {
            changed?(window?.isMainWindow == true)
        }
    }
}
#endif

@MainActor private final class LibraryAccess: ObservableObject {
    @Published private(set) var privacy: LibraryPrivacy?
    @Published private var protection = LibraryLockState()
    var locked: Bool { protection.locked }
    @Published private(set) var failed = false
    @Published private(set) var busy = false
    private var authentication: LAContext?
    private var copy = try? CopyCatalog(locale: Locale.preferredLanguages.first ?? "en", pluginJson: nil)
    func tr(_ key: String) -> String { copy?.text(key: key, params: [:]) ?? key }
    var locale: String { copy?.locale() ?? "en" }
    var colorScheme: ColorScheme? {
        switch privacy?.themeMode { case 1: return .light; case 2: return .dark; default: return nil }
    }

    func load(confirmAge: Bool = false, afterRestore: Bool = false) async {
        if afterRestore {
            // 同一进程的其他窗口可能正在保存设置；随后按恢复出的配置重新评估应用锁。
            while busy {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
        }
        guard !busy, privacy == nil || confirmAge || afterRestore else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            let settings: LibraryPrivacy
            do {
                if confirmAge { try await session.confirmAge() }
                settings = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
            try Task.checkCancellation()
            let language = settings.language.flatMap { $0.isEmpty || $0 == "system" ? nil : $0 }
            copy = try CopyCatalog(locale: language ?? Locale.preferredLanguages.first ?? "en", pluginJson: nil)
            protection.load(enabled: settings.appLock == true)
            privacy = settings
            await SubscriptionScheduler.shared.schedule(hours: settings.subscriptionHours)
        } catch {
            if !Task.isCancelled {
                if afterRestore { privacy = nil }
                failed = true
            }
        }
    }

    func transition(_ phase: ScenePhase) {
        if phase == .active {
            guard privacy?.appLock == true else { return }
            protection.resume(at: ProcessInfo.processInfo.systemUptime, grace: privacy?.appLockAfter ?? 0)
        } else {
            #if os(macOS)
            if phase == .inactive && authentication != nil { return }
            #else
            if phase != .background { return }
            #endif
            if privacy?.appLock == true { protection.leave(at: ProcessInfo.processInfo.systemUptime) }
            authentication?.invalidate()
            authentication = nil
        }
    }

    func setIncognito(_ enabled: Bool) async {
        guard privacy?.adultConfirmed == true, !locked, !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.setIncognito(enabled)
                privacy = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
        } catch { failed = true }
    }

    func updatePrivacy(_ name: String, enabled: Bool) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            if name == "appLock", enabled, privacy?.appLock != true {
                guard try await authenticateOwner(reason: "验证身份以开启应用锁") else { failed = true; return }
            }
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.setPrivacyPreference(name, enabled: enabled)
                privacy = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
        } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
            return
        } catch { failed = true }
    }

    func updatePreference(_ name: String, json: String) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.setPreference(name, json: json)
                let settings = try await session.privacySettings()
                if name == "language" {
                    let language = settings.language.flatMap { $0.isEmpty || $0 == "system" ? nil : $0 }
                    copy = try CopyCatalog(locale: language ?? Locale.preferredLanguages.first ?? "en", pluginJson: nil)
                }
                privacy = settings
            } catch { await session.close(); throw error }
            await session.close()
        } catch { failed = true }
    }

    func finishOnboarding(categories: Set<String>, secureScreen: Bool, blurCovers: Bool) async {
        guard !busy else { return }
        busy = true
        failed = false
        defer { busy = false }
        do {
            let session = try await ProgressSession.openApplicationLibrary()
            do {
                try await session.completeOnboarding(categories: categories.sorted(), secureScreen: secureScreen, blurCovers: blurCovers)
                privacy = try await session.privacySettings()
            } catch { await session.close(); throw error }
            await session.close()
        } catch { failed = true }
    }
    private func authenticateOwner(reason: String) async throws -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        authentication = context
        defer { if authentication === context { authentication = nil } }
        let accepted = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: tr(reason))
        guard authentication === context, !Task.isCancelled else { throw LAError(.appCancel) }
        return accepted
    }

    func unlockWhenActive() async {
        guard !busy, locked, protection.takeAutomaticPrompt() else { return }
        await unlock()
    }

    func unlock() async {
        guard locked, !busy else { return }
        failed = false
        busy = true
        defer { busy = false }
        do {
            if try await authenticateOwner(reason: "验证身份以解锁 HentaiPark") { protection.authenticated() }
            else { failed = true }
        } catch let error as LAError where error.code == .userCancel || error.code == .systemCancel || error.code == .appCancel {
            return
        } catch { failed = true }
    }
}

@MainActor private struct ProtectedWindow: View {
    @ObservedObject var access: LibraryAccess
    @EnvironmentObject private var downloads: DownloadQueue
    @State private var windowID = UUID()
    @State private var group = 0
    @State private var destinations: [Int: LibraryDestination] = [:]
    @Environment(\.scenePhase) private var phase
    #if os(macOS)
    @EnvironmentObject private var desktop: DesktopActivation
    @State private var mainWindow = false
    private var inactive: Bool { !desktop.active || !mainWindow }
    private let captured = false
    #else
    private var inactive: Bool { phase != .active }
    @State private var captured = true
    @State private var sceneIdentifier: String?
    #endif
    private func tryAutomaticUnlock() {
        guard phase == .active else { return }
        Task { await access.unlockWhenActive() }
    }

    private var protectsContent: Bool {
        guard let settings = access.privacy else { return false }
        return settings.secureScreen == true || settings.appLock == true
    }

    private var obscured: Bool { protectsContent && (inactive || captured) }

    var body: some View {
        Group {
            if let settings = access.privacy {
                if settings.adultConfirmed != true {
                    GeometryReader { proxy in
                        ScrollView {
                            VStack(spacing: ParkGap.xl) {
                                Image(systemName: "hand.raised.fill")
                                    .font(.largeTitle).foregroundStyle(Color.accentColor)
                                    .frame(width: 80, height: 80)
                                    .background(Color.accentColor.opacity(0.12), in: Circle())
                                    .accessibilityHidden(true)
                                Text(access.tr("这里的内容来自第三方站点，可能包含成人内容。继续前请确认：你已年满 18 周岁（或所在地区的法定成年年龄），并且在你所在的地区浏览此类内容是合法的。"))
                                    .font(.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                                Button { Task { await access.load(confirmAge: true) } } label: {
                                    Text(access.tr("我已成年，继续")).font(.headline)
                                        .frame(maxWidth: .infinity, minHeight: 30)
                                }
                                .controlSize(.large).parkCapsuleBorder().parkPrimaryButton().disabled(access.busy)
                                if access.failed { Text(access.tr("保存失败，请重试")) }
                            }
                            .padding(ParkGap.xl)
                            .frame(maxWidth: 500, minHeight: proxy.size.height)
                            .frame(maxWidth: .infinity)
                        }
                    }
                } else if access.locked {
                    VStack {
                        Text(access.tr("HentaiPark 已锁定"))
                        Button(access.tr(access.failed ? "重试" : "解锁")) { Task { await access.unlock() } }.disabled(access.busy)
                    }
                    .onAppear { tryAutomaticUnlock() }
                    .onChange(of: phase) { _ in tryAutomaticUnlock() }
                    .onChange(of: access.busy) { _ in tryAutomaticUnlock() }
                } else if settings.onboarded != true {
                    AppleOnboardingPanel(access: access)
                        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
                } else {
                    LibraryWindow(access: access, group: $group, destinations: $destinations)
                        .environment(\.blurCovers, settings.blurCovers == true)
                        .environment(\.autoTranslateContent, settings.autoTranslateContent == true)
                        .environment(\.dataSavingMode, settings.savingMode)
                        .environment(\.privacyObscured, obscured)
                        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
                }
            } else if access.failed {
                Button(access.tr("重试")) { Task { await access.load() } }
            } else { ProgressView() }
        }
        #if os(macOS)
        .background(DesktopWindowActivity(main: $mainWindow))
        #else
        .environment(\.windowSceneIdentifier, sceneIdentifier)
        .background(ScreenCapture(captured: $captured, sceneIdentifier: $sceneIdentifier,
                                  protectionEnabled: protectsContent, obscured: obscured)
            .allowsHitTesting(false).accessibilityHidden(true))
        #endif
        .onAppear {
            if access.privacy?.adultConfirmed == true { downloads.attach(windowID) }
            Task { await access.load() }
        }
        .onChange(of: access.privacy?.adultConfirmed) { confirmed in
            if confirmed == true { downloads.attach(windowID) } else { downloads.detach(windowID) }
        }
        .onDisappear { downloads.detach(windowID) }
    }
}

#if os(macOS)
private struct LibraryNavigationKey: FocusedValueKey { typealias Value = (Int) -> Void }
private extension FocusedValues {
    var navigateLibrary: ((Int) -> Void)? {
        get { self[LibraryNavigationKey.self] }
        set { self[LibraryNavigationKey.self] = newValue }
    }
}

@MainActor private struct LibraryCommands: Commands {
    @ObservedObject var access: LibraryAccess
    @FocusedValue(\.navigateLibrary) private var navigate
    var body: some Commands {
        CommandMenu(access.tr("书库")) {
            ForEach(Array(librarySections.enumerated()), id: \.offset) { index, label in
                Button(access.tr(label)) { navigate?(index) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(navigate == nil || access.locked)
            }
        }
    }
}
#else
private struct ScreenCapture: UIViewRepresentable {
    @Binding var captured: Bool
    @Binding var sceneIdentifier: String?
    let protectionEnabled: Bool
    let obscured: Bool

    final class ScreenView: UIView {
        var changed: ((Bool, String?) -> Void)?
        var protectionEnabled = false
        var obscured = false
        private weak var host: UIWindow?
        private var stopObservingCapture: (() -> Void)?
        private var cover: UIView?
        private var wasHiddenFromAccessibility = false
        private var wasInteractive = true

        // UIKit presents sheets and alerts outside the SwiftUI content subtree.
        // Cover only this window, leaving its presentation stack and drafts intact.
        func updateCover(leaving: Bool = false) {
            guard let host else { return }
            guard protectionEnabled && (leaving || obscured || host.windowScene?.activationState != .foregroundActive) else {
                removeCover()
                return
            }
            guard cover == nil else { return }
            let view = UIView(frame: host.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.backgroundColor = .systemBackground
            view.layer.zPosition = 1
            cover = view
            wasHiddenFromAccessibility = host.accessibilityElementsHidden
            wasInteractive = host.isUserInteractionEnabled
            host.addSubview(view)
            host.accessibilityElementsHidden = true
            host.isUserInteractionEnabled = false
            host.endEditing(true)
        }

        private func removeCover() {
            guard let cover else { return }
            host?.accessibilityElementsHidden = wasHiddenFromAccessibility
            host?.isUserInteractionEnabled = wasInteractive
            cover.removeFromSuperview()
            self.cover = nil
        }

        func detach() {
            stopObservingCapture?()
            stopObservingCapture = nil
            NotificationCenter.default.removeObserver(self)
            removeCover()
            host = nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A full-screen presentation can temporarily detach the observer.
            guard let window, let scene = window.windowScene else { return }
            if host !== window {
                detach()
                host = window
                let center = NotificationCenter.default
                for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
                    center.addObserver(self, selector: #selector(activationChanged(_:)), name: name, object: scene)
                }
                if #available(iOS 17.0, *) {
                    let token = window.registerForTraitChanges([UITraitSceneCaptureState.self]) {
                        [weak self] (_: UIWindow, _: UITraitCollection) in self?.refresh()
                    }
                    stopObservingCapture = { [weak window] in window?.unregisterForTraitChanges(token) }
                } else {
                    center.addObserver(self, selector: #selector(refresh), name: UIScreen.capturedDidChangeNotification, object: scene.screen)
                }
            }
            updateCover()
            refresh()
        }
        @objc private func activationChanged(_ notification: Notification) {
            updateCover(leaving: notification.name == UIScene.willDeactivateNotification)
        }
        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let host = self.host, let scene = host.windowScene else { return }
                let captured: Bool
                if #available(iOS 17.0, *) { captured = host.traitCollection.sceneCaptureState != .inactive }
                else { captured = scene.screen.isCaptured }
                self.changed?(captured, scene.session.persistentIdentifier)
            }
        }
    }
    func makeUIView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.changed = { captured = $0; sceneIdentifier = $1 }
        return view
    }
    func updateUIView(_ view: ScreenView, context: Context) {
        view.changed = { captured = $0; sceneIdentifier = $1 }
        view.protectionEnabled = protectionEnabled
        view.obscured = obscured
        view.updateCover()
    }
    static func dismantleUIView(_ view: ScreenView, coordinator: ()) {
        view.detach()
    }
}
#endif

private let librarySections = ["发现", "收藏", "下载", "我的"]

@MainActor
private final class LibraryModel: ObservableObject {
    @Published private(set) var works: [LibraryWork]?
    @Published private(set) var hiddenHistory = Set<LibraryWorkID>()
    @Published private(set) var failed = false
    private(set) var session: ProgressSession?
    private var generation = UUID()

    func refresh() async {
        let current = generation
        failed = false
        do {
            let opened: ProgressSession
            if let session { opened = session }
            else {
                opened = try await ProgressSession.openApplicationLibrary()
                guard generation == current, !Task.isCancelled else { await opened.close(); return }
                session = opened
            }
            let rows = try await opened.libraryWorks()
            let hidden = try await opened.hiddenHistoryIDs(rows)
            if generation == current && !Task.isCancelled { hiddenHistory = hidden; works = rows }
        } catch {
            if generation == current && !Task.isCancelled { failed = true }
        }
    }

    func close() {
        generation = UUID()
        let opened = session
        session = nil
        works = nil
        Task { await opened?.close() }
    }
}

private enum LibraryDestination {
    case authorPlaylists, reverseImage
    case tavernHistory(String)
    case sites, manageSites, localTavern, search, subscriptions, updates(Int64?), rankings, recordings, settings, categories
    case site(InstalledSite)
    case homeWork(InstalledSite, String, SiteWork?)
    case domainSearch(String)
    case references(String, [InstalledSite])
    case work(LibraryWork), chapter(ChapterKey)
}

#if os(iOS)
private enum DiscoverySearch: Hashable {
    case all, domain(String)
    var category: String? {
        if case .domain(let value) = self { return value }
        return nil
    }
}

private extension LibraryDestination {
    var isChapter: Bool {
        if case .chapter = self { return true }
        return false
    }

    var usesDiscoveryBar: Bool {
        switch self {
        case .rankings, .subscriptions, .reverseImage, .sites, .site, .homeWork: return true
        default: return false
        }
    }

    var searchRoute: DiscoverySearch? {
        switch self {
        case .search: return .all
        case .domainSearch(let category): return .domain(category)
        default: return nil
        }
    }
}
#endif

@MainActor private struct LibraryWindow: View {
    @ObservedObject var access: LibraryAccess
    @EnvironmentObject private var downloads: DownloadQueue
    @StateObject private var model = LibraryModel()
    @State private var discoveryRequest = SearchDetailRequest()
    @StateObject private var shelf = ShelfOptions()
    @StateObject private var downloadSelection = DownloadSelection()
    @State private var homeRefresh = 0
    @State private var homeCategory: String?
    @State private var interactionSources = Set<String>()
    @StateObject private var siteDisplayOrder = SiteDisplayOrder()
    @Binding var group: Int
    @State private var retry = 0
    @Binding var destinations: [Int: LibraryDestination]
    @State private var novelAnchors: [Int: NovelReaderAnchor] = [:]
    private var destination: LibraryDestination? {
        get { destinations[group] }
        nonmutating set { destinations[group] = newValue }
    }
    @State private var expandedDownloads = Set<LibraryWorkID>()
    @State private var downloadMode = "list"
    @State private var savingDownloadMode = false
    @State private var downloadModeError = false
    @State private var presentedHistory: HistoryShelf.Scope?
    @State private var historyReader: LibraryDestination?
    @State private var historyNovelAnchor: NovelReaderAnchor?
    @State private var showingComicExports = false
    @State private var settingsJump: SettingsArea?
    @State private var scheduledBackupFailed = false
    private let labels = librarySections
    private let symbols = ["safari", "heart", "arrow.down.circle", "person.crop.circle"]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var textSize
    @Environment(\.scenePhase) private var phase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @ObservedObject private var notices = SubscriptionNotifications.shared
    @Environment(\.windowSceneIdentifier) private var sceneIdentifier
    @Environment(\.privacyObscured) private var obscured

    private func openNotification() {
        guard phase == .active, !obscured, let sceneIdentifier, notices.take(scene: sceneIdentifier) else { return }
        choose(1)
        destination = .subscriptions
    }

    private func discardHiddenSearch() {
        // An account or visibility change can invalidate a retained result set and its cursors.
        if group != 0, destinations[0]?.searchRoute != nil { leave(0) }
    }
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            if #available(iOS 17.0, *) {
                TabView(selection: selection) {
                    ForEach(labels.indices, id: \.self) { index in
                        tab(index)
                            .environment(\.privacyObscured, obscured || group != index)
                            .tabItem { rootLabel(index) }.tag(index)
                    }
                }
            } else { legacyNavigation }
            #else
            legacyNavigation
            #endif
        }
        .onChange(of: access.privacy?.incognito) { _ in
            // A hidden tab can miss both edges of an incognito round trip.
            discoveryRequest.cancel()
            shelf.term = ""
            shelf.finishSelection()
            downloadSelection.finish()
            destinations.removeAll()
            novelAnchors.removeAll()
            presentedHistory = nil
            historyReader = nil
            historyNovelAnchor = nil
        }
        .environmentObject(siteDisplayOrder)
        .sheet(item: $presentedHistory) { scope in
            if let session = model.session {
                HistoryShelf(session: session, locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr, scope: scope, resume: { work,chapter in
                    historyNovelAnchor=nil
                    historyReader = work.source=="tavern-session" ? .tavernHistory(work.workId) : .chapter(ChapterKey(source:work.source,workId:work.workId,chapterId:chapter))
                })
                #if os(iOS)
                .fullScreenCover(isPresented: historyReaderPresented) {
                    detail(showBack: true, history: true).parkBackPresentation()
                }
                #else
                .sheet(isPresented:historyReaderPresented){detail(showBack:true,history:true)}
                #endif
            }
        }
        .sheet(isPresented: $showingComicExports) {
            if let session = model.session {
                ComicExportShelf(jobs: downloads.exports, session: session, tr: access.tr)
            }
        }
        .task(id: retry) {
            await model.refresh()
            if let session = model.session { await shelf.refresh(session) }
        }
        .onChange(of: downloads.revision) { _ in retry += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .parkFavoritesChanged)) { _ in retry += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .parkHistoryChanged)) { _ in retry += 1 }
        .onDisappear { discoveryRequest.cancel(); model.close() }
        #if os(iOS)
        .onAppear { openNotification() }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteAccountChanged)) { _ in
            homeRefresh += 1
            discardHiddenSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkHomeSiteVisibilityChanged)) { _ in discardHiddenSearch() }
        .onChange(of: notices.pending) { _ in openNotification() }
        .onChange(of: sceneIdentifier) { _ in openNotification() }
        .onChange(of: obscured) { _ in openNotification() }
        #endif
        .task(id: phase) {
            guard phase == .active else { return }
            #if os(iOS)
            openNotification()
            #endif
            guard let session = try? await ProgressSession.openApplicationLibrary() else { return }
            #if os(iOS)
            try? await notices.deliver(session)
            #endif
            do {
                try await session.checkScheduledBackup()
                scheduledBackupFailed = false
            } catch {
                if !Task.isCancelled { scheduledBackupFailed = true }
            }
            if let library = InstalledSources.library,
               let check = try? await session.checkFavorites(library, category: nil, force: false),
               (check.chapters ?? 0) > 0 { downloads.didEnqueue() }
            await session.close()
        }
        #if os(macOS)
        .focusedSceneValue(\.navigateLibrary, choose)
        #endif
    }

    private var legacyNavigation: some View {
        GeometryReader { geometry in
            let fitsColumns = geometry.size.width >= (textSize.isAccessibilityCategory ? 1024 : 740)
            #if os(iOS)
            let wide = UIDevice.current.userInterfaceIdiom == .pad && fitsColumns
            #else
            let wide = fitsColumns
            #endif
            if wide {
                HStack(spacing: 0) {
                    if geometry.size.width >= (textSize.isAccessibilityCategory ? 1280 : 1000) {
                        List {
                            ForEach(labels.indices, id: \.self) { index in
                                Button { choose(index) } label: { rootLabel(index) }
                                    .accessibilityAddTraits(group == index ? [.isSelected] : [])
                            }
                        }.listStyle(.sidebar).frame(width: 180)
                        Divider()
                    }
                    VStack(alignment: .leading) {
                        if geometry.size.width < (textSize.isAccessibilityCategory ? 1280 : 1000) { sectionPicker }
                        section(group)
                    }.frame(minWidth: 420, maxWidth: min(520, geometry.size.width * 0.44))
                    Divider()
                    detail(showBack: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else { compact }
        }
    }

    #if os(iOS)
    @available(iOS 17.0, *)
    @ViewBuilder private func tab(_ index: Int) -> some View {
        // Each tab owns its navigation container. Never swap the entire tree on a resize.
        if index == 0, let search = destinations[index]?.searchRoute, let session = model.session {
            AggregateSearchPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: { leave(index) }, category: search.category, searchRequest: discoveryRequest)
                .id(search)
        } else if index == 0 {
            NavigationStack {
                section(index)
                    .navigationTitle(access.tr(labels[index]))
                    .navigationBarTitleDisplayMode(.large)
                    .navigationDestination(isPresented: Binding(
                        get: { destinations[index] != nil && destinations[index]?.searchRoute == nil },
                        set: { if !$0 && destinations[index]?.searchRoute == nil { leave(index) } }
                    )) {
                        detail(showBack: true, index: index)
                            .environment(\.parkDiscoveryPush, true)
                            .toolbar(.hidden, for: .tabBar)
                            .parkBackHost(when: destinations[index]?.usesDiscoveryBar != true)
                    }
            }
        } else {
            let reading = destinations[index]?.isChapter == true
            NavigationSplitView(preferredCompactColumn: Binding(
                get: { destinations[index] == nil || destinations[index]?.isChapter == true ? .sidebar : .detail },
                set: { if $0 == .sidebar, destinations[index]?.isChapter != true { leave(index) } }
            )) {
                section(index)
                    .navigationTitle(access.tr(labels[index]))
                    .navigationBarTitleDisplayMode(index == 3 ? .large : .inline)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 380, max: 520)
                    .toolbar(reading ? .hidden : .automatic, for: .navigationBar)
            } detail: {
                if case .categories? = destinations[index] {
                    detail(showBack: false, index: index)
                        .parkEdgeNavigation(enabled: horizontalSize == .regular)
                } else if case .settings? = destinations[index] {
                    detail(showBack: false, index: index)
                        .parkEdgeBack(enabled: horizontalSize == .regular) { leave(index) }
                        .navigationTitle(access.tr("应用设置"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            if horizontalSize == .regular {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button { leave(index) } label: {
                                        Label(access.tr("返回"), systemImage: "xmark")
                                    }
                                }
                            }
                        }
                } else if !reading, destinations[index] != nil {
                    detail(showBack: true, index: index)
                        .parkBackHost()
                } else if (index == 1 && shelf.selecting) || (index == 2 && downloadSelection.selecting) {
                    selectionSummary(index)
                } else {
                    ContentUnavailableView(access.tr(index == 3 ? labels[index] : "选择作品"), systemImage: symbols[index])
                }
            }
            .navigationSplitViewStyle(.balanced)
            .parkEdgeNavigation(enabled: horizontalSize == .regular && !reading && destinations[index] != nil, split: true)
            // Keep the sidebar mounted. A chapter has one full-window lifetime independent
            // of the split view's compact push and regular-width column transitions.
            .opacity(reading ? 0 : 1)
            .allowsHitTesting(!reading)
            .accessibilityHidden(reading)
            .overlay {
                if reading {
                    detail(showBack: true, index: index)
                        .parkBackPresentation()
                        .toolbar(.hidden, for: .tabBar)
                }
            }
        }
    }

    @available(iOS 17.0, *)
    private func selectionSummary(_ index: Int) -> some View {
        let rows = model.works ?? []
        let selected = index == 1 ? shelf.rows(rows).filter { shelf.selected.contains($0.libraryID) }
            : downloadSelection.rows(rows).filter { downloadSelection.selected.contains($0.libraryID) }
        return List(selected, id: \.libraryID) { work in
            VStack(alignment: .leading, spacing: 5) {
                Text(work.title).font(.headline)
                Text(([work.source] + work.categoryNames).joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                if index == 2, let status = DownloadSelection.statusLabel(work) {
                    Text(access.tr(status)).font(.callout)
                }
            }.padding(.vertical, 4)
        }
        .overlay {
            if selected.isEmpty {
                ContentUnavailableView(access.tr("选择作品"), systemImage: "checklist")
            }
        }
        .navigationTitle(access.tr("已选择 {value0} 项").replacingOccurrences(of: "{value0}", with: String(selected.count)))
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    private func choose(_ index: Int) {
        guard index != group else { return }
        shelf.finishSelection()
        downloadSelection.finish()
        #if os(iOS)
        if #unavailable(iOS 17.0) { destination = nil }
        #else
        destination = nil
        #endif
        group = index
    }

    private var selection: Binding<Int> { Binding(get: { group }, set: { choose($0) }) }

    private func rootLabel(_ index: Int) -> some View {
        Label(access.tr(labels[index]), systemImage: symbols[index])
    }

    private var sectionPicker: some View {
        Picker(access.tr("书库"), selection: selection) {
            ForEach(labels.indices, id: \.self) { index in Text(access.tr(labels[index])).tag(index) }
        }.pickerStyle(.segmented).labelsHidden().padding()
    }

    @ViewBuilder private var compact: some View {
        #if os(iOS)
        NavigationView {
            ZStack {
                NavigationLink(isActive: Binding(
                    get: { destination != nil },
                    set: { presented in if !presented { leave(group) } }
                )) {
                    if case .chapter? = destination {
                        detail(showBack: false)
                    } else {
                        detail(showBack: true).navigationBarHidden(true)
                    }
                } label: { EmptyView() }
                .accessibilityHidden(true)
                TabView(selection: selection) {
                    ForEach(labels.indices, id: \.self) { index in
                        section(index).tabItem { rootLabel(index) }.tag(index)
                    }
                }
            }
            .navigationTitle(access.tr(labels[group]))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarHidden(false)
        }.navigationViewStyle(.stack)
        #else
        if destination != nil { detail(showBack: true) }
        else { VStack(alignment: .leading) { sectionPicker; section(group) } }
        #endif
    }

    @Environment(\.usesDuoBrand) private var branded

    private func discoveryAction(_ title: String, _ icon: String, _ tint: Color,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: ParkGap.s) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(!branded && scheme == .dark ? Color.black : Color.white)
                    .frame(width: 48, height: 48)
                    .background(branded ? DuoBrand.icon : tint, in: Circle())
                    .accessibilityHidden(true)
                Text(access.tr(title))
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
    }

    private var discoverySearch: some View {
        HStack(spacing: ParkGap.s) {
            Button { destination = .search } label: {
                HStack(spacing: ParkGap.s) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    Text(access.tr(textSize.isAccessibilityCategory ? "搜索" : "搜索作品名或标签"))
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                    .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                    .padding(.vertical, ParkGap.s)
                    .padding(.horizontal, ParkGap.l)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .background(ParkPalette.card(scheme), in: RoundedRectangle(cornerRadius: 25, style: .continuous))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(access.tr("搜索"))
            .accessibilityIdentifier("discover-search")
            Button { destination = .reverseImage } label: {
                Label(access.tr("图片反搜"), systemImage: "photo")
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 50, height: 50)
                    .background(ParkPalette.card(scheme), in: Circle())
            }
            .accessibilityIdentifier("reverse-image")
        }
        .buttonStyle(ParkPressStyle())
    }

    private var discoveryActions: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ParkGap.s, alignment: .top),
                                 count: textSize.isAccessibilityCategory ? 2 : 4), spacing: ParkGap.l) {
            discoveryAction("浏览历史", "clock.fill", Color(parkRGB: scheme == .dark ? 0x6EB8FF : 0x1664C3)) { presentedHistory = .all }
            discoveryAction("排行榜", "chart.bar.fill", Color(parkRGB: scheme == .dark ? 0xFFA860 : 0xB44C0E)) { destination = .rankings }
            discoveryAction("全部站点", "square.grid.2x2.fill", Color(parkRGB: scheme == .dark ? 0x58D7C6 : 0x00766C)) { destination = .sites }
            discoveryAction("订阅", "bell.fill", Color(parkRGB: scheme == .dark ? 0xB1A4FF : 0x5940C9)) { destination = .subscriptions }
        }
    }

    private var discoveryShortcuts: some View {
        Group {
            #if os(iOS)
            if horizontalSize == .regular && !textSize.isAccessibilityCategory {
                HStack(spacing: ParkGap.xl) { discoverySearch; discoveryActions }
            } else {
                VStack(spacing: ParkGap.l) { discoverySearch; discoveryActions }
            }
            #else
            VStack(spacing: ParkGap.l) { discoverySearch; discoveryActions }.frame(maxWidth: 680)
            #endif
        }.frame(maxWidth: .infinity)
    }

    // Keep the detail route above lazy shelves. A size change can recreate a sheet attached to a row.
    private var openHomeWork: ((InstalledSite, String, SiteWork?) -> Void)? {
        #if os(iOS)
        if #available(iOS 17, *) {
            return { site, id, preview in destinations[0] = .homeWork(site, id, preview) }
        }
        #endif
        return nil
    }

    private func discovery(_ rows: [LibraryWork], session: ProgressSession) -> some View {
        let recent = rows.filter { $0.historyMs != nil && !model.hiddenHistory.contains($0.libraryID) }
            .sorted { ($0.historyMs ?? 0) > ($1.historyMs ?? 0) }.prefix(6)
        return ScrollView {
            VStack(alignment: .leading, spacing: ParkGap.l) {
                #if os(iOS)
                if #available(iOS 27.1, *) { DiscoveryScrollTitle(title: access.tr(labels[0])) }
                #endif
                discoveryShortcuts
                if !recent.isEmpty {
                    ContinueReadingShelf(recent: Array(recent), session: session, interactionSources: interactionSources,
                        tr: access.tr, all: { presentedHistory = .all }, open: { open($0, $1) }, details: { showDetails($0) })
                }
                if let library = InstalledSources.library {
                    HomeSiteGroups(session: session, library: library, interests: access.privacy?.homeCategories ?? [],
                        locale: access.locale, incognito: access.privacy?.incognito == true, revision: homeRefresh, tr: access.tr,
                        history: { presentedHistory = .domain($0) }, search: { destination = .domainSearch($0) },
                        references: { destination = .references($0, $1) },
                        capabilities: { interactionSources = Set($0.filter(\.interaction).map(\.key)) },
                        open: { destination = .site($0) }, openWork: openHomeWork, selection: $homeCategory)
                }
            }
            .frame(maxWidth: 1080).frame(maxWidth: .infinity)
            .padding(.horizontal, ParkGap.page)
            .padding(.top, ParkGap.xs)
            .padding(.bottom, ParkGap.l)
        }
        #if os(iOS)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        #else
        .background(ParkPalette.surface(scheme))
        #endif
        .refreshable { homeRefresh += 1 }
    }

    #if os(iOS)
    private var settingsLink: some View {
        let active: Bool
        if horizontalSize == .regular, case .settings? = destinations[3] { active = true }
        else { active = false }
        let summary = [access.themeName, access.usesDefaultAccent ? nil : access.accentName]
            .compactMap { $0 }.joined(separator: " · ")
        return Button { destination = .settings } label: {
            HStack(spacing: ParkGap.m) {
                if !textSize.isAccessibilityCategory {
                    Image(systemName: "gearshape.fill")
                        .font(.title2)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 44, height: 44)
                        .background(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.78)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: ParkGap.xs) {
                    Text(access.tr("应用设置")).font(.headline)
                    Text(summary).font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: active ? "checkmark" : "chevron.forward")
                    .font(.footnote.bold()).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, ParkGap.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .accessibilityLabel(access.tr("应用设置"))
        .accessibilityValue(summary)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
    #endif

    private func libraryLink(_ title: String, _ icon: String, _ tint: Color,
                             route: LibraryDestination) -> some View {
        Button { destination = route } label: {
            HStack(spacing: ParkGap.m) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text(access.tr(title)).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
    }

    @ViewBuilder private func section(_ index: Int) -> some View {
        if index == 3 {
            List {
                Section {
                    #if os(iOS)
                    settingsLink
                    if #available(iOS 17, *), horizontalSize == .regular, case .settings? = destinations[index] {
                        ForEach(SettingsArea.available(hasSession: model.session != nil), id: \.self) { area in
                            Button { settingsJump = area } label: {
                                Label {
                                    Text(access.tr(area.rawValue)).fixedSize(horizontal: false, vertical: true)
                                } icon: {
                                    Image(systemName: area.symbol).foregroundStyle(Color.accentColor)
                                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                }
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(ParkPressStyle())
                            .listRowInsets(EdgeInsets(top: 0, leading: 32, bottom: 0, trailing: 16))
                            .accessibilityIdentifier("settings-side-\(area)")
                        }
                    }
                    #else
                    libraryLink("应用设置", "gearshape.fill", .gray, route: .settings)
                    #endif
                    libraryLink("站点管理", "globe", .blue, route: .manageSites)
                    libraryLink("角色卡与世界书", "person.text.rectangle.fill", .indigo, route: .localTavern)
                }
                Section {
                    Toggle(isOn: Binding(get: { access.privacy?.incognito == true }, set: { enabled in
                        Task { await access.setIncognito(enabled) }
                    })) { Label(access.tr("无痕模式"), systemImage: "eye.slash") }
                    .disabled(access.busy)
                    if access.failed { Text(access.tr("保存失败，请重试")) }
                }
            }
            #if os(iOS)
            .accentColor(access.settingsAccent)
            #endif
        } else if model.failed {
            Text(access.tr("加载失败"))
            Button(access.tr("重试")) { retry += 1 }
        } else if let rows = model.works {
            if index == 1, let session = model.session {
                favorites(rows, session: session)
            } else if index == 2, let session = model.session {
                downloadList(rows, session: session)
            } else if index == 0, let session = model.session {
                discovery(rows, session: session)
            }
        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    private func favorites(_ rows: [LibraryWork], session: ProgressSession) -> some View {
        let filtered = shelf.rows(rows)
        return ShelfControls(options: shelf, session: session, visible: filtered,
            sources: Array(Set(rows.filter(\.favorite).map(\.source))).sorted(),
            incognito: access.privacy?.incognito == true, tr: access.tr,
            manageCategories: { destinations[1] = .categories },
            openUpdates: { destinations[1] = .updates(shelf.category) },
            openPlaylists: { destinations[1] = .authorPlaylists },
            openSubscriptions: { destinations[1] = .subscriptions },
            locale: access.locale) {
                ShelfWorkGrid(options: shelf, works: filtered, session: session, tr: access.tr,
                              details: showDetails, open: open)
            }
    }

    private func downloadList(_ rows: [LibraryWork], session: ProgressSession) -> some View {
        let filtered = downloadSelection.rows(rows)
        let damaged = downloadSelection.status == nil || downloadSelection.status == 4
            ? rows.filter(\.invalidDownload) : []
        let mode = Binding(get: { downloadMode }, set: { value in
            guard !savingDownloadMode, value != downloadMode else { return }
            savingDownloadMode = true
            Task {
                defer { savingDownloadMode = false }
                do {
                    try await session.setDownloadDisplayMode(value)
                    downloadMode = value
                    downloadModeError = false
                } catch { downloadModeError = true }
            }
        })
        return DownloadControls(selection: downloadSelection, works: filtered, allWorks: rows,
            untypedSources: Set(rows.filter { $0.downloaded && !$0.invalidDownload && $0.itemKind == nil }.map(\.source)),
            session: session, tr: access.tr, showExports: { showingComicExports = true },
            manageCategories: { destinations[2] = .categories }, recordings: { destinations[2] = .recordings },
            displayMode: mode, savingMode: savingDownloadMode) {
                if downloadModeError { Button(access.tr("重试")) { retry += 1 } }
                if downloads.failed {
                    Text(access.tr("下载失败"))
                    Button(access.tr("重试")) { downloads.refresh(); retry += 1 }
                }
                if !downloadSelection.selecting {
                    ForEach(damaged, id: \.libraryID) { work in
                        InvalidDownloadRow(work: work, session: session, tr: access.tr)
                    }
                    GameQueueRows(session: session, media: downloadSelection.kind, status: downloadSelection.status,
                                  showEmpty: filtered.isEmpty && damaged.isEmpty, tr: access.tr)
                }
                if downloadMode == "grid" && !filtered.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilityCategory ? 220 : 145),
                                                alignment: .topLeading)], alignment: .leading, spacing: 16) {
                        downloadRows(filtered, session: session)
                    }
                } else { downloadRows(filtered, session: session) }
            }
            .parkFeedback(.selection, trigger: downloadSelection.selected.count, active: downloadSelection.selecting)
            .task(id: retry) {
                do {
                    let current = try await session.downloadDisplayMode()
                    try Task.checkCancellation()
                    if !savingDownloadMode { downloadMode = current; downloadModeError = false }
                } catch { if !Task.isCancelled { downloadModeError = true } }
            }
    }

    @ViewBuilder private func downloadRows(_ works: [LibraryWork], session: ProgressSession) -> some View {
        ForEach(works, id: \.libraryID) { work in
            let grid = downloadMode == "grid"
            let selected = downloadSelection.selected.contains(work.libraryID)
            let readable = work.pendingDeletion == nil && work.downloadStatus == 3 && ["comic","novel","video","bundle"].contains(work.media)
            let hasDetail = work.source != "local" && work.media != "bundle"
            let ids = work.chapters.map(\.id)
            let coverAction = DownloadTileAction.resolve(grid: grid, cover: true, canShowDetail: hasDetail, canRead: readable, saved: work.historyChapter, chapters: ids)
            let titleAction = DownloadTileAction.resolve(grid: grid, cover: false, canShowDetail: hasDetail, canRead: readable, saved: work.historyChapter, chapters: ids)
            VStack(alignment: .leading, spacing: 8) {
                if downloadSelection.selecting {
                    Button {
                        if selected { downloadSelection.selected.remove(work.libraryID) } else { downloadSelection.selected.insert(work.libraryID) }
                    } label: {
                        HStack(spacing: ParkGap.m) {
                            ParkSelectionMark(selected: selected)
                            Text(work.title).multilineTextAlignment(.leading)
                        }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ParkPressStyle())
                    .accessibilityLabel(Text(work.title))
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                } else {
                    let cover = Button {
                        followDownloadAction(coverAction, work: work)
                    } label: {
                        DownloadArtwork(session: session, work: work, allowRemote: access.privacy?.savingMode.showsHomeFeeds == true)
                            .frame(width: grid ? nil : 52, height: grid ? 114 : 62)
                            .frame(maxWidth: grid ? .infinity : nil).contentShape(Rectangle())
                    }.buttonStyle(.borderless).disabled(coverAction == .unavailable)
                        .accessibilityLabel(Text(access.tr(grid ? "继续阅读" : "作品详情") + " " + work.title))
                        .accessibilityIdentifier("download-cover:" + work.source + ":" + work.workId)
                    if grid { cover }
                    HStack(spacing: grid ? 4 : 10) {
                        if !grid { cover }
                        VStack(alignment: .leading, spacing: 5) {
                            if titleAction == .unavailable {
                                Text(work.title)
                            } else {
                                Button { followDownloadAction(titleAction, work: work) } label: {
                                    Text(work.title).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            if let status = DownloadSelection.statusLabel(work) {
                                HStack(spacing: ParkGap.xs) {
                                    Image(systemName: DownloadSelection.statusSymbol(work))
                                        .accessibilityHidden(true)
                                    Text(access.tr(status))
                                }
                                .font(.footnote).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .font(.headline)
                        if !grid && !textSize.isAccessibilityCategory { downloadActions(work, session: session, compact: true) }
                        DownloadRemovalMenu(work: work, session: session, tr: access.tr)
                            .tint(.primary)
                    }
                    if !work.chapters.isEmpty { chapterDisclosure(work, session: session) }
                    if grid || textSize.isAccessibilityCategory { downloadActions(work, session: session) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
             .accessibilityElement(children: .contain)
             .modifier(DownloadSelectionGesture(grid: grid, work: work, selection: downloadSelection, tr: access.tr))
        }
    }

    private func followDownloadAction(_ action: DownloadTileAction, work: LibraryWork) {
        guard !downloadSelection.selecting else { return }
        switch action {
        case .resume(let chapter): open(work, chapter)
        case .details: showDetails(work)
        case .unavailable: break
        }
    }

    @ViewBuilder private func chapterDisclosure(_ work: LibraryWork, session: ProgressSession?) -> some View {
        let expanded = expandedDownloads.contains(work.libraryID)
        Button {
            if expanded { expandedDownloads.remove(work.libraryID) } else { expandedDownloads.insert(work.libraryID) }
        } label: {
            HStack {
                Text(session == nil ? work.title : access.tr("下载的章节"))
                Spacer()
                Image(systemName: expanded ? "chevron.down" : "chevron.forward").accessibilityHidden(true)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint(Text(access.tr(expanded ? "收起" : "展开")))
        if expanded {
            ForEach(work.chapters, id: \.id) { chapter in
                Button { open(work, chapter.id) } label: {
                    Text(chapter.title).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless)
            }
            if work.media == "comic", let session { ComicExportActions(jobs: downloads.exports, work: work, session: session, tr: access.tr) }
        }
    }

    @ViewBuilder private func downloadActions(_ work: LibraryWork, session: ProgressSession, compact: Bool = false) -> some View {
        if let state = work.downloadStatus, state != 3, !work.invalidDownload, work.pendingDeletion == nil {
            let resume = state == 2 || state == 4
            Button {
                Task { await downloads.toggle(work, resume: resume, fallback: session) }
            } label: {
                let text = access.tr(resume ? (state == 4 ? "重试" : "继续") : "暂停")
                let symbol = state == 4 ? "arrow.clockwise" : (resume ? "play.fill" : "pause.fill")
                if compact {
                    Label(text, systemImage: symbol).labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: Circle())
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                } else {
                    Label(text, systemImage: symbol).frame(minHeight: 44)
                }
            }
            .buttonStyle(.borderless).tint(.primary).accessibilityHint(Text(work.title))
            .accessibilityIdentifier("download-toggle:" + work.source + ":" + work.workId)
        }
    }

    @ViewBuilder private func detail(showBack: Bool, history: Bool = false, index: Int? = nil) -> some View {
        let owner = index ?? group
        let route = history ? $historyReader : $destinations[owner]
        let back: () -> Void = history ? { historyReader = nil; historyNovelAnchor = nil; retry += 1 } : { leave(owner) }
        let anchor = history ? $historyNovelAnchor : $novelAnchors[owner]
        if case .categories? = route.wrappedValue, let session = model.session {
            ShelfCategoryManager(session: session, tr: access.tr, back: back)
        } else if case .updates(let scope)? = route.wrappedValue, let session = model.session {
            FavoriteUpdatesPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: back, category: scope).id(scope)
        } else if case .subscriptions? = route.wrappedValue, let session = model.session {
            SubscriptionPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .rankings? = route.wrappedValue, let session = model.session {
            ChartPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .domainSearch(let domain)? = route.wrappedValue, let session = model.session {
            AggregateSearchPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: back, category: domain)
        } else if case .search? = route.wrappedValue, let session = model.session {
            AggregateSearchPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                                tr: access.tr, back: back)
        } else if case .reverseImage? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            ReverseImagePage(session: session, library: library, locale: access.locale,
                             incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .authorPlaylists? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SavedAuthorVideoLists(session: session, library: library, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .recordings? = route.wrappedValue, let session = model.session {
            BroadcastRecordings(session: session, tr: access.tr, back: back)
        } else if case .localTavern? = route.wrappedValue, let session = model.session {
            TavernLibraryPage(session: session, incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .settings? = route.wrappedValue {
            AppleSettingsPanel(access: access, session: model.session, scheduledBackupFailed: scheduledBackupFailed,
                               showBack: showBack, back: back, jump: $settingsJump)
        } else if case .references(let domain, let sources)? = route.wrappedValue, let session = model.session,
                  let library = InstalledSources.library {
            ReferenceDirectory(session: session, library: library, domain: domain, sites: sources, locale: access.locale,
                incognito: access.privacy?.incognito == true, tr: access.tr, back: back)
        } else if case .homeWork(let site, let id, let preview)? = route.wrappedValue,
                  let session = model.session, let library = InstalledSources.library {
            SiteDetails(session: session, library: library, site: site, workId: id, preview: preview,
                        locale: access.locale, incognito: access.privacy?.incognito == true, tr: access.tr,
                        searchRequest: discoveryRequest, close: back).id([site.key, id])
        } else if case .sites? = route.wrappedValue, let session = model.session {
            SourceDirectory(session:session, locale:access.locale, incognito:access.privacy?.incognito==true, tr:access.tr, close:back)
        } else if case .manageSites? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SiteOrderView(session: session, library: library, locale: access.locale, tr: access.tr, back: back)
        } else if case .site(let site)? = route.wrappedValue, let session = model.session, let library = InstalledSources.library {
            SourceResults(session: session, library: library, site: site, locale: access.locale,
                incognito: access.privacy?.incognito == true, tr: access.tr, pushed: index == 0, close: back).id(site.id)
        } else if case .tavernHistory(let sessionID)? = route.wrappedValue,let session=model.session{
            TavernSessionsPage(session:session,incognito:access.privacy?.incognito==true,tr:access.tr,close:back,initialSessionID:sessionID).id(sessionID)
        } else if case .work(let onlineWork)? = route.wrappedValue, let session = model.session {
            StoredSiteDetails(session:session,source:onlineWork.source,workId:onlineWork.workId,title:onlineWork.title,locale:access.locale,incognito:access.privacy?.incognito==true,tr:access.tr,back:back).id(onlineWork)
        } else if case .chapter(let key)? = route.wrappedValue, let session = model.session, let work = model.works?.first(where: {
            $0.source == key.source && $0.workId == key.workId
        }) {
            let offline = work.media != "voice" && !work.invalidDownload && work.chapters.contains { $0.id == key.chapterId } && work.downloaded
            let online = offline ? nil : InstalledSources.library
            if work.media == "bundle" {
                BundleReaderPage(session: session, work: work, chapter: key.chapterId, incognito: access.privacy?.incognito == true,
                    tr: access.tr, back: back).id(key)
            } else if !offline && online==nil {
                VStack {
                    if showBack { ParkBackButton(access.tr("返回"), action: back) }
                    Text(access.tr("站点加载失败，请重试"))
                }
            } else if work.media == "novel" {
                NovelReader(session: session, key: key, work: work, incognito: access.privacy?.incognito == true,
                             locale: access.locale, showBack: showBack, tr: access.tr, back: back, library:online,
                             changeChapter: { route.wrappedValue = .chapter($0) }, navigationAnchor: anchor).id(key)
            } else if work.media == "voice", let online {
                StoredVoiceReader(session: session, library: online, key: key,
                    title: work.chapters.first { $0.id == key.chapterId }?.title ?? work.title, workTitle:work.title,
                    incognito: access.privacy?.incognito == true, showBack: showBack,
                    tr: access.tr, back: back).id(key)
            } else if work.media == "video" {
                VideoEpisodeReader(key: key, work: work, incognito: access.privacy?.incognito == true,
                                   showBack: showBack, tr: access.tr, back: back, library: online,
                                   resumeSession: offline ? nil : session).id(key)
            } else {
                PageReader(incognito:access.privacy?.incognito==true,tr:access.tr,session:session,key:key,work:work,showBack:showBack,back:back,library:online,changeChapter: { route.wrappedValue = .chapter($0) }).id(work.libraryID)
            }
        } else {
            VStack {
                if route.wrappedValue != nil && showBack { ParkBackButton(access.tr("返回"), action: back) }
                Text(access.tr("选择作品")).foregroundColor(.secondary)
            }
        }
    }

    private var historyReaderPresented:Binding<Bool> {
        Binding(get:{historyReader != nil},set:{shown in if !shown{historyReader=nil;historyNovelAnchor=nil}})
    }
    private func leave(_ index: Int) {
        guard destinations[index] != nil else { return }
        if index == 0 { discoveryRequest.cancel() }
        destinations[index] = nil
        novelAnchors[index] = nil
        retry += 1
    }

    private func showDetails(_ work:LibraryWork){
        destination = work.source=="tavern-session" ? .tavernHistory(work.workId):.work(work)
    }
    private func open(_ work: LibraryWork, _ chapter: String) {
        if work.source=="tavern-session"{destination = .tavernHistory(work.workId);return}
        destination = .chapter(ChapterKey(source: work.source, workId: work.workId, chapterId: chapter))
    }
}

#if os(iOS)
@MainActor private struct ReaderHardwareKeys: UIViewRepresentable {
    let rtl: Bool
    let vertical: Bool
    let showsPageButtons: Bool
    let canAdvance: (Int32) -> Bool
    let advance: (Int32) -> Void

    func makeUIView(context: Context) -> Target { Target() }

    func updateUIView(_ target: Target, context: Context) {
        let horizontal: Int32 = rtl ? 1 : -1
        var steps = [UIKeyCommand.inputLeftArrow: horizontal, UIKeyCommand.inputRightArrow: -horizontal]
        if !showsPageButtons {
            steps[UIKeyCommand.inputPageUp] = -1
            steps[UIKeyCommand.inputPageDown] = 1
        }
        if vertical {
            steps[UIKeyCommand.inputUpArrow] = -1
            steps[UIKeyCommand.inputDownArrow] = 1
        }
        target.advance = advance
        target.updateCommands(steps.filter { canAdvance($0.value) })
    }

    static func dismantleUIView(_ target: Target, coordinator: ()) { target.detach() }

    final class Target: UIView {
        private var steps: [String: Int32] = [:]
        private weak var owner: UIViewController?
        private var commands: [UIKeyCommand] = []
        private let identifier = UUID().uuidString
        var advance: ((Int32) -> Void)?
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func updateCommands(_ values: [String: Int32]) {
            guard values != steps || owner == nil else { return }
            steps = values
            install()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        private func install() {
            detach()
            guard let window, !steps.isEmpty else { return }
            var responder = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let controller = responder as? UIViewController else { return }
            owner = controller
            NotificationCenter.default.addObserver(self, selector: #selector(turn(_:)),
                                                  name: .parkReaderHardwareKey, object: window)
            for key in steps.keys.sorted() {
                let command = UIKeyCommand(title: "", action: #selector(UIWindow.parkReaderTurn(_:)),
                                           input: key, modifierFlags: [], propertyList: identifier)
                command.wantsPriorityOverSystemBehavior = true
                command.allowsAutomaticMirroring = false
                controller.addKeyCommand(command)
                commands.append(command)
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self, name: .parkReaderHardwareKey, object: nil)
            for command in commands { owner?.removeKeyCommand(command) }
            commands.removeAll()
            owner = nil
        }

        @objc private func turn(_ event: Notification) {
            guard window?.isKeyWindow == true, owner?.presentedViewController == nil,
                  let command = event.userInfo?["command"] as? UIKeyCommand,
                  command.propertyList as? String == identifier, let input = command.input,
                  let delta = steps[input] else { return }
            advance?(delta)
        }
    }
}

private extension Notification.Name {
    static let parkReaderHardwareKey = Notification.Name("park.reader.hardwareKey")
}

private extension UIWindow {
    @objc func parkReaderTurn(_ command: UIKeyCommand) {
        NotificationCenter.default.post(name: .parkReaderHardwareKey, object: self, userInfo: ["command": command])
    }
}
#endif

@MainActor struct PageReader: View {
    let incognito:Bool
    let tr:(String)->String
    let session: ProgressSession
    let key: ChapterKey
    let work: LibraryWork
    let showBack: Bool
    let back: () -> Void
    var library:SourceLibrary? = nil
    var initialPage: Int? = nil
    var changeChapter: ((ChapterKey) -> Void)?
    // Keep private choices across chapters, but never beyond this work's reader.
    @State private var privateMode: PrivateComicMode = .stored

    var body: some View {
        ComicChapterReader(incognito: incognito, tr: tr, session: session, key: key, work: work,
                           showBack: showBack, back: back, library: library, initialPage: initialPage,
                           changeChapter: changeChapter, privateMode: $privateMode)
            .id(key)
            .onChange(of: incognito) { _ in privateMode = .stored }
    }
}

private enum PrivateComicMode {
    case stored
    case selected(ComicReadingMode?) // nil explicitly follows the default, even for a saved work.
}

@MainActor private struct ComicChapterReader: View {
    @Environment(\.parkSideBack) private var sideBack
    let incognito:Bool
    let tr:(String)->String
    let session: ProgressSession
    let key: ChapterKey
    let work: LibraryWork
    let showBack: Bool
    let back: () -> Void
    var library:SourceLibrary? = nil
    var initialPage: Int? = nil
    var changeChapter: ((ChapterKey) -> Void)?
    @Binding var privateMode: PrivateComicMode
    @State private var images: ChapterImages?
    @State private var image: CGImage?
    @State private var current: Int32 = 0
    @State private var count: Int32 = 0
    @State private var sliderPage: Double?
    @State private var requested: Int32?
    @State private var retry = 0
    @State private var busy = true
    @State private var failed = false

    private struct VisibleRead { let token:UUID;let turn:PageTurn }
    @State private var visibleRead:VisibleRead?
    @State private var prefetch:Task<Void,Never>?
    @State private var appearance: ComicAppearance?
    @State private var showAppearance = false
    @State private var orientationBeforeAppearance: String?
    @State private var controlsVisible = true
    @StateObject private var display = ReaderDisplayActivity()
    #if os(iOS)
    @State private var orientationDenied = false
    @State private var choosingPage = false
    #endif
    @Environment(\.scenePhase) private var phase
    @Environment(\.privacyObscured) private var obscured
    @State private var storedSettings: ComicReadingSettings?
    private var readingSettings: ComicReadingSettings? {
        guard incognito, case let .selected(mode) = privateMode, let storedSettings else { return storedSettings }
        return ComicReadingSettings(workMode: mode, defaultMode: storedSettings.defaultMode)
    }
    @State private var savingMode = false
    @State private var modeError = false
    @State private var settingsRevision = 0
    @State private var scrollTarget: Int32?
    @State private var pageAspects = [Double]()
    @State private var viewport = ComicViewport()
    @State private var trailingHalf = false
    @State private var zoomed = false
    #if os(iOS)
    @State private var controlsBeforeZoom = true
    #else
    @State private var zoomAnchor = UnitPoint.center
    #endif
    private struct OriginalSelection: Identifiable { let id: Int32 }
    @State private var originalSelection: OriginalSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func spreads(in layout: ComicViewport) -> [ComicSpread] {
        let dual = layout.allowsPair(appearance?.dual)
        return ComicSpread.pages(aspects: pageAspects, dual: dual, coverSingle: appearance?.coverSingle != false,
                                 splitWide: appearance?.splitWide == true, rtl: readingSettings?.effective == .rightToLeft)
    }

    private func ordinal(in pages: [ComicSpread]) -> Int? {
        guard let first = pages.firstIndex(where: { $0.first == current || $0.second == current }) else { return nil }
        if trailingHalf, pages[first].half != nil, first + 1 < pages.count, pages[first + 1].first == current { return first + 1 }
        return first
    }

    private func selectMode(_ mode: ComicReadingMode?) {
        if incognito {
            privateMode = .selected(mode)
            modeError = false
        } else {
            changeMode { try await session.setComicMode(key, mode: mode) }
        }
    }

    private func changeMode(_ operation: @escaping () async throws -> Void) {
        guard !savingMode else { return }
        savingMode = true
        Task {
            defer { savingMode = false }
            do { try await operation(); modeError = false }
            catch { modeError = true }
        }
    }

    private var modeMenu: some View {
        Menu {
            if let appearance {
                Button(tr("外观")) {
                    orientationBeforeAppearance = appearance.orientation
                    showAppearance = true
                }
            }
            if let settings = readingSettings {
                Picker(tr("阅读模式（仅本作）"), selection: Binding(
                    get: { settings.effective },
                    set: selectMode
                )) {
                    ForEach(ComicReadingMode.allCases, id: \.self) { mode in
                        Text(tr(mode.label)).tag(mode)
                    }
                }
                if settings.workMode != nil {
                    if let mode = settings.workMode, mode != settings.defaultMode {
                        Button(tr("设为默认")) { changeMode { try await session.setDefaultComicMode(mode) } }
                    }
                    Button(tr("跟随默认")) { selectMode(nil) }
                }
            } else {
                Button(tr("重试")) { settingsRevision += 1 }
            }
        } label: {
            Label(tr("阅读设置"), systemImage: "slider.horizontal.3")
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("reader-settings")
        .disabled(savingMode)
    }

    private var pageNumber: some View {
        Text("\(Int(sliderPage?.rounded() ?? Double(current)) + 1) / \(count)")
            .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .accessibilityIdentifier("reader-page-counter")
    }

    @ViewBuilder private var pageControl: some View {
        #if os(iOS)
        if count > 1 && !failed {
            Button { choosingPage = true } label: {
                HStack(spacing: ParkGap.xs) {
                    pageNumber
                    Image(systemName: "chevron.down").font(.caption2.bold()).accessibilityHidden(true)
                }
                .padding(.leading, 14).padding(.trailing, ParkGap.s)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(ParkPressStyle())
            .accessibilityHint(tr("阅读进度"))
            .accessibilityIdentifier("reader-page-counter")
            .disabled(busy || sliderPage != nil)
        } else if count > 0 { pageNumber.padding(.leading, 14) }
        #else
        if count > 0 { pageNumber.padding(.leading, 14) }
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                if showBack {
                    ParkBackButton(tr("返回"), id: "reader-back", action: back)
                }
                Text(work.title).font(.headline).lineLimit(1).padding(.trailing, 16)
                    .padding(.leading, showBack && !sideBack ? 0 : 16)
            }.frame(minHeight: 46).readerControlSurface()
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                pageControl
                modeMenu
            }.frame(minHeight: 46).readerControlSurface().layoutPriority(1)
        }
        .padding(.horizontal, 12)
    }

    private var progress: some View {
        #if os(iOS)
        ComicPageSlider(current: current, count: count, label: tr("页码"), preview: $sliderPage) { turn($0) }
            .frame(height: 44).disabled(busy)
        #else
        Slider(value: Binding(get: { sliderPage ?? Double(current) }, set: { sliderPage = $0 }),
               in: 0...Double(max(1, count - 1)), step: 1, onEditingChanged: { editing in
                   guard !editing, let sliderPage else { return }
                   self.sliderPage = nil
                   let page = Int32(sliderPage.rounded())
                   if page != current { turn(page) }
               }, label: { Text(tr("页码")) })
            .accessibilityIdentifier("reader-progress").disabled(busy)
        #endif
    }

    private func pageButton(_ delta: Int32) -> some View {
        let previous = delta < 0
        return Button { advance(delta) } label: {
            Label(tr(previous ? "上一页" : "下一页"), systemImage: previous ? "chevron.backward" : "chevron.forward")
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier(previous ? "reader-previous" : "reader-next")
        .disabled(busy || !canAdvance(delta))
        #if os(macOS)
        .keyboardShortcut(previous != (readingSettings?.effective == .rightToLeft) ? .leftArrow : .rightArrow, modifiers: [])
        #else
        .keyboardShortcut(previous ? .pageUp : .pageDown, modifiers: [])
        #endif
    }

    private var footer: some View {
        HStack(spacing: 4) {
            pageButton(-1)
            if count > 1 { progress }
            if changeChapter != nil && work.chapters.count > 1 {
                Menu {
                    Button(tr("上一章")) { openAdjacent(-1) }.disabled(adjacent(-1) == nil)
                    Button(tr("下一章")) { openAdjacent(1) }.disabled(adjacent(1) == nil)
                } label: {
                    Label(tr("章节"), systemImage: "list.bullet")
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.disabled(busy)
            }
            pageButton(1)
        }
        .environment(\.layoutDirection, readingSettings?.effective == .rightToLeft ? .rightToLeft : .leftToRight)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .readerControlSurface()
    }

    @ViewBuilder private func controls(in layout: ComicViewport) -> some View {
        VStack(spacing: 6) {
            if controlsVisible { header.transition(.opacity) }
            if modeError {
                Button(tr("保存失败，请重试")) { modeError = false; settingsRevision += 1 }
                    .padding(10).readerControlSurface()
            }
            #if os(iOS)
            if controlsVisible && orientationDenied {
                Text(tr("当前窗口的方向由系统管理")).font(.caption).padding(8).readerControlSurface()
            }
            #endif
            Spacer(minLength: 0)
            if count > 0 && !failed {
                Group {
                    if controlsVisible { footer.transition(.opacity) }
                    else if appearance?.showPageNumber != false {
                        pageNumber.padding(.horizontal, 12).padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: max(0, layout.controlsWidth - 24))
                .offset(x: layout.controlsCenter - layout.size.width / 2)
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .animation(reduceMotion || appearance?.animated == false ? nil : ParkMotion.settle, value: controlsVisible)
    }

    private func pageLabel(_ index: Int32) -> String {
        tr("第 {value0} 页").replacingOccurrences(of: "{value0}", with: String(index + 1))
    }

    @ViewBuilder private func content(in layout: ComicViewport) -> some View {
        if failed {
            VStack {
                Text(tr("加载失败"))
                Button(tr("重试")) { retry += 1 }
            }
        } else if readingSettings?.effective == .vertical, let images, count > 0 {
            ComicPageStrip(session: session, images: images, appearance: appearance, count: count, aspects: pageAspects,
                           initial: current, jump: scrollTarget, tr: tr,
                           original: { originalSelection = OriginalSelection(id: $0) },
                           measured: { page, aspect in
                               if pageAspects.indices.contains(Int(page)), pageAspects[Int(page)] == 0 {
                                   pageAspects[Int(page)] = aspect
                               }
                           }, tap: tapped, zoomChanged: setZoomed, decoded: stripDecoded,
                           visible: trackStripPage)
                .background(readerBackground)
                #if os(macOS)
                .modifier(ReaderTaps(tap: tapped, doubleTap: magnify))
                .scaleEffect(zoomed ? 2 : 1, anchor: zoomAnchor).clipped()
                #endif
        } else if let image {
            let pages = spreads(in: layout)
            let spread = ordinal(in: pages).map { pages[$0] }
            let pixels = halfImage(image, spread?.half)
            #if os(iOS)
            let fit = min(layout.size.width / CGFloat(pixels.width), layout.size.height / CGFloat(pixels.height))
            let size = spread?.second == nil
                ? CGSize(width: CGFloat(pixels.width) * fit, height: CGFloat(pixels.height) * fit) : layout.size
            ComicCanvas(layout: ComicCanvasLayout(size: layout.size, tops: [0, size.height], fittedWidth: size.width),
                        current: current, swipe: swipe, tap: tapped, zoomChanged: setZoomed) { _ in
                pagedArtwork(pixels, spread: spread, size: size, in: layout)
            }
            .id(readingSettings?.effective)
            .id(trailingHalf)
            .background(readerBackground)
            #else
            pagedArtwork(pixels, spread: spread, size: layout.size, in: layout)
                .scaleEffect(zoomed ? 2 : 1, anchor: zoomAnchor).clipped()
                .background(readerBackground).contentShape(Rectangle())
                .modifier(ReaderTaps(tap: tapped, doubleTap: magnify))
                .simultaneousGesture(DragGesture(minimumDistance: 35).onEnded { drag in
                    if abs(drag.translation.width) > abs(drag.translation.height) { swipe(drag.translation.width < 0) }
                })
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("reader-viewport")
            #endif
        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    private func swipe(_ left: Bool) {
        guard !busy, !zoomed else { return }
        advance(left != (readingSettings?.effective == .rightToLeft) ? 1 : -1)
    }

    private func pagedArtwork(_ image: CGImage, spread: ComicSpread?, size: CGSize, in layout: ComicViewport) -> some View {
        HStack(spacing: max(0, layout.size.width - layout.left - layout.right)) {
            if let spread, let other = spread.second, let images {
                let pair = readingSettings?.effective == .rightToLeft ? [other, spread.first] : [spread.first, other]
                ForEach(pair, id: \.self) { page in
                    Group {
                        if page == current { ReaderArtwork(image: image, appearance: appearance) }
                        else {
                            ComicStripImage(session: session, chapter: images, index: page, tr: tr, appearance: appearance) { aspect in
                                if pageAspects.indices.contains(Int(page)), pageAspects[Int(page)] == 0 {
                                    pageAspects[Int(page)] = aspect
                                }
                            }
                        }
                    }.frame(width: page == pair[0] ? layout.left : layout.right, height: layout.size.height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(pageLabel(page))
                    .accessibilityIdentifier("reader-page-" + String(page + 1))
                    .contentShape(Rectangle()).contextMenu { originalButton(page) }
                }
            } else {
                ZStack {
                    ReaderArtwork(image: image, appearance: appearance)
                        .id(current)
                        .transition(.opacity)
                }
                .frame(width: size.width, height: size.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pageLabel(current))
                .accessibilityIdentifier("reader-page-" + String(current + 1))
                .contentShape(Rectangle()).contextMenu { originalButton(current) }
            }
        }.environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reading-canvas")
    }

    var body: some View {
        GeometryReader { area in
            let layout = ComicViewport(area)
            content(in: layout)
                .frame(width: area.size.width, height: area.size.height)
                .overlay { controls(in: layout) }
                .onAppear { viewport = layout }
                .onChange(of: layout) { next in
                    sliderPage = nil
                    viewport = next
                }
        }
        .parkBackAction(showBack && !zoomed ? back : nil)
        .task(id: visibleRead?.token) { await saveVisiblePage() }
        #if os(iOS)
        .background {
            if phase == .active, !obscured, originalSelection == nil, !showAppearance, !choosingPage, !zoomed {
                ReaderHardwareKeys(rtl: readingSettings?.effective == .rightToLeft,
                                   vertical: readingSettings?.effective == .vertical,
                                   showsPageButtons: controlsVisible,
                                   canAdvance: { !busy && canAdvance($0) }, advance: { advance($0) })
            }
        }
        .sheet(isPresented: $choosingPage) {
            ReaderPositionSheet(.page(Int(count)), current: Int(current) + 1, tr: tr) { number in
                let target = Int32(number - 1)
                if !busy, !obscured, target != current { turn(target) }
            }
        }
        .background(ReaderSceneOrientation(preference: obscured ? "auto" : orientationBeforeAppearance ?? appearance?.orientation ?? "auto") { orientationDenied = $0 })
        #else
        .background(ReaderKeyboard { keyCode in
            guard !busy, !obscured, originalSelection == nil, !showAppearance, !zoomed else { return false }
            let delta: Int32
            switch keyCode {
            case 123: delta = readingSettings?.effective == .rightToLeft ? 1 : -1
            case 124: delta = readingSettings?.effective == .rightToLeft ? -1 : 1
            case 116: delta = -1
            case 121: delta = 1
            case 125 where readingSettings?.effective == .vertical: delta = 1
            case 126 where readingSettings?.effective == .vertical: delta = -1
            default: return false
            }
            advance(delta)
            return true
        })
        #endif
        .task(id: retry) { await load() }
         .task(id: settingsRevision) {
            do {
                let settings = try await session.comicReadingSettings(key)
                let view = try await session.comicAppearance()
                try Task.checkCancellation()
                let cropChanged = (appearance?.crop ?? false) != view.crop
                appearance = view
                storedSettings = settings
                if cropChanged { retry += 1 }
                modeError = false
            } catch { if !Task.isCancelled { modeError = true } }
         }
         .onChange(of: readingSettings?.effective) { mode in
             setZoomed(false)
             scrollTarget = nil
             if mode != .vertical, image == nil, count > 0 { retry += 1 }
         }
         .onReceive(NotificationCenter.default.publisher(for: .parkReaderModeChanged)) { _ in settingsRevision += 1 }
         .sheet(isPresented: $showAppearance, onDismiss: { orientationBeforeAppearance = nil }) {
            if let appearance { ReaderAppearanceForm(original: appearance, vertical: readingSettings?.effective == .vertical, session: session, tr: tr) }
         }
         .sheet(item: $originalSelection) { selection in
             if let images { OriginalPageActions(session: session, images: images, index: selection.id, tr: tr) }
         }
         .onAppear { display.set(holdingDisplay) }
         .onChange(of: holdingDisplay) { display.set($0) }
         .onDisappear { display.set(false); stopPrefetch() }
         .onChange(of:phase){state in if state != .active {stopPrefetch()} else {recheckVisiblePage()}}
         .onChange(of: obscured) { hidden in
             if hidden {
                 showAppearance = false
                 #if os(iOS)
                 choosingPage = false
                 #endif
                 originalSelection = nil
                 stopPrefetch()
             } else { recheckVisiblePage() }
         }
         .onChange(of:incognito){_ in visibleRead=nil;stopPrefetch()}
         .onReceive(NotificationCenter.default.publisher(for:.parkComicImageOptions)){_ in
             stopPrefetch()
             if !busy,!failed,image != nil,let images {startPrefetch(images,after:current)}
         }
    }

    private func saveVisiblePage() async {
        guard let ticket=visibleRead, image != nil,!failed,!busy,!incognito,!obscured,phase == .active,
              Int64(current)==ticket.turn.pageIndex,ticket.turn.key==key else{return}
        do{
            try Task.checkCancellation()
            _ = try await session.turnReaderPage(ticket.turn)
            if visibleRead?.token==ticket.token {visibleRead=nil}
        }catch{if !Task.isCancelled && visibleRead?.token==ticket.token {requested=current;failed=true}}
    }
    private func recheckVisiblePage() {
        if let pending=visibleRead {visibleRead=VisibleRead(token:UUID(),turn:pending.turn)}
    }
    private func stopPrefetch(){prefetch?.cancel();prefetch=nil}
    private func startPrefetch(_ chapter:ChapterImages,after index:Int32) {
        stopPrefetch()
        guard phase == .active,!obscured,!incognito,index+1<chapter.count() else{return}
        let crop=appearance?.crop == true
        prefetch=Task { try? await session.prefetchComicPages(chapter,after:index,crop:crop) }
    }

    private var holdingDisplay: Bool { phase == .active && !obscured && appearance?.keepAwake == true }
    private func originalButton(_ index: Int32) -> some View {
        Button(pageLabel(index)) {
            originalSelection = OriginalSelection(id: index)
        }
    }
    private var readerBackground: Color {
        switch appearance?.background { case "white": return .white; case "gray": return .gray; default: return .black }
    }

    private func adjacent(_ offset: Int) -> OfflineChapter? {
        guard changeChapter != nil, let index = work.chapters.firstIndex(where: { $0.id == key.chapterId }),
              work.chapters.indices.contains(index + offset) else { return nil }
        return work.chapters[index + offset]
    }

    private func openAdjacent(_ offset: Int) {
        guard !busy, let next = adjacent(offset) else { return }
        changeChapter?(ChapterKey(source: key.source, workId: key.workId, chapterId: next.id))
    }

    private func canAdvance(_ delta: Int32) -> Bool {
        if readingSettings?.effective != .vertical {
            let pages = spreads(in: viewport)
            if let i = ordinal(in: pages) { return pages.indices.contains(i + Int(delta)) || adjacent(Int(delta)) != nil }
        }
        return (0..<count).contains(current + delta) || adjacent(Int(delta)) != nil
    }

    private func setZoomed(_ active: Bool) {
        guard zoomed != active else { return }
        zoomed = active
        #if os(iOS)
        if active { controlsBeforeZoom = controlsVisible }
        controlsVisible = active ? false : controlsBeforeZoom
        #endif
    }

    private func tapped(_ point: UnitPoint) {
        guard !zoomed else { controlsVisible.toggle(); return }
        switch appearance?.tap(x: Double(point.x), y: Double(point.y), mode: readingSettings?.effective ?? .leftToRight) {
        case .next: if !busy { advance(1) }
        case .previous: if !busy { advance(-1) }
        default: controlsVisible.toggle()
        }
    }

    #if os(macOS)
    private func magnify(_ point: UnitPoint) { zoomAnchor = point; setZoomed(!zoomed) }
    #endif

    private func halfImage(_ image: CGImage, _ half: ComicSpread.Half?) -> CGImage {
        guard let half, image.width >= 2 else { return image }
        let mid = image.width / 2
        let x = half == .left ? 0 : mid
        return image.cropping(to: CGRect(x: x, y: 0, width: half == .left ? mid : image.width - mid, height: image.height)) ?? image
    }

    private func advance(_ delta: Int32) {
        if readingSettings?.effective != .vertical {
            let pages = spreads(in: viewport)
            if let i = ordinal(in: pages) {
                let target = i + Int(delta)
                guard pages.indices.contains(target) else { openAdjacent(Int(delta)); return }
                let next = pages[target]
                let lastHalf = next.half != nil && target > 0 && pages[target - 1].first == next.first
                if next.first == current { setZoomed(false); trailingHalf = lastHalf }
                else { turn(next.first, trailing: lastHalf) }
                return
            }
        }
        let next = current + delta
        if (0..<count).contains(next) { turn(next) }
        else { openAdjacent(Int(delta)) }
    }

    // Scrolling never starts a second page load. Only the visible cell may
    // publish its decoded image and commit that page to reading history.
    private func selectStripPage(_ index: Int32) {
        guard index != current else { return }
        stopPrefetch()
        visibleRead = nil
        current = index
        image = nil
    }

    private func trackStripPage(_ index: Int32) {
        #if os(iOS)
        scrollTarget = nil
        selectStripPage(index)
        #else
        if let requested, scrollTarget != nil, index != requested { return }
        if current != index && requested != index { turn(index, scroll: false) }
        #endif
    }

    private func stripDecoded(_ index: Int32, pixels: CGImage) {
        guard index == current, image == nil, readingSettings?.effective == .vertical, let images else { return }
        image = pixels
        if !incognito { markVisible(index, total: count) }
        startPrefetch(images, after: index)
    }

    private func markVisible(_ index: Int32, total: Int32) {
        let turn = PageTurn(key: key, historyChapterId: key.chapterId,
            chapterTitle: work.chapters.first(where: { $0.id == key.chapterId })?.title,
            pageIndex: Int64(index), pageCount: Int64(total), updatedMs: Int64(Date().timeIntervalSince1970 * 1000))
        visibleRead = VisibleRead(token: UUID(), turn: turn)
    }

    private func turn(_ index: Int32, scroll: Bool = true, trailing: Bool = false) {
        guard (0..<count).contains(index) else { return }
        trailingHalf = trailing
        setZoomed(false)
        #if os(iOS)
        if readingSettings?.effective == .vertical {
            selectStripPage(index)
            scrollTarget = index
            return
        }
        #endif
        stopPrefetch()
        visibleRead = nil
        if scroll { scrollTarget = index } else { scrollTarget = nil }
        busy = true
        requested = index
        retry += 1
    }

    @MainActor private func load() async {
        let startingPage = current
        stopPrefetch();visibleRead=nil
        busy = true
        failed = false
        defer {
            if !Task.isCancelled {
                busy = false
                if current != startingPage, readingSettings?.effective == .vertical { recheckVisiblePage() }
            }
        }
        do {
            let chapter: ChapterImages
            if let images { chapter = images }
            else if let library {
                chapter=try await session.comicPages(library,key:key)
                images=chapter
            }
            else {
                let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                chapter = try await session.chapterImages(key, cache: cache)
                images = chapter
            }
            let total = chapter.count()
            guard total > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let index: Int32
            if let requested { index = requested }
            else if count > 0 { index = min(current, total - 1) }
            else if let initialPage { index = Int32(clamping: min(max(initialPage, 0), Int(total - 1))) }
            else {
                let previous = try await session.read(key)
                let history = work.historyChapter == key.chapterId ? work.historyPage : 0
                index = Int32(max(0, min(Int64(total - 1), previous?.pageIndex ?? history)))
            }
            let asset = try await session.pageImage(chapter, index: index, crop: appearance?.crop == true)
            let pixels = try await decodedPage(asset,maxSize:4096)
            try Task.checkCancellation()
            // A settings refresh can finish after the reader has scrolled on.
            guard current == startingPage else { return }
            if (requested != nil || count == 0 && (initialPage != nil || work.historyChapter != key.chapterId)) && !incognito {
                markVisible(index, total: total)
            }
            try Task.checkCancellation()
            if pageAspects.count != total { pageAspects = chapter.aspects() }
            if pageAspects.indices.contains(Int(index)), pageAspects[Int(index)] == 0 {
                pageAspects[Int(index)] = Double(pixels.width) / Double(pixels.height)
            }
            withAnimation(!reduceMotion && appearance?.animated != false && requested != nil && readingSettings?.effective != .vertical ? .easeOut(duration: 0.18) : nil) {
                image = pixels
                current = index
            }
            count = total
            requested = nil
            startPrefetch(chapter,after:index)
        } catch { if !Task.isCancelled, current == startingPage { failed = true } }
    }
}

#if os(macOS)
private struct ComicContentTop: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}
#endif

@MainActor private struct ComicPageStrip: View {
    let session: ProgressSession
    let images: ChapterImages
    let appearance: ComicAppearance?
    let count: Int32
    let aspects: [Double]
    let initial: Int32
    let jump: Int32?
    let tr: (String) -> String
    let original: (Int32) -> Void
    let measured: (Int32, Double) -> Void
    let tap: (UnitPoint) -> Void
    let zoomChanged: (Bool) -> Void
    let decoded: (Int32, CGImage) -> Void
    let visible: (Int32) -> Void
    #if os(macOS)
    @State private var initialized = false
    @State private var aligningTo: Int32?
    @State private var lastTop: CGFloat?
    @Namespace private var viewport
    #endif
    @State private var openingAspect: Double?
    /// Aspects of decoded pages, which differ from the source's sizes when white margins are cropped.
    @State private var loaded = [Int: Double]()
    @Environment(\.displayScale) private var displayScale
    private var gap: CGFloat { CGFloat(appearance?.gap ?? 0) }

    private func knownAspect(_ index: Int) -> Double? {
        guard aspects.indices.contains(index), aspects[index].isFinite, aspects[index] > 0 else { return nil }
        return aspects[index]
    }

    // initial follows the current page. Keep the placeholder stable throughout a reading session.
    private var placeholderAspect: Double { openingAspect ?? knownAspect(Int(initial)) ?? 0.72 }

    private func pageHeight(_ n: Int, width: CGFloat) -> CGFloat {
        width / CGFloat(loaded[n] ?? knownAspect(n) ?? placeholderAspect)
    }

    /// Start of every page in the content, followed by the content height.
    private func layout(width: CGFloat) -> [CGFloat] {
        var result = [CGFloat]()
        var y: CGFloat = 0
        for n in 0..<Int(count) {
            result.append(y)
            y += pageHeight(n, width: width) + gap
        }
        result.append(max(y - gap, 0))
        return result
    }

    #if os(macOS)
    fileprivate static func scrollOffset(of page: Int32, tops: [CGFloat], viewport: CGFloat) -> CGFloat {
        guard tops.count > 1 else { return 0 }
        let start = tops[min(max(Int(page), 0), tops.count - 2)]
        return min(start, max(tops[tops.count - 1] - viewport, 0))
    }

    fileprivate static func visiblePage(top: CGFloat, tops: [CGFloat], viewport: CGFloat,
                                        waitingFor target: Int32?) -> Int32? {
        guard viewport > 0, tops.count > 1, top.isFinite else { return nil }
        if let target {
            guard abs(top + scrollOffset(of: target, tops: tops, viewport: viewport)) <= 2 else { return nil }
            return target
        }
        let last = tops.count - 2
        let content = tops[last + 1]
        if content > viewport, -top + viewport >= content - 2 { return Int32(last) }
        let line = -top + viewport * 0.1
        var low = 0, high = last
        while low < high {
            let middle = (low + high + 1) / 2
            if tops[middle] <= line { low = middle } else { high = middle - 1 }
        }
        return Int32(low)
    }

    private func align(_ page: Int32, tops: [CGFloat], height: CGFloat, using reader: ScrollViewProxy) {
        let offset = Self.scrollOffset(of: page, tops: tops, viewport: height)
        if let lastTop {
            aligningTo = abs(lastTop + offset) <= 2 ? nil : page
        } else {
            aligningTo = offset == 0 ? nil : page
        }
        reader.scrollTo(Int(page), anchor: .top)
    }

    #endif

    private func page(_ n: Int, width: CGFloat) -> some View {
        ComicStripImage(session: session, chapter: images, index: Int32(n), tr: tr, appearance: appearance,
                        measured: { aspect in
                            if loaded[n] != aspect { loaded[n] = aspect }
                            measured(Int32(n), aspect)
                        },
                        // Round up to avoid decoding on every frame while the window resizes.
                        fitWidth: width > 0 ? Int((width * displayScale / 256).rounded(.up)) * 256 : nil,
                        focused: Int32(n) == initial, decoded: decoded)
            .frame(width: width, height: pageHeight(n, width: width))
            .accessibilityIdentifier("reader-page-" + String(n + 1))
            .contentShape(Rectangle()).contextMenu {
                Button(tr("第 {value0} 页").replacingOccurrences(of: "{value0}", with: String(n + 1))) { original(Int32(n)) }
            }
    }

    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            let tops = layout(width: width)
            #if os(iOS)
            ComicCanvas(layout: ComicCanvasLayout(size: area.size, tops: tops, gap: gap),
                        current: initial, jump: jump, visible: visible, tap: tap, zoomChanged: zoomChanged) { n in
                page(n, width: width)
            }
            .onAppear { if openingAspect == nil { openingAspect = placeholderAspect } }
            #else
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: gap) {
                        ForEach(0..<Int(count), id: \.self) { n in
                            page(n, width: area.size.width)
                        }
                    }
                    .background(GeometryReader { content in
                        Color.clear.preference(key: ComicContentTop.self,
                                               value: content.frame(in: .named(viewport)).minY)
                    })
                }
                .coordinateSpace(name: viewport)
                .accessibilityIdentifier("reader-scroll-viewport")
                .onAppear {
                    if openingAspect == nil { openingAspect = placeholderAspect }
                    initialized = true
                    align(initial, tops: tops, height: area.size.height, using: reader)
                }
                .onChange(of: jump) { value in
                    if let value {
                        align(value, tops: tops, height: area.size.height, using: reader)
                    }
                }
                .onChange(of: area.size) { _ in
                    align(aligningTo ?? jump ?? initial, tops: tops, height: area.size.height, using: reader)
                }
                .onChange(of: gap) { _ in
                    align(aligningTo ?? jump ?? initial, tops: tops, height: area.size.height, using: reader)
                }
                .onChange(of: aspects) { _ in
                    if let aligningTo { align(aligningTo, tops: tops, height: area.size.height, using: reader) }
                }
                .onChange(of: loaded) { _ in
                    if let aligningTo { align(aligningTo, tops: tops, height: area.size.height, using: reader) }
                }
                .modifier(ComicScrollProgress(tops: tops, height: area.size.height,
                                              initialized: initialized, aligningTo: $aligningTo,
                                              lastTop: $lastTop, visible: visible))
            }
            #endif
        }
    }
}

#if os(macOS)
@MainActor private struct ComicScrollProgress: ViewModifier {
    let tops: [CGFloat]
    let height: CGFloat
    let initialized: Bool
    @Binding var aligningTo: Int32?
    @Binding var lastTop: CGFloat?
    let visible: (Int32) -> Void

    func body(content: Content) -> some View {
        content.task(id: aligningTo) {
            // Lazy stacks can settle outside the tolerance. Resume tracking on the next scroll.
            guard let target = aligningTo else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled && aligningTo == target { aligningTo = nil }
        }.onPreferenceChange(ComicContentTop.self) { top in
            lastTop = top
            guard initialized, let top,
                  let page = ComicPageStrip.visiblePage(top: top, tops: tops, viewport: height,
                                                       waitingFor: aligningTo) else { return }
            aligningTo = nil
            visible(page)
        }
    }
}

#endif

@MainActor private struct ComicStripImage: View {
    let session: ProgressSession
    let chapter: ChapterImages
    let index: Int32
    let tr: (String) -> String
    let appearance: ComicAppearance?
    var measured: ((Double) -> Void)? = nil
    /// Target width in pixels for the vertical strip; nil keeps the long-edge bound used by paged layouts.
    var fitWidth: Int? = nil
    var focused = false
    var decoded: ((Int32, CGImage) -> Void)? = nil
    @State private var pixels: CGImage?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        Group {
            if let pixels { ReaderArtwork(image: pixels, appearance: appearance) }
            else if failed { Button(tr("重试")) { attempt += 1 } }
            else { ProgressView() }
        }.task(id: "\(attempt)-\(appearance?.crop == true)-\(fitWidth ?? 0)") {
            failed = false
            do {
                let asset = try await session.pageImage(chapter, index: index, crop: appearance?.crop == true)
                let image: CGImage
                if let fitWidth { image = try await decodedPage(asset, fitWidth: fitWidth) }
                else { image = try await decodedPage(asset, maxSize: 4096) }
                try Task.checkCancellation()
                measured?(Double(image.width) / Double(image.height))
                pixels = image
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onChange(of: focused && pixels != nil) { ready in
            if ready, let pixels { decoded?(index, pixels) }
        }
        .onDisappear { pixels = nil }
    }
}

func decodedPage(_ asset:PageImage,maxSize:Int) async throws -> CGImage {
    try await Task.detached {
        try withExtendedLifetime(asset) {
            try thumbnail(at: URL(fileURLWithPath: try asset.path()), maxSize: maxSize)
        }
    }.value
}

/// Decodes a vertical-strip page at the given pixel width, never upscaling and capping the total pixels.
func decodedPage(_ asset: PageImage, fitWidth width: Int) async throws -> CGImage {
    try await Task.detached {
        try withExtendedLifetime(asset) { () throws -> CGImage in
            let url = URL(fileURLWithPath: try asset.path())
            return try thumbnail(at: url, maxSize: stripPixelSize(at: url, width: width))
        }
    }.value
}

private func stripPixelSize(at url: URL, width: Int) -> Int {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          var w = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          var h = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
          w > 0, h > 0 else { return 4096 }
    if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, (5...8).contains(orientation) {
        swap(&w, &h)
    }
    let scale = min(1, Double(max(width, 1)) / w, (4096.0 * 4096 / (w * h)).squareRoot())
    return max(1, Int(max(w, h) * scale))
}

func thumbnail(at url: URL, maxSize: Int) throws -> CGImage {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSize
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return image
}

struct AppleCategoryOption: Identifiable {
    let id: String
    let label: String
}

let appleCategoryOptions: [AppleCategoryOption] = [
    AppleCategoryOption(id: "feed", label: "吃瓜"), AppleCategoryOption(id: "doujin", label: "本子"),
    AppleCategoryOption(id: "anime", label: "里番"), AppleCategoryOption(id: "aiDrama", label: "AI短剧"),
    AppleCategoryOption(id: "jav", label: "JAV"), AppleCategoryOption(id: "adult", label: "成人视频"),
    AppleCategoryOption(id: "shortvideo", label: "短视频"), AppleCategoryOption(id: "recording", label: "录播"),
    AppleCategoryOption(id: "gallery", label: "三次元美图"), AppleCategoryOption(id: "illustration", label: "二次元美图"),
    AppleCategoryOption(id: "game", label: "游戏资源"), AppleCategoryOption(id: "onlineGame", label: "在线游戏"),
    AppleCategoryOption(id: "other", label: "创作社区"), AppleCategoryOption(id: "live", label: "直播"),
    AppleCategoryOption(id: "novel", label: "小说"), AppleCategoryOption(id: "tavern", label: "酒馆"),
    AppleCategoryOption(id: "asmr", label: "音声")
]

#if os(iOS)
@available(iOS 27.1, *)
private struct DiscoveryScrollTitle: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    let title: String

    var body: some View {
        if edge != nil {
            // A vertical bar can expand the large title on pop and shift every visible shelf.
            HStack(spacing: ParkGap.m) {
                Image("DiscoveryCat").resizable().frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}
#endif

@MainActor private struct HomeSiteGroups: View {
    @EnvironmentObject private var displayOrder: SiteDisplayOrder
    let session: ProgressSession
    let library: SourceLibrary
    let interests: [String]
    let locale: String
    let incognito: Bool
    let revision: Int
    let tr: (String) -> String
    let history: (String) -> Void
    let search: (String) -> Void
    let references: (String, [InstalledSite]) -> Void
    let capabilities: ([InstalledSite]) -> Void
    let open: (InstalledSite) -> Void
    let openWork: ((InstalledSite, String, SiteWork?) -> Void)?
    @Binding var selection: String?
    @Environment(\.sizeCategory) private var textSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSize
    #endif
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loaded = false
    @State private var feedback = 0
    @State private var sites: [InstalledSite] = []
    @State private var failed = false
    @State private var attempt = 0
    @State private var dimension = "all"
    @State private var media = "all"
    @State private var order: [String] = []
    @State private var saving = false
    @State private var expanded = Set<String>()
    @State private var hidden = Set<String>()
    @Environment(\.dataSavingMode) private var savingMode
    private var dataSaver: Bool { !savingMode.showsHomeFeeds }
    @State private var feedRevision = 0
    @State private var optionsSite: InstalledSite?
    @StateObject private var translation = TranslationPage()

    private struct Domain: Identifiable {
        let option: AppleCategoryOption
        let rows: [InstalledSite]
        let catalogs: [InstalledSite]
        var id: String { option.id }
    }

    private var domains: [Domain] {
        discoveryDomains(order: order, dimension: dimension, media: media).compactMap { id in
            guard let option = appleCategoryOptions.first(where: { $0.id == id }) else { return nil }
            let rows = sites.filter { $0.isBrowsableSite && $0.category == id }
            let catalogs = sites.filter { $0.offersReference(in: id) }
            guard !rows.isEmpty || !catalogs.isEmpty else { return nil }
            return Domain(option: option, rows: displayOrder.ordered(rows), catalogs: displayOrder.ordered(catalogs))
        }
    }

    private let dimensions = [("all", "全部"), ("twoD", "二次元"), ("threeD", "三次元")]
    private let mediaTypes = [("all", "全部"), ("image", "图片"), ("video", "视频"), ("voice", "音频"), ("other", "其他")]
    private var filtered: Bool { dimension != "all" || media != "all" }

    private func save(dimension: String, media: String) {
        guard self.dimension != dimension || self.media != media else { return }
        update {
            try await session.setDiscoveryScope(dimension: dimension, media: media)
            self.dimension = dimension
            self.media = media
            if !domains.contains(where: { $0.id == selection }) { selection = nil }
        }
    }

    private func icon(_ key: String, _ symbol: String) -> some View {
        Label(tr(key), systemImage: symbol)
            .labelStyle(.iconOnly).font(.body.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }

    private var inlineCategories: Bool {
        #if os(iOS)
        horizontalSize == .regular && !textSize.isAccessibilityCategory
        #else
        false
        #endif
    }

    private func feedActions(_ choices: [Domain]) -> some View {
        HStack(spacing: 0) {
            Text(tr("分类")).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if inlineCategories && !choices.isEmpty {
                categoryBar(choices).padding(.horizontal, ParkGap.l)
            } else { Spacer(minLength: ParkGap.s) }
            Menu {
                Section(header: Text(tr("内容范围"))) {
                    Picker(tr("内容范围"), selection: Binding(get: { dimension }, set: { save(dimension: $0, media: media) })) {
                        ForEach(dimensions, id: \.0) { item in
                            Text(item.0 == "all" ? tr("内容范围") + " · " + tr("全部") : tr(item.1)).tag(item.0)
                        }
                    }
                }
                Section(header: Text(tr("媒体类型"))) {
                    Picker(tr("媒体类型"), selection: Binding(get: { media }, set: { save(dimension: dimension, media: $0) })) {
                        ForEach(mediaTypes, id: \.0) { item in
                            Text(item.0 == "all" ? tr("媒体类型") + " · " + tr("全部") : tr(item.1)).tag(item.0)
                        }
                    }
                }
                if filtered {
                    Button(tr("重置")) { save(dimension: "all", media: "all") }
                }
            } label: {
                icon("筛选", filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .disabled(saving).accessibilityIdentifier("discover-filter")
            TranslationControls(page: translation, tr: tr)
                .labelStyle(.iconOnly)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                .accessibilityIdentifier("discover-translation")
            Button {
                if !dataSaver { feedRevision += 1 }
                attempt += 1
            } label: { icon("刷新", "arrow.clockwise") }
                .accessibilityIdentifier("discover-refresh")
        }
        .buttonStyle(.borderless).tint(.primary)
    }

    private var filterSummary: some View {
        let filters = [dimensions.first { $0.0 == dimension }, mediaTypes.first { $0.0 == media }]
            .compactMap { $0 }.filter { $0.0 != "all" }.map { tr($0.1) }
        return HStack {
            Text(filters.joined(separator: " · ")).font(.subheadline.weight(.medium))
            Spacer()
            Button { save(dimension: "all", media: "all") } label: {
                Label(tr("重置"), systemImage: "xmark.circle.fill").frame(minHeight: 44)
            }
            .buttonStyle(.borderless).disabled(saving).accessibilityIdentifier("discover-reset")
        }
    }

    private func select(_ id: String?) {
        guard selection != id else { return }
        selection = id
        feedback += 1
    }

    private func categoryBar(_ choices: [Domain]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ParkGap.s) {
                    ParkFilterPill(label: tr(interests.isEmpty ? "全部" : "首页兴趣"), selected: selection == nil) {
                        select(nil)
                    }.id("all").accessibilityIdentifier("discover-category:all")
                    ForEach(choices) { domain in
                        ParkFilterPill(label: tr(domain.option.label), selected: selection == domain.id) {
                            select(domain.id)
                        }.accessibilityIdentifier("discover-category:" + domain.id)
                    }
                }
            }
            .onChange(of: selection) { value in
                withAnimation(reduceMotion ? nil : ParkMotion.settle) {
                    proxy.scrollTo(value ?? "all", anchor: .center)
                }
            }
            .onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
        }
    }

    private func domainMenu(_ domain: Domain) -> some View {
        Menu {
            Button { history(domain.id) } label: { Label(tr("浏览历史"), systemImage: "clock") }
                .accessibilityIdentifier("domain-history:" + domain.id)
            if !domain.catalogs.isEmpty {
                Button { references(domain.id, domain.catalogs) } label: {
                    Label(tr("搜索作品资料"), systemImage: "books.vertical")
                }
                .accessibilityIdentifier("domain-references:" + domain.id)
            }
            if let first = domain.rows.first, domain.rows.count > 1 {
                Menu(tr("选择展示站点")) {
                    ForEach(domain.rows) { site in
                        Button {
                            guard site.key != first.key else { return }
                            update {
                                try await session.moveSite(library, key: site.key, anchor: first.key, after: false)
                                displayOrder.clear()
                                NotificationCenter.default.post(name: .parkSiteOrderChanged, object: nil)
                            }
                        } label: {
                            if site.key == first.key { Label(site.name ?? site.key, systemImage: "checkmark") }
                            else { Text(site.name ?? site.key) }
                        }
                        .accessibilityIdentifier("featured-site:" + site.key)
                    }
                }
                .accessibilityIdentifier("choose-featured-site:" + domain.id)
            }
        } label: { icon("更多", "ellipsis.circle") }
            .accessibilityLabel(tr(domain.option.label) + " · " + tr("更多"))
            .accessibilityIdentifier("domain-menu:" + domain.id)
    }

    private func domainTitle(_ domain: Domain) -> some View {
        let wide = expanded.contains(domain.id)
        return HStack(spacing: 0) {
            Text(tr(domain.option.label)).font(.headline)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if domain.rows.count > 1 {
                Button {
                    update {
                        expanded = Set(try await session.setHomeDomain(domain.id, expanded: !wide))
                        if expanded.contains(domain.id) != wide { feedback += 1 }
                    }
                } label: {
                    HStack(spacing: ParkGap.xs) {
                        Text(domain.rows.count.formatted()).monospacedDigit()
                        Image(systemName: wide ? "chevron.up" : "chevron.down").font(.caption.bold())
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, ParkGap.s).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .disabled(saving)
                .accessibilityLabel(tr(wide ? "收起为仅显示首个站点" : "展开域内全部站点"))
                .accessibilityValue(tr("全部站点 · {count}").replacingOccurrences(of: "{count}", with: domain.rows.count.formatted()))
                .accessibilityIdentifier("domain-expand:" + domain.id)
            }
            Spacer(minLength: ParkGap.xs)
            Button { search(domain.id) } label: { icon("搜索", "magnifyingglass") }
                .accessibilityLabel(tr(domain.option.label) + " · " + tr("搜索"))
                .accessibilityIdentifier("domain-search:" + domain.id)
            domainMenu(domain)
        }
        .buttonStyle(.borderless).tint(ParkPalette.onSurfaceVariant(scheme))
    }

    private func siteCard(_ site: InstalledSite) -> some View {
        let name = site.name ?? site.key
        return VStack(alignment: .leading, spacing: ParkGap.s) {
            HStack(spacing: ParkGap.s) {
                Button { open(site) } label: {
                    HStack(spacing: ParkGap.s) {
                        ParkSiteAvatar(name: name, brandColor: site.brandColor, size: 30)
                        Text(name).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(ParkPressStyle()).foregroundColor(.primary)
                    .accessibilityIdentifier("discover-site:" + site.key)
                    .contextMenu { siteOptions(site) }
                Menu { siteOptions(site) } label: { icon("站点设置", "slider.horizontal.3") }
                    .tint(ParkPalette.onSurfaceVariant(scheme))
                    .accessibilityLabel(tr("站点设置") + " · " + name)
                    .accessibilityIdentifier("discover-options:" + site.key)
            }
            if !dataSaver && !hidden.contains(site.key) && site.entryFeed != nil {
                HomeFeedPreview(session: session, library: library, site: site, locale: locale,
                                incognito: incognito, tr: tr, translation: translation, revision: feedRevision, openWork: openWork)
            }
        }
        .padding(.horizontal, ParkGap.m)
        .padding(.vertical, ParkGap.s)
        .background(ParkPalette.card(scheme), in: RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous))
    }

    @ViewBuilder private func siteOptions(_ site: InstalledSite) -> some View {
        Button(tr("站点设置")) { optionsSite = site }
        visibilityButton(site)
    }

    var body: some View {
        let choices = domains
        let visible = choices.filter { domain in
            if let selection { return selection == domain.id }
            return interests.isEmpty || interests.contains(domain.id)
        }
        let tabs = choices.count > 1 || !interests.isEmpty ? choices : []
        return VStack(alignment: .leading, spacing: ParkGap.xs) {
            feedActions(tabs)
            if filtered { filterSummary }
            if !inlineCategories && !tabs.isEmpty { categoryBar(tabs) }
            if dataSaver {
                Text(tr(savingMode.searchOnlySources
                    ? "主页和域页仅显示站点入口；站点页不自动加载作品，只响应搜索"
                    : "主页和域页仅显示站点入口，进入站点后再加载作品"))
                    .font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
            }
            if failed {
                Button { attempt += 1 } label: {
                    Label(tr("站点加载失败，请重试"), systemImage: "arrow.clockwise").frame(minHeight: 44)
                }
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 80)
            } else if visible.isEmpty {
                ParkEmptyState(icon: "square.grid.2x2", title: tr(filtered || !interests.isEmpty
                    ? "这个分类还没有启用的站点" : "还没有启用的站点"))
            }
            LazyVStack(alignment: .leading, spacing: ParkGap.s) {
                ForEach(visible) { domain in
                    Section {
                        ForEach(domain.rows.prefix(expanded.contains(domain.id) ? domain.rows.count : 1)) { site in
                            siteCard(site)
                        }
                    } header: { domainTitle(domain) }
                }
            }
        }
        .parkFeedback(.selection, trigger: feedback)
        .onChange(of: revision) { _ in
            if !dataSaver { feedRevision += 1 }
            attempt += 1
        }.onReceive(NotificationCenter.default.publisher(for: .parkSiteOrderChanged)) { _ in
            attempt += 1
        }.onReceive(NotificationCenter.default.publisher(for: .parkHomeSiteVisibilityChanged)) { _ in
            attempt += 1
        }.task(id: attempt) {
            do {
                let settings = try await session.privacySettings()
                let values = try await session.installedSites(library)
                try Task.checkCancellation()
                dimension = settings.homeDimension ?? "all"
                media = settings.homeMedia ?? "all"
                order = settings.domainOrder ?? []
                expanded = Set(settings.homeExpandedDomains ?? [])
                hidden = Set(settings.homeHiddenSources ?? [])
                sites = values
                loaded = true
                if let selection, !domains.contains(where: { $0.id == selection }) { self.selection = nil }
                capabilities(values)
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }.sheet(item: $optionsSite) { site in
            SiteSettingsPage(session: session, library: library, site: site, locale: locale, tr: tr,
                             changed: { attempt += 1; feedRevision += 1 }, signedIn: { optionsSite = nil })
        }
    }

    private func visibilityButton(_ site: InstalledSite) -> some View {
        Toggle(tr("显示该站点的作品并自动加载"), isOn: Binding(get: { !hidden.contains(site.key) }, set: { visible in
            update { hidden = Set(try await session.setHomeSite(site.key, visible: visible)) }
        }))
    }

    private func update(_ change: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await change(); failed = false } catch { failed = true }
        }
    }
}

private struct HomeWorkWidth: ViewModifier {
    let aspect: CGFloat
    let large: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.containerRelativeFrame(.horizontal) { available, _ in
                let width = ParkAspect.shelfCardWidth(viewportWidth: available + 2 * ParkGap.page,
                                                      aspect: aspect, accessibility: large)
                return large ? max(width, 204) : min(width, aspect >= 1.15 ? 248 : 148)
            }
        } else {
            content.frame(width: large ? 204 : aspect >= 1.15 ? 180 : 108)
        }
    }
}

@MainActor private struct HomeFeedPreview: View {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    @ObservedObject var translation: TranslationPage
    let revision: Int
    let openWork: ((InstalledSite, String, SiteWork?) -> Void)?
    @StateObject private var prompt = SitePrompt()
    @State private var works: [SiteWork] = []
    @State private var shelfAspect: CGFloat?
    private struct Selection: Identifiable {
        let id: String
        let preview: SiteWork?
    }
    @State private var selected: Selection?
    @State private var failure: String?
    @State private var retry = 0
    @State private var manualRetry = false
    @State private var loading = true
    @State private var loadingMore = false
    @State private var hasNext = false
    @State private var cursor: String?
    @State private var pageNumber = 1
    @State private var appendRevision = 0
    @State private var loadedFeed: String?
    @State private var completedRequest: String?
    @State private var seenIDs = Set<String>()
    @State private var emptyPages = 0
    @State private var paused = false
    @State private var cursorHistory = Set<String>()
    @Environment(\.sizeCategory) private var textSize

    // Snapshots only carry display fields. A detail request may use a preview
    // only after this site's live page has supplied its full listing context.
    private func open(_ work: SiteWork) {
        let preview = seenIDs.contains(work.id) ? work : nil
        if let openWork { openWork(site, work.id, preview) }
        else { selected = Selection(id: work.id, preview: preview) }
    }

    var body: some View {
        let aspect = shelfAspect ?? ParkAspect.batchAspect(for: works, mediaType: site.mediaType, category: site.category)
        let placeholder = ParkAspect.placeholderSymbol(mediaType: site.mediaType, category: site.category)
        let identity = "\(site.key)|\(site.entryFeed?.key ?? "")|\(locale)"
        let feed = "\(identity)|\(incognito)/\(revision)/\(retry)"
        let request = "\(feed)/\(appendRevision)"
        return VStack(alignment: .leading, spacing: ParkGap.s) {
            if loading && works.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 140)
            }
            ParkShelfScroll {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(works) { work in
                        Button { open(work) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ShelfCover(session: session, source: site.key, address: work.cover ?? "",
                                           placeholder: placeholder, aspect: aspect)
                                RemoteText(original: work.title, dictionary: nil, session: session, library: library, locale: locale, page: translation)
                                    .font(.subheadline).lineLimit(textSize.isAccessibilityCategory ? nil : 3)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }.modifier(HomeWorkWidth(aspect: aspect, large: textSize.isAccessibilityCategory))
                        }.buttonStyle(ParkPressStyle()).disabled(!site.detail)
                            .accessibilityIdentifier("discover-work:" + site.key + ":" + work.id)
                    }
                    // Keep the continuation trigger at the end of the horizontal
                    // shelf.  An onAppear outside this scroll view fires while the
                    // shelf is merely mounted and can request every page at once.
                    if failure == nil {
                        if hasNext || paused || loadingMore {
                            ParkAutoLoadFooter(hasNext: hasNext, loading: loadingMore, paused: paused,
                                               error: nil, totalLoaded: works.count, tr: tr) {
                                guard hasNext, !loadingMore else { return }
                                appendRevision += 1
                            }
                            .frame(width: 132)
                        }
                    }
                }
            }
            if let failure {
                HStack {
                    Label(tr(failure), systemImage: "exclamationmark.circle").font(.subheadline)
                    Spacer()
                    Button {
                        manualRetry = true
                        appendRevision = 0
                        retry += 1
                    } label: {
                        Label(tr("重试"), systemImage: "arrow.clockwise").frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("discover-retry:" + site.key)
                }
            } else if !loading && works.isEmpty && !hasNext {
                Text(tr("暂无内容")).font(.subheadline).foregroundStyle(.secondary)
            }
        }.task(id: request) {
            // Navigation can restart this task with the same shelf and pagination cursor.
            guard completedRequest != request else { return }
            completedRequest = nil
            let append = appendRevision > 0 && loadedFeed == feed
            if incognito { HomePreviewCache.clear(site: site.key) }
            if append {
                guard hasNext else { return }
                loadingMore = true
            } else {
                failure = nil
                loading = true
                loadingMore = false
                seenIDs.removeAll()
                shelfAspect = nil
                if !incognito, let cached = HomePreviewCache.load(site: site.key, identity: identity) {
                    works = cached
                } else {
                    works = []
                }
                loadedFeed = nil
                pageNumber = 1
                cursor = nil
                hasNext = false
                paused = false
                emptyPages = 0
                cursorHistory.removeAll()
            }
            defer {
                if !Task.isCancelled {
                    completedRequest = request
                    loading = false
                    loadingMore = false
                }
            }
            do {
                func fetch(_ ticket: ManualRead?) async throws -> SiteWorkPage {
                    try await session.sitePage(library, site: site, keyword: "", page: append ? pageNumber + 1 : 1, cursor: append ? cursor : nil, confirmation: ticket)
                }
                // Automatic previews should not open verification sheets while scrolling.
                let page: SiteWorkPage
                if manualRetry {
                    manualRetry = false
                    page = try await prompt.perform(fetch)
                } else {
                    page = try await fetch(nil)
                }
                try Task.checkCancellation()
                let incoming = page.items.filter { seenIDs.insert($0.id).inserted }
                // Card width and shelf height both depend on this ratio. Keep the
                // first live batch's dimensions while extending the shelf.
                if !incoming.isEmpty && (!append || works.isEmpty) {
                    shelfAspect = ParkAspect.batchAspect(for: incoming, mediaType: site.mediaType, category: site.category)
                }
                if append {
                    works.append(contentsOf: incoming)
                    pageNumber += 1
                } else {
                    loadedFeed = feed
                    works = incoming
                    if works.isEmpty && !incognito { HomePreviewCache.clear(site: site.key) }
                    pageNumber = 1
                }
                if let nextCursor = page.cursor, cursorHistory.contains(nextCursor) {
                    paused = true
                    hasNext = false
                } else {
                    if let nextCursor = page.cursor { cursorHistory.insert(nextCursor) }
                    emptyPages = incoming.isEmpty ? emptyPages + 1 : 0
                    paused = emptyPages >= 3
                    cursor = page.cursor
                    hasNext = page.hasNext && !paused
                    if !incognito, !works.isEmpty {
                        HomePreviewCache.save(works: Array(works.prefix(40)), site: site.key, identity: identity)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    // A safe snapshot remains readable while the refresh can be retried.
                    failure = siteMessage(error)
                }
            }
        }.siteConfirmation(prompt, tr: tr)
        .sheet(item: $selected) { work in
            SiteDetails(session: session, library: library, site: site, workId: work.id, preview: work.preview, locale: locale,
                        incognito: incognito, tr: tr, close: { selected = nil })
                .parkBackPresentation()
            #if os(macOS)
            .frame(minWidth: 440, minHeight: 360)
            #endif
        }
    }
}

private struct HomePreviewCacheEntry: Codable {
    let id: String
    let title: String
    let cover: String?
    let coverAspect: Double?
    let mediaKind: String?
    let badge: String?
    let badgeColor: String?
    let uploaded: String?
}

private struct HomePreviewCacheRecord: Codable {
    let savedAt: Date
    let identity: String
    let items: [HomePreviewCacheEntry]
}

private enum HomePreviewCache {
    private static let prefix = "hentai-park.home-preview."

    private static func key(_ site: String) -> String {
        prefix + site.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    }

    static func clear(site: String) { UserDefaults.standard.removeObject(forKey: key(site)) }

    static func load(site: String, identity: String) -> [SiteWork]? {
        guard let data = UserDefaults.standard.data(forKey: key(site)),
              let record = try? JSONDecoder().decode(HomePreviewCacheRecord.self, from: data),
              record.identity == identity,
              Date().timeIntervalSince(record.savedAt) <= 15 * 60 else { return nil }
        return record.items.prefix(40).compactMap { entry in
            var object: [String: Any] = ["id": entry.id, "title": entry.title]
            if let cover = entry.cover { object["cover"] = cover }
            if let aspect = entry.coverAspect { object["coverAspect"] = aspect }
            if let media = entry.mediaKind { object["mediaKind"] = media }
            if let badge = entry.badge { object["badge"] = badge }
            if let color = entry.badgeColor { object["badgeColor"] = color }
            if let uploaded = entry.uploaded { object["uploaded"] = uploaded }
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object),
                  let work = try? JSONDecoder().decode(SiteWork.self, from: data) else { return nil }
            return work
        }
    }

    static func save(works: [SiteWork], site: String, identity: String) {
        let items = works.prefix(40).map {
            HomePreviewCacheEntry(id: $0.id, title: $0.title, cover: $0.cover,
                coverAspect: $0.coverAspect, mediaKind: $0.mediaKind, badge: $0.badge,
                badgeColor: $0.badgeColor, uploaded: $0.uploaded)
        }
        guard let data = try? JSONEncoder().encode(HomePreviewCacheRecord(savedAt: Date(), identity: identity, items: items)) else { return }
        UserDefaults.standard.set(data, forKey: key(site))
    }
}

private struct MissingRestoredSite:Identifiable {
    let source:RestoredSource
    var id:String {source.key}
}

@MainActor private struct RestoredSiteReviewPage:View {
    let item:MissingRestoredSite
    let session:ProgressSession
    let tr:(String)->String
    let close:()->Void
    let resolved:()->Void
    @State private var candidate:BundledRestoreCandidate?
    @State private var review:BundledRestoreReview?
    @State private var loading=true
    @State private var busy=false
    @State private var failed=false
    @State private var confirm=false
    @State private var attempt=0
    @State private var checking:Task<Void,Never>?

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack{Text(tr("内置站点")).font(.headline);Spacer();Button(tr("返回"),action:close)}
            Text(verbatim:item.id).font(.caption).textSelection(.enabled)
            ScrollView {VStack(alignment:.leading,spacing:10) {
                if loading {ProgressView()}
                else if let review {reviewFields(review)}
                else if let candidate {
                    Text(verbatim:candidate.name).font(.title3)
                    Text(tr("版本")+" · "+candidate.version)
                    Text(tr("只在隔离环境中运行内置插件的注册代码；不会安装插件或访问备份中的网址。")).font(.caption)
                    Button(tr("检查内置插件")){inspect(candidate)}
                } else if !failed {Text(tr("站点未安装"))}
                if failed {
                    Text(tr("操作失败，请重试"))
                    if candidate == nil && review == nil { Button(tr("重试")){attempt += 1} }
                }
                if busy {ProgressView()}
            }.frame(maxWidth:.infinity,alignment:.leading)}
            Button(tr("跳过"),action:resolved)
        }.padding()
        .parkEdgeBack(perform: close)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .task(id:attempt){await previewIndex()}
        .onDisappear{checking?.cancel()}
        .confirmationDialog(tr("安装站点「{value0}」？").replacingOccurrences(of:"{value0}",with:item.id),
            isPresented:$confirm,titleVisibility:.visible) {
            if let review {Button(tr("信任并安装")){install(review)}}
            Button(tr("取消"),role:.cancel){}
        }
    }
    @ViewBuilder private func reviewFields(_ grant:BundledRestoreReview)->some View {
        Text(verbatim:grant.name).font(.title3)
        Text(tr("版本")+" · "+grant.version)
        Text(tr("声明的域名")).font(.headline)
        ForEach(grant.domains,id:\.self){Text(verbatim:$0)}
        Text(verbatim:"SHA-256: "+grant.sha256).font(.caption).textSelection(.enabled)
        Button(tr("安装")){confirm=true}
    }
    private func previewIndex() async {
        candidate=nil;review=nil;failed=false;loading=true
        defer{if !Task.isCancelled{loading=false}}
        do {
            guard let library=InstalledSources.library else{throw SiteReadError.malformed}
            let found=try await session.bundledRestoreCandidate(item.source,library:library)
            try Task.checkCancellation()
            guard found==nil || found?.key==item.id else{throw SiteReadError.malformed}
            candidate=found
        }catch{if !Task.isCancelled{failed=true}}
    }
    private func inspect(_ source:BundledRestoreCandidate) {
        guard !busy,source.key==item.id else{return}
        busy=true;failed=false
        checking=Task{
            defer{if !Task.isCancelled{busy=false}}
            do{
                let result=try await session.inspectBundledRestore(source)
                try Task.checkCancellation()
                guard result.key==item.id else{throw SiteReadError.malformed}
                review=result
            }catch{if !Task.isCancelled{failed=true}}
        }
    }
    private func install(_ grant:BundledRestoreReview) {
        guard !busy,grant.key==item.id else{return}
        busy=true;failed=false
        checking=Task{
            defer{if !Task.isCancelled{busy=false}}
            do{
                try await session.installBundledRestore(grant)
                try Task.checkCancellation();resolved()
            }catch{if !Task.isCancelled{review=nil;failed=true}}
        }
    }
}

@MainActor private struct AppleBackupSettings: View {
    let session: ProgressSession
    let tr: (String) -> String
    let didRestore: () async -> Void
    @EnvironmentObject private var downloads: DownloadQueue
    @State private var open = false
    @State private var creating = false
    @State private var picking = false
    @State private var selectedBackup: URL?
    @State private var retryBackup: URL?
    @State private var restored = false
    @State private var missingSites = [MissingRestoredSite]()
    @State private var reviewingSite:MissingRestoredSite?
    @State private var removing: URL?
    @State private var files: [URL] = []
    @State private var hours = 24
    @State private var copies = 3
    @State private var library = true
    @State private var settings = true
    @State private var sources = true
    @State private var credentials = false
    @State private var encrypt = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var message: String?
    @State private var busy = false
    @State private var failed = false

    private func restore(_ url: URL, password: String?) {
        guard !busy else { return }
        busy = true; failed = false; message = nil; restored = false; retryBackup = nil; missingSites = []; reviewingSite=nil
        Task {
            defer { busy = false }
            do {
                guard let siteLibrary = InstalledSources.library else { throw SiteReadError.malformed }
                let missing = try await session.restoreBackup(from: url, library: siteLibrary, password: password)
                var keys=Set<String>()
                missingSites=missing.filter{!$0.key.isEmpty && keys.insert($0.key).inserted}
                    .sorted{$0.key<$1.key}.map{MissingRestoredSite(source:$0)}
            } catch StorageError.InvalidBackup {
                message = "密码或本机密钥不匹配，或备份文件无效。"
                retryBackup = url
                return
            } catch {
                failed = true; retryBackup = url
                return
            }
            // 导入已提交，不因后续刷新失败而提示再次导入同一文件。
            restored = true
            downloads.refresh()
            await didRestore()
            do { try await refresh() } catch { failed = true }
        }
    }

    private func refresh() async throws {
        let prefs = try await session.backupPreferences()
        hours = prefs.autoBackupHours ?? 24
        copies = prefs.autoBackupKeep ?? 3
        files = try await session.localBackups()
    }
    private func change(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failed = false
        message = nil
        Task {
            defer { busy = false }
            do { try await operation(); try await refresh() }
            catch StorageError.InvalidBackup { message = "密码或本机密钥不匹配，或备份文件无效。" }
            catch { failed = true }
        }
    }

    var body: some View {
        Section { Button(tr("备份与恢复")) {
            restored = false; failed = false; message = nil; retryBackup = nil; missingSites = []; reviewingSite=nil; open = true
        } }
            .sheet(isPresented: $open) {
                VStack(alignment: .leading) {
                    HStack {
                        Text(tr("备份与恢复")).font(.headline)
                        Spacer()
                        Button(tr("完成")) { open = false }.disabled(busy)
                    }.padding()
                    List {
                        Button(tr("创建备份")) {
                            library = true; settings = true; sources = true; credentials = false
                            encrypt = true; password = ""; confirmation = ""
                            creating = true
                        }.accessibilityIdentifier("backup-create")
                        Button(tr("从文件恢复")) { picking = true }
                            .accessibilityIdentifier("backup-import")
                        Text(tr("新自动备份使用本机密钥加密，仅可在本机恢复。")).font(.footnote)
                        if let url = retryBackup {
                            Button(tr("重试")) { selectedBackup = url }
                                .accessibilityIdentifier("backup-restore-retry")
                        }
                        if restored { Text(tr("恢复完成")).accessibilityIdentifier("backup-restored") }
                        if !missingSites.isEmpty {
                            Section(header: Text(tr("未安装站点的设置已保留，安装后自动恢复"))) {
                                ForEach(missingSites) { item in
                                    Button { reviewingSite=item } label:{
                                        HStack {Text(verbatim:item.id);Spacer();Text(tr("查看"))}
                                    }.accessibilityIdentifier("backup-review-"+item.id)
                                }
                            }
                        }
                        Section {
                            Picker(tr("自动备份"), selection: Binding(get: { hours }, set: { value in
                                change { try await session.updateBackupInterval(value) }
                            })) {
                                ForEach([0, 12, 24, 72, 168], id: \.self) { value in
                                    Text(tr([0:"关闭", 12:"每 12 小时", 24:"每天", 72:"每 3 天", 168:"每周"][value]!)).tag(value)
                                }
                            }.pickerStyle(.menu)
                            Picker(tr("保留份数"), selection: Binding(get: { copies }, set: { value in
                                change { try await session.updateBackupRetention(value) }
                            })) {
                                ForEach([1, 2, 3, 5, 10], id: \.self) { Text(String($0)).tag($0) }
                            }.pickerStyle(.menu)
                        }
                        Section(header: Text(tr("本机备份"))) {
                            ForEach(files, id: \.self) { url in
                                VStack(alignment: .leading) {
                                    Text(url.lastPathComponent).textSelection(.enabled)
                                    HStack {
                                        FileShareButton(url: url, label: tr("分享"))
                                        Button(tr("从此备份恢复")) { selectedBackup = url }
                                            .accessibilityIdentifier("backup-restore-" + url.lastPathComponent)
                                        Button(tr("删除"), role: .destructive) { removing = url }
                                            .accessibilityIdentifier("backup-delete-" + url.lastPathComponent)
                                    }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }.disabled(busy)
                    if busy { ProgressView().padding(.horizontal) }
                    if failed { Text(tr("操作失败，请重试")).padding(.horizontal) }
                    if let message { Text(tr(message)).padding(.horizontal) }
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 340)
                #endif
                .interactiveDismissDisabled(busy)
                .sheet(item:$reviewingSite){item in
                    RestoredSiteReviewPage(item:item,session:session,tr:tr,close:{reviewingSite=nil},
                      resolved:{missingSites.removeAll{$0.id==item.id};reviewingSite=nil}).id(item.id)
                }
                .task { do { try await refresh() } catch { failed = true } }
                .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "parkbak") ?? .data]) { result in
                    switch result {
                    case .success(let url): selectedBackup = url
                    case .failure(let error):
                        if (error as NSError).code != NSUserCancelledError { failed = true }
                    }
                }
                .alert(tr("删除备份？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { url in
                    Button(tr("删除"), role: .destructive) { change { try await session.deleteBackup(url) } }
                    Button(tr("取消"), role: .cancel) {}
                } message: { Text($0.lastPathComponent) }
                .sheet(isPresented: Binding(get: { selectedBackup != nil }, set: { if !$0 { selectedBackup = nil } }),
                       onDismiss: { password = "" }) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(tr("恢复备份？")).font(.headline)
                        Text(verbatim: selectedBackup?.lastPathComponent ?? "")
                        Text(tr("备份会与当前数据合并：收藏与进度保留合并规则，设置会被覆盖；如果包含登录与确认状态，也会替换对应站点的当前会话。"))
                        SecureField(tr("备份密码（本机或未加密备份留空）"), text: $password)
                        HStack {
                            Button(tr("取消"), role: .cancel) { selectedBackup = nil }
                            Spacer()
                            Button(tr("恢复")) {
                                guard let url = selectedBackup else { return }
                                selectedBackup = nil
                                restore(url, password: password.isEmpty ? nil : password)
                            }.accessibilityIdentifier("backup-restore-confirm")
                        }
                    }.padding()
                    #if os(macOS)
                    .frame(minWidth: 380, minHeight: 240)
                    #endif
                }
                .sheet(isPresented: $creating, onDismiss: { password = ""; confirmation = "" }) {
                    VStack(alignment: .leading) {
                        Text(tr("备份内容")).font(.headline)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Toggle(tr("书库"), isOn: $library)
                                Toggle(tr("应用设置"), isOn: $settings)
                                Toggle(tr("站点列表与站点设置"), isOn: $sources)
                                Toggle(tr("站点登录与确认状态"), isOn: $credentials).disabled(!sources)
                                if credentials { Text(tr("包括 Cookie、令牌、私有数据和敏感请求头。部分站点可能需要重新验证。")).font(.footnote) }
                                Toggle(tr("密码加密"), isOn: $encrypt).disabled(credentials)
                                if encrypt {
                                    Text(tr("请妥善保管密码，遗失后无法恢复备份。")).font(.footnote)
                                    SecureField(tr("备份密码"), text: $password)
                                    SecureField(tr("确认备份密码"), text: $confirmation)
                                    if !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8) {
                                        Text(tr("两次输入的密码不一致")).foregroundColor(.red)
                                    }
                                } else {
                                    Text(tr("未加密的备份可被他人直接读取。")).foregroundColor(.red)
                                }
                            }
                        }
                        HStack {
                            Button(tr("取消"), role: .cancel) { creating = false }
                            Spacer()
                            Button(tr("创建备份")) {
                                let secret = encrypt ? password : nil
                                creating = false
                                change { try await session.createBackup(library: library, settings: settings, sources: sources,
                                                                         credentials: credentials, password: secret) }
                            }.disabled((!library && !settings && !sources) ||
                                      (encrypt && (password.isEmpty || !password.utf8.elementsEqual(confirmation.utf8))))
                                .accessibilityIdentifier("backup-create-confirm")
                        }
                    }.padding()
                    .onChange(of: sources) { if !$0 { credentials = false } }
                    .onChange(of: credentials) { if $0 { encrypt = true } }
                    #if os(macOS)
                    .frame(minWidth: 380, minHeight: 330)
                    #endif
                }
            }
    }
}

private extension Notification.Name {
    static let parkComicImageOptions = Notification.Name("park.comic.image-options.changed")
}
@MainActor private struct AppleReaderImageSettings:View {
    let session:ProgressSession
    let tr:(String)->String
    @State private var concurrency=6
    @State private var preload=4
    @State private var clean=false
    @State private var confirm=false
    @State private var busy=false
    @State private var ready=false
    @State private var failed=false
    @State private var retry=0
    private enum Change {case concurrency(Int),preload(Int),deleteRead(Bool)}
    private func save(_ change:Change) {
        guard ready,!busy else{return}
        busy=true
        Task {
            defer {busy=false}
            do{
                switch change {
                case .concurrency(let n):try await session.setReaderImageConcurrency(n);concurrency=n
                case .preload(let n):try await session.setReaderPreloadPages(n);preload=n
                case .deleteRead(let b):try await session.setDeleteAfterRead(b);clean=b
                }
                failed=false
                NotificationCenter.default.post(name:.parkComicImageOptions,object:nil)
            }catch{failed=true}
        }
    }
    var body:some View {
        Section(header: SettingsHeading(tr("阅读设置"))) {
            Stepper(tr("每个站点的图片并发数")+" · "+String(concurrency),
                value:Binding(get:{concurrency},set:{save(.concurrency($0))}),in:2...12)
                .disabled(busy || !ready)
            Stepper(tr("预加载页数")+" · "+String(preload),
                value:Binding(get:{preload},set:{save(.preload($0))}),in:0...10)
                .disabled(busy || !ready)
            Toggle(tr("读完后删除"),isOn:Binding(get:{clean},set:{value in
                if value {confirm=true} else{save(.deleteRead(false))}
            })).disabled(busy || !ready)
            Text(tr("章节被标记为已读后删除它的下载（本地导入的作品除外）")).font(.caption)
            if failed {Button(tr("重试")){retry += 1}}
        }.confirmationDialog(tr("读完后删除"),isPresented:$confirm,titleVisibility:.visible) {
            Button(tr("读完后删除"),role:.destructive){save(.deleteRead(true))}
            Button(tr("取消"),role:.cancel){}
        }message:{Text(tr("章节被标记为已读后删除它的下载（本地导入的作品除外）"))}
        .onReceive(NotificationCenter.default.publisher(for:.parkComicImageOptions)){_ in retry += 1}
        .task(id:retry){
            do{let opt=try await session.readerImageOptions();try Task.checkCancellation()
                concurrency=opt.concurrency;preload=opt.preload;clean=opt.deleteAfterRead;ready=true;failed=false
            }catch{if !Task.isCancelled{failed=true}}
        }
    }
}

@MainActor private struct AppleStorageSettings: View {
    let session: ProgressSession
    let tr: (String) -> String
    @EnvironmentObject private var downloads: DownloadQueue
    @State private var confirming = false
    @State private var choosingSite = false
    @State private var sites: [ProgressSession.ManagedSite] = []
    @State private var chosen = ""
    @State private var busy = false
    @State private var feedback = ""

    private func perform(_ operation: @escaping () async throws -> String) {
        guard !busy else { return }
        busy = true
        feedback = ""
        Task {
            defer { busy = false }
            do { feedback = try await operation() }
            catch { feedback = tr("保存失败，请重试") }
        }
    }

    var body: some View {
        Section(header: SettingsHeading(tr("存储空间"))) {
            ForEach([true, false], id: \.self) { home in
                Button(tr(home ? "主页数据缓存" : "媒体缓存")) {
                    perform {
                        try await session.clearCache(home: home)
                        return tr("缓存已清除")
                    }
                }
            }
            Button(tr("删除已读章节的下载")) { confirming = true }
                .alert(tr("删除已读章节的下载"), isPresented: $confirming) {
                    Button(tr("取消"), role: .cancel) {}
                    Button(tr("删除"), role: .destructive) {
                        perform {
                            let count = try await downloads.removeRead(fallback: session)
                            return tr("已删除 {value0} 个章节").replacingOccurrences(of: "{value0}", with: String(count))
                        }
                    }
                } message: { Text(tr("只删除标记为已读的漫画章节，本地导入不受影响")) }
            Button(tr("清除某个站点的 Cookie")) {
                perform {
                    guard let library = InstalledSources.library else { throw SiteReadError.malformed }
                    sites = try await session.managedSites(library)
                    chosen = ""
                    choosingSite = true
                    return ""
                }
            }
            .sheet(isPresented: $choosingSite) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(tr("清除哪个站点的 Cookie？")).font(.headline)
                    Picker(tr("站点"), selection: $chosen) {
                        Text(verbatim: "—").tag("")
                        ForEach(sites) { site in Text(site.name).tag(site.id) }
                    }.pickerStyle(.menu)
                    HStack {
                        Button(tr("取消")) { choosingSite = false }
                        Button(tr("清除"), role: .destructive) {
                            let selected = sites.first { $0.id == chosen }
                            guard let selected, let library = InstalledSources.library else { return }
                            choosingSite = false
                            perform {
                                try await session.clearCookies(library, source: selected.id)
                                return tr("已清除 {value0} 的 Cookie").replacingOccurrences(of: "{value0}", with: selected.name)
                            }
                        }.disabled(chosen.isEmpty)
                    }
                }.padding()
            }
            if !feedback.isEmpty { Text(feedback) }
        }.disabled(busy)
    }
}

private struct AppleSettingsForm<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        ScrollView {
            Form(content: content).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        #else
        Form(content: content)
        #endif
    }
}

private struct SettingsHeading: View {
    let title: String
    @Environment(\.colorScheme) private var scheme

    init(_ title: String) { self.title = title }

    var body: some View {
        #if os(iOS)
        Text(title).font(.headline).textCase(nil)
            .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
            .fixedSize(horizontal: false, vertical: true)
        #else
        Text(title)
        #endif
    }
}

private enum SettingsArea: String, CaseIterable {
    case appearance = "外观"
    case privacy = "隐私与安全"
    case network = "网络"
    case reader = "阅读设置"
    case storage = "存储空间"
    case backup = "备份与恢复"
    case language = "语言"
    case translation = "内容翻译"
    case interests = "首页兴趣"

    var symbol: String {
        switch self {
        case .appearance: return "paintpalette"
        case .privacy: return "hand.raised"
        case .network: return "network"
        case .reader: return "book"
        case .storage: return "internaldrive"
        case .backup: return "arrow.clockwise.icloud"
        case .language: return "globe"
        case .translation: return "character.bubble"
        case .interests: return "square.grid.2x2"
        }
    }

    @MainActor static func available(hasSession: Bool) -> [SettingsArea] {
        allCases.filter {
            switch $0 {
            case .reader, .storage, .backup: return hasSession
            case .translation: return hasSession && InstalledSources.library != nil
            default: return true
            }
        }
    }
}

#if os(iOS)
@MainActor private extension LibraryAccess {
    var usesDefaultAccent: Bool { DuoBrand.isDefault(privacy?.seedColor) }
    var settingsAccent: Color? { usesDefaultAccent ? DuoBrand.accent : privacy?.seedColor.map(ParkAccent.color(for:)) }

    var themeName: String {
        switch colorScheme {
        case .light: return tr("浅色")
        case .dark: return tr("深色")
        default: return tr("跟随系统")
        }
    }

    var accentName: String {
        guard let saved = privacy?.seedColor, !usesDefaultAccent else { return tr("默认") }
        return tr(ParkAccent.presets.first { $0.seed == saved }?.name ?? "当前")
    }
}

private struct ThemeSample: View {
    let mode: Int
    let accent: Color

    private func page(dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().fill(dark ? Color.white : .black).frame(width: 22, height: 4)
            HStack(spacing: 4) {
                Circle().fill(accent).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(.gray.opacity(0.85)).frame(height: 3)
                    Capsule().fill(.gray.opacity(0.4)).frame(height: 3).padding(.trailing, 9)
                }
            }
            .padding(5)
            .background(dark ? Color(parkRGB: 0x343438) : .white,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Capsule().fill(accent).frame(height: 5)
        }
        .padding(8)
        .background(dark ? Color(parkRGB: 0x151517) : Color(parkRGB: 0xE9E9EF))
    }

    var body: some View {
        page(dark: mode == 2)
            .overlay {
                if mode == 0 {
                    page(dark: true).mask(HStack(spacing: 0) { Color.clear; Color.black })
                }
            }
            .frame(width: 68)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

@MainActor private struct SettingsAppearance: View {
    @ObservedObject var access: LibraryAccess
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ParkFeedback.preference) private var hapticFeedback = true
    @Environment(\.colorScheme) private var scheme
    @State private var feedback = 0

    private var mode: Int { access.privacy?.themeMode ?? 0 }
    private var accent: Color { access.settingsAccent ?? .accentColor }

    private func save(_ key: String, value: String) {
        guard !access.busy else { return }
        Task {
            await access.updatePreference(key, json: value)
            if !access.failed { feedback += 1 }
        }
    }

    private func theme(_ id: Int, _ title: String, stacked: Bool) -> some View {
        let selected = mode == id
        let preview = ThemeSample(mode: id, accent: accent)
            .padding(3)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? accent : .clear, lineWidth: 2)
            }
        let label = Text(access.tr(title))
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .fixedSize(horizontal: false, vertical: true)
        let mark = ParkSelectionMark(selected: selected, checkmark: Color(uiColor: .systemBackground))
        return Button {
            guard !selected else { return }
            save("themeMode", value: String(id))
        } label: {
            Group {
                if stacked {
                    HStack(spacing: ParkGap.m) { preview; label; Spacer(minLength: 0); mark }
                } else {
                    VStack(spacing: ParkGap.s) {
                        preview
                        label.frame(maxHeight: .infinity, alignment: .top)
                        mark
                    }
                }
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .accessibilityLabel(access.tr(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings-theme-\(id)")
    }

    @ViewBuilder private func choices(stacked: Bool) -> some View {
        theme(0, "跟随系统", stacked: stacked)
        theme(1, "浅色", stacked: stacked)
        theme(2, "深色", stacked: stacked)
    }

    @ViewBuilder private var themes: some View {
        let rows = VStack(spacing: ParkGap.m) { choices(stacked: true) }
        if #available(iOS 16, *), !typeSize.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: ParkGap.s) { choices(stacked: false) }
                    .fixedSize(horizontal: false, vertical: true)
                rows
            }
        } else { rows }
    }

    private func swatch(_ value: UInt32, _ title: String) -> some View {
        let selected = (access.privacy?.seedColor ?? DuoBrand.seed) == value
        let color = value == DuoBrand.seed ? DuoBrand.icon : ParkAccent.color(for: value)
        return Button {
            guard !selected else { return }
            save("seedColor", value: String(value))
        } label: {
            HStack(spacing: ParkGap.s) {
                ZStack {
                    Circle().fill(color).frame(width: 32, height: 32)
                    if selected {
                        Circle().strokeBorder(color, lineWidth: 2)
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color(uiColor: .systemBackground))
                    }
                }
                .frame(width: 40, height: 40)
                .animation(reduceMotion ? nil : ParkMotion.settle, value: selected)
                if typeSize.isAccessibilitySize {
                    Text(access.tr(title)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .accessibilityLabel(access.tr(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings-accent-\(value)")
    }

    @ViewBuilder private var swatches: some View {
        swatch(DuoBrand.seed, "默认")
        ForEach(ParkAccent.presets, id: \.seed) { preset in
            swatch(preset.seed, preset.name)
        }
    }

    @ViewBuilder private var palette: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: ParkGap.s) { swatches }
        } else if #available(iOS 16, *) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { swatches }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) { swatches }
            }
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) { swatches }
        }
    }

    var body: some View {
        Section(header: SettingsHeading(access.tr("外观"))) {
            themes.padding(.vertical, ParkGap.xs)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(access.tr("主题"))
                .accessibilityIdentifier("settings-theme")
            VStack(alignment: .leading, spacing: ParkGap.s) {
                HStack {
                    Text(access.tr("强调色"))
                    Spacer(minLength: ParkGap.xs)
                    Text(access.accentName).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                }
                palette
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-accent")
            Toggle(isOn: $hapticFeedback) {
                HStack(spacing: ParkGap.m) {
                    Image(systemName: "hand.tap").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                    Text(access.tr("触感反馈")).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("settings-haptics")
        }
        .parkFeedback(.selection, trigger: feedback)
    }
}
#endif

@MainActor private struct AppleSettingsPanel: View {
    @ObservedObject var access: LibraryAccess
    let session: ProgressSession?
    let scheduledBackupFailed: Bool
    let showBack: Bool
    let back: () -> Void
    @Binding var jump: SettingsArea?
    private let allCategories = Set(appleCategoryOptions.map { $0.id })
    private var categories: Set<String> {
        guard let saved = access.privacy?.homeCategories, !saved.isEmpty else { return allCategories }
        return Set(saved)
    }
    @State private var editProxy = false
    @State private var dictionaries = false
    @State private var searchTranslationSettings=false
    @State private var shortVideoSettings = false
    @State private var runtimeLog = false
    @State private var subscriptionSettings = false
    @State private var proxy = ""
    @State private var invalidProxy = false
    #if os(macOS)
    @State private var displaySettingsFailed = false
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if os(iOS)
        ScrollViewReader { proxy in
            form
                .accentColor(access.settingsAccent)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            ForEach(SettingsArea.available(hasSession: session != nil), id: \.self) { area in
                                Button { jump = area } label: {
                                    Label(access.tr(area.rawValue), systemImage: area.symbol)
                                }
                                .accessibilityIdentifier("settings-menu-\(area)")
                            }
                        } label: {
                            Label(access.tr("目录"), systemImage: "list.bullet")
                        }
                        .accessibilityIdentifier("settings-index")
                    }
                }
                .onChange(of: jump) { area in
                    guard let area else { return }
                    jump = nil
                    withAnimation(reduceMotion ? nil : ParkMotion.settle) {
                        // Form aligns the first control, leaving its header behind the bar at .top.
                        proxy.scrollTo(area, anchor: UnitPoint(x: 0.5, y: 0.2))
                    }
                }
        }
        #else
        form
        #endif
    }

    private var form: some View {
        AppleSettingsForm {
            if showBack {
                HStack {
                    Button(access.tr("返回"), action: back)
                    Text(access.tr("应用设置")).font(.headline)
                }
            }
            #if os(iOS)
            SettingsAppearance(access: access).id(SettingsArea.appearance)
            #else
            Section(header: SettingsHeading(access.tr("外观"))) {
                Picker(access.tr("主题"), selection: Binding(get: { access.privacy?.themeMode ?? 0 }, set: { mode in
                    Task { await access.updatePreference("themeMode", json: String(mode)) }
                })) {
                    Text(access.tr("跟随系统")).tag(0); Text(access.tr("浅色")).tag(1); Text(access.tr("深色")).tag(2)
                }.pickerStyle(.menu).accessibilityIdentifier("settings-theme")
                Picker(access.tr("强调色"), selection: Binding(get: { access.privacy?.seedColor }, set: { selected in
                    if let selected { Task { await access.updatePreference("seedColor", json: String(selected)) } }
                })) {
                    if access.privacy?.seedColor == nil { Text(access.tr("跟随系统")).tag(UInt32?.none) }
                    if let saved = access.privacy?.seedColor, !ParkAccent.presets.contains(where: { $0.seed == saved }) {
                        Text(access.tr("当前")).tag(Optional(saved))
                    }
                    ForEach(ParkAccent.presets, id: \.seed) { preset in
                        Label { Text(access.tr(preset.name)) } icon: { Circle().fill(Color(parkRGB: preset.seed)).frame(width: 12,height: 12) }
                            .tag(Optional(preset.seed))
                    }
                }.pickerStyle(.menu).accessibilityIdentifier("settings-accent")
            }
            Section {
                Button(access.tr("屏幕刷新率")) {
                    guard let panel = FileManager.default.urls(for: .preferencePanesDirectory, in: .systemDomainMask).first else {
                        displaySettingsFailed = true
                        return
                    }
                    displaySettingsFailed = !NSWorkspace.shared.open(panel.appendingPathComponent("Displays.prefPane"))
                }
                if displaySettingsFailed { Text(access.tr("无法打开链接")) }
            }
            #endif
            Section(header: SettingsHeading(access.tr("隐私与安全"))) {
                Toggle(access.tr("模糊封面"), isOn: Binding(
                    get: { access.privacy?.blurCovers == true },
                    set: { value in Task { await access.updatePrivacy("blurCovers", enabled: value) } }
                ))
                Toggle(access.tr("安全屏幕"), isOn: Binding(
                    get: { access.privacy?.secureScreen == true },
                    set: { value in Task { await access.updatePrivacy("secureScreen", enabled: value) } }
                ))
                Toggle(access.tr("应用锁"), isOn: Binding(
                    get: { access.privacy?.appLock == true },
                    set: { value in Task { await access.updatePrivacy("appLock", enabled: value) } }
                ))
                if access.privacy?.appLock == true {
                    Picker(access.tr("离开多久后重新锁定"), selection: Binding(
                        get: { access.privacy?.appLockAfter ?? 0 },
                        set: { seconds in Task { await access.updatePreference("appLockAfter", json: String(seconds)) } }
                    )) {
                        Text(access.tr("立即")).tag(0)
                        Text(access.tr("1 分钟")).tag(60)
                        Text(access.tr("5 分钟")).tag(300)
                        Text(access.tr("15 分钟")).tag(900)
                    }.pickerStyle(.menu)
                }
                Toggle(access.tr("订阅通知"), isOn: Binding(
                    get: { access.privacy?.subscriptionNotifications == true },
                    set: { value in Task { await access.updatePrivacy("subscriptionNotifications", enabled: value) } }
                ))
                Toggle(access.tr("通知显示预览"), isOn: Binding(
                    get: { access.privacy?.subscriptionNotificationPreview == true },
                    set: { value in Task { await access.updatePrivacy("subscriptionNotificationPreview", enabled: value) } }
                ))
            }.id(SettingsArea.privacy)
            if session != nil {
                Section(header: SettingsHeading(access.tr("订阅与通知"))) {
                    Button(access.tr("订阅与通知设置")) { subscriptionSettings = true }
                }
            }
            Section(header: SettingsHeading(access.tr("网络"))) {
                Picker(access.tr("省流量模式"), selection: Binding(
                    get: { access.privacy?.savingMode ?? .off },
                    set: { (mode: DataSavingMode) in
                        Task { await access.updatePreference("dataSavingMode", json: "\"\(mode.rawValue)\"") }
                    })) {
                    Text(access.tr("关闭")).tag(DataSavingMode.off)
                    Text(access.tr("普通省流")).tag(DataSavingMode.standard)
                    Text(access.tr("超级省流")).tag(DataSavingMode.searchOnly)
                }.pickerStyle(.menu).disabled(access.busy)
                Button(access.tr("HTTP 代理")) {
                    proxy = access.privacy?.proxy ?? ""
                    invalidProxy = false
                    editProxy = true
                }
                let stored = access.privacy?.proxy ?? ""
                Text(stored.isEmpty ? access.tr("未设置（使用系统网络 / VPN）") :
                    ProgressSession.proxySummary(stored) ?? access.tr("代理地址格式无效，请填写主机:端口")).font(.caption)
            }.id(SettingsArea.network)
            if let session {
                AppleReaderImageSettings(session:session,tr:access.tr).id(SettingsArea.reader)
                AppleStorageSettings(session: session, tr: access.tr).id(SettingsArea.storage)
                AppleBackupSettings(session: session, tr: access.tr) { await access.load(afterRestore: true) }.id(SettingsArea.backup)
                if scheduledBackupFailed { Text(access.tr("导出失败，请重试")) }
            }
            Section(header: SettingsHeading(access.tr("语言"))) {
                Picker(access.tr("界面语言"), selection: Binding(
                    get: { access.privacy?.language.flatMap { $0 == "system" ? nil : $0 } ?? "" },
                    set: { value in
                        guard let encoded = try? JSONEncoder().encode(value) else { return }
                        Task { await access.updatePreference("language", json: String(decoding: encoded, as: UTF8.self)) }
                    }
                )) {
                    Text(access.tr("跟随系统")).tag("")
                    Text("简体中文").tag("zh-Hans")
                    Text("繁體中文").tag("zh-Hant")
                    Text("English").tag("en")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                    Text("Español").tag("es")
                    Text("Русский").tag("ru")
                    Text("العربية").tag("ar")
                }.pickerStyle(.menu).accessibilityIdentifier("settings-language")
            }.id(SettingsArea.language)
            if session != nil, InstalledSources.library != nil {
                Section(header: SettingsHeading(access.tr("内容翻译"))) {
                    Button(access.tr("目标语言")){searchTranslationSettings=true}
                    Toggle(access.tr("自动翻译可见内容"), isOn: Binding(get: { access.privacy?.autoTranslateContent == true }, set: { active in
                        Task { await access.updatePreference("autoTranslateContent", json: String(active)) }
                    }))
                    Text(access.tr("翻译时，所选标题、简介、标签、评论、正文、字幕、弹幕及搜索词会发送给 Google 翻译。已命中当前语言词包的内容不发送；账号凭据、Cookie 和阅读记录不作为翻译数据发送。")).font(.caption)
                }.id(SettingsArea.translation)
                Section(header: SettingsHeading(access.tr("官方标签翻译包"))) {
                    Button(access.tr("翻译包管理")) { dictionaries = true }
                }
                Section(header: SettingsHeading(access.tr("短视频"))) {
                    Button(access.tr("短视频设置")) { shortVideoSettings = true }
                }
            }
            if session != nil {
                Section(header: SettingsHeading(access.tr("关于"))) {
                    Button(access.tr("运行日志")) { runtimeLog = true }.accessibilityIdentifier("settings-runtime-log")
                }
            }
            Section(header: SettingsHeading(access.tr("首页兴趣"))) {
                ForEach(appleCategoryOptions) { option in
                    Toggle(access.tr(option.label), isOn: Binding(
                        get: { categories.contains(option.id) },
                        set: { enabled in
                            var selected = categories
                            if enabled { selected.insert(option.id) }
                            else { selected.remove(option.id) }
                            guard !selected.isEmpty,
                                  let data = try? JSONEncoder().encode(selected == allCategories ? [] : selected.sorted()) else { return }
                            Task { await access.updatePreference("homeCategories", json: String(decoding: data, as: UTF8.self)) }
                        }
                    )).disabled(categories.count == 1 && categories.contains(option.id))
                }
            }.id(SettingsArea.interests)
            if access.failed { Text(access.tr("保存失败，请重试")) }
        }
        .disabled(access.busy)
        .sheet(isPresented: $subscriptionSettings) {
            if let session {
                SubscriptionPage(session: session, locale: access.locale, incognito: access.privacy?.incognito == true,
                    tr: access.tr, back: { subscriptionSettings = false }, fromSettings: true)
                .parkEdgeNavigation()
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 390)
                #endif
            }
        }
        .sheet(isPresented:$searchTranslationSettings){
          if let session{SearchTranslationPanel(session:session,library:nil,original:nil,tr:access.tr,close:{searchTranslationSettings=false},accepted:{_ in})}
        }
        .sheet(isPresented: $dictionaries) {
            if let session, let library = InstalledSources.library {
                AppleTagPacks(session: session, library: library, initialLocale: access.locale, tr: access.tr)
            }
        }
        .sheet(isPresented: $shortVideoSettings) {
            if let session { ShortVideoSettings(session: session, tr: access.tr, close: { shortVideoSettings = false }) }
        }
        .sheet(isPresented: $runtimeLog) {
            if let session { AppleRuntimeLogPage(session: session, tr: access.tr) }
        }
        .sheet(isPresented: $editProxy) {
            VStack(alignment: .leading, spacing: 12) {
                Text(access.tr("HTTP 代理")).font(.headline)
                TextField(access.tr("填写代理主机:端口，留空表示不使用"), text: $proxy)
                    .accessibilityIdentifier("proxy-address")
                    .textFieldStyle(.roundedBorder).onChange(of: proxy) { _ in invalidProxy = false }
                if invalidProxy { Text(access.tr("代理地址格式无效，请填写主机:端口")) }
                if access.failed { Text(access.tr("保存失败，请重试")) }
                HStack {
                    Button(access.tr("取消")) { editProxy = false }
                    Button(access.tr("保存")) {
                        let value = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard value.isEmpty || ProgressSession.proxySummary(value) != nil else { invalidProxy = true; return }
                        Task {
                            guard let encoded = try? JSONEncoder().encode(value) else { return }
                            await access.updatePreference("proxy", json: String(decoding: encoded, as: UTF8.self))
                            if !access.failed { editProxy = false }
                        }
                    }
                }
            }.padding().disabled(access.busy).interactiveDismissDisabled(access.busy)
        }
    }
}

@MainActor private struct AppleOnboardingPanel: View {
    @ObservedObject var access: LibraryAccess
    @State private var categories = Set(appleCategoryOptions.map { $0.id })

    private func complete(_ selected: Set<String>) {
        Task { await access.finishOnboarding(categories: selected, secureScreen: access.privacy?.secureScreen == true,
                                             blurCovers: access.privacy?.blurCovers == true) }
    }

    private var finish: some View {
        Button(access.tr("完成设置")) {
            complete(categories.count == appleCategoryOptions.count ? [] : categories)
        }.disabled(access.busy || categories.isEmpty)
    }

    private var skip: some View {
        Button(access.tr("跳过")) { complete([]) }.disabled(access.busy)
    }

    var body: some View {
        AppleSettingsForm {
            Text(access.tr("首次使用设置")).font(.title2)
            Text(access.tr("选择首页内容范围，并设置隐私保护选项。之后仍可在我的页面调整。"))
                .foregroundColor(.secondary)
            Section(header: Text(access.tr("隐私"))) {
                Toggle(access.tr("模糊封面"), isOn: Binding(get: { access.privacy?.blurCovers == true },
                    set: { value in Task { await access.updatePrivacy("blurCovers", enabled: value) } }))
                Toggle(access.tr("安全屏幕"), isOn: Binding(get: { access.privacy?.secureScreen == true },
                    set: { value in Task { await access.updatePrivacy("secureScreen", enabled: value) } }))
                Toggle(access.tr("应用锁"), isOn: Binding(
                    get: { access.privacy?.appLock == true },
                    set: { value in Task { await access.updatePrivacy("appLock", enabled: value) } }
                ))
            }
            Section(header: Text(access.tr("首页兴趣"))) {
                ForEach(appleCategoryOptions) { option in
                    Toggle(access.tr(option.label), isOn: Binding(
                        get: { categories.contains(option.id) },
                        set: { enabled in
                            if enabled { categories.insert(option.id) }
                            else { categories.remove(option.id) }
                        }
                    ))
                }
            }
            if access.failed { Text(access.tr("保存失败，请重试")) }
            #if !os(macOS)
            skip
            finish
            #endif
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                HStack { Spacer(); skip; finish.keyboardShortcut(.defaultAction) }.padding()
            }.background(.regularMaterial)
        }
        #endif
        .disabled(access.busy)
        .onAppear {
            if let saved = access.privacy?.homeCategories, !saved.isEmpty { categories = Set(saved) }
        }
    }
}
