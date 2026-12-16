import ParkCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

private extension View {
    @ViewBuilder func shelfSheetSize() -> some View {
        #if os(macOS)
        self.frame(minWidth: 480, minHeight: 300)
        #else
        self
        #endif
    }
}

private extension View {
    @ViewBuilder func keepFormActionsVisible() -> some View {
        #if os(iOS) && compiler(>=6.4)
        if #available(iOS 27.0, *) {
            toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else { self }
        #else
        self
        #endif
    }
}

// Keep decisions outside the scrolling form, including in compact landscape sheets.
@MainActor struct LibraryForm<Fields: View, Finish: View>: View {
    let title: String
    let cancel: String?
    let saving: Bool
    var onCancel: (() -> Void)? = nil
    let finish: Finish
    @ViewBuilder let fields: () -> Fields
    @Environment(\.dismiss) private var dismiss
    @Environment(\.privacyObscured) private var obscured

    var body: some View {
        Group {
            #if os(iOS)
            if #available(iOS 17.0, *) {
                NavigationStack {
                    Form { fields() }
                        .scrollDismissesKeyboard(.interactively)
                        .navigationTitle(title)
                        .navigationBarTitleDisplayMode(.inline)
                        .keepFormActionsVisible()
                        .toolbar {
                            if let cancel {
                                ToolbarItem(placement: .cancellationAction) { cancelButton(cancel) }
                            }
                            ToolbarItem(placement: .confirmationAction) { finish.disabled(saving) }
                        }
                }
            } else { legacy }
            #else
            legacy
            #endif
        }
        .disabled(saving)
        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
    }

    private var legacy: some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            #if os(iOS)
            Form { fields() }
            #else
            ScrollView { Form { fields() }.frame(maxWidth: .infinity) }
            #endif
            HStack {
                if let cancel { cancelButton(cancel).keyboardShortcut(.cancelAction) }
                Spacer()
                finish.keyboardShortcut(.defaultAction)
            }
        }.padding().shelfSheetSize()
    }

    private func cancelButton(_ title: String) -> some View {
        Button(title, role: .cancel) {
            if let onCancel { onCancel() } else { dismiss() }
        }
            .disabled(saving).accessibilityIdentifier("library-form-cancel")
    }
}

@MainActor struct ShelfCategoryManager: View {
    let session: ProgressSession
    let tr: (String) -> String
    let back: () -> Void
    @State private var rows: [LibraryCategory]?
    @State private var revision = 0
    @State private var editing = false
    @State private var deleting = false
    @State private var target: LibraryCategory?
    @State private var draft = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        Group {
            #if os(iOS)
            if #available(iOS 17.0, *) {
                categoryList
                    .navigationTitle(tr("管理分类"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button { edit(nil) } label: {
                                Label(tr("新建分类"), systemImage: "plus")
                            }.disabled(rows == nil).accessibilityIdentifier("category-create")
                        }
                    }
            } else { legacy }
            #else
            legacy
            #endif
        }
        .disabled(busy)
        .task(id: revision) {
            do {
                let fresh = try await session.shelfCategories()
                try Task.checkCancellation()
                rows = fresh
                if message == "加载失败" { message = nil }
            } catch { if !Task.isCancelled { message = "加载失败"; rows = nil } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .parkFavoritesChanged)) { _ in revision += 1 }
        .sheet(isPresented: $editing, onDismiss: { draft = ""; message = nil }) {
            let confirm = Button(tr("确定"), action: save)
                .disabled(trimmedName.isEmpty).accessibilityIdentifier("shelf-form-done")
            LibraryForm(title: tr(target == nil ? "新建分类" : "重命名分类"),
                        cancel: tr("取消"), saving: busy, finish: confirm) {
                TextField(tr("分类"), text: $draft)
                    .onSubmit(save).accessibilityIdentifier("category-name")
                if let message { Text(tr(message)).foregroundStyle(.red) }
            }
            .interactiveDismissDisabled(busy || draft != (target?.name ?? ""))
        }
        .alert(tr("删除分类「{value0}」？").replacingOccurrences(of: "{value0}", with: target?.name ?? ""), isPresented: $deleting) {
            Button(tr("取消"), role: .cancel) {}
            Button(tr("删除"), role: .destructive) {
                if let id = target?.id { write { try await session.removeShelfCategory(id) } }
            }
        } message: { Text(tr("分类中的作品不会被取消收藏；不再属于任何分类的作品会出现在\"默认\"中。")) }
    }

    private var legacy: some View {
        VStack(alignment: .leading) {
            HStack {
                Button(tr("返回"), action: back)
                Text(tr("管理分类")).font(.headline)
                Spacer()
                Button(tr("新建分类")) { edit(nil) }.disabled(rows == nil)
            }.padding()
            categoryList
        }
    }

    private var categoryList: some View {
        VStack(alignment: .leading) {
            if let message, !editing { Text(tr(message)).padding(.horizontal) }
            if let rows {
                if rows.isEmpty {
                    Text(tr("还没有分类")).padding()
                    Text(tr("分类用于整理收藏和下载；一部作品可以同时属于多个分类")).padding(.horizontal)
                }
                List {
                    ForEach(rows, id: \.id) { row in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(row.name)
                                Text(tr("{value0} 部作品").replacingOccurrences(of: "{value0}", with: String(row.count))).font(.caption)
                            }
                            Spacer()
                            Menu {
                                Button(tr("重命名")) { edit(row) }
                                Button(tr("上移")) { move(row.id, by: -1) }.disabled(row.id == rows.first?.id)
                                Button(tr("下移")) { move(row.id, by: 1) }.disabled(row.id == rows.last?.id)
                                Button(tr("删除"), role: .destructive) { target = row; deleting = true }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .accessibilityLabel(tr("更多") + " · " + row.name)
                            .accessibilityIdentifier("category-menu-\(row.id)")
                        }
                    }
                }
            } else if message == nil { ProgressView() }
            else { Button(tr("重试")) { revision += 1 } }
        }
    }

    private var trimmedName: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func edit(_ row: LibraryCategory?) {
        target = row; draft = row?.name ?? ""; message = nil; editing = true
    }

    private func save() {
        let name = trimmedName
        guard !busy, !name.isEmpty else { return }
        let id = target?.id
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                try await session.nameShelfCategory(name, id: id)
                editing = false
            } catch StorageError.Conflict { message = "分类名称为空或已存在" }
            catch { message = "保存失败，请重试" }
        }
    }

    private func move(_ id: Int64, by step: Int) {
        guard var order = rows?.map(\.id), let from = order.firstIndex(of: id), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step)
        write { try await session.reorderShelfCategories(order) }
    }

    private func write(conflict: String = "保存失败，请重试", _ change: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; message = nil
        Task {
            defer { busy = false }
            do { try await change() }
            catch StorageError.Conflict { message = conflict; revision += 1 }
            catch { message = "保存失败，请重试" }
        }
    }
}

