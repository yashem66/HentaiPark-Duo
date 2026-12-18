import Foundation
import SwiftUI
import WebKit
import ParkCore
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import UIKit
#else
import AppKit
#endif

// Drag coordinates lie inside the fitted image, not the enclosing screen.
enum ReverseCropGeometry {
  static func pixels(_ a: CGPoint, _ b: CGPoint, display: CGSize, width: Int, height: Int) -> CGRect? {
    guard display.width > 0, display.height > 0, width > 0, height > 0 else { return nil }
    let sx = CGFloat(width) / display.width, sy = CGFloat(height) / display.height
    let l = floor(max(0,min(display.width,min(a.x,b.x))) * sx), r = ceil(max(0,min(display.width,max(a.x,b.x))) * sx)
    let t = floor(max(0,min(display.height,min(a.y,b.y))) * sy), d = ceil(max(0,min(display.height,max(a.y,b.y))) * sy)
    guard r-l >= 2, d-t >= 2 else { return nil }
    return CGRect(x:l,y:t,width:r-l,height:d-t)
  }
}

enum ReverseSearchScope {
  static func confirmed(_ ids:[String], selection:Set<String>, enabled:[String])->[String] {
    let request=Set(ids)
    guard !request.isEmpty, request.count==ids.count, request.isSubset(of:selection), request.isSubset(of:Set(enabled)) else {return []}
    var seen=Set<String>()
    return enabled.filter { request.contains($0) && seen.insert($0).inserted }
  }
}

