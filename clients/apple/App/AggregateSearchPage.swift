import ParkCore
import SwiftUI

// A tab can disappear while its search is still the current task. Keep the
// stream (including its pagination cursors) alive for the lifetime of that task.
@MainActor private final class SearchResults: ObservableObject {
  @Published private(set) var rows: [SiteSearchSection] = []
  private(set) var receivedSnapshot = false
  private(set) var batch: AggregateSearch?
  private var consumer: Task<Void, Never>?

  func start(_ next: AggregateSearch) {
    batch = next
    consumer = Task { [weak self] in
      if !Task.isCancelled { await next.start() }
      for await snapshot in next.updates {
        guard !Task.isCancelled, self?.batch === next else { break }
        self?.receivedSnapshot = true
        self?.rows = snapshot
      }
      await next.close()
    }
  }

  func reset() {
    consumer?.cancel()
    consumer = nil
    batch = nil
    receivedSnapshot = false
    rows = []
  }

  deinit { consumer?.cancel() }
}

#if os(iOS)
@available(iOS 17.0, *)
struct ParkSearchField: View {
  @Binding var query: String
  let focus: FocusState<Bool>.Binding
  let tr: (String) -> String
  let prefix: String
  @Environment(\.dynamicTypeSize) private var typeSize
  let disabled: Bool
  let submit: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var searchButton: some View {
    Button(action: submit) {
      Label(tr("搜索"), systemImage: "arrow.up")
        .font(.headline).labelStyle(.iconOnly).frame(minWidth: 32, minHeight: 32)
    }
    .buttonBorderShape(.circle)
    .accessibilityIdentifier(prefix + "-submit")
    .disabled(disabled)
    .parkPrimaryButton(floating: true)
  }

  var body: some View {
    HStack(spacing: ParkGap.s) {
      HStack(spacing: ParkGap.s) {
        if !typeSize.isAccessibilitySize {
          Image(systemName: "magnifyingglass")
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundColor(ParkPalette.onSurfaceVariant(scheme)).accessibilityHidden(true)
        }
        TextField(tr("搜索"), text: $query, prompt: Text(tr("搜索")).foregroundColor(ParkPalette.onSurfaceVariant(scheme)))
          .textFieldStyle(.plain)
          .fixedSize(horizontal: false, vertical: true)
          .frame(minHeight: 44)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .focused(focus)
          .submitLabel(.search)
          .onSubmit { if !disabled { submit() } }
          .accessibilityIdentifier(prefix + "-keyword")
        if !query.isEmpty {
          Button {
            query = ""
            focus.wrappedValue = true
          } label: {
            Label(tr("清空"), systemImage: "xmark.circle.fill")
              .labelStyle(.iconOnly)
              .foregroundStyle(.secondary)
              .frame(minWidth: 44, minHeight: 44)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier(prefix + "-clear-draft")
        }
      }
      .padding(.leading, ParkGap.l)
      .padding(.trailing, query.isEmpty ? ParkGap.l : 0)
      .frame(minHeight: 46)
      .background(ParkPalette.card(scheme), in: Capsule())
      .overlay(Capsule().strokeBorder(focus.wrappedValue ? Color.accentColor : .clear, lineWidth: 1.5)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focus.wrappedValue)
        .allowsHitTesting(false))
      searchButton
    }
    .padding(.horizontal, ParkGap.l)
    .padding(.vertical, ParkGap.xs)
  }
}
#endif

#if os(iOS)
@available(iOS 17.0, *)
private struct SearchSiteLabel: View {
  let site: InstalledSite
  let tr: (String) -> String
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let name = site.name ?? site.key
    HStack(spacing: ParkGap.m) {
      if !typeSize.isAccessibilitySize {
        ParkSiteAvatar(name: name, brandColor: site.brandColor, size: 40)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.body.weight(.medium))
        if let category = appleCategoryOptions.first(where: { $0.id == site.category }) {
          Text(tr(category.label)).font(.footnote).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
        }
      }.fixedSize(horizontal: false, vertical: true)
    }.frame(minHeight: 44)
  }
}

@available(iOS 17.0, *)
private struct SearchSiteOptions: View {
  let sites: [InstalledSite]
  @Binding var excluded: Set<String>
  let tr: (String) -> String
  @State private var filter = ""
  @State private var bulkChange = 0
  @Environment(\.colorScheme) private var scheme
  private var matches: [InstalledSite] {
    let word = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else { return sites }
    return sites.filter { ($0.name ?? $0.key).localizedStandardContains(word) }
  }

  private func row(_ site: InstalledSite) -> some View {
    Toggle(isOn: Binding(get: { !excluded.contains(site.key) }, set: { enabled in
      if enabled { excluded.remove(site.key) } else { excluded.insert(site.key) }
    })) {
      SearchSiteLabel(site: site, tr: tr)
    }
    .accessibilityLabel(site.name ?? site.key)
  }

  var body: some View {
    options.modifier(ParkSiteFilter(filter: $filter, tr: tr))
  }

