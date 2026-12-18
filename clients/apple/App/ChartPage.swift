import ParkCore
import SwiftUI

@MainActor struct ChartPage: View {
  let session: ProgressSession
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var charts: [SiteChart]?
  @State private var active: SiteChart?
  @State private var settings: ChartSettings?
  @State private var busy = false
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    ParkDiscoveryPage(title: tr("排行榜"), backTitle: tr("返回"), back: back, actions: { EmptyView() }) {
      if let error {
        ParkEmptyState(icon: "exclamationmark.circle", title: tr(error),
                       actionTitle: tr("重试"), action: { attempt += 1 })
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let charts, charts.isEmpty {
        ParkEmptyState(icon: "chart.bar", title: tr("暂无可用排行榜"))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let charts, let active, let settings, let library = InstalledSources.library {
        ChartResults(session: session, library: library, chart: active, charts: charts,
                     locale: locale, incognito: incognito, tr: tr, settings: settings,
                     saved: { self.settings = $0 }) {
          boardMenu(active, charts, settings)
        }
        .id(active.id)
      } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }.task(id: attempt) {
      do {
        guard let library = InstalledSources.library else { throw SiteReadError.malformed }
        let boards = try await session.charts(library, locale: locale)
        let saved = try await session.chartSettings()
        try Task.checkCancellation()
        charts = boards; settings = saved; active = saved.board(in: boards); error = nil
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }
  }

  private func select(_ board: SiteChart?) {
    guard let board, board.id != active?.id, !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do { settings = try await session.rememberChart(board); active = board }
      catch { self.error = "保存失败，请重试" }
    }
  }
  private func boardMenu(_ active: SiteChart, _ boards: [SiteChart], _ settings: ChartSettings) -> some View {
    let rows = boards.filter { $0.category == active.category }
    let group = rows.filter { $0.section == active.section }
    return Menu {
      Section {
        choice(categoryName(active.category), boards.map(\.category), categoryName) {
          select(settings.board(in: boards, category: $0))
        }
        choice(sectionName(active.section), rows.map(\.section), sectionName) {
          select(settings.board(in: boards, category: active.category, section: $0))
        }
        choice(kindName(active.kind), group.map(\.kind), kindName) {
          select(settings.board(in: boards, category: active.category, section: active.section, kind: $0))
        }
      }
      Section {
        ForEach(group.filter { $0.kind == active.kind }) { board in
          Button { select(board) } label: {
            if board.id == active.id { Label(boardLabel(board), systemImage: "checkmark") }
            else { Text(boardLabel(board)) }
          }.accessibilityIdentifier("chart-board:" + board.id)
        }
      }
    } label: {
      HStack(spacing: ParkGap.s) {
        VStack(alignment: .leading, spacing: ParkGap.xs) {
          Text(boardLabel(active)).font(.headline).foregroundStyle(.primary)
          Text([categoryName(active.category), sectionName(active.section), kindName(active.kind)].joined(separator: " · "))
            .font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
        }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
      }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
    }
    .disabled(busy)
    .accessibilityIdentifier("chart-select")
  }

  private func boardLabel(_ board: SiteChart) -> String { (board.site.name ?? board.site.key) + " · " + board.label }
  private func choice(_ title: String, _ keys: [String], _ label: @escaping (String) -> String,
                      _ change: @escaping (String) -> Void) -> some View {
    var seen = Set<String>()
    let values = keys.filter { seen.insert($0).inserted }
    return Group {
      if values.count > 1 {
        Menu(title) { ForEach(values, id: \.self) { key in Button(label(key)) { change(key) } } }
      }
    }
  }
  private func sectionName(_ id: String) -> String { tr(id == "market" ? "市场排行榜" : "站点排行榜") }
  private func kindName(_ id: String) -> String { tr(["work":"作品榜","seller":"卖家榜","actress":"女优榜","genre":"分类榜"][id] ?? id) }
  private func categoryName(_ id: String) -> String {
    tr(["feed":"吃瓜","gallery":"三次元美图","illustration":"二次元美图","doujin":"本子","anime":"里番",
        "jav":"JAV","adult":"成人视频","shortvideo":"短视频","aiDrama":"AI短剧","recording":"录播",
        "live":"直播","asmr":"音声","novel":"小说","tavern":"酒馆","onlineGame":"在线游戏","game":"游戏资源","other":"创作社区"][id] ?? id)
  }
}

@MainActor private struct ChartResults<BoardMenu: View>: View {
  @Environment(\.openURL) private var openURL
  let session: ProgressSession
  let library: SourceLibrary
  let chart: SiteChart
  let charts: [SiteChart]
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let settings: ChartSettings
  let saved: (ChartSettings) -> Void
  @ViewBuilder let boardMenu: () -> BoardMenu
  @Environment(\.colorScheme) private var scheme
  @Environment(\.sizeCategory) private var size
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @StateObject private var prompt = SitePrompt()
  @State private var definitions: [PluginOption]?
  @State private var values: [String: PluginOptionValue] = [:]
  @State private var rows = [SiteWork]()
  @State private var candidates = [InstalledSite]()
  @State private var searchSites = [InstalledSite]()
  @State private var cursor: String?
  @State private var offset = 0
  @State private var page = 1
  @State private var more = true
  @State private var loading = true
  @State private var error: String?
  @State private var revision = 0
  @State private var replacing=false
  @State private var expanded=Set<String>()
  @State private var revealBlocked=false
  @State private var confirmReveal=false
  @State private var original: URL?
  @State private var originalReady = false
  @State private var originalFailed = false
  @State private var failedExternal:URL?
  @State private var search: String?
  @State private var work: String?
  @State private var info: SiteWork?
  @State private var filters = false
  @State private var configuring = false
  @State private var committing = false

