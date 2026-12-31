import ParkCore
import SwiftUI

@MainActor struct HistoryRowMenu: ViewModifier {
    let enabled: Bool
    let work: LibraryWork
    let session: ProgressSession?
    let offersInteractions: Bool
    let tr: (String) -> String
    let detail: () -> Void
    @State private var removing = false
    @State private var categories = false
    @State private var authors = false
    @State private var interactions = false
    @State private var failed = false
    @State private var busy = false
    @ViewBuilder func body(content: Content) -> some View {
        if enabled, let session {
            content.contextMenu {
                Button(tr("详情"), action: detail)
                if offersInteractions { Button(tr("原站互动")) { interactions = true } }
                Button(tr(work.favorite ? "取消应用内收藏" : "应用内收藏")) {
                    run { try await session.setStoredFavorite(work, enabled: !work.favorite) }
                }
                if work.favorite { Button(tr("设置分类")) { categories = true } }
                Button(tr("屏蔽作品")) { run { try await session.blockHistoryWork(work) } }
                Button(tr("屏蔽作者")) { authors = true }
                Button(tr("移除记录"), role: .destructive) { removing = true }
            }.disabled(busy)
            .alert(tr("移除记录"), isPresented: $removing) {
                Button(tr("取消"), role: .cancel) {}
                Button(tr("移除记录"), role: .destructive) { run { try await session.removeHistory([work]) } }
            } message: { Text(work.title + "\n" + tr("从继续阅读与历史中移除，章节的已读状态会保留。")) }
            .alert(tr("操作失败，请重试"), isPresented: $failed) { Button(tr("确定")) {} }
            .sheet(isPresented: $categories) { DownloadCategorySheet(work: work, session: session, tr: tr, favoriteOnly: true) }
            .sheet(isPresented: $authors) { HistoryAuthors(work: work,session: session,tr: tr) }
            .sheet(isPresented: $interactions) {
                if let library = InstalledSources.library { HistorySiteInteractions(work: work,session: session,library: library,tr: tr) }
            }
        } else { content }
    }
    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { failed = true }
        }
    }
}

@MainActor private struct HistoryAuthors: View {
    let work: LibraryWork
    let session: ProgressSession
    let tr: (String)->String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var prompt = SitePrompt()
    @State private var authors: [String]?
    @State private var chosen: String?
    @State private var failed = false
    @State private var busy = false
    @State private var revision = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("屏蔽作者")).font(.headline)
            Text(work.title)
            if let authors {
                if authors.isEmpty { Text(tr("本站未提供作者信息")) }
                else {
                    Picker(tr("作者"), selection: $chosen) {
                        ForEach(authors,id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
            } else if !failed { ProgressView() }
            if failed { Button(tr("操作失败，请重试")) { revision += 1 } }
            HStack {
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(tr("确定")) {
                    guard let chosen else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await session.blockHistoryWork(work, author: chosen); dismiss() } catch { failed = true }
                    }
                }.keyboardShortcut(.defaultAction).disabled(chosen == nil)
            }
        }.padding().disabled(busy).interactiveDismissDisabled(busy)
        .task(id: revision) {
            failed = false
            do {
                var values = try await session.storedAuthors(work)
                if values.isEmpty, let library = InstalledSources.library,
                   let site = try await session.installedSites(library).first(where: { $0.key == work.source }), site.detail {
                    let item = try await prompt.perform { try await session.siteDetail(library,site:work.source,id:work.workId,confirmation:$0) }
                    values = item.authors ?? []
                }
                try Task.checkCancellation()
                var seen = Set<String>()
                authors = values.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
                chosen = authors?.first
            } catch { if !Task.isCancelled { failed = true } }
        }.siteConfirmation(prompt,tr:tr)
    }
}