@MainActor private struct ShelfMigration: View {
    let work: LibraryWork
    let session: ProgressSession
    let incognito: Bool
    let tr: (String) -> String
    let cancel: () -> Void
    let completed: (String) -> Void
    @StateObject private var prompt = SitePrompt()
    @State private var sites: [InstalledSite]?
    @State private var site: InstalledSite?
    @State private var results: [SiteWork]?
    @State private var choice: SiteWork?
    @State private var term = ""
    @State private var categories = true
    @State private var progress = true
    @State private var busy = false
    @State private var failed = false
    @State private var request = 0

    var body: some View {
        VStack(alignment: .leading) {
            Text(tr("迁移到其他站点")).font(.headline)
            Text(work.title)
            if let site, let choice {
                Text(site.name ?? site.key)
                Text(choice.title)
                Toggle(tr("复制分类"), isOn: $categories)
                if work.media != "game" {
                    Toggle(tr("复制已读章节"), isOn: $progress).disabled(incognito)
                }
                HStack {
                    Button(tr("复制")) { apply(site, choice, remove: false) }
                    Button(tr("迁移")) { apply(site, choice, remove: true) }
                }
                Button(tr("返回")) { self.choice = nil; failed = false }
            } else if let site {
                Text(site.name ?? site.key)
                TextField(tr("搜索"), text: $term)
                Button(tr("搜索")) { request += 1 }.disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let results {
                    if results.isEmpty { Text(tr("没有找到")) }
                    List(results) { row in Button(row.title) { choice = row; failed = false } }
                }
                Button(tr("返回")) { self.site = nil; results = nil; failed = false }
            } else if let sites {
                if sites.isEmpty { Text(tr("没有找到")) }
                List(sites) { target in Button(target.name ?? target.key) {
                    site = target; term = work.title; request += 1
                } }
            }
            if busy { ProgressView() }
            if failed {
                Text(tr("加载失败"))
                if choice == nil { Button(tr("重试")) { request += 1 } }
            }
            Button(tr("取消"), action: cancel)
        }
        .padding().shelfSheetSize().disabled(busy).interactiveDismissDisabled(busy)
        .siteConfirmation(prompt, tr: tr)
        .task(id: request) {
            busy = true; failed = false
            defer { if !Task.isCancelled { busy = false } }
            do {
                guard let library = InstalledSources.library else { throw SiteReadError.malformed }
                if let site {
                    results = nil
                    let page = try await prompt.perform { confirmation in
                        try await session.sitePage(library, site: site, keyword: term.trimmingCharacters(in: .whitespacesAndNewlines),
                            page: 1, cursor: nil, confirmation: confirmation)
                    }
                    try Task.checkCancellation()
                    results = page.items
                } else {
                    sites = try await session.sites(library).filter {
                        $0.key != work.source && $0.mediaType == work.media && $0.search == true && $0.detail
                    }
                }
            } catch { if !Task.isCancelled { failed = true } }
        }.onAppear { progress = !incognito && work.media != "game" }
    }

