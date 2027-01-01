import ParkCore
import SwiftUI
import ImageIO
import Photos
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Physical coordinates, independent of both the interface language and the book's reading order.
struct ComicViewport: Equatable {
    let size: CGSize
    let left: CGFloat
    let right: CGFloat
    let controlsWidth: CGFloat
    let controlsCenter: CGFloat
    private let horizontalDivision: Bool

    init(size: CGSize = .zero, divisions: [CGRect] = [], occlusions: [CGRect] = []) {
        self.size = size
        let bounds = CGRect(origin: .zero, size: size)
        let seams = divisions.map { $0.intersection(bounds) }.filter { !$0.isNull }
        horizontalDivision = seams.contains { $0.width > $0.height }
        let vertical = seams.filter { $0.height > $0.width }
        left = vertical.map(\.minX).min() ?? size.width / 2
        right = size.width - (vertical.map(\.maxX).max() ?? size.width / 2)

        // Keep the thumb and counter on a continuous length of the bottom edge.
        let edge = CGRect(x: 0, y: size.height - 80, width: size.width, height: 80)
        let blocks = (vertical + occlusions).filter { $0.intersects(edge) }.sorted { $0.minX < $1.minX }
        var start: CGFloat = 0, longest: ClosedRange<CGFloat> = 0...0
        for rect in blocks + [CGRect(x: size.width, y: 0, width: 0, height: 0)] {
            if rect.minX - start > longest.upperBound - longest.lowerBound { longest = start...rect.minX }
            start = max(start, rect.maxX)
        }
        controlsWidth = min(520, longest.upperBound - longest.lowerBound)
        controlsCenter = (longest.lowerBound + longest.upperBound) / 2
    }

    func allowsPair(_ preference: String?) -> Bool {
        // Leave each page a readable column even in compact windows and split views.
        guard !horizontalDivision, min(left, right) >= 280 else { return false }
        return preference == "always" || (preference == "landscape" && size.width > size.height)
    }
}

extension ComicViewport {
    init(_ area: GeometryProxy) {
        #if os(iOS) && compiler(>=6.4)
        if #available(iOS 27.1, *) {
            self.init(size: area.size,
                      divisions: area.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).map(\.frame),
                      occlusions: area.reservedRegions(kind: .occlusion, layoutDirectionBehavior: .fixed).map(\.frame))
            return
        }
        #endif
        self.init(size: area.size)
    }
}

extension View {
    @ViewBuilder func readerControlSurface() -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
        }
        #else
        self.background(.regularMaterial, in: Capsule())
        #endif
    }
}

#if os(iOS)
struct ReaderSheetPresentation: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
        } else if #available(iOS 16, *) {
            content.presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        } else { content }
    }
}

/// The slider edits only the sheet's draft. Never save a preview on dismissal or resize.
struct ReaderPositionSheet: View {
    enum Unit { case page(Int), percent }
    let unit: Unit
    let tr: (String) -> String
    let preview: ((Int) -> String)?
    let apply: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Double

    init(_ unit: Unit, current: Int, tr: @escaping (String) -> String,
         preview: ((Int) -> String)? = nil, apply: @escaping (Int) -> Void) {
        self.unit = unit
        self.tr = tr
        self.preview = preview
        self.apply = apply
        _draft = State(initialValue: Double(current))
    }

    private var range: ClosedRange<Double> {
        switch unit {
        case .page(let count): return 1...Double(max(2, count))
        case .percent: return 0...100
        }
    }

    private var value: String {
        switch unit {
        case .page(let count): return "\(Int(draft)) / \(count)"
        case .percent: return (draft / 100).formatted(.percent.precision(.fractionLength(0)))
        }
    }