@MainActor struct HistorySiteInteractions: View {
    let work: LibraryWork
    let session: ProgressSession
    let library: SourceLibrary
    let tr: (String)->String
    @Environment(\.dismiss) private var dismiss
    @State private var interactions: [ProgressSession.Interaction]?
    @State private var error: String?
    @State private var busy = false
    @State private var rating = 3.0
    @State private var target: InstalledSite?
    @State private var folders: [ProgressSession.SiteFolder] = []
    @State private var choosing = false
    @State private var folderError = false
    @State private var reload = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("原站互动")).font(.headline); Text(work.title)
            if let interactions {
                ForEach(interactions) { item in
                    if item.type == "rating" {
                        Stepper(value:$rating,in:0.5...5,step:0.5) { Text(tr("原站评分") + " · " + String(rating)) }
                        Button(tr("原站评分")) { update(.rating(stars: rating)) }
                    } else if item.type == "favorite", let target {
                        Button { choosing = true } label: {
                            Label(tr("原站收藏"), systemImage: item.value == .flag(true) ? "heart.fill" : "heart")
                        }
                            .confirmationDialog(tr("选择原站收藏夹"), isPresented: $choosing, titleVisibility: .visible) {
                                ForEach(folders) { folder in
                                    Button(folder.name) { update(.favoriteIn(folder: folder.id)) }
                                }
                                if item.value == .flag(true) && item.canUnset != false {
                                    Button(tr("取消原站收藏"), role: .destructive) { update(.favorite(enabled: false)) }
                                }
                                Button(tr("取消"), role: .cancel) {}
                            }
                            .task(id: reload) {
                                folderError = false
                                do {
                                    let response = try await session.siteFavoriteFolders(library, site: target)
                                    try Task.checkCancellation()
                                    folders = response
                                    folderError = response.isEmpty
                                } catch { if !Task.isCancelled { folderError = true } }
                            }
                            .disabled(folders.isEmpty && (item.value != .flag(true) || item.canUnset == false))
                        if folderError {
                            Button(tr("操作失败，请重试")) { reload += 1 }
                        } else if folders.isEmpty { ProgressView() }
                    } else {
                        let active = item.value == .flag(true)
                        Toggle(tr(item.type == "like" ? "原站点赞" : "原站收藏"), isOn: Binding(get: { active },set: { on in
                            update(item.type == "like" ? .like(enabled:on) : .favorite(enabled:on))
                        })).disabled(active && item.canUnset == false)
                    }
                }
            } else if error == nil { ProgressView() }
            if let error {
                Text(tr(error))
                if error != "本站未提供原站互动" { Button(tr("重试")) { reload += 1 } }
            }
            Button(tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding().disabled(busy).interactiveDismissDisabled(busy)
        .task(id: reload) { await perform(nil) }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteAccountChanged)) { event in
            if event.object as? String == work.source { dismiss() }
        }
    }
    private func update(_ change: SitePreference) { guard !busy else { return }; Task { await perform(change) } }
    private func perform(_ change: SitePreference?) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            if change == nil {
                let sites = try await session.installedSites(library)
                target = sites.first { $0.key == work.source && $0.favoriteTarget }
            }
            let next = try await session.siteInteractions(library,work:work,change:change)
            try Task.checkCancellation()
            interactions = next
            if case .number(let value) = next.first(where: { $0.type == "rating" })?.value { rating = NSDecimalNumber(decimal:value).doubleValue }
        } catch SourceFailure.Unsupported { self.error = "本站未提供原站互动" }
        catch SourceFailure.LoginRequired {
            folders = []
            interactions = nil
            self.error = "登录后可使用原站收藏"
        }
        catch { if !Task.isCancelled { self.error = "操作失败，请重试" } }
    }
}

@MainActor struct SiteFavoritesEntry: View {
    let session: ProgressSession
    let library: SourceLibrary
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    @State private var sites: [InstalledSite] = []
    @State private var selected: InstalledSite?
    @State private var revision = 0
    @State private var failed = false
    @State private var loaded = false

