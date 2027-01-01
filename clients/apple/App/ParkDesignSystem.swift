import ImageIO
import ParkCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Color & Tokens

extension Color {
    init(parkRGB value: UInt32) {
        self.init(
            .sRGB,
            red: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255
        )
    }

    init?(parkHex raw: String?) {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard hex.count == 6 || hex.count == 8, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(parkRGB: value)
    }
}

enum DuoBrand {
    static let seed: UInt32 = 0xFFEC0F51

    static func isDefault(_ value: UInt32?) -> Bool {
        value == nil || value == seed
    }

    static let icon = Color(parkRGB: 0xEC0F51)
    static let selection = Color(parkRGB: 0xE80D50)
    static let progress = Color(parkRGB: 0xFFBB2D)

    #if os(iOS)
    static let accent = Color(uiColor: UIColor { traits in
        let dark = traits.userInterfaceStyle == .dark
        let increased = traits.accessibilityContrast == .high
        let rgb: UInt32 = dark ? (increased ? 0xFFABBF : 0xFF648B)
                               : (increased ? 0xA00036 : 0xD40948)
        return UIColor(Color(parkRGB: rgb))
    })
    #endif
}

extension EnvironmentValues {
    @Entry var usesDuoBrand = false
}

enum ParkGap {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    static let page: CGFloat = 16
}

enum ParkRadii {
    static let tiny: CGFloat = 6
    static let small: CGFloat = 10
    static let medium: CGFloat = 16
    static let large: CGFloat = 24
}

/// The seed stays portable across platforms and backups. Only the rendered tint adapts to iOS traits.
struct ParkAccent: Sendable {
    let seed: UInt32
    let name: String
    private let light, dark, highLight, highDark: UInt32

    static let presets = [
        Self(seed: 0xFFC96442, name: "陶土", light: 0xA94325, dark: 0xFFA082,
             highLight: 0x7D2912, highDark: 0xFFCEBC),
        Self(seed: 0xFFB8862F, name: "琥珀", light: 0x865500, dark: 0xFFBE5D,
             highLight: 0x633D00, highDark: 0xFFE0AA),
        Self(seed: 0xFF5F8A62, name: "青苔", light: 0x356B3E, dark: 0x8DD69D,
             highLight: 0x1B4E24, highDark: 0xC1F5C8),
        Self(seed: 0xFF4F6FB8, name: "靛蓝", light: 0x3D5FA7, dark: 0x93B9FF,
             highLight: 0x233F84, highDark: 0xCBDEFF),
        Self(seed: 0xFF8A5C9E, name: "梅紫", light: 0x804698, dark: 0xDAA5F3,
             highLight: 0x602B7D, highDark: 0xEFD0FF),
        Self(seed: 0xFFC25878, name: "樱粉", light: 0xA93058, dark: 0xFF9AB8,
             highLight: 0x83193F, highDark: 0xFFCDDB)
    ]

    static func color(for seed: UInt32) -> Color {
        #if os(iOS)
        if let preset = presets.first(where: { $0.seed == seed }) {
            return Color(uiColor: UIColor { traits in
                let highContrast = traits.accessibilityContrast == .high
                let rgb = traits.userInterfaceStyle == .dark
                    ? (highContrast ? preset.highDark : preset.dark)
                    : (highContrast ? preset.highLight : preset.light)
                return UIColor(red: CGFloat(rgb >> 16 & 255) / 255,
                               green: CGFloat(rgb >> 8 & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            })
        }
        #endif
        return Color(parkRGB: seed)
    }
}

enum ParkPalette {
    static func surface(_ scheme: ColorScheme) -> Color {
        Color(parkRGB: scheme == .dark ? 0x11100F : 0xF5F3EF)
    }

    static func surfaceLow(_ scheme: ColorScheme) -> Color {
        Color(parkRGB: scheme == .dark ? 0x181715 : 0xEFEDE8)
    }

    static func surfaceContainer(_ scheme: ColorScheme) -> Color {
        Color(parkRGB: scheme == .dark ? 0x1E1D1A : 0xEAE7E1)
    }

    static func card(_ scheme: ColorScheme) -> Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(parkRGB: scheme == .dark ? 0x1E1D1A : 0xFFFFFF)
        #endif
    }

    static func surfaceHigh(_ scheme: ColorScheme) -> Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemFill)
        #else
        Color(parkRGB: scheme == .dark ? 0x272522 : 0xE4E1DA)
        #endif
    }

    static func surfaceHighest(_ scheme: ColorScheme) -> Color {
        #if os(iOS)
        Color(uiColor: .tertiarySystemFill)
        #else
        Color(parkRGB: scheme == .dark ? 0x312F2B : 0xDCD8D0)
        #endif
    }

    static func onSurface(_ scheme: ColorScheme) -> Color {
        #if os(iOS)
        .primary
        #else
        Color(parkRGB: scheme == .dark ? 0xECE9E3 : 0x1F1E1C)
        #endif
    }

    static func onSurfaceVariant(_ scheme: ColorScheme) -> Color {
        #if os(iOS)
        // Secondary text must also work on grouped rows and the tinted sidebar.
        Color(uiColor: UIColor { traits in
            UIColor.label.withAlphaComponent(traits.accessibilityContrast == .high ? 1 : 0.72)
        })
        #else
        Color(parkRGB: scheme == .dark ? 0xA39E94 : 0x625E57)
        #endif
    }

    static func outlineVariant(_ scheme: ColorScheme) -> Color {
        #if os(iOS)
        Color(uiColor: .separator)
        #else
        Color(parkRGB: scheme == .dark ? 0x34322E : 0xE0DCD4)
        #endif
    }

    static func defaultAccent(_ scheme: ColorScheme) -> Color {
        Color(parkRGB: scheme == .dark ? 0xD97757 : 0xC96442)
    }

    static let avatarFallback = Color(parkRGB: 0x3555A6)

    static func contrastingForeground(for hex: String?) -> Color {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return .white }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6 || cleaned.count == 8, let value = UInt32(cleaned, radix: 16) else { return .white }
        func linear(_ byte: UInt32) -> Double {
            let value = Double(byte & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(value >> 16) + 0.7152 * linear(value >> 8) + 0.0722 * linear(value)
        return luminance > 0.179 ? .black : .white
    }

    static let scrim = Color.black.opacity(0.64)
    static let controlScrim = Color.black.opacity(0.45)
}