    private func adjustment(_ delta: Int) -> some View {
        Button { draft += Double(delta) } label: {
            Image(systemName: delta > 0 ? "plus" : "minus")
                .font(.headline).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(minWidth: 44, minHeight: 44)
                .background(.quaternary, in: Circle()).contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .accessibilityLabel(delta > 0 ? "+1" : "−1")
        .accessibilityIdentifier(delta > 0 ? "reader-jump-next" : "reader-jump-previous")
        .disabled(!range.contains(draft + Double(delta)))
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: ParkGap.xl) {
                    Text(value)
                        .font(.largeTitle.bold().monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.55)
                        .accessibilityIdentifier("reader-jump-value")
                    HStack(spacing: ParkGap.l) {
                        adjustment(-1)
                        Slider(value: $draft, in: range, step: 1)
                            .accessibilityLabel(tr("阅读进度"))
                            .accessibilityValue(value)
                            .accessibilityIdentifier("reader-jump-slider")
                        adjustment(1)
                    }
                    if let preview {
                        Text(verbatim: preview(Int(draft)))
                            .font(.body).lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityIdentifier("reader-jump-excerpt")
                    }
                }
                .frame(maxWidth: 480)
                .padding(ParkGap.xl)
            }
            .navigationTitle(tr("阅读进度"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Label(tr("取消"), systemImage: "xmark")
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("reader-jump-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss(); apply(Int(draft)) } label: {
                        Label(tr("跳转"), systemImage: "checkmark")
                    }
                    .labelStyle(.iconOnly)
                    .parkPrimaryButton(floating: true)
                    .accessibilityIdentifier("reader-jump-apply")
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(ReaderSheetPresentation())
    }
}

/// A cancelled touch must discard the preview, even if the window changed screens mid-drag.
@MainActor struct ComicPageSlider: UIViewRepresentable {
    let current: Int32
    let count: Int32
    let label: String
    @Binding var preview: Double?
    let turn: (Int32) -> Void

    final class Control: UISlider {
        var owner: ComicPageSlider?
        private var cancelling = false

        @objc func previewPage() {
            owner?.preview = Double(value.rounded())
        }

        @objc func finish() {
            guard !cancelling, let owner else { return }
            owner.preview = nil
            let page = Int32(clamping: Int(value.rounded()))
            value = Float(page)
            if page != owner.current { owner.turn(page) }
        }

        override func cancelTracking(with event: UIEvent?) {
            cancelling = true
            defer { cancelling = false }
            super.cancelTracking(with: event)
            if let owner {
                value = Float(owner.current)
                owner.preview = nil
            }
        }

        override func accessibilityIncrement() { value += 1; finish() }
        override func accessibilityDecrement() { value -= 1; finish() }
    }