    var body: some View {
        Group {
            if failed {
                Button(tr("站点加载失败，请重试")) { revision += 1 }
            } else if !loaded {
                ProgressView()
            } else if !sites.isEmpty {
                Menu(tr("站点收藏")) {
                    ForEach(sites) { site in
                        Button(site.name ?? site.key) { selected = site }
                    }
                }
            } else { EmptyView() }
        }
        .sheet(item: $selected) { site in
            SiteFavoritesSheet(session: session, library: library, site: site,
                               locale: locale, incognito: incognito, tr: tr)
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkHomeSiteVisibilityChanged)) { _ in
            selected = nil
            revision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteOrderChanged)) { _ in
            selected = nil
            revision += 1
        }
        .task(id: revision) {
            do {
                let result = try await session.installedSites(library)
                try Task.checkCancellation()
                sites = result.filter { $0.favorites && $0.detail }
                failed = false
                loaded = true
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

@MainActor private struct SiteFavoritesSheet: View {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [ProgressSession.SiteFolder] = []
    @State private var folder: String?
    @State private var items: [SiteWork] = []
    @State private var selected: SiteWork?
    @State private var page = 0
    @State private var cursor: String?
    @State private var next = false
    @State private var revision = 0
    @State private var append = false
    @State private var loading = true
    @State private var error: String?
    @State private var login = false
    @StateObject private var translationPage = TranslationPage()

    var body: some View {
        VStack {
            HStack {
                ParkBackButton(tr("返回")) { dismiss() }
                Text(site.name ?? site.key).font(.headline)
                Spacer()
                Button { request() } label: { Label(tr("刷新"), systemImage: "arrow.clockwise") }
                    .disabled(loading)
            }.padding(.horizontal)
            List {
                Picker(tr("站点收藏"), selection: $folder) {
                    Text(tr("全部收藏")).tag(String?.none)
                    ForEach(folders) { Text($0.name).tag(Optional($0.id)) }
                }.pickerStyle(.menu).disabled(folders.isEmpty)
                ForEach(items) { item in
                    Button { selected = item } label: {
                        RemoteText(original: item.title, dictionary: nil, session: session, library: library,
                                   locale: locale, page: translationPage)
                    }
                }
                if loading {
                    ProgressView()
                } else if let error {
                    Text(tr(error))
                    if error == "登录后可使用原站收藏" {
                        Button(tr("去登录")) { login = true }
                    }
                    Button(tr("重试")) { request(append: append) }
                } else if next {
                    Button(tr("加载更多")) { request(append: true) }
                } else if items.isEmpty { Text(tr("暂无内容")) }
            }
        }
        .parkBackPresentation()
        .onChange(of: folder) { _ in
            clearPage()
            request()
        }
        .sheet(item: $selected) { work in
            SiteDetails(session: session, library: library, site: site, workId: work.id, preview: work,
                        locale: locale, incognito: incognito, tr: tr, close: { selected = nil })
                .parkBackPresentation()
        }
        .sheet(isPresented: $login) {
            SiteSettingsPage(session: session, library: library, site: site, locale: locale,
                             tr: tr, signedIn: { login = false })
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkSiteAccountChanged)) { event in
            guard event.object as? String == site.key else { return }
            selected = nil
            folders = []
            folder = nil
            clearPage()
            request()
        }
        .task(id: revision) { await load() }
    }

    private func clearPage() {
        items = []
        page = 0
        next = false
        cursor = nil
    }

    private func request(append: Bool = false) {
        self.append = append
        loading = true
        error = nil
        revision += 1
    }

    private func load() async {
        let epoch = revision
        let number = append ? page + 1 : 1
        let current = folder
        defer { if epoch == revision { loading = false } }
        do {
            if !append {
                let result = try await session.siteFavoriteFolders(library, site: site)
                guard epoch == revision, !Task.isCancelled else { return }
                folders = result
                if let current, !result.contains(where: { $0.id == current }) {
                    folder = nil
                    return
                }
            }
            let result = try await session.siteFavorites(library, site: site, folder: current,
                                                        page: number, cursor: append ? cursor : nil)
            guard epoch == revision, !Task.isCancelled else { return }
            var merged = append ? items : []
            var seen = Set(merged.map(\.id))
            merged.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
            items = merged
            cursor = result.cursor
            next = result.hasNext
            page = number
        } catch {
            guard epoch == revision, !Task.isCancelled else { return }
            if case SourceFailure.LoginRequired = error { self.error = "登录后可使用原站收藏" }
            else { self.error = "站点加载失败，请重试" }
        }
    }
}

enum HistoryVisible {
    static func filter(_ works: [LibraryWork], source: String?, query: String) -> [LibraryWork] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return works.filter { (source == nil || $0.source == source) && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)) }
    }
    static func all(_ ids: Set<LibraryWorkID>, selected: Set<LibraryWorkID>) -> Bool {
        !ids.isEmpty && ids.isSubset(of: selected)
    }
    static func toggleAll(_ ids: Set<LibraryWorkID>, selected: Set<LibraryWorkID>) -> Set<LibraryWorkID> {
        all(ids, selected: selected) ? [] : ids
    }
}

