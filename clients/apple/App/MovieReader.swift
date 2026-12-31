import AVKit
import ParkCore
import SwiftUI
import MediaPlayer
#if os(macOS)
import AppKit
#endif

/// Command Center may deliver a queued event after its OS target has been removed.
/// Revoke before removal; validate the same lease again after hopping to the UI actor.
private final class VoiceCommandTicket: @unchecked Sendable {
  private let lock=NSLock()
  private var valid=true
  var live:Bool{lock.lock();defer{lock.unlock()};return valid}
  func revoke(){lock.lock();valid=false;lock.unlock()}
}

@MainActor private final class VoiceRemoteControls {
  static let shared=VoiceRemoteControls()
  static let preferenceChanged = Notification.Name("park.voice.background.preference")
  private weak var owner:MoviePlayback?
  private var ticket:VoiceCommandTicket?
  private var targets:[(MPRemoteCommand,Any)]=[]
  private var label=""
  func owns(_ candidate:MoviePlayback)->Bool{owner === candidate && ticket?.live==true}
  func activate(_ candidate:MoviePlayback,label:String){
    guard let player=candidate.player else{return}
    if owns(candidate){refresh(candidate);return}
    guard player.timeControlStatus != .paused else{return}
    clear()
    let key=VoiceCommandTicket()
    owner=candidate;ticket=key;self.label=label
    let commands=MPRemoteCommandCenter.shared()
    func add(_ command:MPRemoteCommand,play:Bool?){
      let handle=command.addTarget{[weak self,weak candidate] _ in
        guard key.live else{return .commandFailed}
        Task{@MainActor in
          guard key.live,let self,let candidate,self.owns(candidate),let player=candidate.player else{return}
          if play ?? (player.timeControlStatus == .paused){player.play()}
          else{player.pause();candidate.checkpoint()}
          self.refresh(candidate)
        }
        return .success
      }
      targets.append((command,handle))
    }
    add(commands.playCommand,play:true);add(commands.pauseCommand,play:false);add(commands.togglePlayPauseCommand,play:nil)
    refresh(candidate)
  }
  func refresh(_ candidate:MoviePlayback){
    guard owns(candidate),let player=candidate.player else{return}
    // Deliberately no author, work title, cover, URL, track identifier or protocol headers on the lock screen.
    MPNowPlayingInfoCenter.default().nowPlayingInfo=[MPMediaItemPropertyTitle:label,MPNowPlayingInfoPropertyPlaybackRate:NSNumber(value:player.rate)]
    #if os(macOS)
    MPNowPlayingInfoCenter.default().playbackState=player.timeControlStatus == .paused ? .paused:.playing
    #endif
  }
  func end(_ candidate:MoviePlayback){if owner === candidate {clear()}}
  private func clear(){
    ticket?.revoke();ticket=nil
    for (command,token) in targets{command.removeTarget(token)}
    targets=[];label=""
    if owner != nil{MPNowPlayingInfoCenter.default().nowPlayingInfo=nil
      #if os(macOS)
      MPNowPlayingInfoCenter.default().playbackState = .stopped
      #endif
    }
    owner=nil
  }
}

@MainActor
private final class MoviePlayback: ObservableObject, PlaybackOwner {
  struct Line {
    let index: Int
    let label: String
  }
  @Published private(set) var player: AVPlayer?
  @Published private(set) var web: WebPlayback?
  @Published private(set) var webPaused = true
  @Published private(set) var playing = false
  @Published private(set) var failed = false
  @Published private(set) var confirmation: PlaybackConfirmation?
  @Published private(set) var failureMessage: String?
  private var playbackLibrary: SourceLibrary?
  @Published private(set) var saveFailed = false
  @Published private(set) var options: [VideoLine] = []
  @Published private(set) var selectedLine: Int?
  private(set) var session: ProgressSession?
  private var route: PlaybackSession?
  private var preparingAsset: AVURLAsset?
  private var preparingPlayer: AVPlayer?
  private var statusObservation: NSKeyValueObservation?
  private var diagnostics: PlaybackDiagnostics?
  private var firstWait: TimeInterval?
  private var started = false
  private var identity = UUID()
  private var bundleKey: ChapterKey?
  private var key: ChapterKey?
  private var title = ""
  private var incognito = false
  private var playlistPermission: AuthorPlaylistPermission?
  @Published private(set) var temporarySpeed = false
  private var priorRate: Float = 1
  private var stamp: Int64 = 0
  private var lastPosition: Int64?
  private var duration: Int64?
  private var savedDuration: Int64?
  private var pending: Task<Bool, Never>?
  private var draining: Task<Void, Never>?

  private func playbackMessage(_ error: Error) -> String {
    // 部分站点只限制当前作品，仍可浏览和播放其他内容。
    if case SourceFailure.LoginRequired = error { return "需要登录" }
    return siteMessage(error)
  }

  func load(key: ChapterKey, title: String, incognito: Bool, library: SourceLibrary?, bundle: ChapterKey?,
            recording: RecordingVolume?, line: Line?, playlistPermission: AuthorPlaylistPermission?, initialOffsetMS:Int64?=nil)
    async
  {
    let closed = close(preserveLines: line != nil)
    let generation = identity
    self.incognito = incognito
    self.playlistPermission = playlistPermission
    failed = false
    confirmation = nil
    failureMessage = nil
    playbackLibrary = library
    saveFailed = false
    var opened: ProgressSession?
    var acquired: PlaybackSession?
    var preparation: PlaybackDiagnostics?
    do {
      await closed?.value
      try Task.checkCancellation()
      guard generation == identity else { throw CancellationError() }
      let session = try await ProgressSession.openApplicationLibrary()
      opened = session
      let previous = recording == nil ? try await session.read(key) : nil
      try Task.checkCancellation()
      guard generation == identity else { throw CancellationError() }
      let route: PlaybackSession
      if let recording {
        route = try await session.recordingMedia(recording)
      } else if let bundle {
        route = try await session.bundleMedia(bundle, node: key.chapterId)
      } else if let library {
        let choices = try await session.videoChoices(library, key: key)
        try Task.checkCancellation()
        guard generation == identity else { throw CancellationError() }
        if let web = choices.webPlayback() {
          let log = incognito ? nil : await session.playbackDiagnostics(site: key.source, web: true)
          guard identity == generation, !Task.isCancelled else { throw CancellationError() }
          diagnostics = log
          options = []
          selectedLine = nil
          self.session = session
          self.web = web
          return
        }
        let lines = choices.options()
        guard !lines.isEmpty else { throw SourceFailure.Unsupported }
        let index =
          line.flatMap { saved in
            if lines.indices.contains(saved.index), lines[saved.index].label == saved.label {
              return saved.index
            }
            return lines.firstIndex { $0.label == saved.label }
          } ?? lines.firstIndex(where: { $0.preferred }) ?? 0
        options = lines
        selectedLine = index
        if !incognito { preparation = await session.playbackDiagnostics(site: key.source, web: false) }
        guard identity == generation, !Task.isCancelled else { throw CancellationError() }
        route = try await session.stream(choices, index: Int32(index))
      } else {
        route = try await session.offlineVideo(key)
      }
      acquired = route
      try Task.checkCancellation()
      guard identity == generation else { throw CancellationError() }
      guard let url = URL(string: route.localUrl()), url.host == "127.0.0.1" else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let policy: AVAssetReferenceRestrictions =
        url.pathExtension == "m3u8"
        ? [.forbidCrossSiteReference, .forbidRemoteReferenceToLocal, .forbidLocalReferenceToRemote]
        : .forbidAll
      let asset = AVURLAsset(
        url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: policy.rawValue)])
      preparingAsset = asset
      let time = try await asset.load(.duration)
      try Task.checkCancellation()
      guard identity == generation else { throw CancellationError() }
      let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      preparingPlayer = player
      let end = playbackSeconds(time.seconds).flatMap { $0 > 0 ? $0 : nil }
      let savedStart=min(end ?? Int64.max,max(0,previous?.positionSeconds ?? 0))
      var seekTime=CMTime(value:savedStart,timescale:1)
      if let ms=initialOffsetMS {
        let exact=CMTime(value:max(0,ms),timescale:1000)
        seekTime=time.isNumeric && time.seconds>0 ? CMTimeMinimum(exact,time) : exact
      }
      let start=playbackSeconds(seekTime.seconds,duration:end) ?? 0
      if seekTime.value > 0 {
        let reached: Bool = await withCheckedContinuation { done in
          player.seek(
            to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero
          ) {
            done.resume(returning: $0)
          }
        }
        guard reached else { throw CancellationError() }
      }
      try Task.checkCancellation()
      guard identity == generation else { throw CancellationError() }
      self.session = session
      self.route = route
      self.key = recording == nil ? key : nil
      self.bundleKey = bundle
      self.title = title
      self.duration = end
      self.savedDuration = previous.flatMap { $0.durationSeconds > 0 ? $0.durationSeconds : nil }
      self.stamp = previous?.positionUpdatedMs ?? 0
      self.lastPosition = start
      diagnostics = preparation
      diagnostics?.record(.ready)
      self.player = player
      statusObservation = player.observe(\.timeControlStatus, options: [.new]) {
        [weak self] player, _ in
        Task { @MainActor [weak self, weak player] in
          guard let self, let player, self.player === player else { return }
          let playing = player.timeControlStatus == .playing
          if self.playing != playing { self.playing = playing }
          if player.timeControlStatus == .paused {
            self.firstWait = nil
            PlaybackFocus.shared.release(self)
            VoiceRemoteControls.shared.refresh(self)
          } else {
            if !self.started && player.timeControlStatus == .playing {
              self.started = true
              self.diagnostics?.record(.playing)
            } else if !self.started && self.firstWait == nil {
              self.firstWait = ProcessInfo.processInfo.systemUptime
              self.diagnostics?.record(.waiting)
            }
            do { try PlaybackFocus.shared.claim(self, spoken: false) } catch {
              self.fail()
            }
          }
        }
      }
      preparingAsset = nil
      preparingPlayer = nil
    } catch {
      if identity == generation { cancelPreparation() }
      var reason = error
      do { try acquired?.checkStream() } catch { reason = error }
      acquired?.revoke()
      if identity == generation, !Task.isCancelled { preparation?.record(.failed, error: reason) }
      if identity == generation && !Task.isCancelled, let failure = reason as? SourceFailure {
        failureMessage = playbackMessage(failure)
      }
      if let failure = error as? PlaybackPageError, identity == generation, !Task.isCancelled {
        confirmation = failure.page
      } else if case SourceFailure.ConfirmationRequired = reason, let opened, let library,
         identity == generation, !Task.isCancelled {
        let page = try? await opened.playbackConfirmation(library, source: key.source)
        if identity == generation && !Task.isCancelled { confirmation = page }
      }
      await opened?.close()
      if identity == generation && !Task.isCancelled { failed = true }
    }
  }

  @discardableResult
  func checkpoint() -> Task<Bool, Never>? {
    guard let player, let session, let key, !incognito else { return nil }
    if let current = player.currentItem, let measured = playbackSeconds(current.duration.seconds), measured > 0 {
      duration = measured
    }
    guard let seconds = playbackSeconds(player.currentTime().seconds, duration: duration) else { return pending }
    if seconds == lastPosition && (duration == nil || duration == savedDuration) { return pending }
    stamp = max(stamp + 1, Int64(Date().timeIntervalSince1970 * 1000))
    let value = MediaPosition(
      key: key, chapterTitle: title, seconds: seconds, durationSeconds: duration, updatedMs: stamp)
    let earlier = pending
    let bundle = bundleKey
    let permission = playlistPermission
    let generation = identity
    lastPosition = seconds
    savedDuration = duration ?? savedDuration
    let save = Task { [weak self] in
      _ = await earlier?.value
      do {
        if let permission { try await session.saveAuthorVideoPosition(value, permission: permission) }
        else { _ = try await session.savePosition(value, bundle: bundle) }
        if self?.identity == generation { self?.saveFailed = false }
        return true
      } catch {
        if self?.identity == generation && self?.stamp == value.updatedMs {
          self?.lastPosition = nil
          self?.savedDuration = nil
          self?.saveFailed = true
        }
        return false
      }
    }
    pending = save
    return save
  }

  func holdSpeed(_ pressed: Bool) {
    if pressed {
      guard !temporarySpeed, let player, player.timeControlStatus == .playing, player.rate > 0 else { return }
      priorRate = player.rate
      player.rate = 2
      temporarySpeed = true
    } else if temporarySpeed {
      temporarySpeed = false
      if let player, player.rate == 2 { player.rate = priorRate }
    }
  }

  func interrupt() {
    VoiceRemoteControls.shared.end(self)
    holdSpeed(false)
    webPaused = true
    player?.pause()
    PlaybackFocus.shared.release(self)
    checkpoint()
  }

  func startWeb() {
    guard web != nil else { return }
    do {
      try PlaybackFocus.shared.claim(self, spoken: false)
      webPaused = false
    } catch { fail() }
  }

  func setIncognito(_ enabled: Bool) {
    if enabled { diagnostics = nil }
    incognito = enabled
    if let time = player?.currentTime().seconds {
      lastPosition = playbackSeconds(time, duration: duration)
      savedDuration = duration
    }
  }

  func webDocumentReady() {
    if web != nil { diagnostics?.record(.ready) }
  }

  func tick() {
    guard player?.currentItem?.status != .failed else { fail(); return }
    // Only shorten the initial stall prediction for a requested, buffered start.
    // Never start a paused/preloaded item or seek across a gap.
    if !started, let firstWait, ProcessInfo.processInfo.systemUptime - firstWait >= 4,
       let player, player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
       player.reasonForWaitingToPlay == .toMinimizeStalls, player.rate > 0,
       let item = player.currentItem, item.status == .readyToPlay, item.duration.isNumeric {
      let now = item.currentTime()
      if item.loadedTimeRanges.contains(where: {
        let span = $0.timeRangeValue
        return span.containsTime(now) && CMTimeSubtract(span.end, now).seconds >= 3
      }) {
        player.playImmediately(atRate: player.rate)
        self.firstWait = nil
      }
    }
    checkpoint()
  }

  func fail(timeout: Bool = false) {
    guard !failed else { return }
    var reason = player?.currentItem?.error
    var confirmationSource: String?
    do { try route?.checkStream() }
    catch {
      reason = error
      failureMessage = playbackMessage(error)
      if case SourceFailure.ConfirmationRequired = error { confirmationSource = key?.source }
    }
    if timeout { failureMessage = "请求超时" }
    diagnostics?.record(timeout ? .timeout : .failed, error: reason)
    failed = true
    close(preserveLines: true, confirmationSource: confirmationSource)
  }

  @discardableResult func close(preserveLines: Bool = false, confirmationSource: String? = nil) -> Task<Void, Never>? {
    interrupt()
    let saved = pending
    let opened = session
    identity = UUID()
    statusObservation?.invalidate()
    statusObservation = nil
    firstWait = nil
    started = false
    playing = false
    diagnostics = nil
    cancelPreparation()
    player?.currentItem?.cancelPendingSeeks()
    player?.replaceCurrentItem(with: nil)
    player = nil
    web = nil
    route?.revoke()
    route = nil
    session = nil
    pending = nil
    lastPosition = nil
    // Line names survive an unsuccessful stream. The route and player never do.
    if !preserveLines { options = []; selectedLine = nil }
    if saved != nil || opened != nil {
      let earlier = draining
      let generation = identity
      let library = playbackLibrary
      draining = Task { [weak self] in
        await earlier?.value
        if await saved?.value == false, self?.identity == generation, self?.failed == true {
          self?.saveFailed = true
        }
        if let confirmationSource, let library, let opened, self?.identity == generation {
          let page = try? await opened.playbackConfirmation(library, source: confirmationSource)
          if self?.identity == generation { self?.confirmation = page }
        }
        await opened?.close()
      }
    }
    playbackLibrary = nil
    return draining
  }

  private func cancelPreparation() {
    preparingPlayer?.currentItem?.cancelPendingSeeks()
    preparingPlayer?.replaceCurrentItem(with: nil)
    preparingAsset?.cancelLoading()
    preparingPlayer = nil
    preparingAsset = nil
  }
}