  private var options: some View {
    let visible = matches
    let enabled = sites.filter { !excluded.contains($0.key) }.count
    let keys = Set(visible.map(\.key))
    let allOn = keys.isDisjoint(with: excluded)
    return List {
      if visible.isEmpty {
        ParkEmptyState(icon: "magnifyingglass", title: tr(sites.isEmpty ? "这个范围没有可搜索的站点" : "没有匹配的记录"),
                       detail: sites.isEmpty ? nil : tr("调整搜索或筛选条件试试"))
          .listRowBackground(Color.clear)
      } else {
        Section {
          ForEach(visible) { site in row(site) }
        } header: {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: ParkGap.s) {
              summary(enabled)
              Spacer(minLength: 0)
              bulkButton(keys, allOn: allOn)
            }
            VStack(alignment: .leading) {
              summary(enabled)
              bulkButton(keys, allOn: allOn)
            }
          }
          .textCase(nil)
        }
      }
    }
    .listStyle(.insetGrouped)
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    .scrollDismissesKeyboard(.interactively)
    .navigationBarTitleDisplayMode(.inline)
    .parkFeedback(.selection, trigger: bulkChange)
  }

  private func summary(_ enabled: Int) -> some View {
    Text(tr("{count} 个站点已启用").replacingOccurrences(of: "{count}", with: String(enabled)))
      .font(.subheadline.weight(.semibold)).monospacedDigit()
      .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
      .accessibilityIdentifier("aggregate-site-count")
  }

  private func bulkButton(_ keys: Set<String>, allOn: Bool) -> some View {
    Button {
      // A filtered operation must not change hidden sites or other categories.
      if allOn { excluded.formUnion(keys) } else { excluded.subtract(keys) }
      bulkChange += 1
    } label: {
      Text(tr(allOn ? "取消全选" : "全选") + " · " + String(keys.count))
        .font(.subheadline.weight(.semibold)).monospacedDigit().frame(minHeight: 44)
        .foregroundColor(ParkPalette.onSurface(scheme))
        .contentShape(Rectangle())
    }
    .buttonStyle(ParkPressStyle())
    .accessibilityIdentifier("aggregate-site-bulk")
  }
}

@available(iOS 17.0, *)
private struct SearchOverview: View {
  let keyword: String
  let rows: [SiteSearchSection]
  let hidePreviews: Bool
  let tr: (String) -> String
  let jump: (String) -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize

  private var summary: some View {
    let done = rows.filter { !$0.busy }.count
    let failed = rows.filter { $0.error != nil }.count
    return VStack(alignment: .leading, spacing: ParkGap.s) {
      Text(keyword).font(.title.bold()).foregroundStyle(.primary)
        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
      Text(tr("已完成 {done}/{total} 个站点")
        .replacingOccurrences(of: "{done}", with: String(done))
        .replacingOccurrences(of: "{total}", with: String(rows.count)))
        .foregroundColor(ParkPalette.onSurfaceVariant(scheme)).monospacedDigit()
      if done < rows.count {
        ProgressView(value: Double(done), total: Double(rows.count))
          .accessibilityHidden(true)
      }
      if failed > 0 {
        Label(tr("{count} 个站点搜索失败").replacingOccurrences(of: "{count}", with: String(failed)),
              systemImage: "exclamationmark.triangle")
      }
    }
    .font(.subheadline)
    .padding(.vertical, ParkGap.s)
    .listRowBackground(Color.clear)
    .listRowInsets(EdgeInsets(top: ParkGap.s, leading: 0, bottom: 0, trailing: 0))
  }

  private func entry(_ row: SiteSearchSection) -> some View {
    let name = row.site.name ?? row.id
    let count = hidePreviews ? row.items.filter { !$0.onlyPreviews }.count : row.items.count
    return Button { jump(row.id) } label: {
      HStack(spacing: ParkGap.m) {
        if !typeSize.isAccessibilitySize {
          ParkSiteAvatar(name: name, brandColor: row.site.brandColor, size: 40)
        }
        VStack(alignment: .leading, spacing: ParkGap.xs) {
          Text(name).font(.headline).foregroundStyle(.primary)
          Text(row.error != nil ? tr("加载失败") : tr("作品数：{count}").replacingOccurrences(of: "{count}", with: String(count)))
            .font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if row.busy {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "arrow.turn.up.left")
            .flipsForRightToLeftLayoutDirection(true)
            .font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
            .accessibilityHidden(true)
        }
      }
      .multilineTextAlignment(.leading)
      .frame(minHeight: 48).contentShape(Rectangle())
    }
    .buttonStyle(ParkPressStyle())
    .accessibilityHint(tr("查看全部结果"))
    .accessibilityIdentifier("aggregate-jump-" + row.id)
  }

  var body: some View {
    List {
      summary
      Section {
        ForEach(rows) { row in entry(row) }
      } header: {
        Text(tr("按站点")).textCase(nil).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
      }
    }
    .listStyle(.insetGrouped)
    .scrollDismissesKeyboard(.interactively)
  }
}
#endif

@MainActor struct AggregateSearchPage: View {
  let session: ProgressSession
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  var initialKeyword = ""
  var category: String? = nil
  var preferred: String? = nil
  var metadataOnly = false
  var searchRequest: SearchDetailRequest? = nil
  @Environment(\.colorScheme) private var scheme
  @Environment(\.privacyObscured) private var obscured
  @State private var history: [String] = []
  @State private var historyError = false
  @State private var historyEpoch=UUID()
  @State private var initialConsumed=false
  @State private var selectedDomain = ""
  @State private var availableDomains: [String] = []
  private var domain: String? { category ?? (selectedDomain.isEmpty ? nil : selectedDomain) }
  private var historyScope: [String] { domain.map { ["domain",$0] } ?? ["all"] }

  @State private var scope: SearchScope?
  @State private var query = ""
  @State private var term = ""
  @State private var revision = 0
  @State private var reload = 0
  @StateObject private var results = SearchResults()
  private var rows: [SiteSearchSection] { results.rows }
  @State private var group: String?
  private enum Destination {
    case work(InstalledSite, SiteWork)
    case direct(WorkChoice)
    case suggestion(InstalledSite, String)
  }