@MainActor struct HistoryShelf: View {
    enum Scope: Hashable, Identifiable {
        case all, domain(String)
        var id: Self { self }
    }
    let session: ProgressSession
    let locale: String
    let incognito: Bool
    let tr: (String) -> String
    let resume: (LibraryWork, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var works = [LibraryWork]()
    @State private var positions = [LibraryWorkID: WorkCardHistory]()
    @State private var sourceNames = [String: String]()
    @State private var catalogLoaded = false
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var scope: Scope
    @State private var source: String?
    @State private var sourceDomains = [String: String]()
    @State private var query = ""
    #if os(iOS)
    @State private var searchPresented = false
    @FocusState private var searchFocused: Bool
    #endif
    @State private var grid = false
    @State private var loading = true
    @State private var failed = false
    @State private var busy = false
    @State private var selecting = false
    @State private var selected = Set<LibraryWorkID>()
    @State private var selectionChanges = 0
    @State private var target: LibraryWork?
    @State private var removal = [LibraryWork]()
    @State private var confirming = false
    @State private var revision = 0

    init(session: ProgressSession, locale: String, incognito: Bool, tr: @escaping (String) -> String,
         scope: Scope = .all, resume: @escaping (LibraryWork, String) -> Void) {
        self.session = session
        self.locale = locale
        self.incognito = incognito
        self.tr = tr
        self._scope = State(initialValue: scope)
        self.resume = resume
    }

    private func domain(_ work: LibraryWork) -> String? {
        sourceDomains[work.source] ?? appleCategoryOptions.first(where: { $0.id == work.contentDomain })?.id
    }

    private var domainWorks: [LibraryWork] {
        guard case .domain(let id) = scope else { return works }
        return works.filter { domain($0) == id }
    }

    private var visible: [LibraryWork] {
        if source == nil && query.isEmpty { return domainWorks }
        return HistoryVisible.filter(domainWorks, source: source, query: query)
    }

    private func clearSelection() {
        selected.removeAll()
        selecting = false
    }

    private func mark(_ work: LibraryWork) {
        selecting = true
        if !selected.insert(work.libraryID).inserted { selected.remove(work.libraryID) }
        selectionChanges += 1
    }

    private func propose(_ rows: [LibraryWork]) {
        guard !rows.isEmpty else { return }
        removal = rows
        confirming = true
    }

    private func changeLayout() {
        guard !busy else { return }
        let next = !grid
        busy = true
        Task {
            defer { busy = false }
            do {
                try await session.setHistoryGrid(next)
                grid = next
            } catch { failed = true }
        }
    }

    private var scopePicker: some View {
        Picker(tr("内容范围"), selection: $scope) {
            Text(tr("全部")).tag(Scope.all)
            ForEach(appleCategoryOptions.filter { option in
                scope == .domain(option.id) || works.contains { domain($0) == option.id }
            }) { option in
                Text(tr(option.label)).tag(Scope.domain(option.id))
            }
        }
    }

    private var sitePicker: some View {
        Picker(tr("站点"), selection: $source) {
            Text(tr("全部")).tag(String?.none)
            ForEach(Array(Set(domainWorks.map(\.source))).sorted(), id: \.self) { key in
                Text(sourceNames[key] ?? key).tag(Optional(key))
            }
        }
    }

    private func selectAll(_ ids: Set<LibraryWorkID>) -> some View {
        let complete = HistoryVisible.all(ids, selected: selected)
        return Button(tr(complete ? "取消全选" : "全选")) {
            selected = HistoryVisible.toggleAll(ids, selected: selected)
            selectionChanges += 1
        }
        .disabled(ids.isEmpty)
        .accessibilityIdentifier("history-select-all")
    }

    private func options(_ results: [LibraryWork]) -> some View {
        Menu {
            Button { selecting = true } label: {
                Label(tr("批量选择"), systemImage: "checkmark.circle")
            }
            .disabled(results.isEmpty)
            .accessibilityIdentifier("history-select")
            #if os(macOS)
            layoutButton
            #endif
            Divider()
            Button(role: .destructive) { propose(results) } label: {
                Label(clearTitle(results.count), systemImage: "trash")
            }
            .disabled(results.isEmpty)
            .accessibilityIdentifier("history-clear")
        } label: {
            Label(tr("更多"), systemImage: "ellipsis")
        }
        .accessibilityIdentifier("history-more")
    }

    private var layoutButton: some View {
        Button(action: changeLayout) {
            Label(tr(grid ? "切换为列表" : "切换为网格"), systemImage: grid ? "list.bullet" : "square.grid.2x2")
        }
        .accessibilityIdentifier("history-layout")
    }

    private var filtering: Bool {
        scope != .all || source != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func clearTitle(_ count: Int) -> String {
        filtering ? tr("移除 {value0} 项").replacingOccurrences(of: "{value0}", with: count.formatted()) : tr("清空历史")
    }

    private func detail(_ work: LibraryWork) -> some View {
        StoredSiteDetails(session: session, source: work.source, workId: work.workId, title: work.title,
                          locale: locale, incognito: incognito, tr: tr, back: { target = nil })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    private func loadCatalogIfNeeded() async throws {
        guard !catalogLoaded, let library = InstalledSources.library,
              let sites = try? await session.installedSites(library) else { return }
        try Task.checkCancellation()
        var domains = [String: String]()
        var names = [String: String]()
        for site in sites {
            domains[site.key] = site.category
            if let name = site.name, !name.isEmpty { names[site.key] = name }
        }
        sourceDomains = domains
        sourceNames = names
        catalogLoaded = true
    }

    private func leaveHistory() {
        if selecting { clearSelection() } else { dismiss() }
    }

    var body: some View {
        let results = visible
        Group {
            #if os(iOS)
            NavigationView {
                historyBrowser(results)
                    .parkEdgeBack(enabled: target == nil, perform: leaveHistory)
                    .navigationTitle(tr("浏览历史"))
                    .navigationBarTitleDisplayMode(.inline)
                    .historySearch(query: $query, title: tr("搜索历史"), presented: $searchPresented, focus: $searchFocused)
                    .onChange(of: selecting) { active in
                        if active { searchFocused = false }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(action: leaveHistory) {
                                Label(tr(selecting ? "取消选择" : "关闭"), systemImage: "xmark")
                            }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("history-close")
                        }
                        ToolbarItemGroup(placement: .navigationBarTrailing) {
                            if selecting { selectAll(Set(results.map(\.libraryID))) }
                            else { layoutButton; options(results) }
                        }
                    }
                    .background {
                        NavigationLink(isActive: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                            if let target {
                                if #available(iOS 27.1, *) { detail(target).parkBackHost() }
                                else { detail(target).navigationBarHidden(true).parkEdgeNavigation() }
                            }
                        } label: { EmptyView() }
                        .hidden()
                    }
            }
            .navigationViewStyle(.stack)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selecting { selectionBar(results) }
            }
            .ignoresSafeArea(.keyboard, edges: selectionKeyboardEdges)
            .parkFeedback(.selection, trigger: selectionChanges)
            #else
            if let target { detail(target) }
            else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button(tr("返回")) { if selecting { clearSelection() } else { dismiss() } }.keyboardShortcut(.cancelAction)
                        Text(tr("浏览历史")).font(.headline)
                        Spacer()
                        if selecting {
                            selectAll(Set(results.map(\.libraryID)))
                            Button(tr("取消选择"), action: clearSelection)
                            Button(tr("删除"), role: .destructive) {
                                propose(results.filter { selected.contains($0.libraryID) })
                            }.disabled(selected.isEmpty)
                        } else { options(results) }
                    }
                    scopePicker.pickerStyle(.menu)
                    sitePicker.pickerStyle(.menu)
                    TextField(tr("搜索历史"), text: $query).textFieldStyle(.roundedBorder)
                    if failed { Button(tr("操作失败，请重试")) { revision += 1 } }
                    if loading { ProgressView() }
                    else if results.isEmpty { Text(tr("没有匹配的记录")).foregroundColor(.secondary); Spacer() }
                    else if grid {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 14) {
                                ForEach(results, id: \.libraryID) { work in row(work) }
                            }
                        }
                    } else {
                        List(results, id: \.libraryID) { work in row(work) }
                    }
                }.padding()
            }
            #endif
        }
        .onChange(of: scope) { _ in source = nil; clearSelection() }
        .onChange(of: source) { _ in clearSelection() }
        .onChange(of: query) { _ in clearSelection() }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 560, minHeight: 320, idealHeight: 440)
        #endif
        .disabled(busy)
        .interactiveDismissDisabled(selecting || busy || target != nil)
        .onReceive(NotificationCenter.default.publisher(for: .parkHistoryChanged)) { _ in revision += 1 }
        .task(id: revision) {
            do {
                let rows = try await session.libraryWorks().filter { $0.historyMs != nil }
                let savedPositions = try await session.workCardHistoryByWork()
                let layout = try await session.historyGrid()
                // A domain-specific entry needs the site mapping. All-history can render from local data first.
                if scope != .all { try await loadCatalogIfNeeded() }
                try Task.checkCancellation()
                works = rows
                positions = savedPositions
                grid = layout
                failed = false
                loading = false
                selected.formIntersection(visible.map(\.libraryID))
                if !rows.isEmpty && scope == .all {
                    try await loadCatalogIfNeeded()
                    selected.formIntersection(visible.map(\.libraryID))
                }
            } catch { if !Task.isCancelled { failed = true } }
            if !Task.isCancelled { loading = false }
        }
        .alert(tr("移除 {value0} 项？").replacingOccurrences(of: "{value0}", with: removal.count.formatted()),
               isPresented: $confirming) {
            Button(tr("取消"), role: .cancel) { removal.removeAll() }
            Button(tr("删除"), role: .destructive) {
                let snapshot = removal
                busy = true
                Task {
                    defer { busy = false; removal.removeAll() }
                    do { try await session.removeHistory(snapshot); clearSelection() }
                    catch { failed = true }
                }
            }
        } message: {
            let titles = removal.prefix(3).map(\.title).joined(separator: "\n")
            Text(titles + (removal.count > 3 ? "\n…" : "") + "\n\n" + tr("从继续阅读与历史中移除，章节的已读状态会保留。"))
        }
    }

    #if os(macOS)
    private func row(_ work: LibraryWork) -> some View {
        let chapter = ProgressSession.historyResumeChapter(work, positions[work.libraryID]?.history)
        return HStack {
            Button {
                if selecting { mark(work) }
                else if (grid || work.source == "tavern-session"), let chapter { resume(work, chapter) }
                else { target = work }
            } label: {
              HStack {
                if selecting { Image(systemName: selected.contains(work.libraryID) ? "checkmark.circle.fill" : "circle") }
                VStack(alignment: .leading) {
                    Text(work.title)
                    Text(work.source).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
              }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(work.title))
            .accessibilityAddTraits(selected.contains(work.libraryID) ? [.isSelected] : [])
            if !grid && !selecting, let chapter {
                Button { resume(work, chapter) } label: { Image(systemName: "play.circle") }
                    .buttonStyle(.borderless).accessibilityLabel(Text(tr("继续")))
            }
        }
        .contextMenu {
            Button(tr("批量选择")) { mark(work) }
            if !selecting && work.source != "tavern-session" { Button(tr("详情")) { target = work } }
        }
    }
    #endif
}