    func makeUIView(context: Context) -> Control {
        let slider = Control()
        slider.isContinuous = false
        slider.accessibilityIdentifier = "reader-progress"
        slider.addTarget(slider, action: #selector(Control.previewPage), for: [.touchDragInside, .touchDragOutside])
        slider.addTarget(slider, action: #selector(Control.finish), for: .valueChanged)
        return slider
    }

    func updateUIView(_ slider: Control, context: Context) {
        slider.owner = self
        slider.isEnabled = context.environment.isEnabled
        slider.accessibilityLabel = label
        slider.maximumValue = Float(max(1, count - 1))
        if !slider.isTracking { slider.value = Float(preview ?? Double(current)) }
        slider.accessibilityValue = "\(Int(preview ?? Double(current)) + 1) / \(count)"
    }
}

/// Page coordinates at 1×. The final entry is the bottom of the strip, not a page.
struct ComicCanvasLayout: Equatable {
    let size: CGSize
    let tops: [CGFloat]
    var gap: CGFloat = 0
    var fittedWidth: CGFloat?

    var contentSize: CGSize { CGSize(width: fittedWidth ?? size.width, height: tops.last ?? 0) }

    func frame(_ page: Int) -> CGRect {
        let spacing = page + 2 < tops.count ? gap : 0
        return CGRect(x: 0, y: tops[page], width: contentSize.width,
                      height: max(1, tops[page + 1] - spacing - tops[page]))
    }

    func page(at y: CGFloat) -> Int {
        var low = 0, high = tops.count - 2
        while low < high {
            let mid = (low + high + 1) / 2
            if tops[mid] <= y { low = mid } else { high = mid - 1 }
        }
        return low
    }

    // Keep the same point in the same drawing under the reading line, even if
    // several earlier images change height in one pass.
    func restoredOffset(from old: Self, offset: CGPoint, zoom: CGFloat) -> CGPoint {
        let line: CGFloat = zoom > 1 || fittedWidth != nil ? 0.5 : 0.1
        let y = (offset.y + old.size.height * line) / zoom
        let index = old.page(at: y)
        let before = old.frame(index), after = frame(index)
        let fraction = (y - before.minY) / before.height
        let x = (offset.x + old.size.width / 2) * contentSize.width / old.contentSize.width - size.width / 2
        return CGPoint(x: x, y: (after.minY + fraction * after.height) * zoom - size.height * line)
    }
}

/// Native zoom and pan share one scroll view. Hosting only nearby pages keeps
/// their frames exact without decoding every image or relying on estimated heights.
@MainActor struct ComicCanvas<Page: View>: UIViewControllerRepresentable {
    let layout: ComicCanvasLayout
    let current: Int32
    var jump: Int32?
    var visible: ((Int32) -> Void)?
    var swipe: ((Bool) -> Void)?
    let tap: (UnitPoint) -> Void
    let zoomChanged: (Bool) -> Void
    @ViewBuilder let page: (Int) -> Page
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    func makeUIViewController(context: Context) -> Controller { Controller(self) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.update(self) }

    final class Controller: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private var owner: ComicCanvas
        private let scroll = UIScrollView()
        private let canvas = UIView()
        private var pages = [Int: UIHostingController<Page>]()
        private var installed: ComicCanvasLayout?
        private var applying = false
        private var zoomed = false
        private var trackingPage: Int32?
        private var alignedPage: Int32?
        private var turnGesture: UIPanGestureRecognizer?

        init(_ owner: ComicCanvas) {
            self.owner = owner
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = scroll
            scroll.addSubview(canvas)
            scroll.delegate = self
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.scrollsToTop = false
            scroll.maximumZoomScale = 5
            scroll.bouncesZoom = false
            scroll.showsHorizontalScrollIndicator = false
            scroll.showsVerticalScrollIndicator = false
            scroll.accessibilityIdentifier = owner.visible == nil ? "reader-viewport" : "reader-scroll-viewport"
            let single = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
            single.delegate = self
            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
            double.numberOfTapsRequired = 2
            single.require(toFail: double)
            scroll.addGestureRecognizer(single)
            scroll.addGestureRecognizer(double)
            if owner.swipe != nil {
                let turn = UIPanGestureRecognizer(target: self, action: #selector(turnPage(_:)))
                turn.maximumNumberOfTouches = 1
                turn.delegate = self
                scroll.addGestureRecognizer(turn)
                turnGesture = turn
            }
        }

        func update(_ next: ComicCanvas) {
            loadViewIfNeeded()
            let previous = owner
            owner = next
            let layout = next.layout
            guard layout.size.width > 0, layout.size.height > 0, layout.tops.count > 1 else { return }
            let jump = next.jump != previous.jump ? next.jump : nil
            let reset = next.visible == nil && next.current != previous.current
            applying = true
            defer { applying = false }
            if jump != nil || reset {
                scroll.setZoomScale(1, animated: false)
                trackingPage = nil
            }
            if next.visible != nil, installed == nil || jump != nil { alignedPage = jump ?? next.current }
            if installed != layout || jump != nil || reset {
                let zoom = scroll.zoomScale
                let size = layout.contentSize
                let scaled = CGSize(width: size.width * zoom, height: size.height * zoom)
                var offset = CGPoint.zero
                if let alignedPage {
                    offset.y = layout.tops[Int(alignedPage)]
                } else if let old = installed, old.tops.count == layout.tops.count, !reset {
                    offset = layout.restoredOffset(from: old, offset: scroll.contentOffset, zoom: zoom)
                }
                installed = layout
                canvas.bounds.size = size
                canvas.center = CGPoint(x: scaled.width / 2, y: scaled.height / 2)
                scroll.contentSize = scaled
                centerArtwork()
                offset.x = min(max(0, offset.x), max(0, scaled.width - layout.size.width)) - scroll.contentInset.left
                offset.y = min(max(0, offset.y), max(0, scaled.height - layout.size.height)) - scroll.contentInset.top
                if abs(scroll.contentOffset.x - offset.x) > 0.25 || abs(scroll.contentOffset.y - offset.y) > 0.25 {
                    scroll.setContentOffset(offset, animated: false)
                }
            }
            updatePages(refresh: true)
        }

        private func updatePages(refresh: Bool) {
            guard let layout = installed else { return }
            let y = scroll.contentOffset.y / scroll.zoomScale
            let height = layout.size.height / scroll.zoomScale
            let range = layout.page(at: y - height * 0.5)...layout.page(at: y + height * 1.5)
            for (index, child) in pages where !range.contains(index) {
                child.willMove(toParent: nil)
                child.view.removeFromSuperview()
                child.removeFromParent()
                pages.removeValue(forKey: index)
            }
            for index in range {
                if let child = pages[index] {
                    if refresh {
                        child.view.frame = layout.frame(index)
                        child.rootView = owner.page(index)
                    }
                } else {
                    let child = UIHostingController(rootView: owner.page(index))
                    if #available(iOS 16.4, *) { child.safeAreaRegions = [] }
                    addChild(child)
                    child.view.backgroundColor = .clear
                    child.view.frame = layout.frame(index)
                    canvas.addSubview(child.view)
                    child.didMove(toParent: self)
                    pages[index] = child
                }
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

        // Letterbox space belongs to the viewport, never to the zoomable page.
        private func centerArtwork() {
            guard owner.visible == nil else { return }
            let dx = max(0, (owner.layout.size.width - canvas.frame.width) / 2)
            let dy = max(0, (owner.layout.size.height - canvas.frame.height) / 2)
            scroll.contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { alignedPage = nil }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { alignedPage = nil }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerArtwork()
            let active = scrollView.zoomScale > 1
            guard active != zoomed else { return }
            zoomed = active
            turnGesture?.isEnabled = !active
            if !applying { owner.zoomChanged(active) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !applying, let layout = installed, let visible = owner.visible else { return }
            updatePages(refresh: false)
            guard !scroll.isZooming, scroll.isDragging || scroll.isDecelerating else { return }
            let line = (scroll.contentOffset.y + layout.size.height * 0.1) / scroll.zoomScale
            let bottom = scroll.contentSize.height - layout.size.height
            let last = bottom > 0 && scroll.contentOffset.y >= bottom - 1
            let index = Int32(last ? layout.tops.count - 2 : layout.page(at: line))
            if index != (trackingPage ?? owner.current) {
                trackingPage = index
                visible(index)
            }
        }

        @objc private func singleTap(_ gesture: UITapGestureRecognizer) {
            let p = gesture.location(in: scroll)
            owner.tap(UnitPoint(x: (p.x - scroll.bounds.minX) / max(1, scroll.bounds.width),
                                y: (p.y - scroll.bounds.minY) / max(1, scroll.bounds.height)))
        }

        @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
            let point = gesture.location(in: canvas)
            let scale: CGFloat = zoomed ? 1 : 2
            let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                   width: size.width, height: size.height), animated: !owner.reduceMotion)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UITapGestureRecognizer { return !scroll.isDecelerating && !scroll.isZooming }
            guard let turn = turnGesture, gestureRecognizer === turn, !zoomed, !scroll.isZooming else { return false }
            let velocity = turn.velocity(in: scroll)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer is UITapGestureRecognizer { return !scroll.isDecelerating }
            // The leading edge belongs to interactive back, even if the user cancels it.
            let x = touch.location(in: scroll).x
            return (owner.direction == .rightToLeft ? scroll.bounds.maxX - x : x - scroll.bounds.minX) > 24
        }

        @objc private func turnPage(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, !zoomed else { return }
            let delta = pan.translation(in: scroll)
            if abs(delta.x) >= 35 && abs(delta.x) > abs(delta.y) { owner.swipe?(delta.x < 0) }
        }
    }
}
#endif

struct ReaderTaps: ViewModifier {
    let tap: (UnitPoint) -> Void
    let doubleTap: (UnitPoint) -> Void
    @State private var size: CGSize = .zero
    @State private var pending: Task<Void, Never>?
    @State private var lastLocation: CGPoint?
    @State private var started: Date?

    private func point(_ location: CGPoint) -> UnitPoint {
        UnitPoint(x: min(1, max(0, location.x / max(1, size.width))),
                  y: min(1, max(0, location.y / max(1, size.height))))
    }

    @ViewBuilder func body(content: Content) -> some View {
        let measured = content.background(GeometryReader { area in
            Color.clear.onAppear { size = area.size }.onChange(of: area.size) { size = $0 }
        })
        if #available(iOS 16, macOS 13, *) {
            measured.simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { doubleTap(point($0.location)) }
                    .exclusively(before: SpatialTapGesture().onEnded { tap(point($0.location)) })
            )
        } else {
            measured.simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { event in
                if started == nil { started = event.time }
            }.onEnded { drag in
                defer { started = nil }
                guard let started, drag.time.timeIntervalSince(started) < 0.45,
                      hypot(drag.translation.width, drag.translation.height) < 8 else { return }
                let location = drag.location
                let anchor = point(location)
                if let previous = lastLocation, hypot(location.x - previous.x, location.y - previous.y) < 24 {
                    pending?.cancel()
                    lastLocation = nil
                    doubleTap(anchor)
                } else {
                    pending?.cancel()
                    lastLocation = location
                    pending = Task { @MainActor in
                        do { try await Task.sleep(nanoseconds: 280_000_000) } catch { return }
                        lastLocation = nil
                        tap(anchor)
                    }
                }
            }).onDisappear { pending?.cancel(); lastLocation = nil }
        }
    }
}