// MARK: - Interaction

enum ParkMotion {
    static var settle: Animation {
        if #available(iOS 17, macOS 14, *) { return .smooth(duration: 0.24) }
        return .easeOut(duration: 0.2)
    }
}

/// Scoped to the pressed label, never the surrounding scroll view or navigation stack.
struct ParkPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(!enabled ? 0.64 : configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : configuration.isPressed ? .easeOut(duration: 0.09) : ParkMotion.settle,
                       value: configuration.isPressed)
    }
}

enum ParkFeedback {
    case selection, success
    static let preference = "park.hapticFeedback"
}

private struct ParkFeedbackModifier<Value: Equatable>: ViewModifier {
    let kind: ParkFeedback
    let trigger: Value
    let active: Bool
    #if os(iOS)
    @AppStorage(ParkFeedback.preference) private var enabled = true
    @Environment(\.privacyObscured) private var obscured
    @Environment(\.scenePhase) private var phase
    private var allowed: Bool { enabled && active && !obscured && phase == .active }
    #endif

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 17, *) {
            content.sensoryFeedback(kind == .selection ? .selection : .success, trigger: trigger) { _, _ in allowed }
        } else {
            content.onChange(of: trigger) { _ in
                guard allowed else { return }
                switch kind {
                case .selection: UISelectionFeedbackGenerator().selectionChanged()
                case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        }
        #else
        content
        #endif
    }
}

extension View {
    func parkFeedback<Value: Equatable>(_ kind: ParkFeedback, trigger: Value, active: Bool = true) -> some View {
        modifier(ParkFeedbackModifier(kind: kind, trigger: trigger, active: active))
    }

    @ViewBuilder func parkCapsuleBorder() -> some View {
        #if os(iOS)
        buttonBorderShape(.capsule)
        #else
        self
        #endif
    }

    @ViewBuilder func parkPrimaryButton(floating: Bool = false) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26, *) {
            // Glass belongs on the controls above the list. Use a solid fill within content.
            let tint = Color.accentColor.mix(with: .black, by: 0.21)
            if floating { buttonStyle(.glassProminent).tint(tint) }
            else { buttonStyle(.borderedProminent).tint(tint) }
        } else { buttonStyle(.borderedProminent) }
        #else
        buttonStyle(.borderedProminent)
        #endif
    }
}

struct ParkSelectionCount: View {
    let count: Int
    let tr: (String) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder var body: some View {
        let text = Text(tr("已选择 {value0} 项").replacingOccurrences(of: "{value0}", with: String(count)))
            .font(.headline.monospacedDigit())
        if #available(iOS 17, macOS 14, *) {
            text.contentTransition(reduceMotion ? .identity : .numericText(value: Double(count)))
                .animation(reduceMotion ? nil : ParkMotion.settle, value: count)
        } else { text }
    }
}

struct ParkSelectionMark: View {
    let selected: Bool
    var checkmark: Color = .white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: "circle").foregroundStyle(.secondary)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(checkmark, Color.accentColor)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .font(.title3)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(reduceMotion ? nil : ParkMotion.settle, value: selected)
        .accessibilityHidden(true)
    }
}

// MARK: - Toast System

@MainActor final class ParkToastCenter: ObservableObject {
    struct ToastItem: Identifiable {
        let id = UUID()
        let message: String
        let actionTitle: String?
        let action: (() -> Void)?
    }

    @Published private(set) var current: ToastItem?
    @Published private(set) var completed = 0
    private var dismissTask: Task<Void, Never>?

    func show(_ message: String, success: Bool = false, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        dismissTask?.cancel()
        let item = ToastItem(message: message, actionTitle: actionTitle, action: action)
        current = item
        if success { completed += 1 }
        #if os(iOS)
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        #endif
        let duration: UInt64 = actionTitle == nil ? 2_800_000_000 : 6_000_000_000
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: duration) } catch { return }
            guard let self, self.current?.id == item.id else { return }
            self.current = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        current = nil
    }
}

@MainActor struct ParkToastHost: ViewModifier {
    @StateObject private var center = ParkToastCenter()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.environmentObject(center).overlay(alignment: .bottom) {
            ZStack {
                if let item = center.current {
                    ParkToastBanner(item: item, scheme: scheme) { center.dismiss() }
                        .id(item.id)
                        .padding(.horizontal, ParkGap.page)
                        .padding(.bottom, ParkGap.l)
                        .transition(reduceMotion ? .identity : .offset(y: 10).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : ParkMotion.settle, value: center.current?.id)
        }
        .parkFeedback(.success, trigger: center.completed)
        .onDisappear { center.dismiss() }
    }
}

@MainActor private struct ParkToastBanner: View {
    let item: ParkToastCenter.ToastItem
    let scheme: ColorScheme
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: ParkGap.m) {
            Text(item.message)
                .font(.subheadline)
                .foregroundColor(ParkPalette.onSurface(scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let title = item.actionTitle, let action = item.action {
                Spacer(minLength: 4)
                Button {
                    dismiss()
                    action()
                } label: {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, ParkGap.l)
        .padding(.vertical, item.actionTitle == nil ? 12 : 2)
        .background(
            RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous)
                .fill(ParkPalette.card(scheme))
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.45 : 0.14), radius: 12, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous)
                .stroke(ParkPalette.outlineVariant(scheme), lineWidth: 0.5)
        )
        .frame(maxWidth: 460)
    }
}

extension View {
    func parkToastHost() -> some View {
        modifier(ParkToastHost())
    }
}

// MARK: - Aspect Ratio, Formatting & Layout Helpers

