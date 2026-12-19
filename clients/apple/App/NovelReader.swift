import AVFoundation
import CoreText
import ParkCore
import SwiftUI
#if os(iOS)
import UIKit
import NaturalLanguage
#elseif os(macOS)
import AppKit
#endif

private struct ChapterMatch: Identifiable {
  let id: Int
  let excerpt: String

  static func find(_ query: String, in body: NSString) -> [ChapterMatch] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return [] }
    var offset = 0
    var found: [ChapterMatch] = []
    while offset < body.length && found.count < 500 {
      let range = body.range(of: term, options: [.literal, .caseInsensitive],
                             range: NSRange(location: offset, length: body.length - offset))
      guard range.location != NSNotFound, range.length > 0 else { break }
      let start = max(0, range.location - 20)
      let end = min(body.length, NSMaxRange(range) + 28)
      let excerpt = body.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end-start))
      found.append(ChapterMatch(id: range.location, excerpt: body.substring(with: excerpt)))
      offset = NSMaxRange(range)
    }
    return found
  }
}

#if os(iOS)
@MainActor private final class NovelSerif: ObservableObject {
  @Published private(set) var ready: String?
  private var requested: String?

  static func script(of text: NSString) -> String? {
    // Detection stays on-device. Only a font name reaches the system font service.
    let sample = text.substring(to: min(2048, text.length))
    switch NLLanguageRecognizer.dominantLanguage(for: sample) {
    case .simplifiedChinese: return "SC"
    case .traditionalChinese: return "TC"
    default: return nil
    }
  }

  func activate(_ name: String?) {
    guard requested != name else { return }
    requested = name
    ready = nil
    guard let name else { return }
    if UIFont(name: name, size: 17) != nil {
      ready = name
      return
    }
    let descriptor = CTFontDescriptorCreateWithNameAndSize(name as CFString, 0)
    CTFontDescriptorMatchFontDescriptorsWithProgressHandler([descriptor] as CFArray, nil) {
      [weak self] state, _ in
      if state == .didFinish {
        Task { @MainActor [weak self] in
          guard let self, self.requested == name, UIFont(name: name, size: 17) != nil else { return }
          self.ready = name
        }
      }
      return true
    }
  }
}
#endif

private func novelBoundary(_ index: Int, in text: NSString) -> Int {
  guard index > 0, index < text.length else { return min(text.length, max(0, index)) }
  return text.rangeOfComposedCharacterSequence(at: index).location
}

/// 断行和绘制使用相同的字体、宽度及 Core Text 行；字号或窗口改变时从原文锚点重新排版。
private struct NovelPage {
  let lines: [CTLine]
  let baselines: [CGFloat]
  let indents: [CGFloat]
  let next: Int
  let content: String

  init(text: NSString, cursor: Int, box: CGSize, style: NovelScrollStyle, backwards: Bool = false) {
    let font = style.font as CTFont
    let ascent = CTFontGetAscent(font)
    let descent = CTFontGetDescent(font)
    let lineHeight = max(style.size * style.leading, ascent + descent + CTFontGetLeading(font))
    let width = max(1, box.width)
    let height = max(lineHeight, box.height)
    let start = novelBoundary(backwards ? cursor - 16000 : cursor, in: text)
    let end = novelBoundary(backwards ? cursor : cursor + 16000, in: text)
    let section = text.substring(with: NSRange(location: start, length: end - start))
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
      NSAttributedString.Key(kCTKernAttributeName as String): style.spacing,
    ]
    let setter = CTTypesetterCreateWithAttributedString(
      NSAttributedString(string: section, attributes: attributes) as CFAttributedString)
    var drawn: [CTLine] = []
    var starts: [Int] = []
    var positions:[CGFloat]=[], shifts:[CGFloat]=[], heights:[CGFloat]=[], newParagraph:[Bool]=[]
    var used:CGFloat=0
    var index = 0
    while index < end - start {
      let absolute=start+index
      let paragraph=absolute==0 || [10,13,0x2028,0x2029].contains(Int(text.character(at:absolute-1)))
      let indent:CGFloat=paragraph && style.indent ? min(width/3,style.size*2):0
      let usable=max(1,width-indent)
      let y=used+(paragraph && !starts.isEmpty ? style.gap:0)
      if !backwards && !starts.isEmpty && y+lineHeight>height{break}
      let count = CTTypesetterSuggestLineBreak(setter, index, Double(usable))
      let length = count > 0 ? count : text.rangeOfComposedCharacterSequence(at: absolute).length
      let line = CTTypesetterCreateLine(setter, CFRange(location: index, length: length))
      // Emoji and fallback fonts may extend above or below the primary font's metrics.
      var above: CGFloat = 0, below: CGFloat = 0
      _ = CTLineGetTypographicBounds(line, &above, &below, nil)
      let baseline = max(ascent, above)
      let measured = max(lineHeight, baseline + max(descent, below))
      if !backwards && !starts.isEmpty && y + measured > height { break }
      starts.append(start + index)
      newParagraph.append(paragraph)
      heights.append(measured)
      used = y + measured
      if !backwards {
        positions.append(y + baseline)
        shifts.append(indent)
        let stop = start + index + length
        let midParagraph = stop < text.length && text.character(at: stop-1) != 10 && text.character(at: stop) != 10
        drawn.append(style.justified && midParagraph
          ? CTLineCreateJustifiedLine(line, 1, Double(usable)) ?? line : line)
      }
      index += length
    }
    var first=max(0,starts.count-1),taken=heights.last ?? 0
    if backwards {while first>0 {
      let more = heights[first - 1] + (newParagraph[first] ? style.gap : 0)
      guard taken+more<=height else{break};taken+=more;first-=1
    }}
    next = backwards ? (starts.isEmpty ? start:starts[first]) : start+index
    content = backwards ? "" : text.substring(with: NSRange(location: start, length: index))
    lines = drawn
    baselines=positions;indents=shifts
  }
}

/// Frames use physical coordinates so Core Text can draw a spread without mirroring glyphs.
private struct NovelViewport: Equatable {
  let frames: [CGRect]

  init(size: CGSize = .zero, divisions: [CGRect] = [], paged: Bool = false,
       font: CGFloat = 0, rightToLeft: Bool = false) {
    let bounds = CGRect(origin: .zero, size: size)
    guard let seam = divisions.first(where: { $0.intersects(bounds) }) else {
      frames = [bounds]
      return
    }
    if seam.height > seam.width {
      let left = max(0, seam.minX)
      let right = max(0, size.width - seam.maxX)
      let width = min(left, right)
      if paged && width >= max(200, 9 * font) {
        // Equal measures keep line breaks stable when paging backward across the gutter.
        let a = CGRect(x: left - width, y: 0, width: width, height: size.height)
        let b = CGRect(x: seam.maxX, y: 0, width: width, height: size.height)
        frames = rightToLeft ? [b, a] : [a, b]
      } else {
        let trailing = right > left || (right == left && rightToLeft)
        frames = [CGRect(x: trailing ? seam.maxX : 0, y: 0,
                         width: max(left, right), height: size.height)]
      }
    } else {
      let top = max(0, seam.minY)
      let bottom = max(0, size.height - seam.maxY)
      frames = [CGRect(x: 0, y: bottom > top ? seam.maxY : 0,
                       width: size.width, height: max(top, bottom))]
    }
  }