  @State private var destination: Destination?

  private struct WorkChoice:Identifiable{
    let site:InstalledSite
    let work:String
    var id:[String]{[site.key,work]}
  }
  @State private var choices:[WorkChoice]=[]
  @State private var choicesFor:[String]=[]
  @State private var referenceError=false
  private var referenceKey:[String]{
    let word=query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !metadataOnly,!word.isEmpty,group==nil,destination == nil else{return []}
    return [word,domain ?? "",locale]
  }
  @State private var suggestions:[String:[SiteQuerySuggestion]]=[:]
  @State private var suggestionsFor:[String]=[]
  @FocusState private var queryFocused:Bool
  private var suggestionSites:[InstalledSite]{
    guard let scope,!metadataOnly else{return []}
    return scope.sites.filter{$0.searchSuggestions && !scope.excluded.contains($0.key)}
  }
  private var suggestionKey:[String]{
    guard queryFocused,destination == nil,group==nil else{return []}
    let word=query.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !word.isEmpty else{return []}
    return [word,locale]+suggestionSites.map(\.key)
  }
  @State private var confirmClear = false
  @State private var siteSaveFailed = false
  @State private var scopeFeedback = 0
  #if os(iOS)
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var scrollTarget: String?
  @State private var sidebarHidden = false
  @Environment(\.horizontalSizeClass) private var horizontalSize
  @Environment(\.parkUsesVerticalBar) private var verticalBar
  private var backInDetail: Bool { horizontalSize == .regular && verticalBar }
  #else
  private let backInDetail = false
  #endif
  @State private var choosing = false
  @State private var excluded = Set<String>()
  @State private var saving = false
  @State private var revealBlocked=false
  @State private var hidePreviews=false
  @State private var translatePrompt=false
  @State private var translatedWords:[String]=[]
  @State private var confirmReveal=false
  @State private var status: String?

  private func show(_ next: Destination?) {
    searchRequest?.cancel()
    destination = next
  }

  private func closeDetail() { show(nil) }

  private func leaveSearch() {
    if group != nil { group = nil } else { closeDetail(); back() }
  }

  private func isSelected(_ site: InstalledSite, _ item: SiteWork) -> Bool {
    guard case .work(let source, let work) = destination else { return false }
    return source.key == site.key && work.id == item.id
  }

  @ViewBuilder private var detail: some View {
    if let library = InstalledSources.library, let destination {
      switch destination {
      case .direct(let hit):
        SiteDetails(session: session, library: library, site: hit.site, workId: hit.work, preview: nil,
                    locale: locale, incognito: incognito, tr: tr, searchRequest: searchRequest, showDetailBack: backInDetail, close: closeDetail)
          .id(hit.id)
      case .suggestion(let site, let word):
        SourceResults(session: session, library: library, site: site, locale: locale, incognito: incognito, tr: tr,
                      startingTag: DetailSearchTag(name: word), close: closeDetail)
          .id([site.key, word])
          .parkBackHost()
      case .work(let site, let item):
        if metadataOnly {
          ReferenceDetailPage(session: session, library: library, site: site, id: item.id, locale: locale,
                              incognito: incognito, domain: domain, tr: tr, back: closeDetail)
        } else {
          SiteDetails(session: session, library: library, site: site, workId: item.id, preview: item,
                      locale: locale, incognito: incognito, tr: tr, searchRequest: searchRequest, showDetailBack: backInDetail, close: closeDetail)
            .id([site.key, item.id])
        }
      }
    }
  }

  private var domainPicker: some View {
    Picker(tr("内容分类"), selection: $selectedDomain) {
      Text(tr("全部分类")).tag("")
      ForEach(availableDomains,id: \.self) { value in Text(tr(appleCategoryOptions.first { $0.id == value }?.label ?? value)).tag(value) }
    }
    .pickerStyle(.menu)
    .accessibilityIdentifier("aggregate-domain")
    .onChange(of: selectedDomain) { _ in
      scope = nil
      revealBlocked=false;hidePreviews=false
      resetResults()
      term = ""
      query = ""
      history = []
      revision += 1
      reload += 1
    }
  }

  @ViewBuilder private var visibilityActions: some View {
    Button(tr(revealBlocked ? "隐藏被过滤内容":"显示被过滤内容")){
      if revealBlocked { setReveal(false) } else { confirmReveal = true }
    }
    Button(tr(hidePreviews ? "显示预览内容" : "隐藏预览内容")) {
      hidePreviews.toggle()
      if hidePreviews, case .work(_, let item) = destination, item.onlyPreviews { closeDetail() }
    }
  }

  private func chooseSites() {
    queryFocused = false
    excluded = scope?.excluded ?? []
    siteSaveFailed = false
    choosing = true
  }