  var body: some View {
    Group {
      if let original {
        VStack {
          ParkBackButton(tr("返回")) { self.original = nil }
          IsolatedSitePage(policy: .confirmation(original), originalSite: incognito ? nil : chart.site.key,
                           ready: $originalReady, failed: $originalFailed)
          if originalFailed { Text(tr("站点加载失败，请重试")) }
          else if !originalReady { ProgressView() }
        }
      } else if let search {
        AggregateSearchPage(session: session, locale: locale, incognito: incognito, tr: tr, back: { self.search = nil },
                            initialKeyword: search, category: chart.category, preferred: settings.searchSources?[chart.category])
      } else if let work {
        SiteDetails(session: session, library: library, site: chart.site, workId: work, preview: nil,
                    locale: locale, incognito: incognito, tr: tr) { self.work = nil }
      } else if let info {
        ChartInformation(session: session, library: library, chart: chart, row: info, sites: candidates,
                         preferred: settings.detailSources?[chart.category], locale: locale,
                         incognito: incognito, tr: tr) { self.info = nil }
      } else {
        List {
          Section {
            VStack(alignment: .leading, spacing: ParkGap.xs) {
              if size.isAccessibilityCategory {
                boardMenu()
                controls
              } else {
                HStack(spacing: ParkGap.s) { boardMenu(); controls }
              }
              if !chart.metric.isEmpty {
                Text(chart.metric).font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
              }
            }
            .buttonStyle(.borderless).tint(.primary)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
          }
          ForEach(rows) { row in rankedWork(row) }
          if let error { Text(tr(error)); Button(tr("重试")) { revision += 1 } }
          else if loading { ProgressView() }
          else if more { Button(tr("加载更多")) { revision += 1 } }
          else if rows.isEmpty { Text(tr("暂无内容")) }
        }
      }
    }
    #if os(iOS)
    .modifier(DiscoveryBarHidden(inside: original != nil || search != nil || work != nil || info != nil))
    #endif
    .task(id: revision) {
      loading = true; error = nil
      defer { if !Task.isCancelled { loading = false } }
      do {
        if definitions == nil {
          candidates = try await session.chartDetailSites(library, chart: chart, charts: charts)
          searchSites = try await session.searchScope(library, category: chart.category).sites
          let defs = try await prompt.perform { try await session.chartOptions(library, chart: chart, confirmation: $0) }
          let resolved = settings.values(for: chart, definitions: defs)
          if settings.selected != chart.id || settings.options?[chart.id] != resolved {
            saved(try await session.rememberChart(chart, values: resolved))
          }
          try Task.checkCancellation()
          definitions = defs; values = resolved
        }
        let reset=replacing, n=reset ? 1:page, start=reset ? 0:offset, token=reset ? nil:cursor
        let result = try await prompt.perform {
          try await session.chartPage(library, chart: chart, page:n, offset:start, cursor:token, values: values, confirmation: $0,revealBlocked:revealBlocked)
        }
        try Task.checkCancellation()
        rows=SourceResultsMerge.page(rows,result.items,replace:reset,id:\.id)
        expanded.formIntersection(Set(rows.map(\.id)))
        cursor=result.cursor;more=result.hasNext;offset=start+result.receivedCount;page=n+1;replacing=false
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
    .alert(tr("内容已屏蔽"),isPresented:$confirmReveal){
      Button(tr("取消"),role:.cancel){};Button(tr("继续")){setReveal(true)}
    }
    .sheet(isPresented: $filters) {
      PluginFilterForm(localize: chart.localized, definitions: definitions ?? [], values: values, tr: tr) { next, _, _, _ in
        let state = try await session.rememberChart(chart, values: next)
        saved(state); values = next; page = 1; offset = 0; cursor = nil; rows = []; expanded=[];more = true;replacing=false; revision += 1
      }
    }
    .sheet(isPresented: $configuring) {
      ParkDiscoveryPage(title: tr("排行榜配置"), backTitle: tr("返回"), back: { configuring = false },
                        sheet: true, actions: { EmptyView() }) {
        Form {
          Picker(tr("详情站点"), selection: Binding(
            get: { settings.detailSources?[chart.category] ?? "" }, set: { configure(detail: $0) }
          )) {
            Text(tr("源站优先")).tag("")
            ForEach(candidates) { site in Text(site.name ?? site.key).tag(site.key) }
          }.pickerStyle(.menu)
          Picker(tr("搜索站点"), selection: Binding(
            get: { settings.searchSources?[chart.category] ?? "" }, set: { configure(search: $0) }
          )) {
            Text(tr("全部")).tag("")
            Text(tr("域首选项")).tag("preferred")
            ForEach(searchSites) { site in Text(site.name ?? site.key).tag(site.key) }
          }.pickerStyle(.menu)
          if let error { Text(tr(error)) }
        }
      }.disabled(committing).interactiveDismissDisabled(committing)
    }
  }

  private var controls: some View {
    HStack(spacing: ParkGap.xs) {
      if let definitions, !definitions.isEmpty {
        Button { filters = true } label: {
          Label(tr("筛选"), systemImage: "line.3.horizontal.decrease.circle").frame(minWidth: 44, minHeight: 44)
        }
      }
      Button { replacing = true; revision += 1 } label: {
        Label(tr("刷新"), systemImage: "arrow.clockwise").frame(minWidth: 44, minHeight: 44)
      }
      .disabled(loading || committing).accessibilityIdentifier("chart-refresh-current")
      Menu {
        Button(tr("排行榜配置")) { configuring = true }
        Button(tr(revealBlocked ? "隐藏已屏蔽内容" : "显示已屏蔽内容")) {
          if revealBlocked { setReveal(false) } else { confirmReveal = true }
        }.disabled(committing).accessibilityIdentifier("chart-reveal-this-board")
      } label: {
        Label(tr("更多"), systemImage: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
      }.accessibilityIdentifier("chart-more")
    }
    .labelStyle(.iconOnly)
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var horizontalSize
  #endif

  private var inlineActions: Bool {
    #if os(iOS)
    horizontalSize == .regular && !size.isAccessibilityCategory
    #else
    false
    #endif
  }

  private func rankedWork(_ row: SiteWork) -> some View {
    VStack(alignment: .leading, spacing: ParkGap.xs) {
      if inlineActions {
        HStack(spacing: ParkGap.l) {
          rankHeading(row)
          rankActions(row).frame(width: row.rankingLink == nil ? 220 : 276)
        }
      } else {
        rankHeading(row)
        rankActions(row)
      }
      if let url = row.rankingLink, failedExternal == url {
        Text(tr("无法打开原站，请稍后重试")).font(.subheadline)
      }
    }.padding(.top, ParkGap.xs)
  }

  private func rankHeading(_ row: SiteWork) -> some View {
    let showing = expanded.contains(row.id)
    let moreText = showing || size.isAccessibilityCategory
    return Button {
      withAnimation(reduceMotion ? nil : ParkMotion.settle) {
        if showing { expanded.remove(row.id) } else { expanded.insert(row.id) }
      }
    } label: {
      HStack(alignment: .top, spacing: ParkGap.m) {
        if let rank = row.rankingPosition, !size.isAccessibilityCategory {
          Text(rank.formatted()).font(.title3.bold().monospacedDigit())
            .foregroundColor(.primary)
            .frame(minWidth: 40, minHeight: 44)
            .background((rank <= 3 ? Color.accentColor.opacity(0.16) : ParkPalette.surfaceHighest(scheme)),
                        in: RoundedRectangle(cornerRadius: ParkRadii.small, style: .continuous))
            .accessibilityLabel(tr("第 {rank} 名").replacingOccurrences(of: "{rank}", with: rank.formatted()))
        }
        VStack(alignment: .leading, spacing: ParkGap.xs) {
          if let rank = row.rankingPosition, size.isAccessibilityCategory {
            Text(tr("第 {rank} 名").replacingOccurrences(of: "{rank}", with: rank.formatted()))
          }
          Text(row.title).font(.headline).foregroundColor(.primary)
          if let subtitle = row.subtitle, !subtitle.isEmpty { Text(subtitle) }
          if let description = row.description, !description.isEmpty { Text(description) }
          if let count = row.rankingWorkCount {
            Text(tr("作品数：{count}").replacingOccurrences(of: "{count}", with: count.formatted()))
          }
        }
        .font(.subheadline).foregroundColor(ParkPalette.onSurfaceVariant(scheme))
        .lineLimit(moreText ? nil : 2).fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        Image(systemName: showing ? "chevron.up" : "chevron.down")
          .font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
      }.contentShape(Rectangle())
    }
    .buttonStyle(ParkPressStyle())
    .accessibilityValue(tr(showing ? "收起" : "展开"))
    .accessibilityIdentifier("chart-row:" + row.id)
  }

  private func rankActions(_ row: SiteWork) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilityCategory ? 180 : 104), alignment: .leading)]) {
      if let own = chart.workID(for: row) {
        Button { work = own } label: { actionLabel("打开", "book") }
      } else if chart.kind != "seller" {
        Button { search = row.rankingKeyword } label: { actionLabel("搜索", "magnifyingglass") }
      }
      if chart.kind == "work" && !candidates.isEmpty {
        Button { info = row } label: { actionLabel("详情", "info.circle") }
      }
      if let url = row.rankingLink {
        if chart.owns(url) {
          Button { originalReady = false; originalFailed = false; original = url } label: {
            actionLabel("打开原站", "globe")
          }
        } else {
          Button {
            failedExternal = nil
            openURL(url) { ok in if !ok { failedExternal = url } }
          } label: { actionLabel("在浏览器中打开", "safari") }
        }
      }
    }.buttonStyle(ParkPressStyle())
  }