    private func apply(_ site: InstalledSite, _ choice: SiteWork, remove: Bool) {
        guard !busy, let library = InstalledSources.library else { return }
        busy = true; failed = false
        Task {
            defer { busy = false }
            do {
                let detail = try await prompt.perform { confirmation in
                    try await session.siteDetail(library, site: site.key, id: choice.id,
                        preview: choice, confirmation: confirmation)
                }
                let removed = try await session.migrateFavorite(from: work, to: site, item: detail,
                    categories: categories, progress: progress && !incognito && work.media != "game", remove: remove)
                if removed {
                    completed(tr("已迁移到 {value0}").replacingOccurrences(of: "{value0}", with: site.name ?? site.key))
                } else {
                    completed(tr(remove ? "已复制到新的站点；未匹配的进度保留在原收藏中" : "已复制到新的站点"))
                }
            } catch { failed = true }
        }
    }
}

@MainActor private struct ShelfMigrationBatch: View {
    let works: [LibraryWork]
    let session: ProgressSession
    let incognito: Bool
    let tr: (String) -> String
    let cancel: () -> Void
    let completed: (String, Bool) -> Void
    @State private var index = 0

    var body: some View {
        let work = works[index]
        ShelfMigration(work: work, session: session, incognito: incognito, tr: tr,
            cancel: cancel, completed: { message in
                let finished = index + 1 == works.count
                if !finished { index += 1 }
                completed(message, finished)
            }).id(work.libraryID)
    }
}

@MainActor final class ShelfOptions: ObservableObject {
    @Published var term = ""
    @Published var category: Int64?
    @Published var grid = true
    @Published var display = ShelfPreferences()
    @Published var stats: [String: FavoriteCardInfo] = [:]
    @Published var categories: [LibraryCategory] = []
    @Published var selected = Set<LibraryWorkID>()
    @Published var selecting = false
    @Published var failed = false

    func refresh(_ session: ProgressSession) async {
        do {
            let info = try await session.favoriteStats()
            let groups = try await session.shelfCategories()
            let prefs = try await session.shelfPreferences()
            let layout = try await session.shelfGrid()
            try Task.checkCancellation()
            stats = info
            categories = groups
            if let category, !groups.contains(where: { $0.id == category }) { self.category = nil }
            display = prefs
            grid = layout
            failed = false
        } catch { if !Task.isCancelled { failed = true } }
    }

    func rows(_ works: [LibraryWork]) -> [LibraryWork] {
        let sort = display.librarySort, ascending = display.librarySortAsc
        let sources = Set(display.libraryFilterSources)
        let categoryName = categories.first { $0.id == category }?.name
        func info(_ work: LibraryWork) -> FavoriteCardInfo? { stats[work.source + ":" + work.workId] }
        func rank(_ work: LibraryWork) -> Int64 {
            switch sort {
            case "read": return work.historyMs ?? 0
            case "updated": return info(work)?.updated ?? 0
            default: return info(work)?.added ?? 0
            }
        }
        return works.filter { work in
            work.favorite && (term.isEmpty || work.title.localizedCaseInsensitiveContains(term)) &&
                (category == nil || categoryName.map(work.categoryNames.contains) == true) &&
                (display.libraryFilterKind == "all" || work.media == display.libraryFilterKind) &&
                (sources.isEmpty || sources.contains(work.source)) &&
                (!display.libraryFilterUnread || (info(work)?.unread ?? 0) > 0) &&
                (!display.libraryFilterDownloaded || info(work)?.downloaded == true)
        }.sorted { a, b in
            let titles = a.title.localizedStandardCompare(b.title)
            if sort == "title", titles != .orderedSame { return ascending ? titles == .orderedAscending : titles == .orderedDescending }
            if sort != "title", rank(a) != rank(b) { return ascending ? rank(a) < rank(b) : rank(a) > rank(b) }
            if titles != .orderedSame { return titles == .orderedAscending }
            return (a.source, a.workId) < (b.source, b.workId)
        }
    }

    func setSelected(_ id: LibraryWorkID, to value: Bool) {
        selecting = true
        if value { selected.insert(id) } else { selected.remove(id) }
    }

    func finishSelection() {
        selecting = false
        selected.removeAll()
    }
}