enum ParkAspect {
    static let portrait: CGFloat = 0.7
    static let landscape: CGFloat = 16.0 / 9.0
    static let verticalVideo: CGFloat = 9.0 / 16.0

    static func clamped(_ value: Double) -> CGFloat {
        CGFloat(min(1.9, max(0.5, value)))
    }

    static func defaultAspect(mediaType: String?, category: String?) -> CGFloat {
        if mediaType == "novel" || category == "novel" { return portrait }
        if category == "shortvideo" || category == "aiDrama" { return verticalVideo }
        if mediaType == "video" || mediaType == "article"
            || ["live", "feed", "jav", "adult", "anime", "recording"].contains(category ?? "") {
            return landscape
        }
        return portrait
    }

    static func batchAspect(for works: [SiteWork], mediaType: String?, category: String?) -> CGFloat {
        batchAspect(samples: works.compactMap(\.coverAspect), mediaType: mediaType, category: category)
    }

    static func batchAspect(samples: [Double], mediaType: String?, category: String?) -> CGFloat {
        if mediaType == "novel" || category == "novel" { return portrait }
        let samples = samples.filter { $0.isFinite && $0 > 0 }.map { min(1.9, max(0.5, $0)) }.sorted()
        guard !samples.isEmpty else { return defaultAspect(mediaType: mediaType, category: category) }
        return CGFloat(samples[samples.count / 2])
    }

    static func itemAspect(for work: SiteWork, mediaType: String?, category: String?) -> CGFloat {
        if mediaType == "novel" || work.mediaKind == "novel" || category == "novel" { return portrait }
        if let raw = work.coverAspect, raw.isFinite, raw > 0 { return clamped(raw) }
        return defaultAspect(mediaType: work.mediaKind ?? mediaType, category: category)
    }

    static func placeholderSymbol(mediaType: String?, category: String?) -> String {
        if mediaType == "voice" || category == "asmr" { return "headphones" }
        if mediaType == "video" || ["anime", "jav", "adult", "shortvideo", "aiDrama", "recording", "live"].contains(category ?? "") {
            return "film"
        }
        if mediaType == "game" || category == "game" || category == "onlineGame" { return "gamecontroller" }
        if mediaType == "article" || mediaType == "post" || category == "feed" { return "doc.text" }
        if mediaType == "tavern" || category == "tavern" { return "person.text.rectangle" }
        return "book"
    }

    static func gridColumns(for width: CGFloat, aspect: CGFloat, accessibility: Bool, fixed: Int = 0) -> [GridItem] {
        let count: Int
        if fixed > 0 {
            count = max(1, accessibility ? fixed - 1 : fixed)
        } else if aspect >= 1.15 {
            let target: CGFloat = accessibility ? 240 : (width >= 900 ? 220 : 172)
            let computed = Int((max(width, 320) - ParkGap.page * 2 + ParkGap.m) / (target + ParkGap.m))
            count = max(accessibility ? 1 : 2, min(5, computed))
        } else {
            if width < 520 {
                count = accessibility ? 2 : 3
            } else {
                let target: CGFloat = accessibility ? 186 : 144
                let computed = Int((width - ParkGap.page * 2 + ParkGap.m) / (target + ParkGap.m))
                count = max(3, min(7, computed))
            }
        }
        return Array(repeating: GridItem(.flexible(minimum: 60), spacing: ParkGap.m, alignment: .top), count: count)
    }

    static func shelfCardWidth(viewportWidth: CGFloat, aspect: CGFloat, accessibility: Bool) -> CGFloat {
        let isLandscape = aspect >= 1.15
        let visibleCount: CGFloat
        if viewportWidth >= 1040 {
            visibleCount = isLandscape ? 4.2 : 6.2
        } else if viewportWidth >= 680 {
            visibleCount = isLandscape ? 3.15 : 4.4
        } else {
            visibleCount = accessibility ? (isLandscape ? 1.55 : 2.15) : (isLandscape ? 2.15 : 3.1)
        }
        let usable = max(260, viewportWidth - ParkGap.page * 2)
        let raw = (usable - (visibleCount - 1) * ParkGap.m) / visibleCount
        return max(96, min(isLandscape ? 280 : 190, raw.rounded(.down)))
    }

    static func formatDuration(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let seconds = Int64(trimmed), seconds > 0 {
            return formatSeconds(seconds)
        }
        return trimmed
    }

    static func formatSeconds(_ seconds: Int64) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%lld:%02lld:%02lld", hours, mins, secs) }
        return String(format: "%lld:%02lld", mins, secs)
    }

    static func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        if count >= 10_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return String(count)
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }
}

// MARK: - In-Memory Cover Cache

@MainActor final class ParkCoverCache {
    static let shared = ParkCoverCache()
    private final class Box {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
    private let cache: NSCache<NSString, Box> = {
        let store = NSCache<NSString, Box>()
        store.countLimit = 180
        return store
    }()

    func image(source: String, address: String) -> CGImage? {
        cache.object(forKey: (source + "|" + address) as NSString)?.image
    }

    func store(_ image: CGImage, source: String, address: String) {
        cache.setObject(Box(image), forKey: (source + "|" + address) as NSString)
    }
}

// MARK: - Unified Cover Component & Skeletons

@MainActor struct ParkCoverImage: View {
    let session: ProgressSession
    let source: String
    let address: String
    var aspect: CGFloat = ParkAspect.portrait
    var placeholder: String = "book"
    var coverBlurred: Bool = false
    var duration: String? = nil
    var badge: String? = nil
    var badgeColor: String? = nil
    var rank: Int? = nil
    var isFavorite: Bool = false
    var progress: Double? = nil
    var liveMode: Bool = false
    var maxDecodeSize: Int = 440
    var cornerRadius: CGFloat = ParkRadii.small

    @Environment(\.blurCovers) private var globalBlur
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pixels: CGImage?