  private func actionLabel(_ key: String, _ symbol: String) -> some View {
    Label(tr(key), systemImage: symbol).font(.subheadline.weight(.medium))
      .foregroundColor(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
  }

  private func setReveal(_ value:Bool){
    revealBlocked=value;rows=[];expanded=[];page=1;offset=0;cursor=nil;more=true;replacing=true;revision+=1
  }

  private func configure(search: String? = nil, detail: String? = nil) {
    guard !committing else { return }
    committing = true
    Task {
      defer { committing = false }
      do {
        saved(try await session.rememberChart(chart, searchSite: search, detailSite: detail))
        configuring = false
      } catch { self.error = "保存失败，请重试" }
    }
  }
}

@MainActor struct PluginFilterForm: View {
  let localize: (String) -> String
  let definitions: [PluginOption]
  @State var values: [String: PluginOptionValue]
  let tr: (String) -> String
  var query: ((PluginOption, [String: PluginOptionValue]) -> SiteFilterQuery?)? = nil
  var load: ((SiteFilterQuery) async throws -> [PluginOption.Choice])? = nil
  var commonRules: [String: SiteCommonRule] = [:]
  var sharedDimensions: Set<String> = []
  @State var limits: [String: [String: String]] = [:]
  var allowsDates = false
  @State var dates: ClosedRange<Date>? = nil
  @State var remember: Bool? = nil
  let apply: ([String: PluginOptionValue], [String: [String: String]], ClosedRange<Date>?, Bool?) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var active: String?
  @State private var choices: [SiteFilterQuery: [PluginOption.Choice]] = [:]
  @State private var expiry: [SiteFilterQuery: Date] = [:]
  @State private var busy = false
  @State private var failed = false