// Cache ownership is per visible sequence. Inactive assets must neither play nor save progress.
enum ShortCachePlan {
  // Selection from a specific result must never silently play a different work.
  static func initial(_ order:[String], requested:String?)->String? {
    guard let requested else{return order.first}
    return order.contains(requested) ? requested:nil
  }
  static func keys(_ order:[String], focus:String, recent:[String], preload:Int, retained:Int)->[String] {
    guard let i=order.firstIndex(of:focus) else{return []}
    let ahead=order.dropFirst(i+1).prefix(max(0,min(20,preload)))
    let previous=recent.filter{$0 != focus && order.contains($0)}.prefix(max(0,min(5,retained)))
    var seen=Set<String>()
    return ([focus]+ahead+previous).filter{seen.insert($0).inserted}
  }
}

@MainActor private final class ShortMovieDeck:ObservableObject {
  @Published var current:MoviePlayback?
  @Published var registerFailed=false
  private var playingID:String?
  private var recent=[String]()
  private var slots=[String:MoviePlayback]()
  private var loads=[String:Task<Void,Never>]()
  private var work:Task<Void,Never>?
  private var generation=UUID()
  func reset(){
    generation=UUID();work?.cancel();work=nil
    for loader in loads.values{loader.cancel()};loads=[:]
    for slot in slots.values{slot.close()};slots=[:];playingID=nil;recent=[];current=nil
  }
  func focus(_ rows:[SiteWork],id:String,preload:Int,retained:Int,session:ProgressSession,
             library:SourceLibrary,site:InstalledSite,incognito:Bool,play:Bool,force:Bool=false){
    guard let chosen=rows.first(where:{$0.id==id}) else{return}
    let old=playingID
    if old != id || force {
      if let old,let previous=slots[old]{previous.interrupt();previous.setIncognito(true)}
    }
    if force {loads[id]?.cancel();loads[id]=nil;slots.removeValue(forKey:id)?.close()}
    playingID=id;recent.removeAll{$0==id};recent.insert(id,at:0)
    recent=Array(recent.prefix(retained+1))
    let wanted=ShortCachePlan.keys(rows.map(\.id),focus:id,recent:recent,preload:preload,retained:retained)
    for key in Array(slots.keys) where !wanted.contains(key) {
      loads.removeValue(forKey:key)?.cancel();slots.removeValue(forKey:key)?.close()
    }
    let ticket=UUID();generation=ticket;work?.cancel()
    // Store the focused slot immediately, before the first suspension.
    if slots[id]==nil{slots[id]=MoviePlayback()}
    current=slots[id];registerFailed=false
    work=Task { [weak self] in
      guard let self else{return}
      for key in wanted {
        guard !Task.isCancelled,self.generation==ticket,let row=rows.first(where:{$0.id==key}) else{return}
        let slot=self.slots[key] ?? MoviePlayback();self.slots[key]=slot
        if key==id {
          // Registration is only for a foreground, actually selected item. Never register preload neighbors.
          do {_ = try await session.openSiteWork(library,site:site,item:chosen,incognito:incognito)}
          catch {if !Task.isCancelled && self.generation==ticket {self.registerFailed=true};return}
          guard !Task.isCancelled,self.generation==ticket else{return}
        }
        if slot.player==nil && slot.web==nil && !slot.failed {
          let pending:Task<Void,Never>
          if let ongoing=self.loads[key]{pending=ongoing}
          else {
            let episode=row.singleChapterId.flatMap{$0.isEmpty ? nil : $0} ?? "_"
            pending=Task{await slot.load(key:ChapterKey(source:site.key,workId:row.id,chapterId:episode),
              title:row.title,incognito:true,library:library,bundle:nil,recording:nil,line:nil,playlistPermission:nil)}
            self.loads[key]=pending
          }
          await pending.value
          guard !Task.isCancelled,self.generation==ticket else{return}
          self.loads[key]=nil
        }
        if key==id {
          slot.setIncognito(incognito)
          if play {slot.player?.play()}
        }
      }
    }
  }
}

@MainActor private struct MovieConfirmationButton: View {
  let page: PlaybackConfirmation
  let tr: (String) -> String
  let retry: () -> Void
  @State private var visiting = false
  @Environment(\.privacyObscured) private var obscured
  var body: some View {
    Button(tr("去确认")) { visiting = true }
      .sheet(isPresented: $visiting) {
        SiteVisit(playback: page, tr: tr) { resume in
          visiting = false
          if resume && !obscured { retry() }
        }
        .opacity(obscured ? 0 : 1).accessibilityHidden(obscured)
      }
      .onChange(of: obscured) { hidden in if hidden { visiting = false } }
  }
}