  init(_ geometry: GeometryProxy, buttons: CGFloat, font: CGFloat, direction: LayoutDirection) {
    var divisions: [CGRect] = []
    #if os(iOS) && compiler(>=6.4)
    if #available(iOS 27.1, *) {
      divisions = geometry.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).compactMap { region in
        guard region.isActive else { return nil }
        let r = region.frame, m = region.margins
        return r.height > r.width
          ? r.insetBy(dx: -max(8, m.leading, m.trailing), dy: 0)
          : r.insetBy(dx: 0, dy: -max(8, m.top, m.bottom))
      }
    }
    #endif
    let size = CGSize(width: geometry.size.width, height: max(0, geometry.size.height - buttons))
    self.init(size: size, divisions: divisions, paged: buttons > 0, font: font, rightToLeft: direction == .rightToLeft)
  }

  func previous(text: NSString, cursor: Int, style: NovelScrollStyle) -> Int {
    frames.reversed().reduce(cursor) { end, frame in
      guard end > 0 else { return 0 }
      return NovelPage(text: text, cursor: end, box: frame.size, style: style, backwards: true).next
    }
  }
}

private struct NovelSpread {
  let start: Int
  let next: Int
  let pages: [NovelPage]
  var content: String { pages.map(\.content).joined() }

  init(text: NSString, cursor: Int, viewport: NovelViewport, style: NovelScrollStyle) {
    start = cursor == text.length ? viewport.previous(text: text, cursor: cursor, style: style) : cursor
    var at = start
    var columns: [NovelPage] = []
    for frame in viewport.frames where at < text.length {
      let page = NovelPage(text: text, cursor: at, box: frame.size, style: style)
      columns.append(page)
      at = page.next
    }
    pages = columns
    next = at
  }
}

/// Keep just the current layout. Opening a menu, moving a slider, or saving progress
/// should not ask Core Text to typeset the same page again.
private final class NovelSpreadCache {
  private struct Entry {
    let text: NSString
    let cursor: Int
    let viewport: NovelViewport
    let style: NovelScrollStyle
    let spread: NovelSpread
  }
  private var last: Entry?

  func spread(text: NSString, cursor: Int, viewport: NovelViewport, style: NovelScrollStyle) -> NovelSpread {
    if let last, last.text === text, last.cursor == cursor, last.viewport == viewport, last.style == style {
      return last.spread
    }
    let spread = NovelSpread(text: text, cursor: cursor, viewport: viewport, style: style)
    last = Entry(text: text, cursor: cursor, viewport: viewport, style: style, spread: spread)
    return spread
  }
}

@MainActor
private final class NovelSpeech: NSObject, ObservableObject, PlaybackOwner,
  AVSpeechSynthesizerDelegate
{
  private let synthesizer = AVSpeechSynthesizer()
  private var current: AVSpeechUtterance?
  private var source: NSString?
  private var base = 0
  private var end = 0
  private var rate: Float = 0.5
  private var follow: ((Int32) -> Void)?
  private var lastFollow = Date.distantPast

  override init() {
    super.init()
    synthesizer.delegate = self
    #if os(iOS)
      synthesizer.usesApplicationAudioSession = true
    #endif
  }
  func speak(_ text: NSString, from: Int, speed: Double, follow: @escaping (Int32) -> Void) throws {
    stop()
    guard from >= 0, from < text.length else { return }
    try PlaybackFocus.shared.claim(self, spoken: true)
    source=text;end=from;rate=Float(min(0.8,max(0.2,speed)));self.follow=follow;lastFollow = .distantPast
    next()
  }
  private func next() {
    guard let source,end < source.length else { interrupt();return }
    let range=source.rangeOfComposedCharacterSequences(for:NSRange(location:end,length:min(1800,source.length-end)))
    base=range.location;end=NSMaxRange(range)
    let utterance = AVSpeechUtterance(string: source.substring(with:range))
    utterance.rate=rate
    current = utterance
    synthesizer.speak(utterance)
  }
  func stop() { interrupt() }
  func interrupt() {
    current = nil
    source=nil;follow=nil
    synthesizer.stopSpeaking(at: .immediate)
    PlaybackFocus.shared.release(self)
  }
  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    Task { @MainActor [weak self] in
      guard let self,self.current === utterance else{return}
      self.follow?(Int32(clamping:self.end));self.next()
    }
  }
  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
  ) {
    Task { @MainActor [weak self] in
      guard let self, self.current === utterance else { return }
      self.interrupt()
    }
  }
  nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,willSpeakRangeOfSpeechString range:NSRange,utterance:AVSpeechUtterance) {
    Task{@MainActor [weak self] in
      guard let self,self.current === utterance,range.location != NSNotFound,range.location >= 0,
            range.location <= self.end-self.base,Date().timeIntervalSince(self.lastFollow)>=0.65 else{return}
      self.lastFollow=Date();self.follow?(Int32(clamping:self.base+range.location))
    }
  }
}

private enum NovelFailure {
  case load
  case mode(NovelTextMode)
  case font(Double)
  case style(NovelStyleChange)
  case page(Int32, Int32?)
  case speech

  var message: String {
    switch self {
    case .load, .mode: return "加载失败"
    case .font, .style, .page: return "保存失败，请重试"
    case .speech: return "媒体播放失败"
    }
  }
}

struct NovelReaderAnchor {
  let key: ChapterKey
  let offset: Int32
}

enum NovelRatioAnchor {
  static func offset(percent:Double, original:NSString)->Int32 {
    guard percent.isFinite,original.length>0 else{return 0}
    let clipped=min(100,max(0,percent))
    let index = Int((Double(original.length) * clipped / 100).rounded())
    return Int32(clamping: novelBoundary(index, in: original))
  }
}

private enum NovelNotePanel: String, Identifiable {
  case list, bookmark, selection
  var id: Self { self }
}

@MainActor struct NovelReader: View {
  let session: ProgressSession
  let key: ChapterKey
  let work: LibraryWork
  let incognito: Bool
  let locale: String
  let showBack: Bool
  let tr: (String) -> String
  let back: () -> Void
  var library: SourceLibrary? = nil
  var changeChapter: ((ChapterKey) -> Void)?
  @Binding var navigationAnchor: NovelReaderAnchor?
  @State private var showingDirectory = false
  @State private var chapterFilter = ""
  @State private var descending = false
  @State private var document: NovelDocument?
  @State private var original: NSString = ""
  @State private var view: NovelPresentation?
  @State private var text: NSString = ""
  @State private var sourcePosition: Int32 = 0
  @State private var cursor: Int32 = 0
  @State private var updated: Int64 = 0
  @State private var mode: NovelTextMode = .original
  @State private var fontSize = 22.0
  @State private var style: NovelPreferences?
  @State private var viewport = NovelViewport()
  @State private var pageCache = NovelSpreadCache()
  @ScaledMetric(relativeTo: .body) private var fontScale: CGFloat = 1
  @State private var searchingChapter = false
  @State private var controls = true
  @State private var showingAppearance = false
  @State private var autoScroll = false
  @State private var pendingScroll:Int32?
  @State private var orientationDenied=false
  #if os(iOS)
  @State private var currentBrightness: Double?
  @State private var chineseScript: String?
  @StateObject private var serif = NovelSerif()
  private var requestedSerif: String? {
    guard let chineseScript, (style?.novelFont ?? "serif") == "serif" else { return nil }
    return "Songti" + chineseScript + (style?.novelBold == true ? "-Bold" : "-Regular")
  }
  #endif
  @Environment(\.layoutDirection) private var direction
  @State private var seeking = false
  @State private var percent = 0.0
  @State private var query = ""
  @State private var notePanel: NovelNotePanel?
  @State private var error: NovelFailure?
  @State private var retry = 0
  @State private var pending: Task<Void, Never>?
  @StateObject private var speech = NovelSpeech()
  @StateObject private var display = ReaderDisplayActivity()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colors
  @Environment(\.scenePhase) private var phase
  @Environment(\.privacyObscured) private var obscured