    private var shouldBlur: Bool { globalBlur || coverBlurred }

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                ZStack {
                    ParkPalette.surfaceHigh(scheme)
                    if let pixels {
                        Image(decorative: pixels, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: shouldBlur ? 16 : 0)
                            .transition(reduceMotion ? .identity : .opacity)
                    } else {
                        Image(systemName: placeholder)
                            .font(.title2)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if !liveMode {
                    if let rank {
                        Text("#\(rank)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: ParkRadii.tiny, style: .continuous)
                                    .fill(rank <= 3 ? Color.accentColor : ParkPalette.scrim)
                            )
                            .padding(6)
                    } else if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(badgeColor != nil ? ParkPalette.contrastingForeground(for: badgeColor) : .white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: ParkRadii.tiny, style: .continuous)
                                    .fill(Color(parkHex: badgeColor) ?? ParkPalette.scrim)
                            )
                            .padding(6)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if !liveMode && isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .padding(5)
                        .background(Circle().fill(ParkPalette.scrim))
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !liveMode, let duration = ParkAspect.formatDuration(duration) {
                    Text(duration)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: ParkRadii.tiny, style: .continuous)
                                .fill(ParkPalette.scrim)
                        )
                        .padding(6)
                }
            }
            .overlay(alignment: .bottom) {
                if !liveMode, let progress, progress > 0.005 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.35))
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: geo.size.width * CGFloat(min(1, max(0, progress))))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(ParkPalette.outlineVariant(scheme), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .task(id: source + "|" + address) {
                guard !address.isEmpty else { pixels = nil; return }
                if let cached = ParkCoverCache.shared.image(source: source, address: address) {
                    pixels = cached
                    return
                }
                pixels = nil
                guard let library = InstalledSources.library else { return }
                do {
                    let asset = try await session.siteImage(library, site: source, address: address)
                    let decoded = try await decodedPage(asset, maxSize: maxDecodeSize)
                    try Task.checkCancellation()
                    ParkCoverCache.shared.store(decoded, source: source, address: address)
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { pixels = decoded }
                } catch { }
            }
    }
}

@MainActor struct ParkShelfSkeleton: View {
    let aspect: CGFloat
    let cardWidth: CGFloat
    var count: Int = 5
    var liveMode: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: ParkGap.m) {
                ForEach(0..<count, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        Color.clear
                            .aspectRatio(aspect, contentMode: .fit)
                            .background(ParkPalette.surfaceHigh(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: ParkRadii.small, style: .continuous))
                        if !liveMode {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(ParkPalette.surfaceHigh(scheme))
                                .frame(height: 12)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(ParkPalette.surfaceHigh(scheme))
                                .frame(width: cardWidth * 0.65, height: 10)
                        }
                    }
                    .frame(width: cardWidth)
                }
            }
            .padding(.horizontal, ParkGap.page)
        }
        .opacity(0.65)
        .accessibilityHidden(true)
    }
}

@MainActor struct ParkGridSkeleton: View {
    let columns: [GridItem]
    let aspect: CGFloat
    var count: Int = 9
    var liveMode: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: ParkGap.l) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    Color.clear
                        .aspectRatio(aspect, contentMode: .fit)
                        .background(ParkPalette.surfaceHigh(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: ParkRadii.small, style: .continuous))
                    if !liveMode {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(ParkPalette.surfaceHigh(scheme))
                            .frame(height: 12)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(ParkPalette.surfaceHigh(scheme))
                            .frame(maxWidth: 80)
                            .frame(height: 10)
                    }
                }
            }
        }
        .opacity(0.65)
        .accessibilityHidden(true)
    }
}

// MARK: - Site Brand Avatar & Section Header & Filter Pill & Empty State

@MainActor struct ParkSiteAvatar: View {
    @Environment(\.usesDuoBrand) private var branded
    let name: String
    let brandColor: String?
    var size: CGFloat = 26

    private var glyph: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        Text(glyph)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundColor(branded ? .white : ParkPalette.contrastingForeground(for: brandColor))
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(branded ? Color(parkRGB: 0x29282C) : (Color(parkHex: brandColor) ?? ParkPalette.avatarFallback))
            )
            .accessibilityHidden(true)
    }
}

// A vertical edge alone doesn't guarantee a navigation container (for example, in an overlay).
// Only the owner of the current navigation bar opts its content into toolbar-based back actions.
private struct ParkSideBackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var parkUsesVerticalBar: Bool {
        #if os(iOS)
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
        #endif
        return false
    }

    var parkSideBack: Bool {
        get { self[ParkSideBackKey.self] }
        set { self[ParkSideBackKey.self] = newValue }
    }
}

#if os(iOS)
/// Keep the handler local to the presented page. An editor can change what "back"
/// does without replacing its button, so update the closure even for the same owner.
private struct ParkBackAction: Equatable {
    let owner: UUID
    let perform: () -> Void
    private let revision = UUID()
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.revision == rhs.revision }
}

private enum ParkBackActionKey: PreferenceKey {
    static var defaultValue: ParkBackAction? { nil }
    static func reduce(value: inout ParkBackAction?, nextValue: () -> ParkBackAction?) {
        if let next = nextValue() { value = next }
    }
}

private struct ParkBackSource: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var owner = UUID()
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        content.preference(key: ParkBackActionKey.self, value: enabled ? action.map {
            ParkBackAction(owner: owner, perform: $0)
        } : nil)
    }
}

private final class ParkBackRoute {
    var action: ParkBackAction?
    // In a split view, a drag at the window edge starts in the sidebar.
    // Follow the visible detail's own back action, including nested readers.
    weak var detail: ParkBackRoute?
    var current: ParkBackAction? {
        if let detail { return detail.action }
        return action
    }
}

private enum ParkSplitBackKey: EnvironmentKey {
    static var defaultValue: ParkBackRoute? { nil }
}

private extension EnvironmentValues {
    var parkSplitBack: ParkBackRoute? {
        get { self[ParkSplitBackKey.self] }
        set { self[ParkSplitBackKey.self] = newValue }
    }
}