@MainActor struct ShelfWorkGrid: View {
    @ObservedObject var options: ShelfOptions
    let works: [LibraryWork]
    let session: ProgressSession
    let tr: (String) -> String
    let details: (LibraryWork) -> Void
    let open: (LibraryWork, String) -> Void
    @State private var expanded: LibraryWorkID?
    @State private var availableWidth: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private func unreadBadge(_ count: Int64) -> some View {
        Text(String(count))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                Capsule().fill(ParkPalette.card(scheme))
                Capsule().fill(Color.accentColor.opacity(contrast == .increased ? 0.08 : 0.18))
            }
    }

    private func badgeDescription(_ info: FavoriteCardInfo?) -> String {
        guard let info else { return "" }
        var values = [String]()
        if options.display.badgeUnread, !info.oneShot, info.unread > 0 {
            values.append(tr("（未读 {count}）").replacingOccurrences(of: "{count}", with: String(info.unread)))
        }
        if options.display.badgeDownloaded, info.downloaded { values.append(tr("已下载")) }
        return values.joined(separator: " · ")
    }

    private var columns: [GridItem] {
        let gap = ParkGap.m
        let minimum: CGFloat = textSize.isAccessibilityCategory ? 164 : 98
        let limit = max(1, Int((availableWidth + gap) / (minimum + gap)))
        let preferred = options.display.gridColumns
        if preferred == 0 { return [GridItem(.adaptive(minimum: minimum), spacing: gap, alignment: .top)] }
        let count = min(preferred, limit)
        return Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: count)
    }

    var body: some View {
        let textOnly = works.allSatisfy { $0.media == "novel" && (options.stats[$0.source + ":" + $0.workId]?.cover ?? "").isEmpty }
        if options.grid && !textOnly {
            LazyVGrid(columns: columns, alignment: .leading, spacing: ParkGap.l) { entries(grid: true) }
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { availableWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { availableWidth = $0 }
                })
        } else {
            LazyVStack(alignment: .leading, spacing: 0) { entries(grid: false) }
        }
    }

    private func entries(grid: Bool) -> some View {
        ForEach(works, id: \.libraryID) { work in
            let info = options.stats[work.source + ":" + work.workId]
            let selected = options.selected.contains(work.libraryID)
            let localOnly = work.source == "local" || work.media == "bundle"
            let canOpenLocal = work.downloaded && !work.invalidDownload && !work.chapters.isEmpty
            let placeholder = ParkAspect.placeholderSymbol(mediaType: work.media, category: work.contentDomain)
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    if options.selecting {
                        ParkHaptics.selection()
                        options.setSelected(work.libraryID, to: !selected)
                    } else if localOnly {
                        expanded = expanded == work.libraryID ? nil : work.libraryID
                    } else {
                        details(work)
                    }
                } label: {
                    if grid {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack(alignment: .topLeading) {
                                ParkCoverImage(
                                    session: session,
                                    source: work.source,
                                    address: info?.cover ?? "",
                                    aspect: ParkAspect.portrait,
                                    placeholder: placeholder
                                )
                                if options.selecting {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundColor(selected ? .accentColor : .white)
                                        .padding(6)
                                        .background(Circle().fill(ParkPalette.scrim))
                                        .padding(6)
                                }
                                if options.display.badgeUnread, let info, !info.oneShot, info.unread > 0 {
                                    HStack {
                                        Spacer()
                                        unreadBadge(info.unread).padding(6)
                                    }
                                }
                            }
                            Text(work.title)
                                .font(.system(.subheadline, design: .serif).weight(.medium))
                                .foregroundColor(ParkPalette.onSurface(scheme))
                                .lineLimit(textSize.isAccessibilityCategory ? nil : 2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                            HStack(spacing: 4) {
                                if options.display.badgeSource {
                                    Text(work.source)
                                        .font(.caption2)
                                        .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                                        .lineLimit(1)
                                }
                                if options.display.badgeDownloaded, info?.downloaded == true {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption2)
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    } else {
                        HStack(alignment: .center, spacing: ParkGap.m) {
                            if options.selecting {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected ? .accentColor : ParkPalette.onSurfaceVariant(scheme))
                            }
                            ParkCoverImage(
                                session: session,
                                source: work.source,
                                address: info?.cover ?? "",
                                aspect: ParkAspect.portrait,
                                placeholder: placeholder,
                                maxDecodeSize: 240,
                                cornerRadius: 8
                            )
                            .frame(width: 46, height: 64)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(work.title)
                                    .font(.system(.body, design: .serif).weight(.medium))
                                    .foregroundColor(ParkPalette.onSurface(scheme))
                                    .lineLimit(textSize.isAccessibilityCategory ? nil : 2)
                                    .multilineTextAlignment(.leading)
                                let metadata = [options.display.badgeSource ? work.source : nil,
                                                work.categoryNames.prefix(2).joined(separator: " · ")]
                                    .compactMap { $0 }.filter { !$0.isEmpty }
                                if !metadata.isEmpty {
                                    Text(metadata.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                                        .lineLimit(textSize.isAccessibilityCategory ? nil : 2)
                                }
                                if options.display.badgeDownloaded, info?.downloaded == true {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.down.circle.fill")
                                        Text(tr("已下载")).fixedSize(horizontal: false, vertical: true)
                                    }
                                    .font(.caption)
                                    .foregroundColor(contrast == .increased ? .primary : ParkPalette.onSurfaceVariant(scheme))
                                }
                            }
                            Spacer(minLength: 0)
                            if options.display.badgeUnread, let info, !info.oneShot, info.unread > 0 {
                                unreadBadge(info.unread)
                            }
                        }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(work.title))
                .accessibilityValue(Text(badgeDescription(info)))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .disabled(!options.selecting && localOnly && !canOpenLocal)

                if !options.selecting, canOpenLocal {
                    if !localOnly {
                        Button {
                            expanded = expanded == work.libraryID ? nil : work.libraryID
                        } label: {
                            Text(tr(expanded == work.libraryID ? "收起" : "下载的章节"))
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .font(.caption)
                        .foregroundColor(.accentColor)
                        .buttonStyle(.plain)
                    }
                    if expanded == work.libraryID {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(work.chapters, id: \.id) { chapter in
                                Button { open(work, chapter.id) } label: {
                                    Text(chapter.title).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                    .font(.footnote)
                                    .foregroundColor(ParkPalette.onSurface(scheme))
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, grid || textSize.isAccessibilityCategory ? 0 : 58)
                    }
                }
                if !grid {
                    Divider().background(ParkPalette.outlineVariant(scheme))
                }
            }
            .accessibilityElement(children: .contain)
            .contextMenu {
                Toggle(isOn: Binding(get: { options.selected.contains(work.libraryID) },
                                     set: { options.setSelected(work.libraryID, to: $0) })) {
                    Label(work.title, systemImage: "checkmark.circle")
                }
            }
            .accessibilityAction(named: Text(tr("批量选择") + " · " + work.title)) {
                options.setSelected(work.libraryID, to: !options.selected.contains(work.libraryID))
            }
        }
    }
}