#if os(iOS)
private extension View {
    @ViewBuilder func historySearch(query: Binding<String>, title: String, presented: Binding<Bool>,
                                    focus: FocusState<Bool>.Binding) -> some View {
        // Search must not hide selection or removal commands for the filtered results.
        if #available(iOS 17.1, *) {
            let search = searchable(text: query, isPresented: presented, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: Text(title))
                .searchPresentationToolbarBehavior(.avoidHidingContent)
            if #available(iOS 18, *) { search.searchFocused(focus) }
            else { search }
        } else {
            safeAreaInset(edge: .top) {
                TextField(title, text: query).textFieldStyle(.roundedBorder).submitLabel(.search)
                    .focused(focus)
                    .padding(.horizontal, ParkGap.page).padding(.vertical, ParkGap.s)
                    .background(.regularMaterial)
            }
        }
    }

    @ViewBuilder func historyListMargins() -> some View {
        if #available(iOS 17, *) { contentMargins(.top, ParkGap.s, for: .scrollContent) }
        else { self }
    }
}

private struct HistoryDay: Identifiable {
    let id: Date
    var rows: [LibraryWork]

    // libraryWorks returns newest first. Keep its stable order within each local calendar day.
    static func group(_ results: [LibraryWork], calendar: Calendar) -> [Self] {
        var groups = [Self]()
        var interval: DateInterval?
        for work in results {
            guard let time = work.historyMs else { continue }
            let date = Date(timeIntervalSince1970: Double(time) / 1000)
            if interval.map({ date < $0.start || date >= $0.end }) ?? true {
                interval = calendar.dateInterval(of: .day, for: date)
                groups.append(Self(id: interval?.start ?? date, rows: []))
            }
            groups[groups.count - 1].rows.append(work)
        }
        return groups
    }
}