@available(iOS 18.0, *)
private struct ParkBackPan: UIGestureRecognizerRepresentable {
    let route: ParkBackRoute
    let rtl: Bool
    let enabled: Bool
    @Binding var progress: CGFloat

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let route: ParkBackRoute
        var rtl = false
        var owner: UUID?

        init(route: ParkBackRoute) { self.route = route }

        // Test the edge of this page, including the inset edge of a sheet.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard route.current != nil, let view = gesture.view else { return false }
            let x = touch.location(in: view).x
            let inset = rtl ? view.bounds.maxX - x : x - view.bounds.minX
            // A Duo vertical toolbar can occupy the physical leading edge.
            let safe = rtl ? view.safeAreaInsets.right : view.safeAreaInsets.left
            return (0...24).contains(inset) || (0...24).contains(inset - safe)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let current = route.current else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard (rtl ? -velocity.x : velocity.x) > abs(velocity.y) else { return false }
            owner = current.owner
            return true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(route: route) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        context.coordinator.rtl = rtl
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.isEnabled != enabled { pan.isEnabled = enabled }
        context.coordinator.rtl = rtl
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: pan.view)
        let direction: CGFloat = rtl ? -1 : 1
        let travel = direction * delta.x
        let threshold = min(160, max(80, (pan.view?.bounds.width ?? 0) * 0.25))
        let active = pan.state == .began || pan.state == .changed
        progress = active ? min(1, max(0, travel / threshold)) : 0
        guard pan.state == .ended, let current = route.current,
              context.coordinator.owner == current.owner else { return }
        let speed = direction * pan.velocity(in: pan.view).x
        guard travel > abs(delta.y), speed > -150,
              travel >= threshold || (travel >= 44 && speed > 650) else { return }
        current.perform()
    }
}

private struct ParkEdgeNavigation: ViewModifier {
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.parkSplitBack) private var parent
    @State private var route = ParkBackRoute()
    @State private var progress: CGFloat = 0
    let enabled: Bool
    let split: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .environment(\.parkSplitBack, split ? route : nil)
                .onAppear { parent?.detail = route }
                .onDisappear { if parent?.detail === route { parent?.detail = nil } }
                .onPreferenceChange(ParkBackActionKey.self) { [route] value in route.action = value }
                .transformPreference(ParkBackActionKey.self) { $0 = nil }
                .gesture(ParkBackPan(route: route, rtl: direction == .rightToLeft, enabled: enabled, progress: $progress))
                .overlay(alignment: .leading) {
                    if progress > 0 {
                        Image(systemName: "chevron.backward")
                            .font(.headline).frame(width: 40, height: 40)
                            .background(.regularMaterial, in: Circle())
                            .padding(.leading, reduceMotion ? 12 : 40 * progress - 28)
                            .opacity(progress)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
        } else { content }
    }
}
#endif

extension View {
    @ViewBuilder func parkBackAction(_ action: (() -> Void)?) -> some View {
        #if os(iOS)
        modifier(ParkBackSource(action: action))
        #else
        self
        #endif
    }

    @ViewBuilder func parkEdgeNavigation(enabled: Bool = true, split: Bool = false) -> some View {
        #if os(iOS)
        modifier(ParkEdgeNavigation(enabled: enabled, split: split))
        #else
        self
        #endif
    }

    /// For a standalone page whose back button lives in a system toolbar or form.
    func parkEdgeBack(enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        parkBackAction(perform).parkEdgeNavigation(enabled: enabled)
    }
}

#if os(iOS)
@available(iOS 27.1, *)
private struct ParkBackHost: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge
    let active: Bool

    func body(content: Content) -> some View {
        content
            .parkEdgeNavigation(enabled: active)
            .environment(\.parkSideBack, active && edge != nil)
            .navigationBarBackButtonHidden(active)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(active && edge == nil ? .hidden : .automatic, for: .navigationBar)
    }
}
#endif

extension View {
    /// Only use this for a sheet or overlay outside the presenting navigation stack.
    @ViewBuilder func parkBackPresentation() -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            NavigationStack { self.parkBackHost() }.environment(\.parkSplitBack, nil)
        } else { self.parkEdgeNavigation().environment(\.parkSplitBack, nil) }
        #else
        self
        #endif
    }

    /// Keep the view identity stable when a fold changes the toolbar axis or a reader opens.
    @ViewBuilder func parkBackHost(when ownsBar: Bool = true, customBack: Bool = true) -> some View {
        #if os(iOS)
        if !ownsBar { self }
        else if #available(iOS 27.1, *) { self.modifier(ParkBackHost(active: customBack)) }
        else if #available(iOS 16, *) { self.parkEdgeNavigation(enabled: customBack).toolbar(customBack ? .hidden : .automatic, for: .navigationBar) }
        else { self }
        #else
        self
        #endif
    }
}

struct ParkBackButton: View {
    let title: String
    let id: String?
    let action: () -> Void
    @Environment(\.parkSideBack) private var side
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, id: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.id = id
        self.action = action
    }

    var body: some View { control.parkBackAction(action) }

    @ViewBuilder private var control: some View {
        #if os(iOS)
        if #available(iOS 27.1, *), side {
            // Keep the toolbar declaration alive exactly as long as this control is visible.
            Color.clear.frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(action: action) { Label(title, systemImage: "chevron.backward") }
                            .buttonStyle(.automatic)
                            .disabled(!enabled)
                            .accessibilityIdentifier(id ?? "park-back")
                    }
                    .axisBehavior(.verticalPreferred)
                }
        } else { inline }
        #else
        inline
        #endif
    }

    @ViewBuilder private var inline: some View {
        if let id {
            Button(action: action) {
                Label(title, systemImage: "chevron.backward").labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier(id)
        } else { Button(title, action: action) }
    }
}

/// Keep the back action mounted even when the first list row scrolls off screen.
struct ParkBackList<Content: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.parkSideBack) private var side

    var body: some View {
        List {
            if !side { Button(title, action: back) }
            content()
        }
        .parkBackAction(back)
        .background {
            if side { ParkBackButton(title, action: back) }
        }
    }
}