enum DownloadTileAction: Equatable {
    case resume(String), details, unavailable
    static func resolve(grid: Bool, cover: Bool, canShowDetail: Bool, canRead: Bool,
                        saved: String?, chapters: [String]) -> Self {
        if grid == cover {
            guard canRead, let first = chapters.first else { return .unavailable }
            if let saved, chapters.contains(saved) { return .resume(saved) }
            return .resume(first)
        }
        return canShowDetail ? .details : .unavailable
    }
}

@MainActor struct DownloadArtwork: View {
    let session: ProgressSession
    let work: LibraryWork
    let allowRemote: Bool
    var aspect: CGFloat = ParkAspect.portrait
    @Environment(\.blurCovers) private var globalBlur
    @Environment(\.colorScheme) private var scheme
    @State private var descriptor: (String, Bool)?
    @State private var offlinePixels: CGImage?

    private var placeholder: String {
        ParkAspect.placeholderSymbol(mediaType: work.media, category: work.contentDomain)
    }

    var body: some View {
        Group {
            if let offlinePixels {
                Color.clear
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay {
                        ZStack {
                            ParkPalette.surfaceHigh(scheme)
                            Image(decorative: offlinePixels, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .blur(radius: globalBlur ? 14 : 0)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: ParkRadii.small, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ParkRadii.small, style: .continuous)
                            .stroke(ParkPalette.outlineVariant(scheme), lineWidth: 0.5)
                    )
            } else if allowRemote, let descriptor {
                ParkCoverImage(
                    session: session,
                    source: work.source,
                    address: descriptor.0,
                    aspect: aspect,
                    placeholder: placeholder,
                    coverBlurred: descriptor.1,
                    maxDecodeSize: 360
                )
            } else {
                ParkCoverImage(
                    session: session,
                    source: work.source,
                    address: "",
                    aspect: aspect,
                    placeholder: placeholder
                )
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(work.source)|\(work.workId)|\(allowRemote)|\(work.chapters.count)") {
            descriptor = nil
            offlinePixels = nil
            if work.downloaded && !work.invalidDownload && work.media == "comic" {
                if let asset = try? await session.offlineCoverAsset(work),
                   let decoded = try? await decodedPage(asset, maxSize: 360) {
                    if !Task.isCancelled {
                        offlinePixels = decoded
                        return
                    }
                }
            }
            guard allowRemote else { return }
            do {
                let value = try await session.downloadCoverDescriptor(work)
                try Task.checkCancellation()
                descriptor = value
            } catch { }
        }
    }
}

@MainActor struct DownloadSelectionGesture: ViewModifier {
    let grid: Bool
    let work: LibraryWork
    @ObservedObject var selection: DownloadSelection
    let tr: (String) -> String

    @ViewBuilder func body(content: Content) -> some View {
        if grid, !selection.selecting {
            content.simultaneousGesture(LongPressGesture().onEnded { _ in select() })
                .accessibilityAction(named: Text(tr("批量选择"))) { select() }
        } else {
            content.modifier(DownloadRowSelectionMenu(enabled: !grid, work: work, selection: selection, tr: tr))
        }
    }

    private func select() {
        guard !selection.selecting else { return }
        ParkHaptics.selection()
        selection.selected = [work.libraryID]
        selection.selecting = true
    }
}

@MainActor struct ShelfCover: View {
    let session: ProgressSession
    let source: String
    let address: String
    var placeholder = "book"
    var aspect: CGFloat = ParkAspect.portrait

    var body: some View {
        ParkCoverImage(
            session: session,
            source: source,
            address: address,
            aspect: aspect,
            placeholder: placeholder
        )
    }
}

#if os(iOS)
// A local filter is independent of the navigation controller's search presentation.
// The field owns its first responder, so changing columns never reopens a submitted search.
private struct ShelfSearchBar: UIViewRepresentable {
    @Binding var term: String
    let prompt: String

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.searchTextField.accessibilityIdentifier = "shelf-search"
        bar.searchTextField.adjustsFontForContentSizeCategory = true
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        context.coordinator.term = $term
        bar.placeholder = prompt
        if bar.searchTextField.markedTextRange == nil && bar.text != term { bar.text = term }
    }

    func makeCoordinator() -> Coordinator { Coordinator(term: $term) }

    @MainActor final class Coordinator: NSObject, UISearchBarDelegate {
        var term: Binding<String>
        init(term: Binding<String>) { self.term = term }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            guard searchBar.searchTextField.markedTextRange == nil else { return }
            term.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            term.wrappedValue = searchBar.text ?? ""
            searchBar.resignFirstResponder()
        }
    }
}
#endif