  private var title: String {
    work.chapters.first(where: { $0.id == key.chapterId })?.title ?? work.title
  }
  private var chapterIndex: Int? { work.chapters.firstIndex { $0.id == key.chapterId } }
  private var readingPalette: (CGColor, CGColor) { palette(style?.novelTheme ?? "paper") }
  private func palette(_ theme: String) -> (CGColor, CGColor) {
    func rgb(_ code:Int)->CGColor {CGColor(srgbRed:CGFloat((code>>16)&255)/255,green:CGFloat((code>>8)&255)/255,blue:CGFloat(code&255)/255,alpha:1)}
    switch theme {
    case "white":return(rgb(0xffffff),rgb(0x252525))
    case "green":return(rgb(0xcce2cb),rgb(0x243429))
    case "dark":return(rgb(0x191919),rgb(0xbcb7ad))
    case "system":return(CGColor(gray:colors == .dark ? 0:1,alpha:1),CGColor(gray:colors == .dark ? 1:0,alpha:1))
    default:return(rgb(0xf2e8d3),rgb(0x3e352b))
    }
  }

  private var dimming: Double { min(0.7, max(0, style?.novelDim ?? 0)) }
  private var readingScheme: ColorScheme {
    if dimming >= 0.5 { return .dark }
    switch style?.novelTheme {
    case "dark": return .dark
    case "system": return colors
    default: return .light
    }
  }

  private func goToChapter(_ id: String) {
    showingDirectory = false
    guard id != key.chapterId, pending == nil else { return }
    changeChapter?(ChapterKey(source: key.source, workId: key.workId, chapterId: id))
  }

  private var holdingDisplay: Bool { style?.novelKeepScreenOn != false && view != nil && phase == .active && !obscured }
  private var modes: [(NovelTextMode, String)] {
    [(.original, "显示原文"), (.translated, "显示译文"), (.bilingual, "双语对照")]
  }