  private func change(_ option: PluginOption, _ value: PluginOptionValue) {
    guard values[option.key] != value else { return }
    SiteBrowseOptions.reset([option.key], in: definitions, values: &values)
    values[option.key] = value
  }

  private func pick(_ option: PluginOption, _ choice: PluginOption.Choice, remote: Bool) -> some View {
    let selected = values[option.key]
    let members: [PluginOptionValue] = { if case .list(let group) = selected { return group }; return [] }()
    return Button {
      if option.type == "multi" {
        change(option, .list(members.contains(choice.value) ? members.filter { $0 != choice.value } : members + [choice.value]))
      } else { change(option, choice.value) }
    } label: {
      HStack {
        Text(remote ? choice.label : localize(choice.label)); Spacer()
        if selected == choice.value || members.contains(choice.value) { Image(systemName: "checkmark") }
      }
    }
  }

  @ViewBuilder private func commonFields(_ dimensions: [String]) -> some View {
    let labels = ["pages": "页数", "likes": "点赞数", "duration": "时长", "score": "评分", "favorites": "收藏数"]
    ForEach(dimensions, id: \.self) { dimension in
      if let rule = commonRules[dimension], let label = labels[dimension] {
        VStack(alignment: .leading) {
          Text(tr(label)).font(.headline)
          ForEach(["min", "max"].filter(rule.range.contains), id: \.self) { key in
            TextField(tr(key == "min" ? "最小值" : "最大值"), text: Binding(
              get: { limits[dimension]?[key] ?? "" },
              set: { limits[dimension, default: [:]][key] = $0 }))
          }
          if !rule.sort.isEmpty {
            Picker(tr("排序"), selection: Binding(get: { limits[dimension]?["order"] ?? "" }, set: { order in
              if !order.isEmpty {
                for other in SiteCommonRule.dimensions where other != dimension { limits[other]?["order"] = nil }
              }
              limits[dimension, default: [:]]["order"] = order
            })) {
              Text(tr("不限")).tag("")
              if rule.sort.contains("asc") { Text(tr("升序")).tag("asc") }
              if rule.sort.contains("desc") { Text(tr("降序")).tag("desc") }
            }
          }
        }
      }
    }
  }