@MainActor private struct ShortMovieSurface:View {
  @ObservedObject var playback:MoviePlayback
  let tr:(String)->String
  let retry:()->Void
  var body:some View {
    Group {
      if let player=playback.player,!playback.failed {
        // Native timeline, seek and play/pause. An unvisited preloaded player is never shown.
        VideoPlayer(player:player).accessibilityIdentifier("short-native-player")
          .task(id: ObjectIdentifier(player)) {
            while !Task.isCancelled {
              do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
              guard playback.player === player, !playback.failed else { return }
              playback.tick()
            }
          }
          .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)){event in
            guard let item=event.object as? AVPlayerItem,item===player.currentItem else{return}
            playback.checkpoint()
          }
      } else if playback.failed || playback.web != nil {
        VStack {
          if let page = playback.confirmation {
            Text(tr("站点需要在浏览器中确认后访问"))
            MovieConfirmationButton(page: page, tr: tr, retry: retry)
          } else { Text(tr(playback.failureMessage ?? "短视频播放失败")) }
          Button(tr("重试"), action: retry)
        }
      } else {ProgressView()}
    }
  }
}

@MainActor struct ShortVideoSequence:View {
  let session:ProgressSession
  let library:SourceLibrary
  let site:InstalledSite
  let initialID:String?
  let incognito:Bool
  let tr:(String)->String
  let close:()->Void
  let load:(Int,String?,Bool,ManualRead?) async throws->SiteWorkPage
  @Environment(\.scenePhase) private var phase
  @Environment(\.privacyObscured) private var obscured
  @StateObject private var deck=ShortMovieDeck()
  @StateObject private var prompt=SitePrompt()
  @State private var rows:[SiteWork]=[]
  @State private var focus:String?
  @State private var wanted:String?
  @State private var page=1
  @State private var cursor:String?
  @State private var cursors=Set<String>()
  @State private var next=true
  @State private var job:Task<Void,Never>?
  @State private var epoch=UUID()
  @State private var message:String?
  @State private var limited=false
  @State private var reveal=false
  @State private var confirmReveal=false
  @State private var pure=false
  @State private var details=false
  @State private var setup=false
  @State private var preload=2
  @State private var retained=2
  @State private var ready=false
  @State private var wasPlaying=true
  @State private var visible=false
  private var index:Int? {rows.firstIndex{$0.id==focus}}
  private var active:Bool {visible && phase == .active && !obscured}
  var body:some View {
    VStack {
      HStack {
        ParkBackButton(tr("返回"), action: close)
        if !pure {Text(site.name ?? site.key).lineLimit(1)}
        Spacer()
        Menu {
          Button(tr("刷新")){restart()}
          Button(tr(reveal ? "隐藏已屏蔽内容" : "显示已屏蔽内容")){if reveal{reveal=false;restart()}else{confirmReveal=true}}
          Button(tr("短视频设置")){setup=true}
        } label:{Image(systemName:"ellipsis.circle").accessibilityLabel(tr("更多"))}
        Button {pure.toggle()} label:{Image(systemName:pure ? "eye.slash" : "eye")}
          .accessibilityLabel(tr("短视频模式")).accessibilityValue(pure ? tr("启用") : tr("关闭"))
      }.padding(.horizontal)
      if let i=index {
        if deck.registerFailed {Button(tr("重试")){updateDeck(force:true)}}
        else if let slot=deck.current {
          ShortMovieSurface(playback:slot,tr:tr,retry:{updateDeck(force:true)})
            .simultaneousGesture(DragGesture(minimumDistance:45).onEnded{v in
              guard abs(v.translation.height)>1.6*abs(v.translation.width) else{return};move(v.translation.height<0 ? 1 : -1)
            })
        } else {ProgressView()}
        if !pure {
          Text(rows[i].title).font(.headline)
          HStack{
            Button {move(-1)} label:{Image(systemName:"chevron.up")}.accessibilityLabel(tr("上一集")).disabled(i==0)
            Text(verbatim:"\(i+1) / \(rows.count)")
            Button {move(1)} label:{Image(systemName:"chevron.down")}.accessibilityLabel(tr("下一集")).disabled(i+1==rows.count && !next)
            if rows[i].description?.isEmpty==false{Button(tr(details ? "收起简介" : "展开简介")){details.toggle()}}
          }
          if details,let description=rows[i].description{ScrollView{Text(description)}.frame(maxHeight:120)}
        }
      } else if job == nil && message==nil{
        if wanted != nil && !next {Text(tr("没有找到相关作品"))}
        else {Text(tr(next ? "当前页没有可显示的短视频，可继续加载" : "暂时没有更多短视频"))}
      }
      if job != nil {ProgressView()}
      if let message {Text(tr(message));Button(tr("重试")){if limited || !next{restart()}else{fetch()}}}
      else if next && job == nil && (rows.isEmpty || limited){Button(tr("加载更多")){limited=false;fetch()}}
    }.padding(.vertical).siteConfirmation(prompt,tr:tr)
    .parkBackPresentation()
    .sheet(isPresented:$setup){ShortVideoSettings(session:session,tr:tr,close:{setup=false},changed:{p,r in preload=p;retained=r;updateDeck(play:deck.current?.player?.timeControlStatus != .paused)})}
    .alert(tr("内容已屏蔽"),isPresented:$confirmReveal){Button(tr("取消"),role:.cancel){};Button(tr("继续")){reveal=true;restart()}}
    .task{
      visible=true;wanted=initialID
      do {let limits=try await session.shortVideoLimits();try Task.checkCancellation();preload=limits.preload;retained=limits.retained;ready=true;fetch()}
      catch{if !Task.isCancelled{ready=true;message=siteMessage(error)}}
    }
    .onChange(of:phase){_ in visibilityChanged()}
    .onChange(of:obscured){_ in visibilityChanged()}
    .onChange(of:incognito){_ in let play=deck.current?.player?.timeControlStatus != .paused;deck.reset();updateDeck(play:play)}
    .onDisappear{visible=false;epoch=UUID();job?.cancel();job=nil;deck.reset()}
  }
  private func visibilityChanged(){
    if active {updateDeck(play:wasPlaying);if rows.isEmpty && job==nil && next {fetch()}}
    else {if let player=deck.current?.player{wasPlaying=player.timeControlStatus != .paused};job?.cancel();job=nil;epoch=UUID();deck.reset()}
  }
  private func restart(){
    let selection=focus ?? wanted ?? initialID
    epoch=UUID();job?.cancel();job=nil;deck.reset();rows=[];focus=nil;wanted=selection;page=1;cursor=nil;cursors=[];next=true;message=nil;limited=false;details=false;fetch()
  }
  private func fetch(advance:Bool=false){
    guard active,ready,next,job==nil else{return}
    let stamp=epoch;message=nil
    job=Task{
      defer{if epoch==stamp{job=nil}}
      do{
        for _ in 0..<3{
          let number=page,token=cursor
          let result=try await prompt.perform{ticket in try await load(number,token,reveal,ticket)}
          try Task.checkCancellation();guard epoch==stamp else{return}
          let old=rows.count
          rows=SourceResultsMerge.page(rows,result.items,replace:false,id:\.id)
          let nextCursor=result.cursor.flatMap{$0.isEmpty ? nil : $0}
          let cycle=nextCursor.map{!cursors.insert($0).inserted} ?? false
          next=result.hasNext && !cycle && !(nextCursor==nil && rows.count==old && result.receivedCount==0)
          cursor=nextCursor;page+=1
          if cycle && result.hasNext {message="短视频分页数据无效";limited=true}
          if focus==nil,let resolved=ShortCachePlan.initial(rows.map(\.id),requested:wanted){focus=resolved;wanted=nil}
          if advance && rows.count>old{focus=rows[old].id;details=false}
          if !next || (rows.count>old && wanted==nil) {limited=false;break}
          limited=true
        }
        updateDeck(play:deck.current?.player?.timeControlStatus != .paused || advance)
      }catch{if !Task.isCancelled && epoch==stamp {message=siteMessage(error)}}
    }
  }
  private func move(_ distance:Int){
    guard let i=index else{return}
    if rows.indices.contains(i+distance){focus=rows[i+distance].id;details=false;updateDeck();if distance>0 && i+distance>=rows.count-max(1,preload){fetch()}}
    else if distance>0 && next{fetch(advance:true)}
  }
  private func updateDeck(force:Bool=false,play:Bool=true){
    guard active,let focus else{return}
    deck.focus(rows,id:focus,preload:preload,retained:retained,session:session,library:library,site:site,incognito:incognito,play:play,force:force)
  }
}

@MainActor struct ShortVideoSettings:View {
  let session:ProgressSession
  let tr:(String)->String
  let close:()->Void
  var changed:((Int,Int)->Void)?=nil
  @State private var preload=2
  @State private var retained=2
  @State private var ready=false
  @State private var saving=false
  @State private var failed=false
  @State private var attempt=0
  var body:some View {
    VStack(alignment: .leading, spacing: 0) {
      ParkBackButton(tr("返回"), action: close).padding(.horizontal)
      settings
    }
    .disabled(saving)
    .parkBackPresentation()
  }

  private var settings: some View {
    Form {
      Text(tr("短视频设置")).font(.headline)
      if failed {Button(tr("重试")){attempt+=1}}
      if ready {
        Stepper(value:Binding(get:{preload},set:{set(true,$0)}),in:0...20){Text(tr("预加载视频数")+" · "+String(preload))}
        Stepper(value:Binding(get:{retained},set:{set(false,$0)}),in:0...5){Text(tr("保留已看视频数")+" · "+String(retained))}
        Text(tr("提前加载后续视频，保留最近看过的视频及缓冲。仅在当前页面有效；设为 0 可关闭，数量越多占用的内存和流量越多。")).font(.caption)
      }
    }.task(id:attempt){
      do {let v=try await session.shortVideoLimits();try Task.checkCancellation();preload=v.preload;retained=v.retained;failed=false;ready=true;changed?(preload,retained)}
      catch{if !Task.isCancelled{failed=true}}
    }
  }
  private func set(_ ahead:Bool,_ value:Int){
    guard !saving else{return};saving=true
    Task{defer{saving=false};do{try await session.setShortVideoLimit(preload:ahead,value:value);if ahead{preload=value}else{retained=value};failed=false;changed?(preload,retained)}catch{failed=true}}
  }
}

@MainActor private final class MovieChat: ObservableObject {
  struct Configuration: Equatable {
    let player: ObjectIdentifier
    let key: ChapterKey
  }
  struct Connection: Equatable {
    let player: ObjectIdentifier
    let key: ChapterKey
    let active: Bool
    let retry: Int
  }
  enum Status { case idle, connecting, connected, failed }
  @Published private(set) var area: DanmakuArea?
  private(set) var configuredKey: ChapterKey?
  @Published private(set) var status = Status.idle
  @Published private(set) var saving = false
  @Published private(set) var saveFailed = false
  @Published private(set) var revision = 0
  private var generation = UUID()
  var queue = DanmakuQueue()