  var body: some View {
    readerLifecycle
      .parkBackAction(showBack ? back : nil)
      #if os(iOS)
      .sheet(isPresented: $showingAppearance) { appearanceSheet }
      .parkFeedback(.selection, trigger: style?.novelTheme, active: showingAppearance)
      #endif
      .sheet(isPresented:$seeking){ progressSheet }
      .sheet(isPresented:$showingDirectory){ directorySheet }
      .sheet(isPresented:$searchingChapter){ searchSheet }
      .sheet(item:$notePanel){ panel in notesSheet(panel) }
  }
  @ViewBuilder private var readerContent: some View {
    VStack(alignment:.leading) {
      readerHeader
        .animation(reduceMotion || style?.novelAnimate == false ? nil : ParkMotion.settle, value: controls)
      readerFailure
      readerPages
    }
  }
  @ViewBuilder private var readerLayout: some View {
    readerContent
    .frame(maxWidth: max(320, CGFloat(fontSize) * fontScale * 32))
    .padding(.vertical, 8)
    .padding(.horizontal,CGFloat(min(48,max(8,style?.novelMargin ?? 16))))
    .frame(maxWidth: .infinity)
    .background {
      Color(cgColor: readingPalette.0)
        .overlay(Color.black.opacity(dimming))
        .ignoresSafeArea()
    }
    .environment(\.colorScheme, readingScheme)
    #if os(iOS)
    .background(ReaderSceneOrientation(preference:obscured ? "auto":style?.novelOrientation ?? "auto"){orientationDenied=$0})
    .background(NovelScreenBrightness(request:!obscured && phase == .active && view != nil ? style?.novelBrightness : nil){currentBrightness=$0})
    .onChange(of: requestedSerif) { serif.activate($0) }
    .overlay(alignment:.top){if controls && orientationDenied {Text(tr("当前窗口的方向由系统管理")).font(.caption).padding(6).background(.regularMaterial)}}
    #endif
  }
  @ViewBuilder private var readerActivity: some View {
    readerLayout
    .task(id: retry) { await load() }
    .onChange(of:pending != nil){busy in
      guard !busy,let value=pendingScroll else{return}
      pendingScroll=nil
      if !obscured,let view,(style?.novelMode ?? "scroll")=="scroll" {jump(view.source(offset:value),display:value)}
    }
    .onDisappear {
      display.set(false)
      autoScroll=false
      pendingScroll=nil
      pending?.cancel()
      if navigationAnchor?.key == key { navigationAnchor = nil }
      speech.stop()
    }
    .onAppear { display.set(holdingDisplay) }
    .onChange(of:holdingDisplay){display.set($0)}
    .onChange(of: phase) { if $0 != .active { autoScroll=false;speech.stop() } }
    .onChange(of: notePanel != nil || showingDirectory || searchingChapter || seeking || showingAppearance || (style?.novelMode ?? "scroll") != "scroll"){blocked in if blocked {autoScroll=false}}
  }
  @ViewBuilder private var readerLifecycle: some View {
    readerActivity
    .onChange(of: obscured) {
      if $0 {
        notePanel = nil
        searchingChapter = false
        showingDirectory = false
        showingAppearance = false
        seeking = false
        autoScroll=false
        speech.stop()
      }
    }
    #if os(iOS)
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
      { event in
        if (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
          == AVAudioSession.InterruptionType.began.rawValue
        {
          speech.stop()
        }
      }
    #endif
  }
  private func icon(_ name: String, _ symbol: String) -> some View {
    Label(tr(name), systemImage: symbol)
      .labelStyle(.iconOnly).font(.body.weight(.medium))
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
  }

  private func settingsMenu(_ document: NovelDocument) -> some View {
    Menu {
      navigationMenu
      #if os(iOS)
      Menu { displayMenu(document) } label: { Label(tr("显示"), systemImage: "display") }
      Menu { notesMenu(document) } label: { Label(tr("书签与标注"), systemImage: "bookmark") }
      Menu { speechMenu } label: { Label(tr("阅读辅助"), systemImage: "speaker.wave.2") }
      #else
      displayMenu(document)
      typeMenu
      notesMenu(document)
      speechMenu
      #endif
    } label: {
      #if os(iOS)
      icon("阅读设置", "ellipsis")
      #else
      Text(tr("阅读设置"))
      #endif
    }
    .accessibilityIdentifier("novel-settings")
  }

  private var readerHeader: some View {
    HStack(spacing: ParkGap.s) {
      if controls || view == nil {
        if showBack {
          ParkBackButton(tr("返回"), id: "novel-back", action: back)
            .readerControlSurface()
            .layoutPriority(1)
        }
        Text(document.flatMap { $0.title.isEmpty ? nil : $0.title } ?? title)
          .font(.headline).lineLimit(fontScale > 1.4 ? 2 : 1)
          .minimumScaleFactor(0.75).padding(.horizontal, ParkGap.xs)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        if let document, view != nil {
          HStack(spacing: 0) {
            #if os(iOS)
            Button { showingAppearance = true } label: { icon("外观", "textformat.size") }
              .accessibilityIdentifier("novel-appearance")
            Divider().frame(height: 18)
            #endif
            settingsMenu(document)
          }
          .padding(.horizontal, ParkGap.xs)
          .readerControlSurface()
          .layoutPriority(1)
          .disabled(pending != nil)
        }
      } else {
        Spacer()
        Button { controls = true } label: { icon("退出全屏", "eye") }
          .readerControlSurface()
          .accessibilityIdentifier("novel-show-controls")
      }
    }
    .buttonStyle(ParkPressStyle())
    .frame(height: headerHeight)
  }

  @ViewBuilder private var navigationMenu: some View {
    Button(tr("字号") + " +") { resize(to: min(42, fontSize + 2)) }.disabled(fontSize >= 42)
      .accessibilityIdentifier("novel-font-increase")
    Button(tr("字号") + " −") { resize(to: max(12, fontSize - 2)) }.disabled(fontSize <= 12)
      .accessibilityIdentifier("novel-font-decrease")
    if changeChapter != nil {
      Button(tr("章节目录")) { chapterFilter = ""; descending = false; showingDirectory = true }
      if let current = chapterIndex {
        Button(tr("上一章")) { goToChapter(work.chapters[current - 1].id) }.disabled(current == 0)
        Button(tr("下一章")) { goToChapter(work.chapters[current + 1].id) }.disabled(current + 1 >= work.chapters.count)
      }
    }
    Button(tr("本章搜索")) { query = ""; searchingChapter = true }
      .accessibilityIdentifier("novel-search")
    Button(tr("阅读进度"), action: choosePosition)
    Menu(tr("阅读模式")){
      Button(tr("上下滚动")){updateStyle(.readingMode("scroll"))}
        .accessibilityIdentifier("novel-mode-scroll")
      Button(tr("左右翻页")){updateStyle(.readingMode("paged"))}
        .accessibilityIdentifier("novel-mode-paged")
    }
    .accessibilityIdentifier("novel-mode")
  }
  @ViewBuilder private func displayMenu(_ document:NovelDocument) -> some View {
    screenMenu
    Button {controls=false} label:{Label(tr("全屏查看"),systemImage:"eye.slash")}
      .accessibilityIdentifier("novel-hide-controls")
    Toggle(tr("显示阅读状态"),isOn:Binding(get:{style?.novelShowStatus ?? true},set:{updateStyle(.showStatus($0))}))
    Toggle(tr("点击翻页"),isOn:Binding(get:{style?.novelTapToPage ?? true},set:{updateStyle(.tapToPage($0))}))
    Toggle(tr("翻页动画"),isOn:Binding(get:{style?.novelAnimate ?? true},set:{updateStyle(.animate($0))}))
    Toggle(tr("保持屏幕常亮"),isOn:Binding(get:{style?.novelKeepScreenOn ?? true},set:{updateStyle(.keepOn($0))}))
    Menu(tr("亮度遮罩")) {
      ForEach([0,10,20,30,40,50,60,70],id:\.self) { n in Button("\(n)%") { updateStyle(.dim(Double(n)/100)) } }
    }
    Button(tr("标记本章已读")) { jump(Int32(clamping: (document.text as NSString).length)) }
  }
  @ViewBuilder private var screenMenu: some View {
    #if os(iOS)
    Menu(tr("屏幕方向")){
      Button(tr("自动")){updateStyle(.readingOrientation("auto"))}
      Button(tr("竖屏")){updateStyle(.readingOrientation("portrait"))}
      Button(tr("横屏")){updateStyle(.readingOrientation("landscape"))}
    }
    if let currentBrightness {
      Toggle(tr("亮度跟随系统"),isOn:Binding(get:{(style?.novelBrightness ?? -1)<0},set:{updateStyle(.brightness($0 ? -1 : currentBrightness))}))
      if let brightness=style?.novelBrightness,brightness>=0{
        Menu(tr("亮度")+" "+String(Int((brightness*100).rounded()))+"%"){
          ForEach([5,10,20,30,40,50,60,70,80,90,100],id:\.self){n in Button("\(n)%"){updateStyle(.brightness(Double(n)/100))}}
        }
      }
    }
    #endif
    #if !os(iOS)
    EmptyView()
    #endif
  }
  private static let themes = ["paper", "white", "green", "dark", "system"]
  private func themeName(_ name: String) -> String {
    tr(["paper": "纸张", "white": "白色", "green": "护眼绿", "dark": "夜间"][name] ?? "跟随系统")
  }

  private func setting<T>(_ value: T, _ change: @escaping (T) -> NovelStyleChange) -> Binding<T> {
    Binding(get: { value }, set: { updateStyle(change($0)) })
  }

  @ViewBuilder private var typeMenu: some View {
    Picker(tr("字体"), selection: setting(style?.novelFont ?? "serif", NovelStyleChange.family)) {
      Text(tr("系统字体")).tag("system")
      Text(tr("衬线字体")).tag("serif")
      Text(tr("等宽字体")).tag("monospace")
    }
    Picker(tr("行距"), selection: setting(style?.novelLineHeight ?? 1.5, NovelStyleChange.leading)) {
      ForEach([1.2, 1.5, 1.8, 2.0, 2.3, 2.8], id: \.self) { Text($0, format: .number) }
    }
    .accessibilityLabel(tr("行距"))
    .accessibilityValue((style?.novelLineHeight ?? 1.5).formatted())
    Toggle(tr("粗体"), isOn: setting(style?.novelBold ?? false, NovelStyleChange.bold))
    Toggle(tr("两端对齐"), isOn: setting(style?.novelJustify ?? false, NovelStyleChange.justify))
    Toggle(tr("首行缩进"), isOn: setting(style?.novelIndent ?? true, NovelStyleChange.indent))
    Picker(tr("字距"), selection: setting(style?.novelLetterSpacing ?? 0, NovelStyleChange.spacing)) {
      ForEach(0...4, id: \.self) { Text($0, format: .number).tag(Double($0)) }
    }
    Picker(tr("段间距"), selection: setting(style?.novelParagraphGap ?? 12, NovelStyleChange.gap)) {
      ForEach([0, 4, 8, 12, 16, 24, 30, 36], id: \.self) { Text($0, format: .number).tag(Double($0)) }
    }
    Picker(tr("页边距"), selection: setting(style?.novelMargin ?? 16, NovelStyleChange.margin)) {
      ForEach([8, 12, 16, 20, 24, 32, 40, 48], id: \.self) { Text($0, format: .number).tag(Double($0)) }
    }
    #if os(macOS)
    Picker(tr("阅读主题"), selection: setting(style?.novelTheme ?? "paper", NovelStyleChange.theme)) {
      ForEach(Self.themes, id: \.self) { Text(themeName($0)) }
    }
    #endif
  }

  #if os(iOS)
  private var themeOptions: some View {
    let chosen = style?.novelTheme ?? "paper"
    return VStack(alignment: .leading, spacing: ParkGap.m) {
      HStack {
        Text(tr("阅读主题"))
        Spacer(minLength: 4)
        Text(themeName(chosen)).foregroundColor(ParkPalette.onSurfaceVariant(colors))
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 48, maximum: 82), spacing: 8)], spacing: 8) {
        ForEach(Self.themes, id: \.self) { theme in
          let selected = chosen == theme
          let (paper, ink) = palette(theme)
          Button {
            if !selected { updateStyle(.theme(theme)) }
          } label: {
            ZStack {
              Circle().fill(Color(cgColor: paper))
              Image(systemName: theme == "system" ? "circle.lefthalf.filled" : "textformat")
                .font(.headline).foregroundStyle(Color(cgColor: ink))
            }
            .frame(width: 42, height: 42)
            .overlay(Circle().strokeBorder(Color.secondary.opacity(0.4)))
            .padding(3)
            .overlay(Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 2))
            .overlay(alignment: .bottomTrailing) {
              if selected {
                Image(systemName: "checkmark.circle.fill").font(.caption.bold())
                  .symbolRenderingMode(.palette).foregroundStyle(Color(uiColor: .systemBackground), .primary)
              }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          }
          .buttonStyle(ParkPressStyle())
          .accessibilityLabel(themeName(theme))
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityIdentifier("novel-theme-" + theme)
        }
      }
    }
    .padding(.vertical, ParkGap.xs)
  }

  private var appearanceSheet: some View {
    NavigationView {
      Form {
        Section {
          Stepper(value: Binding(get: { fontSize }, set: { resize(to: $0) }), in: 12...42, step: 2) {
            HStack {
              Text(tr("字号"))
              Text(fontSize, format: .number).monospacedDigit().fontWeight(.semibold)
            }
          }
          .accessibilityIdentifier("novel-size")
          themeOptions
        }
        Section { typeMenu.pickerStyle(.menu) }
      }
      .disabled(pending != nil)
      .safeAreaInset(edge: .bottom) {
        if let error {
          HStack {
            Text(tr(error.message))
            Button(tr("重试")) { repeatAction(error) }.disabled(pending != nil)
          }.padding().background(.regularMaterial)
        }
      }
      .navigationTitle(tr("外观"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button { showingAppearance = false } label: {
            Label(tr("完成"), systemImage: "checkmark")
          }
          .labelStyle(.iconOnly)
          .parkPrimaryButton(floating: true)
          .disabled(pending != nil)
          .accessibilityIdentifier("novel-appearance-done")
        }
      }
    }
    .navigationViewStyle(.stack)
    .interactiveDismissDisabled(pending != nil)
    .modifier(ReaderSheetPresentation())
  }
  #endif

  @ViewBuilder private func notesMenu(_ document:NovelDocument) -> some View {
    Button(tr("添加书签")) { notePanel = .bookmark }
    Button(tr("添加标注")) { notePanel = .selection }
    Button(tr("书签与标注")) { notePanel = .list }
    if !document.translation.isEmpty {
      ForEach(modes.indices, id: \.self) { i in
        Button(tr(modes[i].1)) { switchMode(modes[i].0) }
      }
    }
  }
  @ViewBuilder private var speechMenu: some View {
    Button(tr("朗读"), action: speak)
    Menu(tr("朗读速度")){
      ForEach([20,30,40,50,60,70,80],id:\.self){ n in Button(String(format:"%.1f",Double(n)/100)) { updateStyle(.speechRate(Double(n)/100)) } }
    }
    if (style?.novelMode ?? "scroll") == "scroll" {
      Button(tr(autoScroll ? "停止自动滚动":"自动滚动")){
        speech.stop();autoScroll.toggle()
      }
      Menu(tr("自动滚动速度")){
        ForEach([10,20,30,40,50,60,70,80,90,100],id:\.self){n in Button(String(n)){updateStyle(.autoSpeed(Double(n)))}}
      }
    }
    Button(tr("停止朗读")) { speech.stop() }
  }
  @ViewBuilder private var readerFailure: some View {
    if let error {
      HStack {
        Text(tr(error.message))
        Button(tr("重试")) { repeatAction(error) }.disabled(pending != nil)
      }
    }
  }
  @ViewBuilder private var readerPages: some View {
    if let view {
      if (style?.novelMode ?? "scroll") == "scroll" {
        scrolledPages(view)
        if style?.novelShowStatus != false {
          progressControl.frame(maxWidth: 400).frame(maxWidth: .infinity)
        }
      } else { pagedPages(view) }
    } else if error == nil {ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)}
  }
  private var appearance: NovelScrollStyle {
    var chineseFont: String?
    #if os(iOS)
    if let requestedSerif, let chineseScript {
      let fallback = "PingFang" + chineseScript + (style?.novelBold == true ? "-Semibold" : "-Regular")
      chineseFont = serif.ready == requestedSerif ? requestedSerif : fallback
    }
    #endif
    return NovelScrollStyle(size: CGFloat(fontSize) * fontScale, family: style?.novelFont ?? "serif",
      bold: style?.novelBold ?? false, justified: style?.novelJustify ?? false,
      spacing: CGFloat(min(4, max(0, style?.novelLetterSpacing ?? 0))),
      leading: CGFloat(min(2.8, max(1.2, style?.novelLineHeight ?? 1.5))),
      gap: CGFloat(min(36, max(0, style?.novelParagraphGap ?? 12))),
      indent: style?.novelIndent ?? true, theme: style?.novelTheme ?? "paper",
      dark: colors == .dark, chineseFont: chineseFont)
  }

  @ViewBuilder private func scrolledPages(_ view: NovelPresentation) -> some View {
    GeometryReader{ geometry in
      let layout = NovelViewport(geometry, buttons: 0, font: appearance.size, direction: direction)
      let frame = layout.frames[0]
      NovelScrollingText(text:text,anchor:cursor,style:appearance,paper:readingPalette.0,ink:readingPalette.1,
        moved:{display in
          guard !obscured else{return}
          if pending != nil {pendingScroll=display}
          else {jump(view.source(offset:display),display:display)}
        },toggle:{controls.toggle()},tapPages:style?.novelTapToPage ?? true,animate:!reduceMotion && (style?.novelAnimate ?? true),
          autoSpeed:autoScroll && !obscured && phase == .active ? style?.novelAutoScroll ?? 30 : nil,stopAuto:{autoScroll=false})
        .frame(width: frame.width, height: frame.height)
        .overlay(Color.black.opacity(dimming).allowsHitTesting(false))
        .position(x: direction == .rightToLeft ? geometry.size.width - frame.midX : frame.midX, y: frame.midY)
        .onAppear { viewport = layout }
        .onChange(of: layout) { viewport = $0 }
    }
  }

  private var controlsHeight: CGFloat { max(44, 26 * fontScale) }
  private var headerHeight: CGFloat { fontScale > 1.4 ? 42 * fontScale : controlsHeight }

  @ViewBuilder private func pagedPages(_ view: NovelPresentation) -> some View {
    GeometryReader { geometry in
      let layout = NovelViewport(geometry, buttons: controlsHeight, font: appearance.size, direction: direction)
      let page = pageCache.spread(text: text, cursor: Int(cursor), viewport: layout, style: appearance)
      let canAdvance = !layout.frames[0].isEmpty && pending == nil && page.next > Int(cursor) && page.next < text.length
      VStack(spacing: 0) {
        pageArtwork(view, layout: layout, page: page, canAdvance: canAdvance)
        pageButtons(view, layout: layout, page: page, canAdvance: canAdvance)
          .animation(reduceMotion || style?.novelAnimate == false ? nil : ParkMotion.settle, value: controls)
      }
      .onAppear { viewport = layout }
      .onChange(of: layout) { viewport = $0 }
    }
  }
  private func drawPage(_ page:NovelPage, cg:CGContext, bounds:CGSize) {
    cg.translateBy(x: 0, y: bounds.height)
    cg.scaleBy(x: 1, y: -1)
    cg.textMatrix = .identity
    cg.setFillColor(readingPalette.1)
    for (i, line) in page.lines.enumerated() {
      let runs = CTLineGetGlyphRuns(line) as? [CTRun]
      let first = runs?.min {
        CTRunGetStringRange($0).location < CTRunGetStringRange($1).location
      }
      let rtl = first.map { CTRunGetStatus($0).contains(.rightToLeft) } ?? false
      let indent=page.indents[i]
      let offset = CTLineGetPenOffsetForFlush(line, rtl ? 1 : 0, Double(max(1,bounds.width-indent)))
      cg.textPosition = CGPoint(
        x: CGFloat(offset)+(rtl ? 0:indent),
        y: bounds.height - page.baselines[i])
      CTLineDraw(line, cg)
    }
  }
  private func turnPage(_ view: NovelPresentation, layout: NovelViewport, page: NovelSpread,
                        forward: Bool, canAdvance: Bool) {
    guard pending == nil, !layout.frames[0].isEmpty, forward ? canAdvance : page.start > 0 else { return }
    let target = forward ? page.next : layout.previous(text: text, cursor: page.start, style: appearance)
    let offset = Int32(clamping: target)
    jump(view.source(offset: offset), display: offset)
  }

  @ViewBuilder private func pageArtwork(_ view: NovelPresentation, layout: NovelViewport,
                                        page: NovelSpread, canAdvance: Bool) -> some View {
    let turn = { (forward: Bool) in
      turnPage(view, layout: layout, page: page, forward: forward, canAdvance: canAdvance)
    }
    ZStack {
      Canvas { context, bounds in
        context.withCGContext { cg in
          cg.setFillColor(readingPalette.0)
          cg.fill(CGRect(origin: .zero, size: bounds))
          for (column, frame) in zip(page.pages, layout.frames) {
            cg.saveGState()
            cg.clip(to: frame)
            cg.translateBy(x: frame.minX, y: frame.minY)
            drawPage(column, cg: cg, bounds: frame.size)
            cg.restoreGState()
          }
        }
      }.id(page.start).transition(.opacity)
    }
    .animation(!reduceMotion && (style?.novelAnimate ?? true) ? .easeOut(duration: 0.16) : nil, value: page.start)
    .overlay(Color.black.opacity(dimming).allowsHitTesting(false))
    .contentShape(Rectangle())
    .modifier(ReaderTaps(tap: { point in
      guard style?.novelTapToPage != false, point.x < 0.25 || point.x > 0.75 else { controls.toggle(); return }
      turn(direction == .rightToLeft ? point.x < 0.25 : point.x > 0.75)
    }, doubleTap: { _ in controls.toggle() }))
    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
      let x = drag.translation.width
      guard abs(x) > 1.4 * abs(drag.translation.height) else { return }
      turn(direction == .rightToLeft ? x > 0 : x < 0)
    })
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(page.content))
    .accessibilityIdentifier("novel-page")
    .accessibilityAction(named: Text(tr("上一页"))) { turn(false) }
    .accessibilityAction(named: Text(tr("下一页"))) { turn(true) }
    .accessibilityAction(named: Text(tr("阅读设置"))) { controls.toggle() }
  }

  private func pageButtons(_ view: NovelPresentation, layout: NovelViewport,
                           page: NovelSpread, canAdvance: Bool) -> some View {
    HStack(spacing: ParkGap.m) {
      if controls {
        Button {
          turnPage(view, layout: layout, page: page, forward: false, canAdvance: canAdvance)
        } label: { icon("上一页", "chevron.backward") }
        .readerControlSurface()
        .disabled(page.start <= 0 || pending != nil || layout.frames[0].isEmpty)
        .accessibilityIdentifier("novel-previous")
      }
      if style?.novelShowStatus != false {
        progressControl.frame(maxWidth: 320)
      }
      if style?.novelShowStatus == false || layout.frames.count > 1 { Spacer(minLength: 0) }
      if controls {
        Button {
          turnPage(view, layout: layout, page: page, forward: true, canAdvance: canAdvance)
        } label: { icon("下一页", "chevron.forward") }
        .readerControlSurface()
        .disabled(!canAdvance)
        .accessibilityIdentifier("novel-next")
      }
    }
    .buttonStyle(ParkPressStyle())
    .frame(maxWidth: .infinity)
    .frame(height: controlsHeight)
  }

  private var readingFraction: Double {
    min(1, max(0, Double(sourcePosition) / Double(max(1, original.length))))
  }

  private func choosePosition() {
    guard !obscured, document != nil, pending == nil else { return }
    percent = readingFraction * 100
    seeking = true
  }

  @ViewBuilder private var progressControl: some View {
    let fraction = readingFraction
    let value = fraction.formatted(.percent.precision(.fractionLength(0)))
    let label = Text(value).font(.headline.monospacedDigit())
      .foregroundStyle(readingScheme == .dark ? Color.white : .black)
      .lineLimit(1).minimumScaleFactor(0.75)
    if controls {
      HStack(spacing: ParkGap.s) {
        ProgressView(value: fraction)
          .progressViewStyle(.linear).tint(.primary)
          .frame(minHeight: 44).contentShape(Rectangle())
          .onTapGesture(perform: choosePosition)
          .accessibilityHidden(true)
        Button(action: choosePosition) {
          HStack(spacing: ParkGap.xs) {
            label
            Image(systemName: "chevron.down").font(.caption2.bold())
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
          }
          .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .layoutPriority(1)
        .buttonStyle(ParkPressStyle())
        .accessibilityLabel(tr("阅读进度"))
        .accessibilityValue(value)
        .accessibilityIdentifier("novel-progress")
      }
      .disabled(pending != nil)
      .frame(height: controlsHeight)
    } else {
      label.frame(height: controlsHeight)
        .accessibilityLabel(tr("阅读进度"))
        .accessibilityValue(value)
        .accessibilityIdentifier("novel-progress")
    }
  }

  #if os(iOS)
  private func targetPosition(_ target: Int) -> Int32 {
    // Retain the exact anchor behind a rounded percentage, except at the two explicit endpoints.
    if (1...99).contains(target), target == Int(percent.rounded()) { return sourcePosition }
    return NovelRatioAnchor.offset(percent: Double(target), original: original)
  }

  private func excerpt(_ target: Int) -> String {
    guard !obscured, let view, text.length > 0 else { return "" }
    let offset = view.displayed(offset: targetPosition(target))
    let anchor = novelBoundary(Int(offset), in: text)
    let limit = fontScale > 1.4 ? 32 : 72
    let start = anchor == text.length ? max(0, anchor - limit) : anchor
    let range = NSRange(location: start, length: min(limit, text.length - start))
    let sample = text.substring(with: text.rangeOfComposedCharacterSequences(for: range))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if anchor < text.length,
       let end = sample.dropFirst(12).firstIndex(where: { "。？！.!?\n".contains($0) }) {
      return String(sample[...end])
    }
    return sample
  }
  #endif

  @ViewBuilder private var progressSheet: some View {
    #if os(iOS)
    ReaderPositionSheet(.percent, current: Int(percent.rounded()), tr: tr, preview: excerpt) { target in
      let position = targetPosition(target)
      guard !obscured, position != sourcePosition else { return }
      jump(position)
    }
    #else
    VStack(alignment:.leading,spacing:16){
      Text(tr("阅读进度")).font(.headline)
      Text(percent/100,format:.percent.precision(.fractionLength(0))).monospacedDigit()
      Slider(value:$percent,in:0...100,step:1).accessibilityLabel(tr("阅读进度"))
      HStack {
        Button(tr("取消"),role:.cancel){seeking=false}
        Spacer()
        Button(tr("跳转")){
          guard let document else{return}
          seeking=false
          jump(NovelRatioAnchor.offset(percent:percent,original:document.text as NSString))
        }.disabled(document==nil || pending != nil)
      }
    }.padding()
    #endif
  }
  @ViewBuilder private var directorySheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("章节目录")).font(.headline)
      TextField(tr("搜索章节"), text: $chapterFilter)
      Toggle(tr("倒序"), isOn: $descending)
      let matches = work.chapters.filter { chapterFilter.isEmpty || $0.title.localizedCaseInsensitiveContains(chapterFilter) }
      if matches.isEmpty { Text(tr("没有结果")).foregroundStyle(.secondary) }
      List(descending ? Array(matches.reversed()) : matches, id: \.id) { chapter in
        Button { goToChapter(chapter.id) } label: {
          HStack {
            Text(chapter.title)
            if chapter.id == key.chapterId { Image(systemName: "checkmark") }
          }
        }
      }
      Button(tr("取消")) { showingDirectory = false }.keyboardShortcut(.cancelAction)
    }.padding()
    #if os(macOS)
      .frame(minWidth: 480, minHeight: 320)
    #endif
  }
  @ViewBuilder private var searchSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr("本章搜索")).font(.headline)
      TextField(tr("搜索正文"), text: $query).textFieldStyle(.roundedBorder)
      let matches = ChapterMatch.find(query, in: (document?.text ?? "") as NSString)
      if !query.isEmpty && matches.isEmpty { Text(tr("没有结果")).foregroundStyle(.secondary) }
      List(matches) { hit in
        Button(hit.excerpt) {
          searchingChapter = false
          jump(Int32(clamping: hit.id))
        }
      }
      Button(tr("取消")) { searchingChapter = false }
        .keyboardShortcut(.cancelAction)
    }.padding()
    #if os(macOS)
      .frame(minWidth: 480, minHeight: 320)
    #endif
  }
  @ViewBuilder private func notesSheet(_ panel:NovelNotePanel) -> some View {
    if let view, let document {
      let page = pageCache.spread(text: text, cursor: Int(cursor), viewport: viewport, style: appearance)
      NovelNotesView(session: session, key: key, work: work, panel: panel,
                     page: page.content, original: document.text, pageStart: page.start, anchor: sourcePosition,
                     presentation: view, tr: tr, close: { notePanel = nil }) { note in
        if note.chapterId == key.chapterId {
          notePanel = nil
          jump(Int32(clamping: note.offset))
        } else if let changeChapter {
          let next = ChapterKey(source: key.source, workId: key.workId, chapterId: note.chapterId)
          navigationAnchor = NovelReaderAnchor(key: next, offset: Int32(clamping: note.offset))
          notePanel = nil
          changeChapter(next)
        }
      }
    }
  }


  private func speak() {
    autoScroll=false
    do {
      try speech.speak(text,from:Int(cursor),speed:style?.novelSpeechRate ?? 0.5){ offset in
        guard !obscured,phase == .active,let view else{return}
        jump(view.source(offset:offset),display:offset,followingSpeech:true)
      }
      error = nil
    } catch { self.error = .speech }
  }

  private func repeatAction(_ failed: NovelFailure) {
    error = nil
    switch failed {
    case .load: retry += 1
    case .mode(let mode): switchMode(mode)
    case .font(let value): resize(to: value)
    case .style(let value): updateStyle(value)
    case .page(let position, let display): jump(position, display: display)
    case .speech: speak()
    }
  }

  private func load() async {
    do {
      let settings = try await session.novelSettings()
      let engine = settings.translateEngine ?? "google"
      let body: NovelDocument
      if let library {
        body = try await session.sourceNovel(library, key: key, locale: locale, engine: engine)
      } else {
        body = try await session.offlineNovel(key, locale: locale, engine: engine)
      }
      let saved = try await session.read(key)
      try Task.checkCancellation()
      fontSize = min(42, max(12, settings.novelFontSize ?? 22))
      style = settings
      sourcePosition = Int32(
        clamping: saved?.pageIndex ?? (work.historyChapter == key.chapterId ? work.historyPage : 0))
      if let requested = navigationAnchor, requested.key == key { sourcePosition = requested.offset }
      let source = body.text as NSString
      let length = source.length
      sourcePosition = Int32(clamping: novelBoundary(Int(sourcePosition), in: source))
      updated = saved?.pageUpdatedMs ?? 0
      if !incognito && length > 0 {
        let stamp = max(updated + 1, Int64(Date().timeIntervalSince1970 * 1000))
        let visit = PageTurn(key: key, historyChapterId: key.chapterId, chapterTitle: title,
          pageIndex: Int64(sourcePosition), pageCount: Int64(length) + 1, updatedMs: stamp)
        updated = try await session.turnPage(visit).pageUpdatedMs ?? stamp
        try Task.checkCancellation()
      }
      document = body
      original = source
      try render(body, mode)
      if navigationAnchor?.key == key { navigationAnchor = nil }
    } catch { if !Task.isCancelled { self.error = .load } }
  }

  private func render(_ body: NovelDocument, _ mode: NovelTextMode) throws {
    let next = try NovelPresentation(original: body.text, translation: body.translation, mode: mode)
    let at = next.displayed(offset: sourcePosition)
    text = next.text() as NSString
    #if os(iOS)
    chineseScript = NovelSerif.script(of: text)
    #endif
    view = next
    self.mode = mode
    cursor = Int32(clamping: novelBoundary(Int(at), in: text))
  }

  private func switchMode(_ next: NovelTextMode) {
    guard let document else { return }
    speech.stop()
    do {
      try render(document, next)
      error = nil
    } catch { self.error = .mode(next) }
  }

  private func resize(to value: Double) {
    guard pending == nil else { return }
    pending = Task {
      defer { pending = nil }
      do {
        try await session.setNovelFontSize(value)
        fontSize = value
        error = nil
      } catch { if !Task.isCancelled { self.error = .font(value) } }
    }
  }

  private func updateStyle(_ change: NovelStyleChange) {
    guard pending == nil else { return }
    pending = Task {
      defer { pending = nil }
      do {
        style = try await session.setNovelStyle(change)
        error = nil
      } catch { if !Task.isCancelled { self.error = .style(change) } }
    }
  }

  private func jump(_ position: Int32, display: Int32? = nil, followingSpeech: Bool = false) {
    guard pending == nil, let view, document != nil else { return }
    let anchor = novelBoundary(Int(position), in: original)
    let displayed = display ?? view.displayed(offset: Int32(anchor))
    let next = Int32(clamping: novelBoundary(Int(displayed), in: text))
    if !followingSpeech {speech.stop()}
    if Int32(anchor) == sourcePosition {
      cursor = next
      error = nil
      return
    }
    pending = Task {
      defer { pending = nil }
      do {
        if !incognito {
          let stamp = max(updated + 1, Int64(Date().timeIntervalSince1970 * 1000))
          let turn = PageTurn(
            key: key, historyChapterId: key.chapterId, chapterTitle: title,
            pageIndex: Int64(anchor),
            pageCount: Int64(original.length) + 1, updatedMs: stamp)
          try Task.checkCancellation()
          if phase == .active && !obscured {
            updated = try await session.turnReaderPage(turn).pageUpdatedMs ?? stamp
          } else {
            updated = try await session.turnPage(turn).pageUpdatedMs ?? stamp
          }
        }
        try Task.checkCancellation()
        sourcePosition = Int32(anchor)
        cursor = next
        error = nil
      } catch { if !Task.isCancelled { self.error = .page(position, display) } }
    }
  }
}