private struct DiscoveryPushKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var parkDiscoveryPush: Bool {
        get { self[DiscoveryPushKey.self] }
        set { self[DiscoveryPushKey.self] = newValue }
    }
}

#if os(iOS)
@available(iOS 17, *)
struct ParkSiteFilter: ViewModifier {
    @Binding var filter: String
    let tr: (String) -> String
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17.1, *), contrast != .increased {
            content
                .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("搜索站点"))
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            // A system search drawer can hide the sheet buttons on 17.0. The explicit field
            // also keeps a solid surface and a full-contrast prompt with Increase Contrast.
            content.safeAreaInset(edge: .top) {
                HStack(spacing: ParkGap.s) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField(tr("搜索站点"), text: $filter, prompt: Text(tr("搜索站点")).foregroundColor(.primary))
                        .textFieldStyle(.plain).frame(minHeight: 44).submitLabel(.done)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("park-site-filter")
                    if !filter.isEmpty {
                        Button { filter = "" } label: {
                            Label(tr("清空"), systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                        }.tint(.primary)
                    }
                }
                .padding(.horizontal, ParkGap.m)
                .background(ParkPalette.card(scheme), in: RoundedRectangle(cornerRadius: ParkRadii.medium, style: .continuous))
                .padding(.horizontal).padding(.vertical, ParkGap.xs)
                .background(Color(uiColor: .systemGroupedBackground))
            }
        }
    }
}

struct DiscoveryBarHidden: ViewModifier {
    let inside: Bool
    @Environment(\.parkDiscoveryPush) private var pushed

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17, *), pushed {
            content.parkBackHost(customBack: inside)
        } else { content }
    }
}
#endif

/// A discovery push already has a navigation stack. Settings sheets and older hosts supply their own back action.
struct ParkDiscoveryPage<Actions: View, Content: View>: View {
    let title: String
    let backTitle: String
    let back: () -> Void
    var sheet = false
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content
    @Environment(\.parkDiscoveryPush) private var pushed

    @ViewBuilder var body: some View {
        #if os(iOS)
        if #available(iOS 16, *), sheet {
            NavigationStack {
                content()
                    .parkEdgeBack(perform: back)
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(backTitle, action: back) }
                        ToolbarItem(placement: .confirmationAction) { actions() }
                    }
            }
        } else if #available(iOS 17, *), pushed {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { actions() }
                }
        } else { standalone }
        #else
        standalone
        #endif
    }

    private var standalone: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ParkGap.s) {
                if sheet { Button(backTitle, action: back).frame(minHeight: 44) }
                else { ParkBackButton(backTitle, id: "discovery-back", action: back) }
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                actions()
            }
            .padding(.horizontal, ParkGap.m)
            content()
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Align to real cards so the nearest work stays visible when the window changes width.
struct ParkShelfScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @ViewBuilder var body: some View {
        if #available(iOS 17, macOS 14, *) {
            ScrollView(.horizontal, showsIndicators: false) { content().scrollTargetLayout() }
                .scrollTargetBehavior(.viewAligned)
        } else {
            ScrollView(.horizontal, showsIndicators: false, content: content)
        }
    }
}

@MainActor struct ParkFilterPill: View {
    @Environment(\.usesDuoBrand) private var branded
    let label: String
    let selected: Bool
    var icon: String? = nil
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                if let icon {
                    Image(systemName: icon)
                        .font(.caption.weight(.medium))
                }
                Text(label)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .multilineTextAlignment(.center)
            }
            .foregroundColor(selected && branded ? .white : ParkPalette.onSurface(scheme))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(
                Capsule()
                    .fill(selected ? (branded ? DuoBrand.selection : Color.accentColor.opacity(scheme == .dark ? 0.24 : 0.14))
                                   : ParkPalette.surfaceHigh(scheme))
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

@MainActor struct ParkEmptyState: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: ParkGap.m) {
            Image(systemName: icon)
                .font(.largeTitle)
                .symbolRenderingMode(.hierarchical)
                .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                .frame(width: 60, height: 60)
                .background(Circle().fill(ParkPalette.surfaceHigh(scheme)))
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .foregroundColor(ParkPalette.onSurface(scheme))
                .multilineTextAlignment(.center)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(ParkPalette.surfaceHighest(scheme)))
                        .foregroundColor(ParkPalette.onSurface(scheme))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, ParkGap.xl)
        .padding(.horizontal, ParkGap.page)
    }
}

@MainActor struct ParkAutoLoadFooter: View {
    let hasNext: Bool
    let loading: Bool
    let paused: Bool
    let error: String?
    let totalLoaded: Int
    var hiddenCount: Int = 0
    let tr: (String) -> String
    let loadMore: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: ParkGap.s) {
            if let error {
                Text(tr(error))
                    .font(.footnote)
                    .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                    .multilineTextAlignment(.center)
                Button(action: loadMore) {
                    Text(tr("重试"))
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(ParkPalette.surfaceHigh(scheme)))
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
            } else if loading {
                ProgressView()
                    .padding(.vertical, ParkGap.s)
            } else if hasNext {
                if paused {
                    Button(action: loadMore) {
                        Text(tr("继续加载"))
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(ParkPalette.surfaceHigh(scheme)))
                            .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)
                } else {
                    ProgressView()
                        .padding(.vertical, ParkGap.s)
                        .onAppear { loadMore() }
                }
            } else if totalLoaded > 0 {
                let base = tr("{value0} 部作品").replacingOccurrences(of: "{value0}", with: String(totalLoaded))
                let extra = hiddenCount > 0
                    ? " " + tr("（已隐藏 {value0} 部）").replacingOccurrences(of: "{value0}", with: String(hiddenCount))
                    : ""
                Text(base + extra)
                    .font(.caption)
                    .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, ParkGap.m)
    }
}