private extension HistoryShelf {
    // After folding, the dismissed search keyboard can leave its old inset behind.
    // Keep normal keyboard avoidance on systems without search focus control.
    var selectionKeyboardEdges: Edge.Set {
        if #available(iOS 18, *), selecting && !searchFocused { return .bottom }
        return []
    }

    var scopeTitle: String {
        if case .domain(let name) = scope, let option = appleCategoryOptions.first(where: { $0.id == name }) {
            return tr(option.label)
        }
        return tr("内容范围")
    }

    func filterMenu<Content: View>(_ title: String, symbol: String, active: Bool,
                                   @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            HStack(spacing: ParkGap.xs) {
                Image(systemName: symbol).dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down").font(.caption2.bold())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color(uiColor: .label))
            .padding(.horizontal, ParkGap.m)
            .padding(.vertical, ParkGap.xs)
            .frame(minHeight: 34)
            .background(active ? Color.accentColor.opacity(0.15) : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .tint(Color(uiColor: .label))
    }

    @ViewBuilder var filterOptions: some View {
        filterMenu(scopeTitle, symbol: "square.stack", active: scope != .all) { scopePicker }
            .accessibilityIdentifier("history-scope")
        filterMenu(source.map { sourceNames[$0] ?? $0 } ?? tr("站点"), symbol: "globe", active: source != nil) { sitePicker }
            .accessibilityIdentifier("history-source")
    }

    var filters: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ParkGap.xs) { filterOptions }
            } else {
                HStack(spacing: ParkGap.s) { filterOptions }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func heading(_ date: Date) -> some View {
        let title: String
        if calendar.isDateInToday(date) { title = tr("今天") }
        else if calendar.isDateInYesterday(date) { title = tr("昨天") }
        else { title = date.formatted(.dateTime.year().month().day().locale(Locale(identifier: locale))) }
        return Text(title).font(.title3.bold()).textCase(nil).foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }

    func historyBrowser(_ results: [LibraryWork]) -> some View {
        let days = HistoryDay.group(results, calendar: calendar)
        return VStack(spacing: 0) {
            if failed {
                Button(tr("操作失败，请重试")) { revision += 1 }
                    .frame(minHeight: 44)
            }
            if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if days.isEmpty {
                ScrollView {
                    filters
                    if !failed {
                        ParkEmptyState(icon: filtering ? "magnifyingglass" : "clock",
                                       title: tr(filtering ? "没有匹配的记录" : "没有继续阅读的作品"),
                                       detail: filtering ? tr("换个关键词或筛选条件试试") : nil,
                                       actionTitle: filtering ? tr("重置") : nil) {
                            searchPresented = false
                            searchFocused = false
                            scope = .all; source = nil; query = ""
                        }
                        .padding(.top, ParkGap.xxl)
                    }
                }.padding(.horizontal, ParkGap.page)
            } else if grid {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ParkGap.m) {
                        filters
                        ForEach(days) { day in
                            heading(day.id)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 280 : 160),
                                                         spacing: ParkGap.m, alignment: .topLeading)], spacing: ParkGap.m) {
                                ForEach(day.rows, id: \.libraryID) { work in historyRow(work) }
                            }
                        }
                    }.padding(.horizontal, ParkGap.page).padding(.bottom)
                }
            } else {
                List {
                    filters.listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                    ForEach(days) { day in
                        Section {
                            ForEach(day.rows, id: \.libraryID) { work in
                                historyRow(work)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        if !selecting {
                                            Button(role: .destructive) { propose([work]) } label: {
                                                Label(tr("移除记录"), systemImage: "trash")
                                            }
                                            .accessibilityIdentifier("history-remove")
                                        }
                                    }
                            }
                        } header: { heading(day.id) }
                    }
                }
                .listStyle(.insetGrouped)
                .historyListMargins()
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    func selectionBar(_ results: [LibraryWork]) -> some View {
        HStack(spacing: ParkGap.s) {
            ParkSelectionCount(count: selected.count, tr: tr)
                .accessibilityIdentifier("history-count")
            Spacer(minLength: 0)
            Button(role: .destructive) { propose(results.filter { selected.contains($0.libraryID) }) } label: {
                Label(tr("删除"), systemImage: "trash")
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            }
            .disabled(selected.isEmpty)
            .accessibilityIdentifier("history-delete")
        }
        .padding(.horizontal, ParkGap.page).padding(.vertical, ParkGap.xs)
        .background(.regularMaterial)
    }

    func historyRow(_ work: LibraryWork) -> some View {
        let saved = positions[work.libraryID]
        let chapter = ProgressSession.historyResumeChapter(work, saved?.history)
        let chosen = selected.contains(work.libraryID)
        let direct = (grid || work.source == "tavern-session") && chapter != nil
        let item = HistoryItem(work: work, site: sourceNames[work.source] ?? work.source,
                               saved: chapter == nil ? nil : saved, tr: tr, grid: grid,
                               selection: selecting ? chosen : nil)
        return HStack(spacing: ParkGap.s) {
            Button {
                if selecting { mark(work) }
                else if direct, let chapter { resume(work, chapter) }
                else { target = work }
            } label: { item.contentShape(Rectangle()) }
            .buttonStyle(ParkPressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityHint(selecting ? "" : tr(direct ? "继续" : "详情"))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("history-item")
            if !grid && !selecting, let chapter {
                Button { resume(work, chapter) } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.title).foregroundStyle(Color.accentColor)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(ParkPressStyle())
                .accessibilityLabel(tr("继续") + " " + work.title)
                .accessibilityIdentifier("history-resume")
            }
        }
        .contextMenu {
            Button { mark(work) } label: { Label(tr("批量选择"), systemImage: "checkmark.circle") }
            if !selecting {
                if work.source != "tavern-session" {
                    Button { target = work } label: { Label(tr("详情"), systemImage: "info.circle") }
                }
                Button(role: .destructive) { propose([work]) } label: {
                    Label(tr("移除记录"), systemImage: "trash")
                }
            }
        }
    }
}