@MainActor private struct NovelNotesView: View {
  let session: ProgressSession
  let key: ChapterKey
  let work: LibraryWork
  let panel: NovelNotePanel
  let page: String
  let original: String
  let pageStart: Int
  let anchor: Int32
  let presentation: NovelPresentation
  let tr: (String) -> String
  let close: () -> Void
  let go: (NovelNote) -> Void
  @State private var rows: [NovelNote] = []
  @State private var editing: NovelNote?
  @State private var removing: NovelNote?
  @State private var draft = ""
  @State private var selection = NSRange(location: 0, length: 0)
  @State private var identifier = UUID().uuidString
  @State private var busy = false
  @State private var message: String?

  private var sourceRange: NSRange? {
    let body = original as NSString
    if panel == .bookmark {
      let at = novelBoundary(Int(anchor), in: body)
      let end = novelBoundary(at + 60, in: body)
      return NSRange(location: at, length: end - at)
    }
    guard selection.location != NSNotFound, selection.length > 0,
          NSMaxRange(selection) <= (page as NSString).length else { return nil }
    let start = Int(presentation.source(offset: Int32(clamping: pageStart + selection.location)))
    let end = Int(presentation.source(offset: Int32(clamping: pageStart + NSMaxRange(selection))))
    guard start >= 0, end > start, end <= body.length else { return nil }
    return body.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(tr(editing != nil ? "编辑标注" : panel == .list ? "书签与标注" : panel == .selection ? "添加标注" : "添加书签")).font(.headline)
      if let message { Text(tr(message)).foregroundStyle(.secondary) }
      if panel == .list && editing == nil {
        if rows.isEmpty && message == nil { Text(tr("暂无书签与标注")) }
        List(rows, id: \.id) { row in
          VStack(alignment: .leading, spacing: 6) {
            Button {
              guard work.chapters.contains(where: { $0.id == row.chapterId }) || row.chapterId == key.chapterId else {
                message = "章节不可用"; return
              }
              go(row)
            } label: {
              VStack(alignment: .leading) {
                Text(work.chapters.first(where: { $0.id == row.chapterId })?.title ?? row.chapterId).font(.caption)
                Text(row.quote).lineLimit(2)
                if !row.note.isEmpty { Text(row.note) }
              }
            }
            .accessibilityLabel(row.note.isEmpty ? (row.quote.isEmpty ? row.chapterId : row.quote) : row.note)
            .accessibilityValue(work.chapters.first(where: { $0.id == row.chapterId })?.title ?? row.chapterId)
            HStack {
              Button(tr("编辑标注")) { editing = row; draft = row.note; message = nil }
              Button(tr("删除"), role: .destructive) { removing = row }
            }
          }.buttonStyle(.borderless)
        }
        if message != nil { Button(tr("重试")) { Task { await refresh() } } }
        Button(tr("返回"), action: close).keyboardShortcut(.cancelAction)
      } else {
        if panel == .selection {
          NoteTextSelection(text: page, range: $selection).frame(minHeight: 100)
        } else if let editing {
          Text(editing.quote).lineLimit(3)
        } else if let range = sourceRange {
          Text((original as NSString).substring(with: (original as NSString).rangeOfComposedCharacterSequences(for: range))).lineLimit(3)
        }
        TextField(tr("备注"), text: $draft).textFieldStyle(.roundedBorder)
        HStack {
          Button(tr("取消")) {
            if editing != nil { editing = nil; draft = ""; message = nil; Task { await refresh() } }
            else { close() }
          }.keyboardShortcut(.cancelAction)
          Button(tr("保存")) { Task { await save() } }.disabled(editing == nil && sourceRange == nil)
        }
      }
    }.padding()
    .parkEdgeBack(enabled: panel == .list && editing == nil, perform: close)
    .disabled(busy)
    .task { if panel == .list { await refresh() } }
    .alert(tr("删除"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { note in
      Button(tr("删除"), role: .destructive) { Task { await remove(note) } }
      Button(tr("取消"), role: .cancel) {}
    } message: { note in Text(note.note.isEmpty ? note.quote : note.note) }
    #if os(macOS)
      .frame(minWidth: 380, minHeight: 280)
    #endif
  }

  private func refresh() async {
    do { rows = try await session.workNotes(key); message = nil }
    catch { message = "加载失败" }
  }

  private func save() async {
    guard !busy else { return }
    let prior = editing
    let time = Int64(Date().timeIntervalSince1970 * 1000)
    let entry: NovelNote
    if let prior {
      guard prior.time < 8_640_000_000_000_000 else { message = "保存失败，请重试"; return }
      entry = NovelNote(id: prior.id, uid: prior.uid, chapterId: prior.chapterId, offset: prior.offset,
                        quote: prior.quote, note: draft, time: max(time, prior.time + 1))
    } else if let range = sourceRange {
      let body = original as NSString
      let quote = range.length > 0 ? body.substring(with: body.rangeOfComposedCharacterSequences(for: range)) : ""
      entry = NovelNote(id: identifier, uid: key.source + ":" + key.workId, chapterId: key.chapterId,
                        offset: Int64(range.location), quote: quote, note: draft, time: time)
    } else { return }
    busy = true
    defer { busy = false }
    do {
      let target = ChapterKey(source: key.source, workId: key.workId, chapterId: entry.chapterId)
      try await session.changeNote(entry, in: target, previous: prior?.time)
      if prior == nil { close() } else { editing = nil; draft = ""; await refresh() }
    } catch { message = "保存失败，请重试" }
  }

  private func remove(_ note: NovelNote) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let target = ChapterKey(source: key.source, workId: key.workId, chapterId: note.chapterId)
      try await session.changeNote(note, in: target, previous: note.time, delete: true)
      await refresh()
    } catch { message = "保存失败，请重试" }
  }
}