// MARK: - Wrapping Flow Layout (iOS 16+ Layout with iOS 15 / macOS 12 fallback)

@available(iOS 16.0, macOS 13.0, *)
struct ParkNativeFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            totalWidth = max(totalWidth, x - spacing)
        }
        return CGSize(width: min(maxWidth, totalWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct ParkFlowLayout<Content: View>: View {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            ParkNativeFlowLayout(spacing: spacing, lineSpacing: lineSpacing) {
                content()
            }
        } else {
            VStack(alignment: .leading, spacing: lineSpacing, content: content)
        }
    }
}

// MARK: - Work Card & Work Row

enum ParkWorkMetadata {
    static func items(for work: SiteWork, mediaType: String?, tr: (String) -> String) -> [String] {
        var parts: [String] = []
        if let author = work.authors?.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            parts.append(author)
        }
        if let pages = work.pageCount, pages > 0 {
            parts.append(tr("{count} 页").replacingOccurrences(of: "{count}", with: String(pages)))
        } else if let rating = work.rating, rating > 0 {
            parts.append(String(format: "★ %.1f", rating))
        } else if let views = work.views, views > 0 {
            parts.append(ParkAspect.formatCount(views))
        } else if let uploaded = work.uploaded, !uploaded.isEmpty {
            parts.append(String(uploaded.prefix(10)))
        } else if let lang = work.language, !lang.isEmpty {
            parts.append(lang.uppercased())
        }
        if parts.count < 2, let uploaded = work.uploaded, !uploaded.isEmpty {
            let short = String(uploaded.prefix(10))
            if !parts.contains(short) { parts.append(short) }
        }
        return Array(parts.prefix(2))
    }
}

@MainActor struct ParkWorkContextMenu: ViewModifier {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let work: SiteWork
    let isFavorite: Bool
    let tr: (String) -> String
    let openDetail: () -> Void
    var onFavoriteChanged: ((Bool) -> Void)? = nil
    var onBlocked: (() -> Void)? = nil
    var extraShortVideo: (() -> Void)? = nil

    @EnvironmentObject private var toasts: ParkToastCenter
    @State private var choosingAuthor = false
    @State private var choosingCategory = false

    private var authors: [String] {
        var seen = Set<String>()
        return (work.authors ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if site.detail {
                    Button {
                        openDetail()
                    } label: {
                        Label(tr("详情"), systemImage: "info.circle")
                    }
                }
                if let extraShortVideo {
                    Button {
                        extraShortVideo()
                    } label: {
                        Label(tr("短视频模式"), systemImage: "play.rectangle")
                    }
                }
                Button {
                    toggleFavorite()
                } label: {
                    Label(
                        tr(isFavorite ? "取消应用内收藏" : "应用内收藏"),
                        systemImage: isFavorite ? "heart.slash" : "heart"
                    )
                }
                if isFavorite {
                    Button {
                        choosingCategory = true
                    } label: {
                        Label(tr("设置分类"), systemImage: "folder")
                    }
                }
                Divider()
                Button(role: .destructive) {
                    blockWork(author: nil)
                } label: {
                    Label(tr("屏蔽作品"), systemImage: "eye.slash")
                }
                if !authors.isEmpty {
                    Button(role: .destructive) {
                        if authors.count == 1, let single = authors.first {
                            blockWork(author: single)
                        } else {
                            choosingAuthor = true
                        }
                    } label: {
                        Label(tr("屏蔽作者"), systemImage: "person.slash")
                    }
                }
            }
            .sheet(isPresented: $choosingCategory) {
                let placeholder = LibraryWork(
                    downloaded: false, invalidDownload: false, pendingDeletion: nil,
                    downloadStatus: nil, readerMode: nil, media: work.mediaKind ?? site.mediaType ?? "comic",
                    source: site.key, workId: work.id, title: work.title, categoryNames: [],
                    favorite: true, historyMs: nil, historyChapter: nil, historyPage: 0,
                    chapters: [], contentDomain: site.category, itemKind: work.mediaKind ?? site.mediaType
                )
                DownloadCategorySheet(work: placeholder, session: session, tr: tr, favoriteOnly: true)
            }
            .confirmationDialog(tr("屏蔽作者"), isPresented: $choosingAuthor, titleVisibility: .visible) {
                ForEach(authors, id: \.self) { author in
                    Button(author, role: .destructive) { blockWork(author: author) }
                }
                Button(tr("取消"), role: .cancel) {}
            }
    }

    private func toggleFavorite() {
        let next = !isFavorite
        Task {
            do {
                let undo = try await session.changeSiteWorkFavorite(library, site: site, item: work, favorite: next)
                onFavoriteChanged?(next)
                toasts.show(
                    tr(next ? "已收藏" : "已取消收藏"), success: true,
                    actionTitle: tr("撤销")
                ) {
                    Task {
                        if (try? await session.undoFavoriteChange(undo)) == true {
                            onFavoriteChanged?(!next)
                            toasts.show(tr(next ? "已取消收藏" : "已收藏"), success: true)
                        } else {
                            toasts.show(tr("保存失败，请重试"))
                        }
                    }
                }
            } catch {
                toasts.show(tr("保存失败，请重试"))
            }
        }
    }

    private func blockWork(author: String?) {
        Task {
            do {
                try await session.blockSiteWork(source: site.key, workId: work.id, title: work.title, author: author)
                onBlocked?()
                toasts.show(tr("内容已屏蔽"), success: true)
            } catch {
                toasts.show(tr("保存失败，请重试"))
            }
        }
    }
}

@MainActor struct ParkWorkCard: View {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let work: SiteWork
    let aspect: CGFloat
    let locale: String
    let tr: (String) -> String
    var translationPage: TranslationPage? = nil
    var status: WorkCardStatus? = nil
    var rank: Int? = nil
    var isLive: Bool = false
    var onOpen: () -> Void
    var onFavoriteChanged: ((Bool) -> Void)? = nil
    var onBlocked: (() -> Void)? = nil
    var extraShortVideo: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var localFavorite: Bool?
    @Environment(\.dynamicTypeSize) private var textSize