  var body: some View {
    VStack {
      List {
        if allowsDates {
          if let dates {
            DatePicker(tr("开始日期"), selection: Binding(get: { dates.lowerBound }, set: {
              self.dates = Calendar(identifier: .gregorian).startOfDay(for: $0)...dates.upperBound
            }), in: ...dates.upperBound, displayedComponents: .date)
            DatePicker(tr("结束日期"), selection: Binding(get: { dates.upperBound }, set: {
              self.dates = dates.lowerBound...Calendar(identifier: .gregorian).startOfDay(for: $0)
            }), in: dates.lowerBound..., displayedComponents: .date)
            Button(tr("清除日期")) { self.dates = nil }
          } else {
            Button(tr("日期范围")) {
              let today = Calendar(identifier: .gregorian).startOfDay(for: Date())
              dates = today...today
            }
          }
        }
        ForEach(definitions) { option in
          let label = localize(option.label ?? option.key)
          Section(header: Text(label)) {
            if option.dynamic == true, let query, let load {
              let request = query(option, values)
              Button(label) { active = active == option.key ? nil : option.key }.disabled(request == nil)
              if active == option.key, let request {
                RemoteFilterChoices(load: {
                  if let cached = choices[request], let end = expiry[request], end > Date() { return cached }
                  let rows = try await load(request)
                  try Task.checkCancellation()
                  choices[request] = rows
                  expiry[request] = Date().addingTimeInterval(120)
                  return rows
                }, tr: tr) { row in pick(option, row, remote: true) }.id(request)
              }
            } else if let options = option.values, !options.isEmpty {
              ForEach(options, id: \.value) { pick(option, $0, remote: false) }
            } else if option.type == "switch" {
              Toggle(label, isOn: Binding(get: { values[option.key] == .flag(true) }, set: { change(option, .flag($0)) }))
            } else if option.type != "select" && option.type != "multi" {
              let text = Binding<String>(get: {
                switch values[option.key] {
                case .text(let s): return s
                case .number(let n): return NSDecimalNumber(decimal: n).stringValue
                default: return ""
                }
              }, set: { change(option, .text($0)) })
              if option.type == "password" || option.secret == true { SecureField(label, text: text) }
              else { TextField(label, text: text) }
            }
          }
        }
        let dimensions = SiteCommonRule.dimensions.filter { commonRules[$0] != nil }
        commonFields(dimensions.filter { !sharedDimensions.contains($0) })
        let shared = dimensions.filter(sharedDimensions.contains)
        if !shared.isEmpty { Section(header: Text(tr("通用筛选"))) { commonFields(shared) } }
        if remember != nil {
          Toggle(tr("记住筛选项"), isOn: Binding(get: { remember == true }, set: { remember = $0 }))
        }
      }
      if failed { Text(tr("保存失败，请重试")) }
      HStack {
        Button(tr("取消")) { dismiss() }
        Button(tr("重置")) {
          active = nil
          values = SiteBrowseOptions.defaults(definitions)
          dates = nil
          limits = [:]
          if remember != nil { remember = false }
          failed = false
        }
        Button(tr("应用")) {
          busy = true
          Task {
            defer { busy = false }
            do {
              var next = values
              for option in definitions where option.type == "number" {
                if case .text(let input) = next[option.key] {
                  if input.isEmpty { next[option.key] = option.defaultValue; continue }
                  let n = try SiteCommonRule.number(input)
                  guard option.min.map({ n >= $0 }) ?? true,
                        option.max.map({ n <= $0 }) ?? true else { throw SiteReadError.malformed }
                  next[option.key] = .number(n)
                }
              }
              _ = try SiteCommonRule.validated(limits, rules: commonRules)
              try await apply(next, limits, dates, remember); dismiss()
            } catch { failed = true }
          }
        }
      }
    }.padding().disabled(busy).interactiveDismissDisabled(busy)
  }
}

@MainActor private struct RemoteFilterChoices<Choice: View>: View {
  let load: () async throws -> [PluginOption.Choice]
  let tr: (String) -> String
  @ViewBuilder let choice: (PluginOption.Choice) -> Choice
  @State private var rows: [PluginOption.Choice]?
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    Group {
      if let rows {
        if rows.isEmpty { Text(tr("暂无内容")) }
        ForEach(rows, id: \.value) { choice($0) }
      } else if failed { Button(tr("重试")) { attempt += 1 } }
      else { ProgressView() }
    }.task(id: attempt) {
      failed = false
      do {
        let found = try await load()
        try Task.checkCancellation()
        rows = found
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

@MainActor private struct ChartInformation: View {
  let session: ProgressSession
  let library: SourceLibrary
  let chart: SiteChart
  let row: SiteWork
  let sites: [InstalledSite]
  let preferred: String?
  let locale: String
  let incognito: Bool
  let tr: (String) -> String
  let back: () -> Void
  @StateObject private var prompt = SitePrompt()
  @State private var choice: String?
  @State private var references = [ChartReference]()
  @State private var works = [SiteWork]()
  @State private var detail: ChartReference?
  @State private var work: String?
  @State private var selectedID: String?
  @State private var automatic = false
  @State private var loading = true
  @State private var error: String?
  @State private var attempt = 0

  private var ordered: [InstalledSite] {
    sites.filter { $0.key == chart.site.key } + sites.filter { $0.key != chart.site.key }
  }
  private var site: InstalledSite? {
    ordered.first { $0.key == choice } ?? ordered.first { $0.key == preferred } ?? ordered.first
  }
  private func closeDetail() {
    if automatic { back() }
    else { selectedID = nil; detail = nil; work = nil }
  }

  var body: some View {
    Group {
      if let work, let site {
        SiteDetails(session: session, library: library, site: site, workId: work,
                    preview: works.first { $0.id == work }, locale: locale, incognito: incognito, tr: tr, close: closeDetail)
      } else {
        ParkBackList(title: tr("返回"), back: detail != nil || selectedID != nil ? closeDetail : back) {
          if let detail {
            Text(detail.title).font(.headline)
            ReferenceCodeActions(session:session,code:detail.code,domain:chart.category,locale:locale,incognito:incognito,tr:tr)
            if let description = detail.description { Text(description) }
            if let site {ReferenceResources(session:session,library:library,site:site,item:detail,tr:tr).id([site.key,detail.id])}
          } else {
            Text(row.title).font(.headline)
            if let error { Text(tr(error)); Button(tr("重试")) { attempt += 1 } }
            else if loading { ProgressView() }
            else if references.isEmpty && works.isEmpty { Text(tr("未找到作品资料")) }
            else {
              Text(tr("选择作品"))
              ForEach(references) { item in Button(item.title) { automatic = false; selectedID = item.id; attempt += 1 } }
              ForEach(works) { item in Button(item.title) { automatic = false; work = item.id } }
            }
            if !loading && (error != nil || (references.isEmpty && works.isEmpty) || preferred.flatMap({ key in sites.first { $0.key == key } }) == nil) {
              ForEach(ordered.filter { $0.key != site?.key }) { other in Button(other.name ?? other.key) { switchSite(other) } }
            }
          }
        }
      }
    }.task(id: attempt) {
      guard let site else { loading = false; return }
      loading = true; error = nil
      defer { if !Task.isCancelled { loading = false } }
      do {
        if site.key == chart.site.key, let own = chart.workID(for: row) { automatic = true; work = own; return }
        if site.metadataDetail && (site.metadataSearch || site.key == chart.site.key) {
          if selectedID == nil && site.key == chart.site.key { selectedID = row.id; automatic = true }
          if selectedID == nil {
            let found = try await prompt.perform { try await session.chartReferences(library, site: site, chart: chart, row: row, confirmation: $0) }
            try Task.checkCancellation();guard self.site?.key==site.key else{return};references=found
            let exact = references.filter { $0.matches(row) }
            if exact.count == 1 { selectedID = exact[0].id; automatic = true }
          }
          if let selectedID {
            let found = try await prompt.perform { try await session.chartReference(library, site: site, chart: chart, row: row, referenceID: selectedID, confirmation: $0) }
            try Task.checkCancellation();guard self.site?.key==site.key && self.selectedID==selectedID else{return};detail=found
          }
        } else if site.search == true && site.detail {
          let found = try await prompt.perform {
            try await session.sitePage(library, site: site, keyword: row.rankingKeyword, page: 1, cursor: nil, confirmation: $0).items
          }
          try Task.checkCancellation();guard self.site?.key==site.key else{return};works=found
          let exact = works.filter { $0.matchesChartWork(row) }
          if exact.count == 1 { automatic = true; work = exact[0].id }
        }
        try Task.checkCancellation()
        if works.isEmpty && references.isEmpty && detail == nil && work == nil,
           !ordered.contains(where: { $0.key == preferred }), let index = ordered.firstIndex(where: { $0.key == site.key }),
           index + 1 < ordered.count { switchSite(ordered[index + 1]) }
      } catch { if !Task.isCancelled { self.error = siteMessage(error) } }
    }.siteConfirmation(prompt, tr: tr)
  }

  private func switchSite(_ next: InstalledSite) {
    choice = next.key; works = []; references = []; detail = nil; work = nil; selectedID = nil;automatic=false;attempt += 1
  }
}