#if os(iOS)
private struct NoteTextSelection: UIViewRepresentable {
  let text: String
  @Binding var range: NSRange
  final class Coordinator: NSObject, UITextViewDelegate {
    let parent: NoteTextSelection
    init(_ parent: NoteTextSelection) { self.parent = parent }
    func textViewDidChangeSelection(_ textView: UITextView) { parent.range = textView.selectedRange }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.text = text; view.isEditable = false; view.isSelectable = true
    view.font = .preferredFont(forTextStyle: .body); view.adjustsFontForContentSizeCategory = true
    view.delegate = context.coordinator
    return view
  }
  func updateUIView(_ view: UITextView, context: Context) {}
}
#elseif os(macOS)
private struct NoteTextSelection: NSViewRepresentable {
  let text: String
  @Binding var range: NSRange
  final class Coordinator: NSObject, NSTextViewDelegate {
    let parent: NoteTextSelection
    init(_ parent: NoteTextSelection) { self.parent = parent }
    func textViewDidChangeSelection(_ notification: Notification) {
      if let view = notification.object as? NSTextView { parent.range = view.selectedRange() }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    if let view = scroll.documentView as? NSTextView {
      view.string = text; view.isEditable = false; view.isSelectable = true
      view.font = .systemFont(ofSize: NSFont.systemFontSize); view.delegate = context.coordinator
    }
    return scroll
  }
  func updateNSView(_ view: NSScrollView, context: Context) {}
}
#endif