    private var favoriteActive: Bool { localFavorite ?? status?.favorite ?? false }
    private var progressFraction: Double? {
        guard !isLive, let value = status?.progress?.fraction, value > 0 else { return nil }
        return Double(value)
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                ParkCoverImage(
                    session: session,
                    source: site.key,
                    address: work.cover ?? "",
                    aspect: aspect,
                    placeholder: ParkAspect.placeholderSymbol(mediaType: work.mediaKind ?? site.mediaType, category: site.category),
                    coverBlurred: work.coverBlurred == true,
                    duration: work.duration,
                    badge: work.badge,
                    badgeColor: work.badgeColor,
                    rank: rank,
                    isFavorite: favoriteActive,
                    progress: progressFraction,
                    liveMode: isLive
                )
                if !isLive {
                    VStack(alignment: .leading, spacing: 3) {
                        Group {
                            if let translationPage {
                                RemoteText(
                                    original: work.title, dictionary: nil, session: session,
                                    library: library, locale: locale, page: translationPage
                                )
                            } else {
                                Text(work.title)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(ParkPalette.onSurface(scheme))
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)

                        let meta = ParkWorkMetadata.items(for: work, mediaType: work.mediaKind ?? site.mediaType, tr: tr)
                        if !meta.isEmpty {
                            Text(meta.joined(separator: " · "))
                                .font(.caption)
                                .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                                .lineLimit(1)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .modifier(ParkWorkContextMenu(
            session: session, library: library, site: site, work: work,
            isFavorite: favoriteActive, tr: tr, openDetail: onOpen,
            onFavoriteChanged: { value in localFavorite = value; onFavoriteChanged?(value) },
            onBlocked: onBlocked, extraShortVideo: extraShortVideo
        ))
    }
}

@MainActor struct ParkWorkRow: View {
    let session: ProgressSession
    let library: SourceLibrary
    let site: InstalledSite
    let work: SiteWork
    let locale: String
    let tr: (String) -> String
    var translationPage: TranslationPage? = nil
    var status: WorkCardStatus? = nil
    var rank: Int? = nil
    var forceTextOnly: Bool = false
    var onOpen: () -> Void
    var onFavoriteChanged: ((Bool) -> Void)? = nil
    var onBlocked: (() -> Void)? = nil
    var extraShortVideo: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var localFavorite: Bool?
    @Environment(\.dynamicTypeSize) private var textSize

    private var favoriteActive: Bool { localFavorite ?? status?.favorite ?? false }
    private var showCover: Bool {
        if forceTextOnly { return false }
        if (work.mediaKind ?? site.mediaType) == "novel" && (work.cover ?? "").isEmpty { return false }
        return !(work.cover ?? "").isEmpty
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: ParkGap.m) {
                if let rank, !showCover {
                    Text("#\(rank)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundColor(rank <= 3 ? .accentColor : ParkPalette.onSurfaceVariant(scheme))
                        .frame(minWidth: 28, alignment: .leading)
                }
                if showCover {
                    let aspect = ParkAspect.itemAspect(for: work, mediaType: site.mediaType, category: site.category)
                    let thumbWidth: CGFloat = aspect >= 1.15 ? 112 : 68
                    ParkCoverImage(
                        session: session,
                        source: site.key,
                        address: work.cover ?? "",
                        aspect: aspect,
                        placeholder: ParkAspect.placeholderSymbol(mediaType: work.mediaKind ?? site.mediaType, category: site.category),
                        coverBlurred: work.coverBlurred == true,
                        duration: work.duration,
                        badge: nil,
                        rank: rank,
                        isFavorite: favoriteActive,
                        progress: status?.progress.map { Double($0.fraction) },
                        maxDecodeSize: 320,
                        cornerRadius: 8
                    )
                    .frame(width: thumbWidth)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Group {
                            if let translationPage {
                                RemoteText(
                                    original: work.title, dictionary: nil, session: session,
                                    library: library, locale: locale, page: translationPage
                                )
                            } else {
                                Text(work.title)
                            }
                        }
                        .font(.body.weight(.semibold))
                        .foregroundColor(ParkPalette.onSurface(scheme))
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if favoriteActive && !showCover {
                            Image(systemName: "heart.fill")
                                .font(.caption)
                                .foregroundColor(.accentColor)
                        }
                    }

                    if let subtitle = work.subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                            .lineLimit(2)
                    } else if let description = work.description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !showCover {
                        Text(description)
                            .font(.footnote)
                            .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                            .lineLimit(2)
                    }

                    let meta = ParkWorkMetadata.items(for: work, mediaType: work.mediaKind ?? site.mediaType, tr: tr)
                    HStack(spacing: 8) {
                        if !meta.isEmpty {
                            Text(meta.joined(separator: " · "))
                                .font(.caption)
                                .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                                .lineLimit(1)
                        }
                        if let badge = work.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.caption2.weight(.medium))
                                .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: ParkRadii.tiny).fill(ParkPalette.surfaceHigh(scheme)))
                        }
                        if !showCover, let duration = ParkAspect.formatDuration(work.duration) {
                            Text(duration)
                                .font(.caption.monospacedDigit())
                                .foregroundColor(ParkPalette.onSurfaceVariant(scheme))
                        }
                    }

                    if !showCover, let tags = work.tags, !tags.isEmpty {
                        Text(tags.prefix(4).joined(separator: " · "))
                            .font(.caption2)
                            .foregroundColor(ParkPalette.onSurfaceVariant(scheme).opacity(0.85))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(ParkPressStyle())
        .modifier(ParkWorkContextMenu(
            session: session, library: library, site: site, work: work,
            isFavorite: favoriteActive, tr: tr, openDetail: onOpen,
            onFavoriteChanged: { value in localFavorite = value; onFavoriteChanged?(value) },
            onBlocked: onBlocked, extraShortVideo: extraShortVideo
        ))
    }
}