private enum PictureFailure: Error { case invalid }
private struct SearchInputPicture {
  let image: CGImage
  let png: Data
  static func decode(_ source: CGImageSource?) throws -> Self {
    guard let source, let p = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
      let w = p[kCGImagePropertyPixelWidth] as? NSNumber, let h = p[kCGImagePropertyPixelHeight] as? NSNumber,
      w.doubleValue > 0, h.doubleValue > 0, w.doubleValue*h.doubleValue <= 100_000_000 else { throw PictureFailure.invalid }
    for side in [2048,1536,1024,768,512] {
      let opts:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side,kCGImageSourceShouldCacheImmediately:true]
      guard let image=CGImageSourceCreateThumbnailAtIndex(source,0,opts as CFDictionary) else {throw PictureFailure.invalid}
      if let value=try? encode(image) { return value }
    }
    throw PictureFailure.invalid
  }
  static func from(_ data:Data) throws -> Self {
    guard !data.isEmpty, data.count <= 24*1024*1024 else {throw PictureFailure.invalid}
    return try decode(CGImageSourceCreateWithData(data as CFData,nil))
  }
  static func from(_ url:URL) throws -> Self {
    guard url.isFileURL else {throw PictureFailure.invalid}
    let scoped=url.startAccessingSecurityScopedResource()
    defer {if scoped {url.stopAccessingSecurityScopedResource()}}
    var error: NSError?, result: Result<Self,Error>?
    NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&error) { f in
      result=Result {
        let v=try f.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard v.isRegularFile==true, let size=v.fileSize, size>0, size<=24*1024*1024 else {throw PictureFailure.invalid}
        return try decode(CGImageSourceCreateWithURL(f as CFURL,nil))
      }
    }
    if let error {throw error}
    guard let result else {throw PictureFailure.invalid};return try result.get()
  }
  static func encode(_ image:CGImage) throws -> Self {
    let bytes=NSMutableData()
    guard let dest=CGImageDestinationCreateWithData(bytes as CFMutableData,UTType.png.identifier as CFString,1,nil) else {throw PictureFailure.invalid}
    // The upload contains re-encoded pixels only, not the original file metadata.
    CGImageDestinationAddImage(dest,image,nil)
    guard CGImageDestinationFinalize(dest), bytes.length<=1_800_000 else {throw PictureFailure.invalid}
    return Self(image:image,png:bytes as Data)
  }
}
#if os(iOS)
private struct ReversePhotoPicker: UIViewControllerRepresentable {
  let finish:(Result<SearchInputPicture,Error>?) -> Void
  func makeCoordinator()->Coordinator { Coordinator(finish) }
  func makeUIViewController(context:Context)->PHPickerViewController {
    var config=PHPickerConfiguration();config.selectionLimit=1;config.filter = .images
    let picker=PHPickerViewController(configuration:config);picker.delegate=context.coordinator;return picker
  }
  func updateUIViewController(_ ui:PHPickerViewController,context:Context) {}
  final class Coordinator:NSObject,PHPickerViewControllerDelegate {
    let finish:(Result<SearchInputPicture,Error>?) -> Void
    init(_ finish:@escaping(Result<SearchInputPicture,Error>?) -> Void){self.finish=finish}
    func picker(_ picker:PHPickerViewController,didFinishPicking results:[PHPickerResult]) {
      guard let provider=results.first?.itemProvider else {finish(nil);return}
      provider.loadFileRepresentation(forTypeIdentifier:UTType.image.identifier) { url,_ in
        let result=Result { guard let url else {throw PictureFailure.invalid};return try SearchInputPicture.from(url) }
        DispatchQueue.main.async {self.finish(result)}
      }
    }
  }
}
#endif
private struct ReverseCropView:View {
  let input: SearchInputPicture
  let tr:(String)->String
  let cancel:()->Void
  let apply:(CGImage)->Void
  @State private var drag:(CGPoint,CGPoint)?
  var body:some View {
    VStack {
      Text(tr("在图片上拖动选择区域；保留需要识别的画面"))
      GeometryReader { space in
        let size=space.size
        ZStack(alignment:.topLeading) {
          Image(decorative:input.image,scale:1).resizable()
          if let (a,b)=drag {
            Path { $0.addRect(CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(b.x-a.x),height:abs(b.y-a.y))) }
              .stroke(.white,lineWidth:2)
          }
        }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged {drag=($0.startLocation,$0.location)})
        .overlay(alignment:.bottomTrailing) {
          if let (a,b)=drag,let rect=ReverseCropGeometry.pixels(a,b,display:size,width:input.image.width,height:input.image.height) {
            Button(tr("应用裁剪")) {if let piece=input.image.cropping(to:rect){apply(piece)}}.buttonStyle(.borderedProminent)
          }
        }
      }.aspectRatio(CGFloat(input.image.width)/CGFloat(input.image.height),contentMode:.fit)
      Button(tr("取消"),action:cancel)
    }.padding()
  }
}

@MainActor struct ReverseImagePage:View {
  let session:ProgressSession
  let library:SourceLibrary
  let locale:String
  let incognito:Bool
  let tr:(String)->String
  let back:()->Void
  @Environment(\.openURL) private var openURL
  @State private var engines:[InstalledSite]=[]
  @State private var selected=Set<String>()
  @State private var input:SearchInputPicture?
  @State private var batches=[String:AppleReverseBatch]()
  @State private var rows=[String:[AppleReverseResult]]()
  @State private var failures=[String:String]()
  @State private var active:String?
  @State private var query:Task<Void,Never>?
  @State private var browser: ReverseImageBrowser?
  @State private var generation=UUID()
  @State private var note:String?
  @State private var choosing=false
  @State private var cropping=false
  @State private var showHistory=false
  @State private var targets:[String]=[]
  @State private var history:[AppleReverseHistoryEntry]=[]
  @State private var erase:[String]=[]
  @State private var historyProblem=false
  @State private var initializationFailed=false
  @State private var keyword:String?
  @State private var detail:DisplayedMatch?
  @State private var picture:DisplayedPicture?
  @State private var attempt=0
  struct DisplayedMatch:Identifiable { let id=UUID();let row:AppleReverseResult }
  struct DisplayedPicture:Identifiable {let id=UUID();let url:String}
  private var querying:Bool {query != nil}