  func configure(_ library: SourceLibrary, session: ProgressSession, key: ChapterKey) async {
    if configuredKey != key {
      stop()
      area = nil
      configuredKey = nil
      saveFailed = false
    }
    let stored = try? await session.liveChatArea(library, source: key.source)
    guard !Task.isCancelled else { return }
    configuredKey = key
    area = stored
  }

  func changeArea(_ value: DanmakuArea, session: ProgressSession) {
    guard !saving, area != value else { return }
    saving = true
    saveFailed = false
    let key = configuredKey
    Task {
      defer { saving = false }
      do {
        try await session.saveDanmakuArea(value)
        guard key == configuredKey else { return }
        area = value
      } catch { saveFailed = true }
    }
  }

  func stop() {
    generation = UUID()
    queue = DanmakuQueue()
    status = .idle
  }

  func listen(_ library: SourceLibrary, session: ProgressSession, key: ChapterKey) async {
    stop()
    let id = generation
    for delay in [0, 1, 3, 7] {
      guard !Task.isCancelled, id == generation else { return }
      status = .connecting
      queue = DanmakuQueue()
      revision &+= 1
      do {
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
        guard !Task.isCancelled, id == generation else { return }
        for try await event in await session.liveChat(library, key: key) {
          guard !Task.isCancelled, id == generation else { return }
          if status != .connected { status = .connected }
          if case .messages(let rows) = event {
            let idle = queue.isEmpty
            queue.append(rows, at: ProcessInfo.processInfo.systemUptime)
            if idle { revision &+= 1 }
          }
        }
      } catch is CancellationError { return }
      catch { continue }
    }
    if id == generation && !Task.isCancelled { status = .failed }
  }
}

@MainActor private struct MovieChatControls: View {
  @ObservedObject var chat: MovieChat
  let session: ProgressSession
  @Binding var enabled: Bool
  let tr: (String) -> String
  let retry: () -> Void

  private func label(_ area: DanmakuArea) -> String {
    switch area {
    case .topQuarter: return tr("上方四分之一")
    case .topHalf: return tr("上半屏")
    case .bottomHalf: return tr("下半屏")
    case .full: return tr("全屏")
    }
  }

  var body: some View {
    Menu {
      Toggle(tr("直播弹幕"), isOn: $enabled)
      if enabled {
        if chat.status == .failed {
          Button(tr("重试弹幕"), action: retry)
        } else if chat.status == .connecting { Text(tr("弹幕连接中")) }
        if let area = chat.area {
          Picker(tr("弹幕显示区域"), selection: Binding(
            get: { area }, set: { chat.changeArea($0, session: session) }
          )) {
            ForEach(DanmakuArea.allCases, id: \.self) { choice in Text(label(choice)).tag(choice) }
          }.disabled(chat.saving)
        }
        if chat.saveFailed { Text(tr("保存失败，请重试")) }
      }
    } label: {
      if enabled && chat.status == .connecting { ProgressView().controlSize(.small) }
      else if enabled && (chat.status == .failed || chat.saveFailed) { Image(systemName: "exclamationmark.bubble") }
      else { Image(systemName: enabled ? "bubble.left.fill" : "bubble.left") }
    }
    .accessibilityLabel(Text(tr("直播弹幕")))
    .accessibilityValue(Text(tr(!enabled ? "开启弹幕" : chat.status == .failed ? "弹幕连接失败" : "关闭弹幕")))
  }
}

@MainActor private struct MovieChatCanvas: View {
  @ObservedObject var chat: MovieChat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric private var fontSize: CGFloat = 15
  @State private var flights: [DanmakuQueue.Flight] = []
  @State private var current: Layout?

  var body: some View {
    GeometryReader { space in
      if let area = chat.area {
        let height = space.size.height * area.fraction
        let step = fontSize * 1.5
        let width = space.size.width
        let layout = Layout(width: width, height: height, area: area, scale: fontSize, reduce: reduceMotion)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: flights.isEmpty || reduceMotion)) { _ in
          let now = ProcessInfo.processInfo.systemUptime
          ZStack(alignment: .topLeading) {
            ForEach(flights) { flight in
              Text(verbatim: flight.text)
                .font(.system(size: fontSize)).foregroundColor(.white)
                .shadow(color: .black, radius: 2, x: 1, y: 1)
                .lineLimit(1).fixedSize(horizontal: !reduceMotion, vertical: true)
                .offset(x: flight.x(at: now, viewport: width, reduceMotion: reduceMotion),
                        y: step * CGFloat(flight.lane))
            }
          }.frame(width: width, height: height, alignment: .topLeading).clipped()
        }
        .frame(maxHeight: .infinity, alignment: area == .bottomHalf ? .bottom : .top)
        .task(id: Drawing(layout: layout, revision: chat.revision)) {
          if current != layout {
            current = layout
            chat.queue.resetLanes()
            flights = []
          }
          while !Task.isCancelled {
            chat.queue.advance(at: ProcessInfo.processInfo.systemUptime, viewport: width,
                               lanes: max(1, Int(height / step)), gap: fontSize * 2, reduceMotion: reduceMotion) { text in
              #if os(iOS)
              let font = UIFont.systemFont(ofSize: fontSize)
              #else
              let font = NSFont.systemFont(ofSize: fontSize)
              #endif
              return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
            }
            flights = chat.queue.flights
            if chat.queue.isEmpty { break }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { break }
          }
        }
      }
    }
  }

  private struct Drawing: Equatable {
    let layout: Layout
    let revision: Int
  }

  private struct Layout: Equatable {
    let width: CGFloat
    let height: CGFloat
    let area: DanmakuArea
    let scale: CGFloat
    let reduce: Bool
  }
}

/// Frame changes keep the AVKit host and its queues at the same structural path.
/// Coordinates start at the leading edge, matching SwiftUI's mirrored region query.
private struct MovieStageLayout {
  let picture: CGRect
  let panel: CGRect
  let divided: Bool

  init(_ proxy: GeometryProxy, useDivisions: Bool, queue: Bool, audio: Bool) {
    let bounds = CGRect(origin: .zero, size: proxy.size)
    var divisions: [CGRect] = []
    #if os(iOS) && compiler(>=6.4)
    if #available(iOS 27.1, *), useDivisions {
      divisions = proxy.reservedRegions(kind: .division).map { region in
        let area = region.frame
        let margin = region.margins
        return CGRect(x: area.minX - margin.leading, y: area.minY - margin.top,
                      width: area.width + margin.leading + margin.trailing,
                      height: area.height + margin.top + margin.bottom)
      }
    }
    #endif
    self.init(bounds: bounds, divisions: divisions, queue: queue, audio: audio)
  }

  init(bounds: CGRect, divisions: [CGRect], queue: Bool, audio: Bool) {
    // Prefer the upper/leading pane for the picture and the lower/trailing pane for actions.
    for division in divisions where bounds.intersects(division) {
      if division.width >= division.height && division.minY >= 128 && bounds.height - division.maxY >= 96 {
        picture = CGRect(x: 0, y: 0, width: bounds.width, height: division.minY)
        panel = CGRect(x: 0, y: division.maxY, width: bounds.width, height: bounds.height - division.maxY)
      } else if division.height > division.width && division.minX >= 224 && bounds.width - division.maxX >= 176 {
        picture = CGRect(x: 0, y: 0, width: division.minX, height: bounds.height)
        panel = CGRect(x: division.maxX, y: 0, width: bounds.width - division.maxX, height: bounds.height)
      } else { continue }
      divided = true
      return
    }
    divided = false
    guard queue else { picture = bounds; panel = .zero; return }
    // Reserve a usable list column only if the media still fits. Otherwise use
    // a compact action strip and keep the full queue reachable from its menu.
    if bounds.width >= 320 + 264 && bounds.width > bounds.height && bounds.height >= 144 {
      let width = min(340, max(264, bounds.width / 3))
      (panel, picture) = bounds.divided(atDistance: width, from: .maxXEdge)
    } else {
      let strip: CGFloat = 50
      let height: CGFloat
      if audio && bounds.height >= 144 + 136 { height = max(144, min(212, bounds.height / 3)) }
      else if bounds.height >= 320 + 136 { height = max(260, bounds.height * 0.64) }
      else { height = max(0, bounds.height - strip) }
      (picture, panel) = bounds.divided(atDistance: height, from: .minYEdge)
    }
  }
}

#if os(iOS)
/// A SwiftUI slider can keep sending preview values without an editing-end
/// callback across timeline refreshes. Commit once, on the control's value change.
@MainActor private struct MoviePositionSlider: UIViewRepresentable {
  let seconds: Double
  let duration: Double
  let label: String
  @Binding var preview: Double?
  let seek: (Double) -> Void

  final class Control: UISlider {
    var owner: MoviePositionSlider?

    @objc func drag() { owner?.preview = Double(value) }
    @objc func commit() {
      owner?.preview = nil
      owner?.seek(Double(value))
    }
    override func cancelTracking(with event: UIEvent?) {
      super.cancelTracking(with: event)
      owner?.preview = nil
    }
  }