@MainActor struct ShelfControls<Content: View>: View {
    private enum Panel: Identifiable {
        case filters, categories
        case migration([LibraryWork])
        var id: String {
            switch self {
            case .filters: return "filters"
            case .categories: return "categories"
            case .migration: return "migration"
            }
        }
    }
    @ObservedObject var options: ShelfOptions
    let session: ProgressSession
    let visible: [LibraryWork]
    let sources: [String]
    let incognito: Bool
    let tr: (String) -> String
    let manageCategories: () -> Void
    let openUpdates: () -> Void
    let openPlaylists: () -> Void
    let openSubscriptions: () -> Void
    let locale: String
    @ViewBuilder let content: () -> Content
    @Environment(\.privacyObscured) private var obscured
    @State private var panel: Panel?
    @State private var draft = ShelfPreferences()
    @State private var searchDraft = ""
    @State private var categoryDraft: Int64?
    @State private var removal: [LibraryWork]?
    @State private var working = false
    @State private var failed = false
    @State private var name = ""
    @State private var outcome = ""

    private var targets: [LibraryWork] { visible.filter { options.selected.contains($0.libraryID) } }
    private var hasActiveFilters: Bool {
        options.display.libraryFilterKind != "all"
            || !options.display.libraryFilterSources.isEmpty
            || options.display.libraryFilterUnread
            || options.display.libraryFilterDownloaded
    }

    private var filtering: Bool { hasActiveFilters || options.category != nil || !options.term.isEmpty }

    var body: some View {
        shelfList
            .disabled(working)
            .onChange(of: incognito) { _ in
                searchDraft = ""
                panel = nil
                removal = nil
                outcome = ""
            }
            .onChange(of: options.term) { _ in
                if options.selecting { options.finishSelection() }
            }
            .onChange(of: options.categories.map(\.id)) { ids in
                if let categoryDraft, !ids.contains(categoryDraft) { self.categoryDraft = nil }
            }
            .sheet(item: $panel, onDismiss: { searchDraft = ""; name = "" }) { sheet in
                Group {
                    switch sheet {
                    case .filters: filterPanel
                    case .categories: categoryPanel
                    case .migration(let works):
                        ShelfMigrationBatch(works: works, session: session, incognito: incognito, tr: tr,
                            cancel: { panel = nil }, completed: { message, finished in
                                outcome = message
                                if finished { options.finishSelection(); panel = nil }
                            })
                    }
                }
                .interactiveDismissDisabled(working || !name.isEmpty)
                .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
            }
            .alert(tr("取消收藏 {value0} 部作品？").replacingOccurrences(of: "{value0}", with: String(removal?.count ?? 0)),
                   isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                   presenting: removal) { selected in
                Button(tr("取消"), role: .cancel) {}
                Button(tr("取消收藏"), role: .destructive) { apply(.remove, to: selected) }
            }
    }