private struct HistoryItem: View {
    let work: LibraryWork
    let site: String
    let saved: WorkCardHistory?
    let tr: (String) -> String
    let grid: Bool
    let selection: Bool?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var media: HistoryMedia { HistoryMedia(work: work, saved: saved, scheme: scheme) }

    @ViewBuilder private var timestamp: some View {
        if let millis = work.historyMs {
            Text(Date(timeIntervalSince1970: Double(millis) / 1000), style: .time)
                .font(.caption.monospacedDigit()).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
        }
    }

    @ViewBuilder private var metadata: some View {
        let name = Text(site).fixedSize(horizontal: false, vertical: true)
        if let position = media.position {
            let progress = Text(position).monospacedDigit().fontWeight(.semibold)
            if #available(iOS 16, *), !grid, !typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: ParkGap.s) { name; Spacer(minLength: 0); progress }
                    VStack(alignment: .leading, spacing: 2) { name; progress }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) { name; progress }
            }
        } else { name }
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: ParkGap.xs) {
            Text(work.title).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if let chapter = saved?.history.chapterTitle, !chapter.isEmpty, chapter != work.title {
                Text(chapter).font(.subheadline)
            }
            metadata.font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
            if let saved, saved.fraction > 0, media.position != nil {
                ProgressView(value: Double(min(1, saved.fraction)))
                    .progressViewStyle(.linear).tint(media.tint)
                    .accessibilityHidden(true).padding(.top, ParkGap.xs)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        if grid || typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ParkGap.s) {
                HStack {
                    if let selection { ParkSelectionMark(selected: selection) } else { media.badge }
                    Spacer(minLength: 0)
                    timestamp
                }.frame(minHeight: 44)
                description
            }
            .frame(maxHeight: grid ? .infinity : nil, alignment: .topLeading)
            .padding(grid ? ParkGap.m : ParkGap.xs)
            .background(grid ? Color(uiColor: .secondarySystemGroupedBackground) : .clear,
                        in: RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous))
        } else {
            HStack(spacing: ParkGap.m) {
                if let selection { ParkSelectionMark(selected: selection).frame(width: 44) } else { media.badge }
                description
                timestamp
            }
            .padding(.vertical, ParkGap.xs)
        }
    }
}
#endif

private struct HistoryMedia {
    let work: LibraryWork
    let saved: WorkCardHistory?
    let scheme: ColorScheme

    var neutral = false

    var tint: Color {
        if neutral { return .primary }
        switch work.media {
        case "novel": return Color(parkRGB: scheme == .dark ? 0x60DCD8 : 0x007C79)
        case "video": return Color(parkRGB: scheme == .dark ? 0xFFAC6B : 0xB64A13)
        case "voice": return Color(parkRGB: scheme == .dark ? 0xE599FF : 0x9635B1)
        default: return Color(parkRGB: scheme == .dark ? 0xA9A5FF : 0x514CBB)
        }
    }

    var symbol: String {
        switch work.media {
        case "comic": return "rectangle.on.rectangle"
        case "novel": return "book"
        case "video": return "play.rectangle"
        default: return ParkAspect.placeholderSymbol(mediaType: work.media, category: work.contentDomain)
        }
    }

    var badge: some View {
        Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .accessibilityHidden(true)
    }

    var position: String? {
        guard let history = saved?.history else { return nil }
        switch work.media {
        case "voice", "video": return history.position.map(ParkAspect.formatSeconds)
        case "novel" where history.pageCount > 1:
            // The last UTF-16 boundary is also a valid position.
            let fraction = Double(work.historyPage) / Double(history.pageCount - 1)
            return min(1, max(0, fraction)).formatted(.percent.precision(.fractionLength(0)))
        case "comic", "bundle":
            guard history.pageCount > 0 else { return nil }
            let page = min(history.pageCount - 1, max(0, work.historyPage)) + 1
            return "\(page) / \(history.pageCount)"
        default: return nil
        }
    }
}