#if os(macOS)
@MainActor struct ReaderKeyboard: NSViewRepresentable {
    let handle: (UInt16) -> Bool
    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }
    final class Monitor: NSView {
        var handle: ((UInt16) -> Bool)?
        private var token: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window === event.window, window.isKeyWindow,
                      window.attachedSheet == nil, !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else { return event }
                return self.handle?(event.keyCode) == true ? nil : event
            }
        }
        func stop() { if let token { NSEvent.removeMonitor(token); self.token = nil } }
    }
}
#endif

#if os(iOS)
@MainActor struct ReaderSceneOrientation: UIViewRepresentable {
    let preference: String
    let report: (Bool) -> Void

    final class Monitor: UIView {
        static let owners = NSMapTable<UIWindowScene, Monitor>.weakToWeakObjects()
        weak var scene: UIWindowScene?
        private(set) var requestedOrientations: UIInterfaceOrientationMask?
        var preferred = "auto"
        var report: ((Bool) -> Void)?
        private var revision = 0
        private var geometryRejected = false
        private var lastDenial: Bool?

        override func layoutSubviews() {
            super.layoutSubviews()
            if geometryRejected { reportGeometry() }
        }

        private func reportGeometry() {
            guard let scene, let requestedOrientations else { return }
            let orientation = scene.interfaceOrientation
            let aligned = requestedOrientations == .landscape ? orientation.isLandscape : orientation.isPortrait
            let denied = geometryRejected && (scene.traitCollection.userInterfaceIdiom != .phone || !aligned)
            guard lastDenial != denied else { return }
            lastDenial = denied
            notify(denied, attempt: revision)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if scene !== window?.windowScene { release(); scene = window?.windowScene; apply() }
        }
        func apply() {
            guard let scene else { return }
            let next: UIInterfaceOrientationMask? = preferred == "landscape" ? .landscape : preferred == "portrait" ? .portrait : nil
            guard next != requestedOrientations else { return }
            guard let next else { release(); return }
            requestedOrientations = next
            Self.owners.setObject(self, forKey: scene)
            revision += 1
            let attempt = revision
            geometryRejected = false
            lastDenial = nil
            reportGeometry()
            if #available(iOS 16, *) {
                invalidate()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: next)) { [weak self] _ in
                    guard let self, self.revision == attempt else { return }
                    self.geometryRejected = true
                    self.reportGeometry()
                }
            } else { UIViewController.attemptRotationToDeviceOrientation() }
        }
        func release() {
            guard let scene, Self.owners.object(forKey: scene) === self else { requestedOrientations = nil; return }
            Self.owners.removeObject(forKey: scene);requestedOrientations = nil;revision += 1
            geometryRejected = false
            lastDenial = nil
            notify(false, attempt: revision)
            if #available(iOS 16, *) {
                invalidate()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: Self.systemMask(scene))) { _ in }
            } else { UIViewController.attemptRotationToDeviceOrientation() }
        }
        static func systemMask(_ scene: UIWindowScene?) -> UIInterfaceOrientationMask {
            scene?.traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
        }
        @available(iOS 16, *) private func invalidate() {
            var controller = scene?.keyWindow?.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        private func notify(_ denied: Bool, attempt: Int) {
            Task { @MainActor [weak self] in
                guard let self, revision == attempt else { return }
                report?(denied)
            }
        }
    }
    func makeUIView(context: Context) -> Monitor {
        let monitor = Monitor()
        monitor.isUserInteractionEnabled = false
        return monitor
    }
    func updateUIView(_ view: Monitor, context: Context) {
        view.report = report
        view.preferred = preference
        view.apply()
    }
    static func dismantleUIView(_ view: Monitor, coordinator: ()) {
        view.report = nil;view.release()
    }
}
#endif