  func makeUIView(context: Context) -> Control {
    let slider = Control()
    slider.isContinuous = false
    slider.accessibilityIdentifier = "movie-division-position"
    slider.addTarget(slider, action: #selector(Control.drag), for: [.touchDragInside, .touchDragOutside])
    slider.addTarget(slider, action: #selector(Control.commit), for: .valueChanged)
    return slider
  }

  func updateUIView(_ slider: Control, context: Context) {
    slider.owner = self
    slider.isEnabled = context.environment.isEnabled
    slider.accessibilityLabel = label
    if !slider.isTracking {
      slider.maximumValue = Float(duration)
      slider.value = Float(seconds)
    }
  }
}
#endif

/// Touch controls for the lower/trailing pane. AVKit keeps its native transport
/// and full-screen behavior in the picture pane.
@MainActor private struct MovieDividerControls: View {
  let player: AVPlayer
  let tr: (String) -> String
  let prominent: Bool
  @State private var position: Double?

  private static let clock: DateComponentsFormatter = {
    let format = DateComponentsFormatter()
    format.unitsStyle = .positional
    format.allowedUnits = [.hour, .minute, .second]
    format.zeroFormattingBehavior = .pad
    return format
  }()

  private var toggle: some View {
    let paused = player.timeControlStatus == .paused
    return Button {
      if player.timeControlStatus == .paused { player.play() } else { player.pause() }
    } label: {
      Image(systemName: paused ? "play.circle.fill" : "pause.circle.fill")
        .font(.system(size: prominent ? 64 : 30))
        .frame(minWidth: 44, minHeight: 44)
    }
    .buttonStyle(.plain)
    .foregroundColor(prominent ? .white : .accentColor)
    .accessibilityLabel(Text(tr(paused ? "播放" : "暂停")))
    .accessibilityIdentifier("movie-division-toggle")
  }

  @ViewBuilder private var progress: some View {
    if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
      let seconds = min(duration, max(0, position ?? player.currentTime().seconds))
      let label = tr("播放进度 {seconds} 秒").replacingOccurrences(of: "{seconds}", with: String(playbackSeconds(seconds) ?? 0))
      VStack(spacing: 0) {
        #if os(iOS)
        MoviePositionSlider(seconds: seconds, duration: duration, label: label, preview: $position) { target in
          player.seek(to: CMTime(seconds: target, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        .frame(height: 44)
        #else
        Slider(value: Binding(get: { seconds }, set: { position = $0 }),
               in: 0...duration, onEditingChanged: { editing in
          guard !editing, let position else { return }
          self.position = nil
          player.seek(to: CMTime(seconds: position, preferredTimescale: 1000))
        })
        .accessibilityLabel(Text(label)).accessibilityIdentifier("movie-division-position")
        #endif
        if prominent {
          HStack {
            Text(verbatim: Self.clock.string(from: seconds) ?? "")
            Spacer()
            Text(verbatim: Self.clock.string(from: duration) ?? "")
          }.font(.body.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
      }
    }
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
      if prominent {
        VStack(spacing: 20) { toggle; progress }
          .frame(maxWidth: 380).padding(.horizontal, 24)
          .foregroundColor(.white).tint(.white)
          .environment(\.colorScheme, .dark)
      } else {
        HStack(spacing: 8) { toggle; progress }.padding(.horizontal, 8)
      }
    }
  }
}

/// Episodes share one work ID. Author playlists have separate routing and permissions.
@MainActor struct VideoEpisodeReader: View {
  let key: ChapterKey
  let work: LibraryWork
  let incognito: Bool
  let showBack: Bool
  let tr: (String) -> String
  let back: () -> Void
  let library: SourceLibrary?
  var resumeSession: ProgressSession? = nil
  var playOnOpen = false

  fileprivate struct Selection {
    let key: ChapterKey
    let playback: MoviePlayback
    let play: Bool
  }
  struct Queue {
    let items: [OfflineChapter]
    let index: Int
    fileprivate let select: (Selection) -> Void
  }
  @State private var selected: Selection?
  @State private var catalog: [OfflineChapter]?

  var body: some View {
    let current = selected?.key ?? key
    let items = resumeSession == nil ? work.chapters : catalog ?? []
    let index = items.firstIndex { $0.id == current.chapterId }
    let title = index.map { items[$0].title } ?? work.chapters.first { $0.id == current.chapterId }?.title ?? work.title
    let queue = index.flatMap { i -> Queue? in
      guard items.count > 1 else { return nil }
      return Queue(items: items, index: i) { selected = $0 }
    }
    MovieReader(key: current, title: title, incognito: incognito, showBack: showBack, tr: tr,
                back: back, library: library, playOnOpen: playOnOpen, episodes: queue, prepared: selected)
      .id(current)
      .parkFeedback(.selection, trigger: current)
      .task(id: key) {
        // History can contain just the watched episodes. Resolve the original order
        // independently of playback, without fetching anything for a download.
        guard let resumeSession, let library, catalog == nil,
              key.chapterId != "_" || work.contentDomain == "aiDrama" || work.chapters.count > 1,
              let detail = try? await resumeSession.siteDetail(library, site: key.source, id: key.workId),
              !Task.isCancelled, let chapters = detail.chapters else { return }
        catalog = chapters.filter { !$0.id.isEmpty }.map { OfflineChapter(id: $0.id, title: $0.title ?? detail.title) }
      }
  }
}

private extension MovieReader {
  init(key: ChapterKey, title: String, incognito: Bool, showBack: Bool, tr: @escaping (String) -> String,
       back: @escaping () -> Void, library: SourceLibrary?, playOnOpen: Bool, episodes: VideoEpisodeReader.Queue?,
       prepared: VideoEpisodeReader.Selection?) {
    self.init(key: key, title: title, incognito: incognito, showBack: showBack, tr: tr, back: back,
              library: library, playOnOpen: prepared?.play ?? playOnOpen, floatingVideo: true, episodes: episodes)
    if let prepared { _playback = StateObject(wrappedValue: prepared.playback) }
  }
}

@MainActor
struct MovieReader: View {
  let key: ChapterKey
  let title: String
  let incognito: Bool
  let showBack: Bool
  let tr: (String) -> String
  let back: () -> Void
  var library: SourceLibrary? = nil
  var bundle: ChapterKey? = nil
  var recording: RecordingVolume? = nil
  var captions: [VoiceNode] = []
  var tracks: [VoiceNode] = []
  var playOnOpen = false
  var voiceInfo: VoiceWorkInformation? = nil
  var voiceTimeline: VoiceSequenceState? = nil
  var voiceCaptions: ((VoiceNode)->[VoiceNode])? = nil
  var playlistPermission: AuthorPlaylistPermission? = nil
  var playlistPrevious: String? = nil
  var playlistNext: String? = nil
  var playlistItems: [AuthorVideoItem] = []
  var choosePlaylistItem: ((String, Bool) -> Void)? = nil
  var selectTrack: ((VoiceNode, Bool) -> Void)? = nil
  // Standalone video owns its controls. Embedded players and audio queues keep their host layout.
  var floatingVideo = false
  var episodes: VideoEpisodeReader.Queue? = nil
  @State private var loadingEpisode: MoviePlayback?
  @State private var episodeTask: Task<Void, Never>?
  @State private var episodeError: String?
  @State private var episodeConfirmation: PlaybackConfirmation?
  @State private var requestedEpisode: Int?
  @State private var showingPicker = false
  @State private var controlsHidden = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var transition: Task<Void, Never>?
  @State private var caption: VoiceNode?
  @State private var showingVoiceInfo = false
  @State private var showingVoiceTimeline = false
  @State private var voiceBackground = false
  @State private var savingVoiceBackground = false
  @State private var voiceBackgroundError = false
  @StateObject private var playback = MoviePlayback()
  @StateObject private var chat = MovieChat()
  @State private var chatEnabled = true
  @State private var chatRetry = 0
  @State private var retry = 0
  @State private var line: MoviePlayback.Line?
  private var changing: Bool { transition != nil }
  @State private var resumeOnLineChange: Bool?
  @State private var webReady = false
  @State private var webFailed = false
  @Environment(\.scenePhase) private var phase
  @Environment(\.privacyObscured) private var obscured
  private var voiceAudio: Bool { tracks.first(where: { $0.id == key.chapterId })?.type == "audio" }
  private var allowsBackground: Bool { voiceAudio && voiceBackground && !incognito && !obscured }
  private var wantsPlayback: Bool {
    if let player = playback.player { return player.timeControlStatus != .paused }
    if playback.web != nil { return !playback.webPaused }
    return resumeOnLineChange ?? false
  }
  private func startIfRequested() {
    // A line change carries the current pause state, overriding the original Play tap.
    let resume = resumeOnLineChange ?? playOnOpen
    resumeOnLineChange = nil
    guard resume, !obscured, phase == .active else { return }
    if playback.web != nil { playback.startWeb() }
    else { playback.player?.play() }
  }
  private var chatActive: Bool {
    phase == .active && !obscured && !changing && chatEnabled && chat.area != nil &&
      chat.configuredKey == key && library != nil && recording == nil && bundle == nil && !playback.failed
  }
  private func syncVoiceControls() {
    let center = VoiceRemoteControls.shared
    guard allowsBackground else { center.end(playback); return }
    if center.owns(playback) { center.refresh(playback) }
    else if phase == .active { center.activate(playback, label: tr("音声")) }
  }
  private func leavingForeground() {
    if !allowsBackground || !VoiceRemoteControls.shared.owns(playback) { playback.interrupt() }
    else { playback.holdSpeed(false); playback.checkpoint() }
  }
  private func setVoiceBackground(_ value: Bool) {
    guard let session=playback.session, !savingVoiceBackground, !incognito, !obscured else {return}
    savingVoiceBackground=true
    Task {
      defer {savingVoiceBackground=false}
      do {
        try await session.setVoiceBackgroundEnabled(value)
        NotificationCenter.default.post(name:VoiceRemoteControls.preferenceChanged, object:NSNumber(value:value))
        voiceBackgroundError=false
      } catch {voiceBackgroundError=true}
    }
  }
  private var header: some View {
    HStack(spacing: 4) {
      if showBack {
        ParkBackButton(tr("返回"), id: "movie-back") { afterCheckpoint(back) }
          .layoutPriority(1)
          .disabled(changing)
      }
      Text(verbatim: title).font(.headline).lineLimit(1)
        .accessibilityIdentifier("movie-title")
        .frame(maxWidth: .infinity, alignment: .leading)
      playbackMenus
    }.padding(.horizontal, 8)
  }

  @ViewBuilder private var playbackMenus: some View {
    if chat.area != nil, chat.configuredKey == key, let session = playback.session,
       playback.player != nil, !playback.failed {
      MovieChatControls(chat: chat, session: session, enabled: $chatEnabled, tr: tr, retry: { chatRetry += 1 })
    }
    let options = playback.options
    if let selected = playback.selectedLine, options.count > 1, options.indices.contains(selected) {
      Menu {
        ForEach(options.indices, id: \.self) { index in
          Button(options[index].label) {
            guard selected != index, !changing, playback.options == options else { return }
            showingPicker = false
            let choice = MoviePlayback.Line(index: index, label: options[index].label)
            let resume = wantsPlayback
            afterCheckpoint {
              resumeOnLineChange = resume
              line = choice
              retry += 1
            }
          }
        }
      } label: {
        Text(verbatim: options[selected].label).lineLimit(1).frame(minWidth: 44, minHeight: 44)
      }.disabled(changing)
    }
  }

  @ViewBuilder private var playlistControls: some View {
    Button { changeEpisode(playlistPrevious) } label: {
      Image(systemName: "backward.end").frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityLabel(Text(tr("上一集"))).accessibilityIdentifier("playlist-previous")
    .disabled(playlistPrevious == nil)
    Menu {
      ForEach(playlistItems) { item in
        Button { changeEpisode(item.id) } label: {
          if item.id == key.workId { Label(item.title, systemImage: "checkmark") }
          else { Text(verbatim: item.title) }
        }.disabled(item.id == key.workId)
      }
    } label: { Image(systemName: "list.bullet").frame(minWidth: 44, minHeight: 44) }
    .accessibilityLabel(Text(tr("播放列表"))).accessibilityIdentifier("playlist-items")
    Button { changeEpisode(playlistNext) } label: {
      Image(systemName: "forward.end").frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityLabel(Text(tr("下一集"))).accessibilityIdentifier("playlist-next")
    .disabled(playlistNext == nil)
  }

  private static let actionSize: CGFloat = 48
  private static let actionGap: CGFloat = 12

  private func episodeButton(_ queue: VideoEpisodeReader.Queue, step: Int) -> some View {
    let target = queue.index + step
    return Button { switchEpisode(to: target) } label: {
      Image(systemName: step < 0 ? "backward.end.fill" : "forward.end.fill")
        .frame(width: Self.actionSize, height: Self.actionSize).contentShape(Rectangle())
    }
    .buttonStyle(ParkPressStyle())
    .accessibilityLabel(Text(tr(step < 0 ? "上一集" : "下一集")))
    .accessibilityIdentifier(step < 0 ? "episode-previous" : "episode-next")
    .disabled(!queue.items.indices.contains(target))
  }

  private var canHideControls: Bool {
    #if os(iOS)
    !voiceOver && !switchControl && !showingPicker &&
      episodeError == nil && !playback.saveFailed && loadingEpisode == nil &&
      (playback.playing || (playback.web != nil && webReady && !webFailed && !playback.webPaused))
    #else
    false
    #endif
  }

  @ViewBuilder private var playbackPicker: some View {
    let picker = VStack(spacing: 8) {
      if let episodes {
        HStack { playbackMenus }
        episodeList(episodes)
      } else {
        Text(verbatim: title).font(.headline).lineLimit(3)
          .accessibilityIdentifier("movie-title")
        HStack { playbackMenus }
      }
    }
    .padding(12)
    .frame(width: 280)
    .foregroundStyle(.primary)
    .tint(.accentColor)
    .preferredColorScheme(.dark)
    #if os(iOS)
    if #available(iOS 16.4, *) { picker.presentationCompactAdaptation(.popover) }
    else { picker }
    #else
    picker
    #endif
  }

  private func episodeList(_ queue: VideoEpisodeReader.Queue) -> some View {
    ScrollViewReader { scroll in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(queue.items.indices, id: \.self) { i in
            queueRow(queue.items[i].title, selected: i == queue.index) {
              showingPicker = false
              switchEpisode(to: i)
            }
            .id(i)
          }
        }
        .buttonStyle(.plain)
      }
      .onAppear { scroll.scrollTo(queue.index, anchor: .center) }
    }
    .frame(height: CGFloat(min(7, queue.items.count)) * 44)
  }

  private var pickerButton: some View {
    let count = episodes.map { "\($0.index + 1) / \($0.items.count)" }
    return Button { showingPicker = true } label: {
      VStack(spacing: 2) {
        if loadingEpisode != nil { ProgressView().controlSize(.small) }
        else { Image(systemName: episodes == nil ? "info" : "list.bullet") }
        if let count {
          Text(verbatim: count).font(.caption2.weight(.medium)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.65)
        }
      }
      .frame(width: Self.actionSize, height: Self.actionSize).contentShape(Rectangle())
    }
    .buttonStyle(ParkPressStyle())
    .accessibilityLabel(Text(tr(episodes == nil ? "作品详情" : "选集")))
    .accessibilityValue(Text(verbatim: count.map { $0 + " · " + title } ?? title))
    .accessibilityIdentifier(episodes == nil ? "movie-info" : "episode-list")
    .popover(isPresented: $showingPicker) { playbackPicker }
  }

  private func videoActions(compact: Bool) -> some View {
    VStack(spacing: Self.actionGap) {
      if showBack {
        ParkBackButton(tr("返回"), id: "movie-back") { afterCheckpoint(back) }
          #if os(iOS)
          .environment(\.parkSideBack, false)
          #endif
          .frame(width: Self.actionSize, height: Self.actionSize)
          .readerControlSurface()
      }
      VStack(spacing: 0) {
        if let episodes, !compact { episodeButton(episodes, step: -1) }
        pickerButton
        if let episodes, !compact { episodeButton(episodes, step: 1) }
      }
      .disabled(loadingEpisode != nil)
      .readerControlSurface()
    }
    .font(.body.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .foregroundStyle(.white).tint(.white)
    // Keep Back in the same position with and without an episode list.
    .frame(height: (compact ? 2 : 4) * Self.actionSize + Self.actionGap, alignment: .top)
  }

  private func videoControls(height: CGFloat) -> some View {
    let hidden = controlsHidden && canHideControls
    return ZStack {
      if hidden {
        // Keep edge navigation available without leaving any hidden buttons.
        Color.clear.frame(width: 0, height: 0)
          .parkBackAction(showBack ? { afterCheckpoint(back) } : nil)
      } else {
        videoActions(compact: height < 420).transition(.opacity)
      }
    }
    .padding(.trailing, 12)
    .disabled(changing || obscured)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hidden)
    .onChange(of: canHideControls) { _ in controlsHidden = false }
    .task(id: canHideControls && !hidden) {
      guard canHideControls, !hidden else { return }
      do { try await Task.sleep(nanoseconds: 2_600_000_000) } catch { return }
      controlsHidden = true
    }
  }

  @ViewBuilder private func voiceControls(_ player: AVPlayer, session: ProgressSession) -> some View {
    if tracks.count > 1 {
      Menu {
        ForEach(tracks) { track in
          Button { changeTrack(track) } label: {
            if track.id == key.chapterId { Label(track.name, systemImage: "checkmark") }
            else { Text(verbatim: track.name) }
          }
          .disabled(track.id == key.chapterId)
          .accessibilityIdentifier("voice-track-option")
        }
      } label: { Image(systemName: "list.bullet").frame(minWidth: 44, minHeight: 44) }
      .accessibilityLabel(Text(tr("当前曲目"))).accessibilityValue(Text(verbatim: title))
      .accessibilityIdentifier("voice-tracks")
    }
    if let state = voiceTimeline, let choices = voiceCaptions, !tracks.isEmpty {
      Button { showingVoiceTimeline = true } label: {
        Image(systemName: "waveform").frame(minWidth: 44, minHeight: 44)
      }
      .accessibilityLabel(Text(tr("合并曲目时间轴与字幕"))).accessibilityIdentifier("voice-timeline")
      .sheet(isPresented: $showingVoiceTimeline) {
        VoiceSequencePanel(state: state, tracks: tracks, current: key.chapterId, choices: choices,
          read: { node in try await session.voiceCues(library, key: bundle ?? key, node: node.id) },
          now: {
            let t = player.currentTime().seconds
            return t.isFinite && t >= 0 && t < 315576000 ? Int64((t * 1000).rounded()) : 0
          }, select: { id, ms in
            guard ms >= 0, player === playback.player, let target = tracks.first(where: { $0.id == id }) else { return }
            showingVoiceTimeline = false
            if id == key.chapterId { seek(player, milliseconds: ms) }
            else { changeTrack(target, offset: ms) }
          }, tr: tr, close: { showingVoiceTimeline = false })
          .parkBackPresentation()
      }
    }
    if !captions.isEmpty {
      Menu {
        ForEach(captions) { node in Button(node.name) { caption = node } }
      } label: { Image(systemName: "captions.bubble").frame(minWidth: 44, minHeight: 44) }
      .accessibilityLabel(Text(tr("字幕"))).accessibilityIdentifier("voice-captions")
      .sheet(item: $caption) { node in
        VoiceCaptionPage(session: session, library: library, key: bundle ?? key, node: node, tr: tr,
          dismiss: { caption = nil }, seek: { seek(player, milliseconds: $0) },
          timeline: voiceTimeline, track: key.chapterId)
          .parkBackPresentation()
      }
    }
    if voiceAudio || voiceInfo != nil {
      Menu {
        if voiceAudio {
          Toggle(tr("后台播放"), isOn: Binding(get: { voiceBackground }, set: { setVoiceBackground($0) }))
            .accessibilityIdentifier("voice-background")
            .disabled(incognito || obscured || savingVoiceBackground)
        }
        if voiceInfo != nil { Button(tr("作品详情")) { showingVoiceInfo = true } }
      } label: { Image(systemName: "slider.horizontal.3").frame(minWidth: 44, minHeight: 44) }
      .accessibilityLabel(Text(tr("播放设置"))).accessibilityIdentifier("voice-settings")
      .sheet(isPresented: $showingVoiceInfo) {
        if let voiceInfo {
          VoiceInformationPage(info: voiceInfo, key: key, session: incognito ? nil : session, track: title,
            offline: bundle != nil, tr: tr, close: { showingVoiceInfo = false })
            .parkBackPresentation()
        }
      }
    }
  }

  private func seek(_ player: AVPlayer, milliseconds: Int64) {
    guard milliseconds >= 0, player === playback.player, !changing, !obscured else { return }
    player.seek(to: CMTime(value: milliseconds, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
  }

  @ViewBuilder private func queueRow(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
    let label = HStack {
      Text(verbatim: name).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
      if selected { Image(systemName: "checkmark").foregroundColor(.accentColor).accessibilityHidden(true) }
    }.frame(minHeight: 44).padding(.horizontal, 12).contentShape(Rectangle())
    if selected {
      label.font(.headline).accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isSelected).accessibilityIdentifier("movie-queue-current")
    } else {
      Button(action: action) { label }.accessibilityIdentifier("movie-queue-option")
    }
  }

  private var queueList: some View {
    ScrollViewReader { scroll in
      List {
        if playlistPermission != nil {
          ForEach(playlistItems) { item in
            queueRow(item.title, selected: item.id == key.workId) {
              changeEpisode(item.id)
            }
          }
        } else {
          ForEach(tracks) { track in
            queueRow(track.name, selected: track.id == key.chapterId) { changeTrack(track) }
          }
        }
      }
      .listStyle(.plain)
      .onAppear { scroll.scrollTo(playlistPermission != nil ? key.workId : key.chapterId, anchor: .center) }
    }
  }

  private func controlPanel(_ layout: MovieStageLayout, queue: Bool) -> some View {
    VStack(spacing: 0) {
      if layout.divided, let player = playback.player {
        MovieDividerControls(player: player, tr: tr, prominent: !queue && layout.panel.height >= 190)
          .disabled(phase != .active)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          if playlistPermission != nil { playlistControls }
          if let player = playback.player, let session = playback.session {
            voiceControls(player, session: session)
          }
        }
      }.fixedSize(horizontal: false, vertical: true)
      if layout.panel.height >= (layout.divided ? 176 : 128) && (!tracks.isEmpty || playlistPermission != nil) {
        queueList
      }
    }.disabled(changing || obscured)
  }

  @ViewBuilder private var webControls: some View {
    if webFailed {
      Button(tr("媒体播放失败") + " · " + tr("重试")) { retry += 1 }
    } else if !webReady {
      ProgressView()
    } else if playback.webPaused {
      Button(tr("播放")) { playback.startWeb() }.disabled(obscured || phase != .active)
    }
  }

  private var media: some View {
    VStack {
      if playback.failed {
        if let page = playback.confirmation {
          Text(tr("站点需要在浏览器中确认后访问"))
          MovieConfirmationButton(page: page, tr: tr) { retry += 1 }
        } else {
          Text(tr(playback.failureMessage ?? "媒体播放失败"))
        }
        Button(tr("重试")) { retry += 1 }
      } else if let web = playback.web {
        IsolatedSitePage(
          policy: .video(web), suspended: playback.webPaused || obscured || phase != .active,
          ready: $webReady, failed: $webFailed
        )
        .simultaneousGesture(TapGesture().onEnded(toggleControls), including: floatingVideo ? .all : .subviews)
        .allowsHitTesting(
          webReady && !webFailed && !playback.webPaused && !obscured && phase == .active)
        .task(id: webReady) {
          if webReady { playback.webDocumentReady(); return }
          do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
          if !Task.isCancelled, !webReady, !webFailed, playback.web === web { playback.fail(timeout: true) }
        }
        .overlay {
          if floatingVideo {
            webControls.buttonStyle(.borderedProminent).controlSize(.large)
          }
        }
        if !floatingVideo { webControls }
      } else if let player = playback.player {
        movieSurface(player)
          .task(id: MovieChat.Configuration(player: ObjectIdentifier(player), key: key)) {
            guard let library, let session = playback.session, bundle == nil, recording == nil else { return }
            await chat.configure(library, session: session, key: key)
          }
          .task(id: MovieChat.Connection(player: ObjectIdentifier(player), key: key, active: chatActive, retry: chatRetry)) {
            guard chatActive, let library, let session = playback.session else { chat.stop(); return }
            await chat.listen(library, session: session, key: key)
          }
          .overlay(alignment: floatingVideo ? .top : .topTrailing) {
            if playback.temporarySpeed {
              Text("2×").monospacedDigit().padding(6).background(.regularMaterial, in: Capsule())
                .padding(.top, floatingVideo ? 68 : 0)
                .padding().allowsHitTesting(false)
            }
          }
          .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard !obscured, phase == .active, let item = event.object as? AVPlayerItem,
              item === player.currentItem, let index = tracks.firstIndex(where: { $0.id == key.chapterId }),
              index + 1 < tracks.count else { return }
            changeTrack(tracks[index + 1], play: true, offset:0)
          }
      } else {
        ProgressView()
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      if !floatingVideo { header }
      GeometryReader { proxy in
        let queue = playlistPermission != nil || (playback.player != nil && (!tracks.isEmpty || !captions.isEmpty))
        let layout = MovieStageLayout(proxy, useDivisions: !floatingVideo && playback.player != nil,
                                      queue: queue, audio: voiceAudio)
        ZStack(alignment: .topLeading) {
          media
            .frame(width: layout.picture.width, height: layout.picture.height)
          if !layout.panel.isEmpty {
            controlPanel(layout, queue: queue)
              .frame(width: layout.panel.width, height: layout.panel.height)
              .padding(.leading, layout.panel.minX)
              .padding(.top, layout.panel.minY)
          }
        }
        .background(layout.divided && !queue ? Color.black : Color.clear)
        .overlay(alignment: .trailing) {
          // AVKit owns the top (volume, AirPlay) and bottom (transport) controls.
          if floatingVideo {
            videoControls(height: proxy.size.height)
              #if os(iOS)
              .statusBarHidden()
              #endif
          }
        }
      }
      .ignoresSafeArea(.container, edges: floatingVideo ? .all : [])
      .overlay(alignment: .bottom) {
        if floatingVideo, episodeError != nil || playback.saveFailed {
          videoWarning.padding(.bottom, 84).padding(.trailing, 60)
        }
      }
      if voiceBackgroundError { Text(tr("后台播放不可用")) }
      if !floatingVideo { saveWarning }
    }
    .environment(\.colorScheme, floatingVideo ? .dark : colorScheme)
    .background {
      if floatingVideo {
        #if os(iOS)
        if #available(iOS 27.1, *) {
          // Dismissing Duo's vertical bar leaves its outgoing buttons over the
          // player's controls during the animation. Clear its contents in place.
          Color.black.ignoresSafeArea()
            .navigationBarBackButtonHidden(true)
            .toolbarBackground(.hidden, for: .navigationBar)
        } else if #available(iOS 16, *) {
          Color.black.ignoresSafeArea().toolbar(.hidden, for: .navigationBar)
        } else { Color.black.ignoresSafeArea() }
        #else
        Color.black
        #endif
      }
    }
    .task(id: retry) {
      webReady = false
      webFailed = false
      let requestedMS=tracks.isEmpty ? nil : voiceTimeline?.requestedOffset(key.chapterId)
      if episodes != nil, retry == 0, playback.player != nil || playback.web != nil {
        // A manually selected episode is already loaded and positioned.
        startIfRequested()
      } else {
        await playback.load(
          key: key, title: title, incognito: incognito, library: library, bundle: bundle, recording: recording, line: line,
          playlistPermission: playlistPermission,initialOffsetMS:requestedMS)
      }
      guard !Task.isCancelled else{return}
      if let state=voiceTimeline, !tracks.isEmpty, let player=playback.player {
        if let seconds=player.currentItem?.duration.seconds {state.length(key.chapterId,seconds)}
        if let requestedMS {state.acknowledge(key.chapterId,ms:requestedMS)}
      }
      if voiceAudio, let opened=playback.session {
        let value=(try? await opened.voiceBackgroundEnabled()) ?? false
        guard !Task.isCancelled, playback.session === opened else{return}
        voiceBackground=value;syncVoiceControls()
      }
      while !Task.isCancelled && playback.player != nil && !playback.failed {
        do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        playback.tick()
      }
    }
    .onChange(of: playback.player) { if $0 != nil { startIfRequested() } }
    .onChange(of: playback.web != nil) { if $0 { startIfRequested() } }
    .onChange(of: webFailed) { if $0, playback.web != nil { playback.fail() } }
    .onChange(of: phase) { if $0 != .active { cancelEpisode(); leavingForeground() } else {syncVoiceControls()} }
    .onReceive(NotificationCenter.default.publisher(for:.parkPlaybackFocusClaimed)) { event in
      if let owner=event.object as? MoviePlayback, owner === playback { syncVoiceControls() }
      else { VoiceRemoteControls.shared.end(playback) }
    }
    .onReceive(NotificationCenter.default.publisher(for:VoiceRemoteControls.preferenceChanged)) { event in
      guard voiceAudio,let value=event.object as? NSNumber else{return}
      voiceBackground=value.boolValue;syncVoiceControls()
      if !voiceBackground && phase != .active { playback.interrupt() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
      guard playlistPermission != nil, phase == .active, !obscured,
            let item = event.object as? AVPlayerItem, playback.player?.currentItem === item else { return }
      changeEpisode(playlistNext, play: true)
    }
    #if os(macOS)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in leavingForeground() }
    #endif
    .onChange(of: obscured) { hidden in
      if hidden {
        showingPicker = false
        cancelEpisode()
        dismissVoiceSheets()
        playback.interrupt()
      }
    }
    .onChange(of: incognito) { enabled in
      cancelEpisode()
      playback.setIncognito(enabled)
      voiceTimeline?.clear()
      dismissVoiceSheets()
      if enabled && VoiceRemoteControls.shared.owns(playback) { playback.interrupt() } else {syncVoiceControls()}
    }
    #if os(iOS)
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
      { event in
        if (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
          == AVAudioSession.InterruptionType.began.rawValue
        {
          cancelEpisode()
          playback.interrupt()
        }
      }
    #endif
    .onDisappear {
      cancelEpisode()
      transition?.cancel()
      transition = nil
      chat.stop()
      playback.close()
    }
  }

  private var videoWarning: some View {
    VStack(spacing: 4) {
      if let queue = episodes, let episodeError, let requestedEpisode, queue.items.indices.contains(requestedEpisode) {
        HStack {
          VStack(alignment: .leading) {
            Text(verbatim: queue.items[requestedEpisode].title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(tr(episodeError)).font(.footnote).foregroundStyle(.secondary)
          }
          if let episodeConfirmation {
            MovieConfirmationButton(page: episodeConfirmation, tr: tr) { switchEpisode(to: requestedEpisode) }
          } else {
            Button(tr("重试")) { switchEpisode(to: requestedEpisode) }.frame(minHeight: 44)
          }
          Button { self.episodeError = nil } label: {
            Image(systemName: "xmark").frame(width: 44, height: 44)
          }.accessibilityLabel(tr("关闭"))
        }.accessibilityIdentifier("episode-error")
      }
      saveWarning
    }
    .padding(.horizontal, 12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    .padding(.horizontal, 10)
  }

  @ViewBuilder private var saveWarning: some View {
    if playback.saveFailed {
      if playback.player != nil { Button(tr("保存失败，请重试")) { playback.checkpoint() }.frame(minHeight: 44) }
      else { Text(tr("保存失败")) }
    }
  }

  private func toggleControls() {
    if canHideControls { controlsHidden.toggle() }
  }

  @ViewBuilder private func movieSurface(_ player: AVPlayer) -> some View {
    #if os(iOS)
      let tapAction: (() -> Void)? = floatingVideo ? { toggleControls() } : nil
      MovieTouchPlayer(player: player, holdEnabled: phase == .active && !obscured,
        automaticNowPlaying: !voiceAudio && !incognito && !obscured, change: playback.holdSpeed,
        episodeStep: episodes.map { queue in { step in switchEpisode(to: queue.index + step) } },
        toggleControls: tapAction,
        chat: chatActive ? chat : nil)
        .accessibilityIdentifier("movie-player")
    #else
      VideoPlayer(player: player)
        .overlay { if chatActive { MovieChatCanvas(chat: chat).allowsHitTesting(false) } }
        .accessibilityIdentifier("movie-player")
        .background(MovieMouseHold(enabled: phase == .active && !obscured, change: playback.holdSpeed))
    #endif
  }

  // Never let a delayed save switch a route the user has already left.
  private func afterCheckpoint(_ action: (() -> Void)?) {
    guard !changing, let action else { return }
    cancelEpisode()
    playback.interrupt()
    let saved = playback.checkpoint()
    transition = Task {
      let allowed = await saved?.value != false
      guard !Task.isCancelled else { return }
      transition = nil
      if allowed { action() }
    }
  }

  private func dismissVoiceSheets() {
    showingVoiceTimeline = false
    showingVoiceInfo = false
    caption = nil
  }

  private func cancelEpisode() {
    episodeTask?.cancel()
    episodeTask = nil
    // A candidate that never reached the screen must not update viewing history.
    loadingEpisode?.setIncognito(true)
    loadingEpisode?.close()
    loadingEpisode = nil
  }

  private func switchEpisode(to index: Int) {
    guard let episodes, episodes.items.indices.contains(index), index != episodes.index,
          !changing, loadingEpisode == nil, !obscured, phase == .active else { return }
    let item = episodes.items[index]
    let target = ChapterKey(source: key.source, workId: key.workId, chapterId: item.id)
    let candidate = MoviePlayback()
    loadingEpisode = candidate
    requestedEpisode = index
    episodeError = nil
    episodeConfirmation = nil
    episodeTask = Task {
      await candidate.load(key: target, title: item.title, incognito: incognito, library: library,
                           bundle: nil, recording: nil, line: nil, playlistPermission: nil)
      guard !Task.isCancelled, loadingEpisode === candidate else { return }
      guard !candidate.failed, candidate.player != nil || candidate.web != nil else {
        episodeError = candidate.failureMessage ?? "媒体播放失败"
        episodeConfirmation = candidate.confirmation
        cancelEpisode()
        return
      }
      // Keep the current item playable until the replacement is ready. Respect
      // a pause or resume made during loading and finish the old save first.
      let resume = wantsPlayback
      if #available(iOS 16, macOS 13, *), let player = playback.player {
        candidate.player?.defaultRate = player.defaultRate
      }
      playback.interrupt()
      let saved = await playback.checkpoint()?.value
      guard !Task.isCancelled, loadingEpisode === candidate else { return }
      guard saved != false else { cancelEpisode(); return }
      loadingEpisode = nil
      episodeTask = nil
      episodes.select(.init(key: target, playback: candidate, play: resume))
    }
  }

  private func changeEpisode(_ id: String?, play: Bool? = nil) {
    guard let id, let choosePlaylistItem else { return }
    let resume = play ?? wantsPlayback
    afterCheckpoint { choosePlaylistItem(id, resume) }
  }

  private func changeTrack(_ track: VoiceNode, play: Bool? = nil, offset: Int64? = nil) {
    guard let selectTrack else { return }
    let resume = play ?? wantsPlayback
    afterCheckpoint {
      voiceTimeline?.cancel()
      if let offset { voiceTimeline?.request(track.id, offset) }
      selectTrack(track, resume)
    }
  }

}

#if os(iOS)
@MainActor private struct MovieTouchPlayer: UIViewControllerRepresentable {
  let player: AVPlayer
  let holdEnabled: Bool
  let automaticNowPlaying: Bool
  let change: (Bool) -> Void
  let episodeStep: ((Int) -> Void)?
  let toggleControls: (() -> Void)?
  let chat: MovieChat?

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var chatView: UIHostingController<MovieChatCanvas>?
    var change: ((Bool) -> Void)?
    var episodeStep: ((Int) -> Void)?
    var toggleControls: (() -> Void)?
    lazy var tap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
      tap.cancelsTouchesInView = false
      tap.delaysTouchesEnded = false
      tap.delegate = self
      return tap
    }()
    @objc private func tapped() { toggleControls?() }

    lazy var swipe: UIPanGestureRecognizer = {
      let pan = UIPanGestureRecognizer(target: self, action: #selector(turn(_:)))
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      return pan
    }()
    lazy var hold: UILongPressGestureRecognizer = {
      let press = UILongPressGestureRecognizer(target: self, action: #selector(track(_:)))
      press.minimumPressDuration = 0.45
      press.cancelsTouchesInView = false
      press.delaysTouchesBegan = false
      press.delaysTouchesEnded = false
      press.delegate = self
      return press
    }()

    @objc private func track(_ gesture: UILongPressGestureRecognizer) {
      switch gesture.state {
      case .began: change?(true)
      case .cancelled, .ended, .failed: change?(false)
      default: break
      }
    }

    @objc private func turn(_ gesture: UIPanGestureRecognizer) {
      guard gesture.state == .ended, hold.state != .began, hold.state != .changed else { return }
      let delta = gesture.translation(in: gesture.view)
      guard abs(delta.y) >= 54, abs(delta.y) > 1.6 * abs(delta.x) else { return }
      episodeStep?(delta.y < 0 ? 1 : -1)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard gestureRecognizer === swipe else { return true }
      let velocity = swipe.velocity(in: swipe.view)
      return hold.state != .began && hold.state != .changed && abs(velocity.y) > 1.6 * abs(velocity.x)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      // Leave AVKit's volume, transport and seek gestures alone, even when
      // their touch targets extend beyond the visible button or slider.
      if toggleControls != nil, let surface = gesture.view, gesture === swipe || gesture === hold {
        let point = touch.location(in: surface)
        let insets = surface.safeAreaInsets
        guard point.y > insets.top + 64, point.y < surface.bounds.height - insets.bottom - 64 else { return false }
      }
      if gesture === swipe {
        // A vertical drag may start over the central play button. Only the pan
        // cancels that touch, so a stationary tap still goes to AVKit.
        guard episodeStep != nil, let surface = gesture.view,
              surface.bounds.insetBy(dx: 32, dy: 0).contains(touch.location(in: surface)) else { return false }
      }
      var view = touch.view
      while let current = view {
        if current is UISlider || (gesture !== swipe && current is UIControl) { return false }
        view = current.superview
      }
      return true
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let controller = AVPlayerViewController()
    controller.updatesNowPlayingInfoCenter = automaticNowPlaying
    // Use the system PiP handoff whenever the device supports it.  AVPlayer
    // retains the current time and resumes the same item when PiP returns.
    controller.allowsPictureInPicturePlayback = AVPictureInPictureController.isPictureInPictureSupported()
    if #available(iOS 14.2, *) {
      controller.canStartPictureInPictureAutomaticallyFromInline = true
    }
    controller.player = player
    controller.view.addGestureRecognizer(context.coordinator.hold)
    return controller
  }

  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    controller.updatesNowPlayingInfoCenter = automaticNowPlaying
    if controller.player !== player { controller.player = player }
    context.coordinator.change = change
    context.coordinator.episodeStep = episodeStep
    context.coordinator.toggleControls = toggleControls
    if episodeStep != nil, context.coordinator.swipe.view == nil {
      controller.view.addGestureRecognizer(context.coordinator.swipe)
    } else if episodeStep == nil, context.coordinator.swipe.view != nil {
      controller.view.removeGestureRecognizer(context.coordinator.swipe)
    }
    if toggleControls != nil, context.coordinator.tap.view == nil {
      controller.view.addGestureRecognizer(context.coordinator.tap)
    } else if toggleControls == nil, context.coordinator.tap.view != nil {
      controller.view.removeGestureRecognizer(context.coordinator.tap)
    }
    context.coordinator.hold.isEnabled = holdEnabled
    if let chat, let surface = controller.contentOverlayView, context.coordinator.chatView == nil {
      let host = UIHostingController(rootView: MovieChatCanvas(chat: chat))
      host.view.backgroundColor = .clear
      host.view.isUserInteractionEnabled = false
      host.view.frame = surface.bounds
      host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      controller.addChild(host)
      surface.addSubview(host.view)
      host.didMove(toParent: controller)
      context.coordinator.chatView = host
    } else if chat == nil {
      Self.removeChat(context.coordinator)
    }
  }

  private static func removeChat(_ coordinator: Coordinator) {
    guard let host = coordinator.chatView else { return }
    host.willMove(toParent: nil)
    host.view.removeFromSuperview()
    host.removeFromParent()
    coordinator.chatView = nil
  }

  static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
    removeChat(coordinator)
    controller.view.removeGestureRecognizer(coordinator.hold)
    controller.view.removeGestureRecognizer(coordinator.swipe)
    controller.view.removeGestureRecognizer(coordinator.tap)
    coordinator.toggleControls = nil
    coordinator.episodeStep = nil
    coordinator.change?(false)
    coordinator.change = nil
    controller.player = nil
  }
}
#endif

#if os(macOS)
@MainActor private struct MovieMouseHold: NSViewRepresentable {
  let enabled: Bool
  let change: (Bool) -> Void

  func makeNSView(context: Context) -> Monitor { Monitor() }
  func updateNSView(_ view: Monitor, context: Context) {
    view.change = change
    view.enabled = enabled
    if !enabled { view.endHold() }
  }
  static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

  final class Monitor: NSView {
    var change: ((Bool) -> Void)?
    var enabled = false
    private var events: Any?
    private var timer: Timer?
    private var start: CGPoint?
    private var held = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard let window else { return }
      NotificationCenter.default.addObserver(self, selector: #selector(resigned(_:)), name: NSWindow.didResignKeyNotification, object: window)
      events = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
        self?.handle(event)
        return event
      }
    }

    private func handle(_ event: NSEvent) {
      if event.type == .leftMouseUp { endHold(); return }
      guard enabled, let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil else { endHold(); return }
      let point = convert(event.locationInWindow, from: nil)
      guard visibleRect.contains(point) else { endHold(); return }
      if event.type == .leftMouseDragged {
        if let start, hypot(point.x - start.x, point.y - start.y) > 10 { endHold() }
        return
      }
      endHold()
      guard event.clickCount == 1, let content = window.contentView else { return }
      var hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
      while let view = hit {
        if view is NSControl { return }
        hit = view.superview
      }
      start = point
      let wait = Timer(timeInterval: 0.45, target: self, selector: #selector(beginHold(_:)), userInfo: nil, repeats: false)
      timer = wait
      RunLoop.main.add(wait, forMode: .common)
    }

    @objc private func beginHold(_ sender: Timer) {
      guard sender === timer, start != nil, enabled, window?.isKeyWindow == true, NSEvent.pressedMouseButtons & 1 != 0 else { return }
      held = true
      change?(true)
    }

    @objc private func resigned(_ note: Notification) { endHold() }

    func endHold() {
      timer?.invalidate()
      timer = nil
      start = nil
      if held { held = false; change?(false) }
    }

    func stop() {
      endHold()
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
      if let events { NSEvent.removeMonitor(events); self.events = nil }
    }
  }
}
#endif