/// The home shelf is a small window into the same history used by HistoryShelf.
@MainActor struct ContinueReadingShelf: View {
    @Environment(\.usesDuoBrand) private var branded
    let recent: [LibraryWork]
    let session: ProgressSession
    let interactionSources: Set<String>
    let tr: (String) -> String
    let all: () -> Void
    let open: (LibraryWork, String) -> Void
    let details: (LibraryWork) -> Void
    @State private var positions: [LibraryWorkID: WorkCardHistory] = [:]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: ParkGap.xs) {
            HStack {
                Text(tr("继续看")).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: ParkGap.s)
                Button(action: all) {
                    HStack(spacing: ParkGap.xs) {
                        Text(tr("查看全部")).font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.forward").font(.caption.bold()).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(ParkPressStyle()).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                .accessibilityIdentifier("discover-history")
            }
            .fixedSize(horizontal: false, vertical: true)
            ParkShelfScroll {
                HStack(alignment: .top, spacing: ParkGap.m) {
                    ForEach(recent, id: \.libraryID) { work in
                        item(work)
                            .modifier(HistoryRowMenu(enabled: true, work: work, session: session,
                                offersInteractions: interactionSources.contains(work.source),
                                tr: tr, detail: { details(work) }))
                    }
                }
            }
        }
        .task(id: recent) {
            var saved: [LibraryWorkID: WorkCardHistory] = [:]
            for (source, rows) in Dictionary(grouping: recent, by: \.source) {
                guard !Task.isCancelled else { return }
                let values = try? await session.workCardStatuses(source: source, works: rows.map(\.workId), includeHistory: true)
                for work in rows { saved[work.libraryID] = values?[work.workId]?.progress }
            }
            if !Task.isCancelled { positions = saved }
        }
    }

    @ViewBuilder private func item(_ work: LibraryWork) -> some View {
        if let chapter = work.historyChapter, work.contentDomain != "live",
           ["comic", "novel", "video", "voice", "bundle"].contains(work.media) {
            Button { open(work, chapter) } label: { card(work, symbol: "play.circle.fill") }
                .buttonStyle(ParkPressStyle())
                .accessibilityIdentifier("discover-resume:" + work.source + ":" + work.workId)
        } else if work.downloaded, !work.invalidDownload, !work.chapters.isEmpty,
                  ["comic", "video", "novel", "bundle"].contains(work.media) {
            Menu {
                ForEach(work.chapters, id: \.id) { chapter in
                    Button(chapter.title) { open(work, chapter.id) }
                }
            } label: { card(work, symbol: "list.bullet") }
        } else {
            Button { details(work) } label: { card(work, symbol: "chevron.forward") }
                .buttonStyle(ParkPressStyle())
        }
    }

    private func card(_ work: LibraryWork, symbol: String) -> some View {
        let saved = positions[work.libraryID]
        let media = HistoryMedia(work: work, saved: saved, scheme: scheme, neutral: branded)
        let chapter = saved?.history.chapterTitle ?? work.chapters.first(where: { $0.id == work.historyChapter })?.title
        return VStack(alignment: .leading, spacing: ParkGap.s) {
            HStack(spacing: ParkGap.m) {
                if !textSize.isAccessibilityCategory { media.badge }
                VStack(alignment: .leading, spacing: ParkGap.xs) {
                    Text(work.title).font(.headline).foregroundColor(.primary)
                        .lineLimit(textSize.isAccessibilityCategory ? nil : 2)
                    if let position = media.position {
                        Text(position).font(.subheadline.monospacedDigit().weight(.semibold)).foregroundColor(media.tint)
                    } else if let chapter, !chapter.isEmpty, chapter != work.title {
                        Text(chapter).font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme)).lineLimit(2)
                    }
                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: symbol).font(.title2)
                    .foregroundStyle(branded ? (symbol == "play.circle.fill" ? Color.white : .secondary) : media.tint, branded ? DuoBrand.icon : media.tint)
                    .symbolRenderingMode(branded && symbol == "play.circle.fill" ? .palette : .monochrome)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
            }
            .frame(maxHeight: textSize.isAccessibilityCategory ? nil : .infinity)
            if let saved, saved.fraction > 0, media.position != nil {
                ProgressView(value: Double(min(1, saved.fraction)))
                    .progressViewStyle(.linear).tint(branded ? DuoBrand.progress : media.tint).accessibilityHidden(true)
            }
        }
        .padding(ParkGap.m)
        .background(ParkPalette.card(scheme), in: RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous))
        .contentShape(Rectangle())
        .modifier(ContinueCardWidth())
    }
}

private struct ContinueCardWidth: ViewModifier {
    @Environment(\.sizeCategory) private var textSize

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.containerRelativeFrame(.horizontal) { width, _ in
                if textSize.isAccessibilityCategory { return min(width * 0.93, 436) }
                return width >= 800 ? (width - 2 * ParkGap.m) / 3 : min(308, width * 0.86)
            }
        } else {
            content.frame(width: 266)
        }
    }
}