@MainActor final class ReaderDisplayActivity: ObservableObject {
    #if os(iOS)
    private static var readers = Set<UUID>()
    private static var previous = false
    private let id = UUID()
    #else
    private var activity: NSObjectProtocol?
    #endif

    func set(_ enabled: Bool) {
        #if os(iOS)
        if enabled {
            guard !Self.readers.contains(id) else { return }
            if Self.readers.isEmpty { Self.previous = UIApplication.shared.isIdleTimerDisabled }
            Self.readers.insert(id)
            UIApplication.shared.isIdleTimerDisabled = true
        } else if Self.readers.remove(id) != nil && Self.readers.isEmpty {
            UIApplication.shared.isIdleTimerDisabled = Self.previous
        }
        #else
        if enabled && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Reading")
        } else if !enabled, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        #endif
    }
}

struct ReaderArtwork: View {
    let image: CGImage
    let appearance: ComicAppearance?

    var body: some View {
        let original = Image(decorative: image, scale: 1).resizable().scaledToFit()
        Group {
            if appearance?.inverted == true { original.colorInvert() }
            else { original }
        }
        .saturation(appearance?.gray == true ? 0 : 1)
        .overlay(Color.orange.opacity(appearance?.warmth ?? 0).allowsHitTesting(false))
        .overlay(Color.black.opacity(appearance?.dim ?? 0).allowsHitTesting(false))
    }
}