  var body:some View {
    Group {
      if let keyword {
        AggregateSearchPage(session:session,locale:locale,incognito:incognito,tr:tr,back:{self.keyword=nil},initialKeyword:keyword)
      } else {
        ParkDiscoveryPage(title: tr("图片反搜"), backTitle: tr("返回"), back: back) {
          Button { showHistory = true } label: {
            Label(tr("反搜历史"), systemImage: "clock.arrow.circlepath").labelStyle(.iconOnly)
          }.accessibilityIdentifier("reverse-history")
        } content: {
          List {
            Section {
              if let input {
                Image(decorative: input.image, scale: 1)
                  .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 220)
                  .accessibilityLabel(tr("待反搜图片"))
              }
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: ParkGap.s)], spacing: ParkGap.s) {
                imageAction("选择图片", "photo.on.rectangle") { choosing = true }.accessibilityIdentifier("reverse-pick")
                imageAction("粘贴图片", "doc.on.clipboard", action: paste).accessibilityIdentifier("reverse-paste")
                if input != nil {
                  imageAction("裁剪图片", "crop") { cropping = true }
                  imageAction("移除图片", "xmark.circle") { replace(nil) }
                }
              }.disabled(querying)
            }
            Section {
              Text(tr("选择服务（可多选）")).font(.headline)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
              if initializationFailed {Button(tr("重试")){attempt+=1}}
              else if engines.isEmpty {Text(tr("没有启用的反搜服务"))}
              ForEach(engines){ e in
                Toggle(e.name ?? e.key,isOn:Binding(get:{selected.contains(e.key)},set:{ yes in
                  clearResults();if yes {selected.insert(e.key)}else{selected.remove(e.key)}
                })).disabled(querying)
              }
            }
            Section {
              Label(tr("点击搜索后，图片会上传至所选服务；请勿上传私人或敏感图片"), systemImage: "hand.raised")
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
              Button { targets = engines.map(\.key).filter(selected.contains) } label: {
                HStack(spacing: ParkGap.s) {
                  Image(systemName: "magnifyingglass").accessibilityHidden(true)
                  Text(tr("开始反搜")).fixedSize(horizontal: false, vertical: true)
                }
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
              }
              .buttonStyle(ParkPressStyle())
              .disabled(input == nil || selected.isEmpty || querying).accessibilityIdentifier("reverse-start")
            }
            if querying {ProgressView();Button(tr("取消")){clearInFlight();note="已取消"}}
            if let note {Text(tr(note))}
            if !rows.isEmpty || !failures.isEmpty {resultList}
          }
        }
      }
    }
    #if os(iOS)
    .modifier(DiscoveryBarHidden(inside: keyword != nil))
    #endif
    .task(id:attempt){
      do {let es=try await session.reverseEngines(library);try Task.checkCancellation();engines=es;selected.formIntersection(Set(es.map(\.key)));initializationFailed=false}
      catch{if !Task.isCancelled {initializationFailed=true}}
    }
    #if os(iOS)
    .sheet(isPresented:$choosing) { ReversePhotoPicker { result in
      choosing=false;guard let result else{return}
      switch result {case .success(let p): replace(p);case .failure:note="图片无法处理"}
    }}
    #else
    .fileImporter(isPresented:$choosing,allowedContentTypes:[.image]) {r in
      guard case .success(let url)=r else{return}
      do {replace(try SearchInputPicture.from(url))} catch {note="图片无法处理"}
    }
    #endif
    .sheet(isPresented:$cropping) {if let input {ReverseCropView(input:input,tr:tr,cancel:{cropping=false}){img in
      do {replace(try SearchInputPicture.encode(img));cropping=false}catch{note="图片无法处理";cropping=false}
    }}}
    .alert(tr("图片反搜上传"),isPresented:Binding(get:{!targets.isEmpty},set:{if !$0 {targets=[]}}),presenting:targets){ ids in
      Button(tr("取消"),role:.cancel){}
      Button(tr("开始反搜")) { submit(ids) }.accessibilityIdentifier("reverse-confirm")
    } message:{ids in Text(tr("点击搜索后，图片会上传至所选服务；请勿上传私人或敏感图片")+"\n"+ids.compactMap{key in engines.first(where:{$0.key==key}).map{$0.name ?? key}}.joined(separator:"、"))}
    .sheet(isPresented:$showHistory){historyView}
    .sheet(item:$browser) { request in
      VStack(spacing: 0) {
        HStack {
          Text(tr("图片反搜上传")).font(.headline)
          Spacer()
          Button(tr("取消")) { request.cancel() }
        }.padding()
        ReverseBrowserView(browser: request)
      }
      .onDisappear { request.cancel() }
      #if os(macOS)
      .frame(minWidth: 520, minHeight: 480)
      #endif
    }
    .sheet(item:$detail){item in matchView(item.row).parkBackPresentation()}
    .onChange(of:incognito){_ in clearInFlight()}
    .onDisappear{clearInFlight()}
  }
  private func imageAction(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: ParkGap.s) {
        Image(systemName: icon).font(.title3.weight(.medium)).accessibilityHidden(true)
        Text(tr(title)).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(ParkGap.s)
      .frame(maxWidth: .infinity, minHeight: 78)
      .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous))
      .contentShape(Rectangle())
    }.buttonStyle(ParkPressStyle())
  }

  private func clearInFlight() {
    generation=UUID()
    query?.cancel()
    query=nil
    browser?.cancel()
    browser=nil
  }
  private func clearResults(){clearInFlight();batches=[:];rows=[:];failures=[:];active=nil;note=nil}
  private func replace(_ new:SearchInputPicture?){clearResults();input=new}
  private func paste(){
    #if os(iOS)
    let board=UIPasteboard.general
    let bytes=[UTType.png.identifier,UTType.jpeg.identifier,UTType.gif.identifier,UTType.tiff.identifier].lazy.compactMap{board.data(forPasteboardType:$0)}.first
    #else
    let board=NSPasteboard.general
    let bytes=board.data(forType:.png) ?? board.data(forType:.tiff)
    #endif
    do{guard let bytes else{throw PictureFailure.invalid};replace(try SearchInputPicture.from(bytes))}catch{note="图片无法处理"}
  }
  private func submit(_ keys:[String]){
    guard let input,!keys.isEmpty,!querying else{return}
    let ids=ReverseSearchScope.confirmed(keys,selection:selected,enabled:engines.map(\.key))
    guard !ids.isEmpty else{return}
    let fresh=Set(ids)==selected
    if fresh {clearResults()}
    let id=UUID();generation=id;note=nil
    let save=(!incognito && fresh)
    query=Task {
      defer {if generation==id{query=nil}}
      var any=false
      for key in ids {
        guard !Task.isCancelled,generation==id else{return}
        do {
          var b=try await session.submitReverseImage(library,source:key,png:input.png)
          try Task.checkCancellation();guard generation==id else{return}
          if b.browserURL != nil {
            do {
              let request = try ReverseImageBrowser(batch: b, png: input.png)
              browser = request
              defer { if browser === request { browser = nil } }
              let page = try await request.result()
              try Task.checkCancellation()
              b = try await session.finishReverseImage(b, page: page)
              try Task.checkCancellation()
              guard generation == id else { return }
            } catch is CancellationError {
              if generation == id { note = "已取消" }
              return
            } catch {
              if generation == id { failures[key] = "反搜页面加载失败，请重试" }
              continue
            }
          }
          batches[key]=b;rows[key]=b.rows;failures[key]=nil;active=active ?? key;any=true
        } catch {if !Task.isCancelled && generation==id {failures[key]=siteMessage(error)}}
      }
      guard save,any,!Task.isCancelled,generation==id else{return}
      do {try await session.rememberReverseImage(png:input.png,sources:ids)}
      catch {if !Task.isCancelled && generation==id {note="保存失败，请重试"}}
    }
  }
  @ViewBuilder private var resultList:some View {
    Section(header:Text(tr("识别结果"))){
      if !failures.isEmpty {
        ForEach(failures.keys.sorted(),id:\.self) {key in Text((engines.first{$0.key==key}?.name ?? key)+" · "+tr(failures[key] ?? "加载失败"))}
        Button(tr("重试")) {targets=engines.map(\.key).filter{failures[$0] != nil}}.disabled(querying)
      }
      if !rows.isEmpty {
        Picker(tr("识别结果"),selection:Binding(get:{active ?? ""},set:{active=$0})){
          ForEach(engines.filter{rows[$0.key] != nil}) {e in Text(e.name ?? e.key).tag(e.key)}
        }
        if let key=active,let matches=rows[key]{
          if matches.isEmpty {Text(tr("服务未返回候选结果"))}
          ForEach(Array(matches.enumerated()),id:\.offset){_,row in Button(row.title){detail = .init(row:row)}}
          if let b=batches[key],b.hasMore {Button(tr("查看全部结果")){expand(key,b)}.disabled(querying)}
        }
      }
    }
  }
  private func expand(_ key:String,_ batch:AppleReverseBatch){
    guard !querying else{return};let id=UUID();generation=id
    query=Task{
      defer{if generation==id{query=nil}}
      do{let rest=try await session.expandReverseImage(batch);try Task.checkCancellation();guard id==generation else{return};rows[key]=rest;batches[key]=nil}
      catch{if !Task.isCancelled && id==generation {note=siteMessage(error)}}
    }
  }
  private func matchView(_ row:AppleReverseResult)->some View {
    ParkBackList(title: tr("返回"), back: { detail = nil }) {
      Text(row.title).font(.headline)
      if let d=row.description {Text(d)}
      if row.uncertain==true {Text(tr("服务标记为低可信候选，请核对"))}
      if let rank=row.similarity {Text(tr("相似度 {score}%").replacingOccurrences(of:"{score}",with:String(rank)))}
      if let episode=row.episode {Text(tr("第 {episode} 集").replacingOccurrences(of:"{episode}",with:episode))}
      if let start=row.from {Text(verbatim: row.to.map { String(format:"%.1f s – %.1f s",start,$0) } ?? String(format:"%.1f s",start))}
      ForEach(row.details.keys.sorted(),id:\.self) {key in
        if let value=row.details[key] {VStack(alignment:.leading){Text(key).font(.caption);Text(value).textSelection(.enabled)}}
      }
      if let target=row.url.flatMap(URL.init(string:)),["http","https"].contains(target.scheme?.lowercased() ?? ""),target.host != nil,target.user==nil,target.password==nil {
        Button(tr("打开原站")) {openURL(target){if !$0 {note="无法打开原站"}}}
      }
      if let word=row.keyword,!word.isEmpty {Button(tr("搜索资源")){detail=nil;keyword=word}}
      ForEach(Array(row.images.enumerated()),id:\.offset) {_,image in Button(image.label ?? tr("查看图片")){picture = .init(url:image.url)}}
    }.sheet(item:$picture){item in ReversePreview(address:item.url,tr:tr,close:{picture=nil}).parkBackPresentation()}
  }
  private var historyView:some View {
    ParkDiscoveryPage(title: tr("反搜历史"), backTitle: tr("返回"), back: { showHistory = false }, sheet: true) {
      if !history.isEmpty {
        Button(role: .destructive) { erase = history.map(\.id) } label: {
          Label(tr("清空反搜历史"), systemImage: "trash").labelStyle(.iconOnly)
        }
      }
    } content: {
      List {
        if historyProblem { Button(tr("重试")) { Task { await readHistory() } } }
        else if history.isEmpty {
          ParkEmptyState(icon: "clock.arrow.circlepath", title: tr("暂无反搜历史"))
            .listRowBackground(Color.clear)
        }
        ForEach(history, id: \.id) { entry in
          HStack {
            Button {
              Task {
                do {
                  let data = try await session.reverseHistoryPicture(entry.id)
                  let picture = try SearchInputPicture.from(data)
                  replace(picture)
                  selected = Set(entry.sources).intersection(Set(engines.map(\.key)))
                  showHistory = false
                } catch { historyProblem = true }
              }
            } label: {
              VStack(alignment: .leading, spacing: ParkGap.xs) {
                Text(entry.sources.joined(separator: "、")).font(.headline)
                Text(entry.time).font(.subheadline).foregroundStyle(.secondary)
              }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(ParkPressStyle())
            Button(role: .destructive) { erase = [entry.id] } label: {
              Label(tr("删除"), systemImage: "trash").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(.borderless)
          }
        }
      }
    }.task { await readHistory() }
    .alert(tr("删除"),isPresented:Binding(get:{!erase.isEmpty},set:{if !$0 {erase=[]}}),presenting:erase){ids in
      Button(tr("取消"),role:.cancel){}
      Button(tr("删除"),role:.destructive){Task{do{try await session.removeReverseHistory(ids);await readHistory()}catch{historyProblem=true}}}
    }
  }
  private func readHistory() async {
    do{history=try await session.reverseHistoryEntries();historyProblem=false}catch{historyProblem=true}
  }
}

// No authenticated site session or direct URLSession request for a third-party result image.
private struct ReversePreview:View {
  let address:String
  let tr:(String)->String
  let close:()->Void
  @Environment(\.openURL) private var openURL
  @State private var image: CGImage?
  @State private var zoom: CGFloat = 1
  @GestureState private var magnification: CGFloat = 1
  @State private var failed=false
  @State private var attempt=0
  var body:some View {
    VStack {
      ParkBackButton(tr("返回"),action:close)
      if let image {
        GeometryReader { proxy in
          let size=proxy.size
          let fit=min(size.width/CGFloat(image.width),size.height/CGFloat(image.height))
          let scale=max(1,min(6,zoom*magnification))
          ScrollView([.horizontal,.vertical]) {
            Image(decorative:image,scale:1).resizable()
              .frame(width:CGFloat(image.width)*fit*scale,height:CGFloat(image.height)*fit*scale)
              .frame(minWidth:size.width,minHeight:size.height)
              .simultaneousGesture(MagnificationGesture().updating($magnification){value,state,_ in state=value}
                .onEnded{zoom=max(1,min(6,zoom*$0))})
              .onTapGesture(count:2){zoom=zoom>1 ? 1 : 2}
          }
        }
      }
      else if let u=URL(string:address),["https","http"].contains(u.scheme?.lowercased() ?? ""),u.host != nil,u.user==nil,u.password==nil {
        Button(tr("在浏览器中打开")) {openURL(u){if !$0 {failed=true}}}
        if failed {Text(tr("无法打开原站"))}
      } else if failed {Button(tr("图片加载失败，点击重试")){attempt+=1}}
      else {ProgressView()}
    }.padding().task(id:attempt){
      guard address.hasPrefix("data:") else{return}
      do {
        guard address.utf8.count<=524_288,let comma=address.firstIndex(of:","),
          ["data:image/png;base64","data:image/jpeg;base64","data:image/webp;base64","data:image/gif;base64"].contains(address[..<comma].lowercased()),
          let bytes=Data(base64Encoded:String(address[address.index(after:comma)...])) else{throw PictureFailure.invalid}
        image=try SearchInputPicture.from(bytes).image;failed=false
      } catch{failed=true}
    }
  }
}

@MainActor private struct ReverseBrowserView: PlatformWebView {
  let browser: ReverseImageBrowser
  #if os(iOS)
  func makeUIView(context: Context) -> WKWebView { browser.view }
  func updateUIView(_ view: WKWebView, context: Context) {}
  #else
  func makeNSView(context: Context) -> WKWebView { browser.view }
  func updateNSView(_ view: WKWebView, context: Context) {}
  #endif
}