  #if os(iOS)
  @available(iOS 17.0, *)
  private var scopeBar: some View {
    let count = scope?.sites.filter { scope?.excluded.contains($0.key) == false }.count ?? 0
    let summary = tr("{count} 个站点已启用").replacingOccurrences(of: "{count}", with: String(count))
    return HStack(spacing: ParkGap.s) {
      if let category, let item = appleCategoryOptions.first(where: { $0.id == category }) {
        Text(tr(item.label)).font(.subheadline.weight(.semibold)).lineLimit(2)
          .accessibilityIdentifier("aggregate-category")
      } else if !availableDomains.isEmpty {
        domainPicker
          .font(.subheadline.weight(.medium))
          .tint(.primary)
          .controlSize(.large)
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .frame(minHeight: 44)
      }
      Spacer(minLength: 0)
      Button(action: chooseSites) {
        HStack(spacing: 6) {
          Image(systemName: "globe")
          if !typeSize.isAccessibilitySize { Text(tr("站点")) }
          if let scope {
            Text("\(count)/\(scope.sites.count)").monospacedDigit()
          }
          Image(systemName: "chevron.down").font(.caption.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(ParkPressStyle())
      .accessibilityLabel(tr("站点"))
      .accessibilityValue(summary)
      .accessibilityIdentifier("aggregate-sites")
      .disabled(scope == nil)
    }
    .padding(.horizontal, ParkGap.l)
  }

  @available(iOS 17.0, *)
  private var sourceMenu: some View {
    Menu {
      ForEach(rows) { row in
        Button { jump(to: row.id) } label: {
          Text(row.site.name ?? row.id)
          if row.error != nil { Image(systemName: "exclamationmark.triangle") }
        }
        .accessibilityIdentifier("aggregate-menu-" + row.id)
      }
    } label: {
      Label(tr("按站点"), systemImage: "list.bullet")
    }
    .accessibilityIdentifier("aggregate-source-menu")
  }

  @available(iOS 17.0, *)
  private func jump(to site: String) {
    queryFocused = false
    sidebarHidden = false
    scrollTarget = site
  }

  @available(iOS 17.0, *)
  private var draftContext: some View {
    HStack(spacing: ParkGap.s) {
      Button {
        queryFocused = false
        query = term
      } label: {
        HStack(spacing: ParkGap.s) {
          Image(systemName: "arrow.uturn.backward.circle")
          Text(term).lineLimit(1).truncationMode(.middle)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
      }
      .accessibilityLabel(tr("恢复") + " " + term)
      .accessibilityIdentifier("aggregate-restore")
      Spacer(minLength: 0)
      if !incognito && !history.isEmpty {
        Menu {
          ForEach(history, id: \.self) { word in
            Button(word) { query = word; submit() }
          }
          Button(tr("清空历史"), role: .destructive) { confirmClear = true }
        } label: {
          Label(tr("最近搜索"), systemImage: "clock.arrow.circlepath")
            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("aggregate-recents")
      }
    }
    .font(.subheadline)
    .padding(.horizontal, ParkGap.l)
  }
  #endif

  private var recentSearches: some View {
    Section {
      ForEach(history, id: \.self) { word in
        HStack(spacing: ParkGap.s) {
          Button {
            query = word
            submit()
          } label: {
            HStack(spacing: ParkGap.m) {
              Image(systemName: "clock").foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityHidden(true)
              Text(word).multilineTextAlignment(.leading).foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(ParkPressStyle())
          Button { editHistory(.remove(term: word)) } label: {
            Image(systemName: "xmark").font(.footnote.weight(.semibold))
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
              .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
              .frame(minWidth: 44, minHeight: 56)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(tr("删除 {value0}").replacingOccurrences(of: "{value0}", with: word))
        }
        .listRowInsets(EdgeInsets(top: 0, leading: ParkGap.l, bottom: 0, trailing: ParkGap.xs))
      }
    } header: {
      HStack {
        Text(tr("最近搜索")).font(.headline).foregroundColor(.primary)
        Spacer(minLength: ParkGap.s)
        Button { confirmClear = true } label: {
          Text(tr("清空"))
            .font(.subheadline.weight(.medium))
            .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .accessibilityLabel(tr("清空历史"))
        .accessibilityIdentifier("aggregate-clear-history")
      }
      .textCase(nil)
    }
  }

  @ViewBuilder private var legacyHeader: some View {
    HStack {
      ParkBackButton(tr("返回"), action: leaveSearch)
      if let group, let row = rows.first(where: { $0.id == group }) {
        Text(row.site.name ?? row.id).font(.headline)
      } else {
        TextField(tr("搜索"), text: $query).focused($queryFocused).onSubmit { submit() }
          .accessibilityIdentifier("aggregate-keyword")
        Button(tr("搜索")) { submit() }.accessibilityIdentifier("aggregate-submit").disabled(scope == nil)
        if metadataOnly && (!query.isEmpty || !term.isEmpty) {
          Button(tr("清空")){query="";term="";group=nil;resetResults();initialConsumed=true;revision+=1}
            .accessibilityIdentifier("reference-clear-search")
        }
        if category == nil { Button(tr("站点"), action: chooseSites).disabled(scope == nil) }
      }
    }.padding(.horizontal)
    if group == nil && !metadataOnly {
      HStack {
        if #available(iOS 16.0, macOS 13.0, *) {
          PasteButton(payloadType: String.self) { values in
            guard let text = values.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            query = text
            submit()
          }.disabled(scope == nil)
        }
        if category == nil && !availableDomains.isEmpty {
          domainPicker
        }
      }.padding(.horizontal)
    }
    if !metadataOnly,scope != nil {
      HStack{
      Menu(tr("筛选")){
        visibilityActions
      }.accessibilityIdentifier("aggregate-result-visibility")
      if group==nil {
        Button(tr("多语言搜索")){queryFocused=false;translatePrompt=true}
          .disabled(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
      }
      }.padding(.horizontal)
    }
  }

  private func resultLabel(_ item: SiteWork, site: InstalledSite, selected: Bool) -> some View {
    let metadata = ParkWorkMetadata.items(for: item, mediaType: item.mediaKind ?? site.mediaType, tr: tr)
    return HStack(spacing: ParkGap.m) {
      VStack(alignment: .leading, spacing: 4) {
        Text(item.title).font(.body.weight(.medium)).foregroundStyle(.primary)
        if !metadata.isEmpty {
          Text(metadata.joined(separator: " · ")).font(.footnote).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
        }
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: selected ? "checkmark.circle.fill" : "chevron.forward")
        .font(selected ? .body : .footnote.weight(.semibold))
        .foregroundColor(selected ? .accentColor : .secondary)
        .frame(width: 20)
        .accessibilityHidden(true)
    }
    .frame(minHeight: 32)
    .contentShape(Rectangle())
  }

  private func sourceHeader(_ site: InstalledSite) -> some View {
    HStack(spacing: ParkGap.s) {
      ParkSiteAvatar(name: site.name ?? site.key, brandColor: site.brandColor)
      Text(site.name ?? site.key).font(.headline).foregroundColor(.primary).textCase(nil)
    }
  }

  private var resultList: some View {
    VStack(alignment: .leading) {
      if historyError && !incognito {
        HStack {Text(tr("保存失败，请重试"));Button(tr("重试")){editHistory(.read)}}.padding(.horizontal)
      }
      if let status {
        Text(tr(status)).padding(.horizontal)
        if scope == nil { Button(tr("重试")) { reload += 1 } }
        else if referenceError{Button(tr("重试")){statusReset();revision+=1}}
      } else if scope == nil { ProgressView() }
      List {
        if !referenceKey.isEmpty,choicesFor==referenceKey,!choices.isEmpty {
          Section(header:Text(tr("选择作品"))){
            ForEach(choices){hit in Button((hit.site.name ?? hit.site.key)+"  "+hit.work){queryFocused=false;show(.direct(hit))}}
          }
        }
        if !suggestionKey.isEmpty && suggestionsFor==suggestionKey {
          ForEach(suggestionSites){source in
            if let words=suggestions[source.key],!words.isEmpty{
              Section(header:Text(source.name ?? source.key)){
                ForEach(words,id:\.keyword){suggestion in
                  Button {
                    queryFocused=false;suggestions=[:];show(.suggestion(source, suggestion.keyword))
                  } label: {
                    VStack(alignment:.leading){Text(suggestion.label);if !suggestion.subtitle.isEmpty {Text(suggestion.subtitle).font(.caption).foregroundStyle(.secondary)}}
                  }
                }
              }
            }
          }
        }
        if group == nil && !incognito && !metadataOnly && query.isEmpty && !history.isEmpty {
          if term.isEmpty || searchRequest == nil { recentSearches }
        }
        ForEach(rows.filter { group == nil || $0.id == group }) { row in
          Section(header: sourceHeader(row.site)) {
            let visible=row.items.filter{!hidePreviews || !$0.onlyPreviews}
            ForEach(visible) { item in
              if metadataOnly ? row.site.metadataDetail : row.site.detail {
                let chosen = isSelected(row.site, item)
                Button {
                  queryFocused = false
                  if !chosen { show(.work(row.site, item)) }
                } label: {
                  resultLabel(item, site: row.site, selected: chosen)
                }
                .buttonStyle(ParkPressStyle())
                .listRowBackground(chosen ? Color.accentColor.opacity(0.12) : nil)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("aggregate-result")
              } else { Text(item.title) }
            }
            if row.busy { ProgressView() }
            else if let error = row.error {
              Text(tr(siteMessage(error)))
              Button(tr("重试")) { Task { await results.batch?.more(site: row.id) } }
            } else if row.hasNext && group == nil && rows.count > 1 {
              Button(tr("查看全部结果")) {
                if case .work(let site, _) = destination, site.key != row.id { closeDetail() }
                group = row.id
              }
                .accessibilityHint(row.site.name ?? row.id)
                .accessibilityIdentifier("results:" + row.id)
            } else if row.hasNext {
              Button(tr("加载更多")) { Task { await results.batch?.more(site: row.id) } }
            } else if visible.isEmpty { Text(tr("暂无内容")) }
          }
          .id(row.id)
        }
        if let scope, status == nil, rows.isEmpty {
          if searchRequest != nil && !scope.sites.contains(where: { !scope.excluded.contains($0.key) }) {
            ParkEmptyState(icon: "globe", title: tr("这个范围没有可搜索的站点"),
                           actionTitle: !scope.sites.isEmpty ? tr("参与搜索的站点") : nil,
                           action: chooseSites)
              .listRowBackground(Color.clear)
          } else if !term.isEmpty {
            if results.receivedSnapshot {
              ParkEmptyState(icon: "magnifyingglass", title: tr("暂无内容"))
            } else {
              ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
          } else if searchRequest != nil && query.isEmpty && (history.isEmpty || incognito) {
            let enabled = scope.sites.filter { !scope.excluded.contains($0.key) }.count
            ParkEmptyState(icon: "magnifyingglass", title: tr("搜索作品"),
                           detail: tr("{count} 个站点已启用").replacingOccurrences(of: "{count}", with: String(enabled)))
              .listRowBackground(Color.clear)
          }
        }
      }
    }
  }

  #if os(iOS)
  @available(iOS 17.0, *)
  private func scopeOverview(_ scope: SearchScope) -> some View {
    let enabled = scope.sites.filter { !scope.excluded.contains($0.key) }
    return List {
      Section {
        if enabled.isEmpty {
          ParkEmptyState(icon: "globe", title: tr("这个范围没有可搜索的站点"))
            .listRowBackground(Color.clear)
        }
        ForEach(enabled) { site in
          SearchSiteLabel(site: site, tr: tr)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("aggregate-included:" + site.key)
        }
      } header: {
        Text(tr("{count} 个站点已启用").replacingOccurrences(of: "{count}", with: enabled.count.formatted()))
          .font(.subheadline.weight(.semibold)).textCase(nil)
          .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
      }
    }
    .listStyle(.insetGrouped)
    .navigationTitle(tr("参与搜索的站点"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !scope.sites.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Button(action: chooseSites) { Label(tr("编辑"), systemImage: "slider.horizontal.3") }
            .accessibilityIdentifier("aggregate-manage-scope")
        }
      }
    }
  }

  private var backButton: some View {
    Button(action: leaveSearch) { Label(tr("返回"), systemImage: "chevron.backward") }
      .accessibilityIdentifier("aggregate-back")
  }

  @available(iOS 17.0, *)
  private var splitSearch: some View {
    NavigationSplitView(columnVisibility: Binding(
      get: { sidebarHidden ? .detailOnly : .all },
      set: { sidebarHidden = $0 == .detailOnly }
    ), preferredCompactColumn: Binding(
      get: { destination != nil ? .detail : .sidebar },
      set: { if $0 == .sidebar { closeDetail() } }
    )) {
      VStack(spacing: 0) {
        if group == nil {
          ParkSearchField(query: $query, focus: $queryFocused, tr: tr, prefix: "aggregate",
                          disabled: scope == nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            submit()
          }
          scopeBar
          if !term.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines) != term {
            draftContext
          }
        }
        // Let the split view choose the list style as it moves between columns.
        ScrollViewReader { proxy in
          resultList
            .scrollContentBackground(.hidden)
            .onChange(of: scrollTarget) { _, site in
              guard let site else { return }
              scrollTarget = nil
              withAnimation(reduceMotion ? nil : ParkMotion.settle) {
                proxy.scrollTo(site, anchor: .top)
              }
            }
        }
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle(rows.first { $0.id == group }?.site.name ?? tr("搜索"))
      .navigationBarTitleDisplayMode(.inline)
      .navigationSplitViewColumnWidth(min: 280, ideal: 344, max: 460)
      .toolbar {
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button(tr("完成")) { queryFocused = false }
            .accessibilityIdentifier("aggregate-dismiss-keyboard")
        }
        if !backInDetail {
          ToolbarItem(placement: .cancellationAction) { backButton }
        }
        if group == nil && rows.count > 1 {
          ToolbarItem(placement: .topBarTrailing) { sourceMenu }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            if group == nil {
              PasteButton(payloadType: String.self) { values in
                guard let text = values.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                query = text
                submit()
              }
              Button { queryFocused = false; translatePrompt = true } label: {
                Label(tr("多语言搜索"), systemImage: "character.bubble")
              }.disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            visibilityActions
          } label: { Label(tr("筛选"), systemImage: "line.3.horizontal.decrease") }
          .disabled(scope == nil)
          .accessibilityIdentifier("aggregate-result-visibility")
        }
      }
    } detail: {
      Group {
        if destination != nil { detail }
        else if group == nil && rows.count > 1 {
          SearchOverview(keyword: term, rows: rows, hidePreviews: hidePreviews, tr: tr, jump: jump)
        } else if group == nil, term.isEmpty, let scope {
          scopeOverview(scope)
        } else { ContentUnavailableView(tr("选择作品"), systemImage: "book.closed") }
      }
      // Only the detail column can contribute to a vertical bar.
      .toolbar {
        if backInDetail && destination == nil {
          ToolbarItem(placement: .cancellationAction) { backButton }
        }
      }
    }
    .navigationSplitViewStyle(.balanced)
    .parkBackAction(leaveSearch)
    .parkEdgeNavigation(enabled: destination == nil || horizontalSize == .regular, split: true)
  }
  #endif

  @ViewBuilder private var singleColumn: some View {
    if destination != nil { detail }
    else { VStack(alignment: .leading) { legacyHeader; resultList } }
  }

  var body: some View {
    Group {
      #if os(iOS)
      if #available(iOS 17.0, *), searchRequest != nil { splitSearch }
      else { singleColumn }
      #else
      singleColumn
      #endif
    }.task(id:referenceKey){
      let key=referenceKey;choices=[];choicesFor=[]
      guard let word=key.first,let lib=InstalledSources.library else{return}
      do{
        let matches=try await session.recognizedSearchWorks(lib,keyword:word,category:domain,linksOnly:false)
        try Task.checkCancellation();guard key==referenceKey else{return}
        choices=matches.map{WorkChoice(site:$0.0,work:$0.1)};choicesFor=key
      }catch{}
    }.task(id:suggestionKey){
      let key=suggestionKey;suggestions=[:];suggestionsFor=key
      guard key.count>2,let library=InstalledSources.library,let word=key.first else{return}
      do{try await Task.sleep(nanoseconds:300_000_000)}catch{return}
      let sites=suggestionSites
      // At most four active suggestion requests. One failing site does not remove another's rows.
      for i in stride(from:0,to:sites.count,by:4){
        await withTaskGroup(of:(String,[SiteQuerySuggestion]).self){g in
          for source in sites[i..<min(i+4,sites.count)]{
            g.addTask{[session,locale] in
              let value=(try? await session.querySuggestions(library,site:source,keyword:word,locale:locale)) ?? []
              return (source.key,value)
            }
          }
          for await (source,value) in g{
            guard !Task.isCancelled,key==suggestionKey else{g.cancelAll();return}
            suggestions[source]=value
          }
        }
        if Task.isCancelled || key != suggestionKey{return}
      }
    }.onChange(of:incognito){_ in
      confirmClear = false
      historyEpoch=UUID();history=[];historyError=false;initialConsumed=true
      queryFocused=false;suggestions=[:];closeDetail()
      choices=[];choicesFor=[]
      translatedWords=[];translatePrompt=false
      revealBlocked=false;hidePreviews=false
      query="";term="";resetResults();group=nil;revision+=1;reload+=1
    }.task(id: reload) {
      do {
        guard let library = InstalledSources.library else { throw SiteReadError.malformed }
        if category == nil && !metadataOnly {
          let all = try await session.searchScope(library, preferred: preferred)
          try Task.checkCancellation()
          let available = Set(all.sites.compactMap(\.category))
          let known = appleCategoryOptions.map(\.id)
          availableDomains = known.filter(available.contains) + available.subtracting(known).sorted()
        }
        let next = try await session.searchScope(library, category: domain, preferred: preferred, metadataOnly: metadataOnly)
        try Task.checkCancellation()
        scope = next
        if !metadataOnly && !incognito {
          let key=historyScope, stamp=historyEpoch
          do {
            let saved=try await session.searchHistory(key)
            try Task.checkCancellation()
            if stamp==historyEpoch && key==historyScope {history=saved;historyError=false}
          }catch {
            try Task.checkCancellation()
            if stamp==historyEpoch && key==historyScope {historyError=true}
          }
        }
        if !initialConsumed && !initialKeyword.isEmpty && term.isEmpty { initialConsumed=true;query = initialKeyword; submit() }
        status = nil
      } catch { if !Task.isCancelled { status = "站点加载失败，请重试" } }
    }.task(id: revision) {
      guard let library = InstalledSources.library, let scope, !term.isEmpty, results.batch == nil else { return }
      let request = revision
      if translatedWords.isEmpty && !metadataOnly {
        let word=term,key=referenceKey
        // Pure manifest lookup happens before an ordinary search can transmit a recognized work URL.
        do {
          let matches=try await session.recognizedSearchWorks(library,keyword:word,category:domain,linksOnly:true)
          try Task.checkCancellation(); guard request == revision, term == word else { return }
          if !matches.isEmpty{
            resetResults();term=""
            let found=matches.map{WorkChoice(site:$0.0,work:$0.1)}
            if found.count==1{show(.direct(found[0]))}else{choices=found;choicesFor=key}
            return
          }
        }catch {if !Task.isCancelled{referenceError=true;status="站点加载失败，请重试"};return}
      }
      guard !Task.isCancelled, request == revision, results.batch == nil else { return }
      let batch = AggregateSearch(session: session, library: library, keyword: term, scope: scope,revealBlocked:revealBlocked && !metadataOnly,translatedKeywords:translatedWords)
      results.start(batch)
    }
    .parkFeedback(.selection, trigger: scopeFeedback)
    .alert(tr("清空历史记录？"), isPresented: $confirmClear) {
      Button(tr("取消"), role: .cancel) {}
      Button(tr("清空"), role: .destructive) { editHistory(.clear) }
    } message: {
      Text(tr("搜索历史"))
    }
    .alert(tr("内容已屏蔽"),isPresented:$confirmReveal){
      Button(tr("取消"),role:.cancel){};Button(tr("继续")){setReveal(true)}
    }
    .sheet(isPresented: $choosing) {
      sitePicker
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .alert(tr("保存失败，请重试"), isPresented: $siteSaveFailed) {
          Button(tr("取消"), role: .cancel) {}
          Button(tr("重试"), action: applySites)
        }
        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
    }
    .sheet(isPresented:$translatePrompt){
      SearchTranslationPanel(session:session,library:InstalledSources.library,original:query.trimmingCharacters(in:.whitespacesAndNewlines),tr:tr,
                             close:{translatePrompt=false},accepted:{words in translatePrompt=false;submit(translations:words)})
        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured).allowsHitTesting(!obscured)
    }
  }

  private var siteOptions: some View {
    List {
      ForEach(scope?.sites ?? []) { site in
        Toggle(site.name ?? site.key, isOn: Binding(get: { !excluded.contains(site.key) }, set: { include in
          if include { excluded.remove(site.key) } else { excluded.insert(site.key) }
        }))
      }
    }
  }

  @ViewBuilder private var siteList: some View {
    #if os(iOS)
    if #available(iOS 17.0, *) {
      SearchSiteOptions(sites: scope?.sites ?? [], excluded: $excluded, tr: tr)
    } else { siteOptions }
    #else
    siteOptions
    #endif
  }

  @ViewBuilder private var sitePicker: some View {
    if #available(iOS 16.0, macOS 13.0, *) {
      NavigationStack {
        siteList
          .navigationTitle(tr("站点"))
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button { choosing = false } label: {
                Label(tr("取消"), systemImage: "xmark").foregroundStyle(.primary)
              }
            }
            ToolbarItem(placement: .confirmationAction) {
              if saving { ProgressView() }
              else {
                Button(action: applySites) {
                  Label(tr("应用"), systemImage: "checkmark")
                }
                .accessibilityIdentifier("aggregate-apply")
              }
            }
          }
      }
    } else {
      VStack(alignment: .leading) {
        Text(tr("站点")).font(.headline)
        siteOptions
        HStack {
          Button(tr("取消")) { choosing = false }
          Spacer()
          Button(tr("应用"), action: applySites)
        }
      }.padding()
    }
  }

  private func applySites() {
    guard !saving else { return }
    guard excluded != scope?.excluded else { choosing = false; return }
    saving = true
    Task {
      defer { saving = false }
      do {
        guard let library = InstalledSources.library else { throw SiteReadError.malformed }
        try await session.setSearchExcluded(excluded)
        scope = try await session.searchScope(library, category: domain, preferred: preferred, metadataOnly: metadataOnly)
        status = nil
        choosing = false
        group = nil
        resetResults()
        scopeFeedback += 1
        revision += 1
      } catch { siteSaveFailed = true }
    }
  }

  private func resetResults() {
    closeDetail()
    results.reset()
  }

  private func setReveal(_ flag:Bool){
    guard revealBlocked != flag else{return}
    revealBlocked=flag;resetResults();revision+=1
  }

  private func editHistory(_ edit: KeywordHistoryEdit) {
    guard !incognito && !metadataOnly else{return}
    let key=historyScope, stamp=historyEpoch
    Task {
      do {
        let saved = try await session.searchHistory(key,edit: edit)
        if stamp==historyEpoch && key == historyScope { history = saved; historyError = false }
      } catch { if stamp==historyEpoch && key == historyScope { historyError = true } }
    }
  }

  private func submit(translations:[String]=[]) {
    guard scope != nil else { return }
    statusReset()
    translatedWords=translations
    queryFocused=false;suggestions=[:]
    group = nil
    term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !metadataOnly && !incognito && !term.isEmpty { editHistory(.remember(term: term)) }
    resetResults()
    revision += 1
  }
  private func statusReset(){if referenceError{referenceError=false;status=nil}}
}

@MainActor struct SearchTranslationPanel:View {
  let session:ProgressSession
  let library:SourceLibrary?
  let original:String?
  let tr:(String)->String
  let close:()->Void
  let accepted:([String])->Void
  private let languages=[("zh-CN","简体中文"),("zh-TW","繁體中文"),("en","English"),("ja","日本語"),("ko","한국어"),("es","Español"),("ru","Русский"),("ar","العربية")]
  @State private var selected=Set<String>()
  @State private var ready=false
  @State private var error:String?
  @State private var loadID=0
  @State private var operation:Task<Void,Never>?
  @State private var generation=UUID()
  @ViewBuilder private var confirm: some View {
    if operation != nil {
      ProgressView()
    } else {
      Button(tr(original == nil ? "保存" : "多语言搜索")) { apply() }
        .disabled(!ready || (original != nil && (selected.isEmpty || original?.isEmpty == true || library == nil)))
        .accessibilityIdentifier("search-translation-confirm")
    }
  }

  var body: some View {
    LibraryForm(title: tr("目标语言"), cancel: tr("取消"), saving: false,
                onCancel: { cancel(); close() }, finish: confirm) {
      if !ready {
        if let error {
          Text(tr(error))
          Button(tr("重试")) { self.error = nil; loadID += 1 }
        } else { ProgressView() }
      }
      if let original {
        Section {
          Text(verbatim: original).textSelection(.enabled)
          Text(tr("将关键词翻译为所选语言，同时搜索原词和译词并合并结果。")).font(.callout)
          Text(tr("翻译时，所选标题、简介、标签、评论、正文、字幕、弹幕及搜索词会发送给 Google 翻译。已命中当前语言词包的内容不发送；账号凭据、Cookie 和阅读记录不作为翻译数据发送。"))
            .font(.footnote).fixedSize(horizontal: false, vertical: true)
        }
      }
      if ready {
        Section {
          ForEach(languages.indices, id: \.self) { index in
            let (code, name) = languages[index]
            Toggle(name, isOn: Binding(get: { selected.contains(code) }, set: { on in
              if on { selected.insert(code) } else { selected.remove(code) }
            }))
            .accessibilityIdentifier("search-translation-" + code)
          }
        }.disabled(operation != nil)
      }
    }
    .alert(error.map(tr) ?? "", isPresented: Binding(
      get: { ready && error != nil }, set: { if !$0 { error = nil } }
    )) { Button(tr("确定"), role: .cancel) {} }
    .task(id: loadID) {
      do {
        let words = try await session.searchTranslationTargets()
        try Task.checkCancellation()
        selected = Set(words)
        ready = true
      } catch { if !Task.isCancelled { self.error = "保存失败，请重试" } }
    }
    .onDisappear { cancel() }
  }
  private func cancel(){generation=UUID();operation?.cancel();operation=nil}
  private func apply(){
    guard ready,operation==nil else{return}
    let targets=languages.map{$0.0}.filter(selected.contains)
    let ticket=UUID();generation=ticket;error=nil
    operation=Task{
      defer{if ticket==generation{operation=nil}}
      do{
        try await session.setSearchTranslationTargets(targets);try Task.checkCancellation()
        guard let original else{close();return}
        guard let library else{throw SiteReadError.malformed}
        var words:[String]=[]
        // A failed language does not discard other translations. Scope stays inside this sheet.
        for target in targets{
          try Task.checkCancellation()
          if let result=try? await session.translateTag(original,locale:target,library:library){
            let word=result.trimmingCharacters(in:.whitespacesAndNewlines)
            if !word.isEmpty{words.append(word)}
          }
        }
        try Task.checkCancellation()
        guard !words.isEmpty else{throw SiteReadError.malformed}
        var seen=Set([original.lowercased()])
        let unique=words.filter{seen.insert($0.lowercased()).inserted}
        if ticket==generation{accepted(unique)}
      }catch{if !Task.isCancelled,ticket==generation{self.error=original==nil ? "保存失败，请重试":"翻译失败，请重试"}}
    }
  }
}