@MainActor struct ReaderAppearanceForm: View {
    let original: ComicAppearance
    let session: ProgressSession
    let tr: (String) -> String
    let vertical: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ComicAppearance
    @State private var saving = false
    @State private var failed = false

    init(original: ComicAppearance, vertical: Bool, session: ProgressSession, tr: @escaping (String) -> String) {
        self.original = original
        self.vertical = vertical
        self.session = session
        self.tr = tr
        self._draft = State(initialValue: original)
    }

    private var cancel: some View {
        Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("reader-appearance-cancel")
    }

    private var save: some View {
        Button {
            guard !saving else { return }
            saving = true
            Task {
                defer { saving = false }
                do { try await session.saveComicAppearance(draft, from: original); dismiss() }
                catch { failed = true }
            }
        } label: {
            if saving { ProgressView() } else { Text(tr("保存")) }
        }
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("reader-appearance-save")
    }

    var body: some View {
        #if os(iOS)
        NavigationView {
            settings
                .navigationTitle(tr("外观"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancel.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) { save.parkPrimaryButton(floating: true).disabled(saving) }
                }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(saving)
        #else
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("外观")).font(.headline)
            ScrollView { settings }
            HStack { cancel; Spacer(); save }
        }
        .padding().disabled(saving).interactiveDismissDisabled(saving)
        .frame(minWidth: 480, minHeight: 340)
        #endif
    }

    private var settings: some View {
        Form {
            Section(header: Text(tr("阅读模式"))) {
                if vertical {
                    Slider(value: $draft.gap, in: 0...100, step: 1) { Text(tr("页间距")) }
                        .accessibilityIdentifier("reader-gap")
                    Text(tr("页间距") + " · " + String(Int(draft.gap))).font(.caption)
                } else {
                    Picker(tr("双页显示"), selection: $draft.dual) {
                        Text(tr("关闭")).tag("off")
                        Text(tr("横屏时")).tag("landscape")
                        Text(tr("总是")).tag("always")
                    }
                    Toggle(tr("首页单独显示"), isOn: $draft.coverSingle).disabled(draft.dual == "off")
                    Toggle(tr("拆分宽页"), isOn: $draft.splitWide)
                    Toggle(tr("翻页动画"), isOn: $draft.animated)
                }
                Toggle(tr("裁剪白边"), isOn: $draft.crop)
            }
            Section(header: Text(tr("点击翻页"))) {
                Toggle(tr("点击翻页"), isOn: $draft.tapEnabled)
                    .accessibilityIdentifier("reader-tap-enabled")
                Picker(tr("点击区域"), selection: $draft.tapLayout) {
                    ForEach(Array(["自动（随阅读模式）", "左右分区", "L 形", "Kindle 式", "边缘", "已关闭"].enumerated()), id: \.offset) { index, key in
                        Text(tr(key)).tag(index)
                    }
                }.accessibilityIdentifier("reader-tap-layout").disabled(!draft.tapEnabled)
                Toggle(tr("左右反转点击区域"), isOn: $draft.invertH).disabled(!draft.tapEnabled)
                Toggle(tr("上下反转点击区域"), isOn: $draft.invertV).disabled(!draft.tapEnabled)
            }
            Section(header: Text(tr("外观"))) {
                #if os(iOS)
                Picker(tr("屏幕方向"), selection: $draft.orientation) {
                    Text(tr("跟随系统")).tag("auto")
                    Text(tr("竖屏")).tag("portrait")
                    Text(tr("横屏")).tag("landscape")
                }
                #endif
                Picker(tr("背景颜色"), selection: $draft.background) {
                    Text(tr("黑")).tag("black")
                    Text(tr("灰")).tag("gray")
                    Text(tr("白")).tag("white")
                }.accessibilityIdentifier("reader-background")
                Toggle(tr("显示页码"), isOn: $draft.showPageNumber)
                Toggle(tr("保持屏幕常亮"), isOn: $draft.keepAwake)
                VStack(alignment: .leading) {
                    Text(tr("调暗"))
                    Slider(value: $draft.dim, in: 0...0.8, step: 0.05) { Text(tr("调暗")) }
                        .accessibilityIdentifier("reader-dim")
                }
                VStack(alignment: .leading) {
                    Text(tr("护眼（暖色）"))
                    Slider(value: $draft.warmth, in: 0...0.5, step: 0.05) { Text(tr("护眼（暖色）")) }
                        .accessibilityIdentifier("reader-warmth")
                }
                Toggle(tr("灰度"), isOn: $draft.gray)
                Toggle(tr("反色"), isOn: $draft.inverted)
                Button(tr("重置滤镜")) { draft.resetFilters() }
            }
        }
        .disabled(saving)
        .safeAreaInset(edge: .bottom) {
            if failed {
                Label(tr("保存失败，请重试"), systemImage: "exclamationmark.circle")
                    .padding().frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
    }
}

private final class OriginalPageFile: @unchecked Sendable {
    let url: URL
    private let folder: URL

    init(asset: PageImage, index: Int32) throws {
        let original = URL(fileURLWithPath: try asset.path())
        guard let image = CGImageSourceCreateWithURL(original as CFURL, nil),
              let type = CGImageSourceGetType(image),
              let ext = UTType(type as String)?.preferredFilenameExtension else { throw CocoaError(.fileReadCorruptFile) }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = folder.appendingPathComponent("page-\(index + 1)").appendingPathExtension(ext)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try withExtendedLifetime(asset) { try FileManager.default.copyItem(at: original, to: url) }
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

@MainActor struct OriginalPageActions: View {
    let session: ProgressSession
    let images: ChapterImages
    let index: Int32
    let tr: (String) -> String
    @Environment(\.dismiss) private var dismiss
    @State private var file: OriginalPageFile?
    @State private var retry = 0
    @State private var message: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("第 {value0} 页").replacingOccurrences(of: "{value0}", with: String(index + 1))).font(.headline)
            if let file {
                Button(tr("保存到相册")) { savePhoto(file) }
                SavedFileExportButton(url: file.url, filename: file.url.lastPathComponent, label: tr("另存为副本"), tr: tr)
                FileShareButton(url: file.url, label: tr("分享"))
            } else if message == nil { ProgressView() }
            if let message {
                Text(tr(message))
                if file == nil { Button(tr("重试")) { retry += 1 } }
            }
            Button(tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding()
        .disabled(saving).interactiveDismissDisabled(saving)
        .task(id: retry) {
            message = nil
            do {
                let asset = try await session.pageImage(images, index: index)
                let copy = try await Task.detached { try OriginalPageFile(asset: asset, index: index) }.value
                try Task.checkCancellation()
                file = copy
            } catch { if !Task.isCancelled { message = "加载失败" } }
        }
    }

    private func savePhoto(_ file: OriginalPageFile) {
        saving = true
        Task {
            defer { saving = false }
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else { message = "需要相册权限才能保存图片"; return }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file.url, options: nil)
                }
                message = "已保存到相册"
            } catch { message = "保存失败，请重试" }
        }
    }
}