    @ViewBuilder private var shelfList: some View {
        #if os(iOS)
        if #available(iOS 17.0, *) {
            List { rows }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !options.selecting {
                        ShelfSearchBar(term: $options.term, prompt: tr("搜索"))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, ParkGap.s)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { selectionButton }
                    ToolbarItem(placement: .topBarTrailing) { if !options.selecting { filterButton } }
                    ToolbarItem(placement: .topBarTrailing) { moreButton }
                    ToolbarItem(placement: .topBarTrailing) { if options.selecting { removeButton } }
                }
        } else { legacy }
        #else
        legacy
        #endif
    }

    private var legacy: some View {
        List {
            HStack {
                if !options.selecting {
                    TextField(tr("搜索"), text: $options.term).accessibilityIdentifier("shelf-search")
                    filterButton
                }
                selectionButton
                moreButton
                if options.selecting { removeButton }
            }.buttonStyle(.borderless).labelStyle(.iconOnly)
            rows
        }
    }

    @ViewBuilder private var rows: some View {
        if options.failed {
            Button(tr("重试")) { Task { await options.refresh(session) } }
            Text(tr("加载失败"))
        }
        if options.selecting {
            Text(tr("已选择 {value0} 项").replacingOccurrences(of: "{value0}", with: String(targets.count)))
                .accessibilityIdentifier("shelf-selection-count")
        } else {
            if !options.categories.isEmpty {
                Picker(tr("分类"), selection: $options.category) { categoryChoices }
                    .pickerStyle(.menu).accessibilityIdentifier("shelf-scope")
            }
            if let library = InstalledSources.library {
                SiteFavoritesEntry(session: session, library: library, locale: locale, incognito: incognito, tr: tr)
            }
        }
        if failed { Text(tr("保存失败，请重试")).foregroundStyle(.red) }
        if !outcome.isEmpty { Text(outcome).font(.footnote).foregroundStyle(.secondary) }
        if visible.isEmpty {
            if !options.failed {
                Label(tr(filtering ? "没有匹配的记录" : "还没有收藏"),
                      systemImage: filtering ? "magnifyingglass" : "heart")
                    .foregroundStyle(.secondary)
                if filtering && !options.selecting {
                    Button(tr("清除筛选")) {
                        beginDraft()
                        clearFilters()
                        saveFilters()
                    }.accessibilityIdentifier("shelf-clear")
                }
            }
        } else { content() }
    }

    @ViewBuilder private var categoryChoices: some View {
        Text(tr("全部分类")).tag(nil as Int64?)
        ForEach(options.categories, id: \.id) { Text($0.name).tag(Optional($0.id)) }
    }

    @ViewBuilder private var selectionButton: some View {
        if options.selecting {
            Button { options.finishSelection() } label: { Label(tr("取消选择"), systemImage: "xmark") }
                .accessibilityIdentifier("shelf-cancel")
        } else {
            Button { options.selecting = true } label: { Label(tr("批量选择"), systemImage: "checkmark.circle") }
                .disabled(visible.isEmpty).accessibilityIdentifier("shelf-select")
        }
    }

    private var filterButton: some View {
        Button { beginDraft(); panel = .filters } label: {
            Label(tr("筛选与排序"), systemImage: hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }.accessibilityIdentifier("shelf-filter")
    }

    private var removeButton: some View {
        Button(role: .destructive) { removal = targets } label: { Label(tr("取消收藏"), systemImage: "heart.slash") }
            .disabled(targets.isEmpty).accessibilityIdentifier("shelf-delete")
    }

    private var moreButton: some View {
        Menu {
            if options.selecting {
                Button { name = ""; failed = false; panel = .categories } label: {
                    Label(tr("分类"), systemImage: "folder")
                }
                Button {
                    let selected = targets
                    if !selected.isEmpty { panel = .migration(selected) }
                } label: {
                    Label(tr("迁移到其他站点"), systemImage: "arrow.right.arrow.left")
                }
                Button { apply(.markRead, to: targets) } label: {
                    Label(tr("标为已读"), systemImage: "checkmark.circle")
                }
            } else {
                Button(action: toggleGrid) {
                    Label(tr(options.grid ? "切换为列表" : "切换为网格"), systemImage: options.grid ? "list.bullet" : "square.grid.2x2")
                }.accessibilityIdentifier("shelf-layout")
                Button(action: manageCategories) {
                    Label(tr("管理分类"), systemImage: "folder.badge.gearshape")
                }.accessibilityIdentifier("shelf-manage")
                Section {
                    Button(action: openUpdates) { Label(tr("书库更新"), systemImage: "arrow.triangle.2.circlepath") }
                    Button(action: openPlaylists) { Label(tr("播放列表"), systemImage: "play.square.stack") }
                        .accessibilityIdentifier("saved-author-playlists")
                    Button(action: openSubscriptions) { Label(tr("订阅更新"), systemImage: "bell") }
                }
            }
        } label: { Label(tr("更多"), systemImage: "ellipsis.circle") }
        .disabled(options.selecting && targets.isEmpty)
        .accessibilityIdentifier("shelf-more")
    }

    private func toggleGrid() {
        guard !working else { return }
        let next = !options.grid
        working = true
        Task {
            defer { working = false }
            do {
                try await session.setShelfGrid(next)
                options.grid = next
                failed = false
                ParkHaptics.selection()
            } catch { failed = true }
        }
    }

    private func beginDraft() {
        draft = options.display
        searchDraft = options.term
        categoryDraft = options.category
        failed = false
    }

    private func clearFilters() {
        searchDraft = ""
        categoryDraft = nil
        draft.libraryFilterKind = "all"
        draft.libraryFilterSources = []
        draft.libraryFilterUnread = false
        draft.libraryFilterDownloaded = false
    }

    private func saveFilters() {
        guard !working else { return }
        let updated = draft
        working = true
        Task {
            defer { working = false }
            do {
                try await session.saveShelfOptions(updated)
                options.display = updated
                options.term = searchDraft
                options.category = categoryDraft
                failed = false
                panel = nil
            } catch { failed = true }
        }
    }

    private var filterPanel: some View {
        let confirm = Button(tr("完成"), action: saveFilters).accessibilityIdentifier("shelf-form-done")
        return LibraryForm(title: tr("筛选与排序"), cancel: tr("取消"), saving: working, finish: confirm) {
            if failed { Text(tr("保存失败，请重试")).foregroundStyle(.red) }
            Section {
                TextField(tr("搜索"), text: $searchDraft).accessibilityIdentifier("shelf-filter-query")
                Picker(tr("分类"), selection: $categoryDraft) { categoryChoices }
                    .pickerStyle(.menu).accessibilityIdentifier("shelf-category")
                Picker(tr("媒体类型"), selection: $draft.libraryFilterKind) {
                    ForEach(["all","comic","novel","video","voice","game","article"], id: \.self) { key in
                        Text(tr(["all":"全部","comic":"漫画","novel":"小说","video":"视频","voice":"音声","game":"游戏","article":"文章"][key] ?? key)).tag(key)
                    }
                }
                Toggle(tr("有未读"), isOn: $draft.libraryFilterUnread)
                Toggle(tr("已下载"), isOn: $draft.libraryFilterDownloaded)
                Button(tr("清除筛选"), action: clearFilters)
            }
            if !sources.isEmpty || !draft.libraryFilterSources.isEmpty {
                Section(header: Text(tr("站点"))) {
                    ForEach(Array(Set(sources + draft.libraryFilterSources)).sorted(), id: \.self) { source in
                        Toggle(source, isOn: Binding(get: { draft.libraryFilterSources.contains(source) }, set: { selected in
                            draft.libraryFilterSources.removeAll { $0 == source }
                            if selected { draft.libraryFilterSources.append(source) }
                        }))
                    }
                }
            }
            Section {
                Picker(tr("排序"), selection: $draft.librarySort) {
                    ForEach(["added","title","read","updated"], id: \.self) { key in
                        Text(tr(["added":"添加时间","title":"标题","read":"最近阅读","updated":"最近更新"][key] ?? "")).tag(key)
                    }
                }
                Toggle(tr("升序"), isOn: $draft.librarySortAsc)
                Picker(tr("每行封面数"), selection: $draft.gridColumns) {
                    Text(tr("自动")).tag(0)
                    ForEach([2,3,4], id: \.self) { Text(String($0)).tag($0) }
                }
                Toggle(tr("站点图标"), isOn: $draft.badgeSource)
                Toggle(tr("未读数徽标"), isOn: $draft.badgeUnread)
                Toggle(tr("已下载徽标"), isOn: $draft.badgeDownloaded)
            }
        }.interactiveDismissDisabled()
    }

    private var categoryPanel: some View {
        let confirm = Button(tr("新建分类"), action: createCategory)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("shelf-form-done")
        return LibraryForm(title: tr("分类"), cancel: tr("取消"), saving: working, finish: confirm) {
            Section(header: Text(tr("新建分类"))) {
                TextField(tr("新建分类"), text: $name).onSubmit(createCategory)
                if failed { Text(tr("保存失败，请重试")).foregroundStyle(.red) }
            }
            Section(header: Text(tr("添加选中项"))) {
                ForEach(options.categories, id: \.id) { row in
                    Button(row.name) { apply(.addCategory(id: row.id), to: targets) }
                }
            }
        }
    }

    private func createCategory() {
        let newName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working, !newName.isEmpty else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await session.nameShelfCategory(newName)
                await options.refresh(session)
                name = ""
                failed = false
            } catch { failed = true }
        }
    }

    private func apply(_ action: FavoriteEdit, to selected: [LibraryWork]) {
        guard !working, !selected.isEmpty else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await session.editFavorites(selected, action: action)
                failed = false
                panel = nil
                options.finishSelection()
            } catch { failed = true }
        }
    }
}
