import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Duration / ContinuousClock (iOS 16+ in Foundation)
//
// The app uses Duration and ContinuousClock pervasively for playback timing.
// iOS 15 has neither, so the module carries its own minimal versions with the
// same surface the call sites use. These shadow the Foundation types inside
// this module on every OS; behavior matches for the operations used here
// (comparisons, addition, components, sleeping).

struct Duration: Comparable, Hashable, Sendable {
    var secondsValue: Double

    static let zero = Duration(secondsValue: 0)

    static func seconds(_ value: Double) -> Duration { Duration(secondsValue: value) }
    static func seconds(_ value: Int) -> Duration { Duration(secondsValue: Double(value)) }
    static func milliseconds(_ value: Double) -> Duration { Duration(secondsValue: value / 1_000) }
    static func milliseconds(_ value: Int) -> Duration { Duration(secondsValue: Double(value) / 1_000) }
    static func microseconds(_ value: Double) -> Duration { Duration(secondsValue: value / 1_000_000) }
    static func microseconds(_ value: Int) -> Duration { Duration(secondsValue: Double(value) / 1_000_000) }

    var components: (seconds: Int64, attoseconds: Int64) {
        let whole = Int64(secondsValue.rounded(.towardZero))
        let fraction = secondsValue - Double(whole)
        return (whole, Int64((fraction * 1e18).rounded()))
    }

    static func < (lhs: Duration, rhs: Duration) -> Bool { lhs.secondsValue < rhs.secondsValue }
    static func + (lhs: Duration, rhs: Duration) -> Duration {
        Duration(secondsValue: lhs.secondsValue + rhs.secondsValue)
    }
    static func - (lhs: Duration, rhs: Duration) -> Duration {
        Duration(secondsValue: lhs.secondsValue - rhs.secondsValue)
    }
    static func += (lhs: inout Duration, rhs: Duration) { lhs = lhs + rhs }
    static func -= (lhs: inout Duration, rhs: Duration) { lhs = lhs - rhs }
    static prefix func - (value: Duration) -> Duration { Duration(secondsValue: -value.secondsValue) }
}

struct ContinuousClock: Sendable {
    struct Instant: Comparable, Hashable, Sendable {
        var uptime: TimeInterval

        static var now: Instant { Instant(uptime: ProcessInfo.processInfo.systemUptime) }

        func duration(to other: Instant) -> Duration {
            Duration(secondsValue: other.uptime - uptime)
        }

        func advanced(by duration: Duration) -> Instant { self + duration }

        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.uptime < rhs.uptime }
        static func + (lhs: Instant, rhs: Duration) -> Instant {
            Instant(uptime: lhs.uptime + rhs.secondsValue)
        }
        static func - (lhs: Instant, rhs: Duration) -> Instant {
            Instant(uptime: lhs.uptime - rhs.secondsValue)
        }
        static func - (lhs: Instant, rhs: Instant) -> Duration {
            Duration(secondsValue: lhs.uptime - rhs.uptime)
        }
        static func += (lhs: inout Instant, rhs: Duration) { lhs = lhs + rhs }
    }

    var now: Instant { .now }

    static var now: Instant { .now }
}

extension Task where Success == Never, Failure == Never {
    static func sleep(for duration: Duration) async throws {
        let nanoseconds = UInt64(max(0, duration.secondsValue) * 1_000_000_000)
        try await sleep(nanoseconds: nanoseconds)
    }

    static func sleep(until deadline: ContinuousClock.Instant, clock: ContinuousClock) async throws {
        let remaining = ContinuousClock.now.duration(to: deadline)
        if remaining > .zero {
            try await sleep(for: remaining)
        }
    }
}

// MARK: - SwiftUI modifier shims (real API on iOS 16+, degraded on iOS 15)

extension View {
    /// `scrollContentBackground` is iOS 16+; on iOS 15 the list keeps its
    /// system background.
    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    /// `scrollDismissesKeyboard` is iOS 16+; on iOS 15 the keyboard stays
    /// until dismissed by the usual means.
    @ViewBuilder
    func compatScrollDismissesKeyboardInteractively() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }

    /// `presentationDetents` is iOS 16+; on iOS 15 sheets are full height.
    @ViewBuilder
    func compatPresentationDetentsMediumLarge() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            presentationDetents([.medium, .large])
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func compatPresentationDetentHeight(_ height: CGFloat) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            presentationDetents([.height(height)])
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `presentationDragIndicator` is iOS 16+.
    @ViewBuilder
    func compatPresentationDragIndicatorVisible() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            presentationDragIndicator(.visible)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `persistentSystemOverlays` is iOS 16+.
    @ViewBuilder
    func compatPersistentSystemOverlaysHidden() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            persistentSystemOverlays(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `toolbarColorScheme` is iOS 16+.
    @ViewBuilder
    func compatToolbarColorScheme(_ scheme: ColorScheme?) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            toolbarColorScheme(scheme, for: .navigationBar, .tabBar)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `toolbarBackground` is iOS 16+; on iOS 15 the bar keeps its
    /// system background.
    @ViewBuilder
    func compatToolbarBackgroundHidden(_ hidden: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            toolbarBackground(hidden ? .hidden : .automatic, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `menuIndicator` is iOS 16+; on iOS 15 menus show their indicator.
    @ViewBuilder
    func compatMenuIndicatorHidden() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            menuIndicator(.hidden)
        } else {
            self
        }
    }

    /// `contentTransition` is iOS 16+; on iOS 15 content swaps instantly.
    @ViewBuilder
    func compatContentTransitionOpacity(_ enabled: Bool = true) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            contentTransition(enabled ? .opacity : .identity)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatContentTransitionNumericText() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            contentTransition(.numericText())
        } else {
            self
        }
    }

    /// `lineLimit(_:reservesSpace:)` is iOS 16+; iOS 15 just limits lines.
    @ViewBuilder
    func compatLineLimit(_ limit: Int, reservesSpace: Bool) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            lineLimit(limit, reservesSpace: reservesSpace)
        } else {
            lineLimit(limit)
        }
    }
}

// MARK: - LabeledContent (iOS 16+)

/// Label/value row. On iOS 16+ this is `LabeledContent`; on iOS 15 it is an
/// HStack with the value trailing, matching the grouped-form look.
struct CompatLabeledContent<Content: View, Label: View>: View {
    @ViewBuilder var content: () -> Content
    @ViewBuilder var label: () -> Label

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            LabeledContent(content: content, label: label)
        } else {
            HStack {
                label()
                Spacer(minLength: 12)
                content()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension CompatLabeledContent where Content == Text, Label == Text {
    init(_ title: String, value: String) {
        content = { Text(value) }
        label = { Text(title) }
    }
}

// MARK: - ViewThatFits (iOS 16+)

/// On iOS 16+ this is `ViewThatFits`; on iOS 15 the first candidate is used
/// (call sites put the horizontal arrangement first, so narrow iOS 15
/// windows may squeeze instead of stacking).
struct CompatViewThatFits<Content: View>: View {
    @ViewBuilder var content: () -> Content

    init(in axis: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            ViewThatFits(content: content)
        } else {
            // Without ViewThatFits there is no candidate picking; the
            // content's first child is not directly addressable, so stack
            // candidates vertically as the safe degradation.
            VStack(alignment: .leading) {
                content()
            }
        }
    }
}

// MARK: - ShareLink (iOS 16+)

#if os(iOS)
/// On iOS 16+ this is `ShareLink`; on iOS 15 a button presenting the system
/// activity sheet with the same item.
struct CompatShareLink<Label: View>: View {
    let item: Any
    @ViewBuilder var label: () -> Label
    @State private var showsSheet = false

    init(item: URL, @ViewBuilder label: @escaping () -> Label) {
        self.item = item
        self.label = label
    }

    init(item: UIImage, @ViewBuilder label: @escaping () -> Label) {
        self.item = item
        self.label = label
    }

    var body: some View {
        if #available(iOS 16.0, *), let url = item as? URL {
            ShareLink(item: url, label: label)
        } else if #available(iOS 16.0, *), let image = item as? UIImage {
            ShareLink(item: Image(uiImage: image),
                      preview: SharePreview("分享", image: Image(uiImage: image)),
                      label: label)
        } else {
            Button {
                showsSheet = true
            } label: {
                label()
            }
            .sheet(isPresented: $showsSheet) {
                ActivityViewController(items: [item])
            }
        }
    }
}

private struct ActivityViewController: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

// MARK: - Navigation (NavigationStack / NavigationLink(value:) are iOS 16+)
//
// iOS 16+ uses the real NavigationStack. iOS 15 uses NavigationView with a
// chain of programmatic NavigationLink(isActive:) driven by the same
// [Destination] path binding, so push/pop/openDestination behave the same.
// CompatNavigationLink(value:) appends to the path through the environment
// on iOS 15 and is a plain NavigationLink(value:) on iOS 16+.

private struct CompatNavigationPathKey: EnvironmentKey {
    static let defaultValue: Binding<[Destination]>? = nil
}

extension EnvironmentValues {
    var compatNavigationPath: Binding<[Destination]>? {
        get { self[CompatNavigationPathKey.self] }
        set { self[CompatNavigationPathKey.self] = newValue }
    }
}

struct CompatNavigationLink<Label: View>: View {
    let value: Destination
    @ViewBuilder var label: () -> Label
    @Environment(\.compatNavigationPath) private var path

    init(value: Destination, @ViewBuilder label: @escaping () -> Label) {
        self.value = value
        self.label = label
    }

    var body: some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            NavigationLink(value: value, label: label)
        } else {
            Button {
                path?.wrappedValue.appendIfNotCurrent(value)
            } label: {
                label()
            }
            .buttonStyle(.plain)
        }
    }
}

/// Navigation container with a [Destination] path. The destination builder
/// renders a pushed page; on iOS 16+ it is registered through
/// navigationDestination by the caller (DestinationsModifier), on iOS 15
/// the link chain below uses it directly.
struct CompatNavigationStack<Root: View, DestinationContent: View>: View {
    @Binding var path: [Destination]
    @ViewBuilder var root: () -> Root
    @ViewBuilder var destination: (Destination) -> DestinationContent

    init(path: Binding<[Destination]>,
         @ViewBuilder destination: @escaping (Destination) -> DestinationContent,
         @ViewBuilder root: @escaping () -> Root) {
        _path = path
        self.destination = destination
        self.root = root
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            NavigationStack(path: $path) {
                root()
                    .navigationDestination(for: Destination.self) { destination($0) }
            }
            .environment(\.compatNavigationPath, $path)
        } else {
            NavigationView {
                root()
                    .background {
                        LegacyDestinationLink(path: $path, index: 0, destination: destination)
                    }
            }
            .navigationViewStyle(.stack)
            .environment(\.compatNavigationPath, $path)
        }
        #else
        NavigationStack(path: $path) {
            root()
                .navigationDestination(for: Destination.self) { destination($0) }
        }
        .environment(\.compatNavigationPath, $path)
        #endif
    }
}

/// Sheet-style stack with its own path state.
struct CompatSheetNavigationStack<Root: View>: View {
    @State private var path: [Destination] = []
    @ViewBuilder var root: () -> Root

    init(@ViewBuilder root: @escaping () -> Root) {
        self.root = root
    }

    var body: some View {
        CompatNavigationStack(path: $path, destination: { DestinationPage(destination: $0) }, root: root)
    }
}

#if os(iOS)
/// One level of the iOS 15 push chain: active while the path reaches this
/// index; popping truncates the path back to this index.
private struct LegacyDestinationLink<DestinationContent: View>: View {
    @Binding var path: [Destination]
    let index: Int
    @ViewBuilder var destination: (Destination) -> DestinationContent

    var body: some View {
        if index < path.count {
            NavigationLink(
                destination: destination(path[index])
                    .background {
                        LegacyDestinationLink(path: $path, index: index + 1, destination: destination)
                    }
                    .environment(\.compatNavigationPath, $path),
                isActive: Binding(
                    get: { index < path.count },
                    set: { active in
                        if !active, index < path.count {
                            path = Array(path.prefix(index))
                        }
                    }
                )
            ) {
                EmptyView()
            }
            .hidden()
        }
    }
}
#endif

// MARK: - OSAllocatedUnfairLock (iOS 16+ in os)
//
// Same shadowing approach as Duration above: an NSLock-backed box with the
// surface the call sites use (init(initialState:), withLock,
// withLockIfAvailable, withLockUnchecked, and the Void-state init).

struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private final class Box {
        var state: State
        let lock = NSLock()
        init(_ state: State) { self.state = state }
    }

    private let box: Box

    init(initialState: State) { box = Box(initialState) }

    func withLock<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        box.lock.lock()
        defer { box.lock.unlock() }
        return try body(&box.state)
    }

    func withLockIfAvailable<Result>(_ body: (inout State) throws -> Result) rethrows -> Result? {
        guard box.lock.try() else { return nil }
        defer { box.lock.unlock() }
        return try body(&box.state)
    }

    func withLockUnchecked<Result>(_ body: () throws -> Result) rethrows -> Result {
        box.lock.lock()
        defer { box.lock.unlock() }
        return try body()
    }

    func lock() { box.lock.lock() }
    func unlock() { box.lock.unlock() }
}

extension OSAllocatedUnfairLock where State == Void {
    init() { self.init(initialState: ()) }

    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        try withLockUnchecked(body)
    }
}

// MARK: - Regex helpers (Swift Regex is iOS 16+)
//
// NSRegularExpression-backed equivalents for the lyric parsers: first match
// or all matches, each as the full-match range plus capture groups
// (empty string for unmatched groups).

struct CompatRegexMatch {
    let range: Range<String.Index>
    let groups: [String]
}

extension String {
    func compatFirstMatch(_ pattern: String) -> CompatRegexMatch? {
        compatMatches(pattern).first
    }

    func compatMatches(_ pattern: String) -> [CompatRegexMatch] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let full = NSRange(startIndex..., in: self)
        return regex.matches(in: self, range: full).compactMap { match in
            guard let range = Range(match.range, in: self) else { return nil }
            let groups = (1..<match.numberOfRanges).map { index -> String in
                guard let groupRange = Range(match.range(at: index), in: self) else { return "" }
                return String(self[groupRange])
            }
            return CompatRegexMatch(range: range, groups: groups)
        }
    }
}

// MARK: - More SwiftUI modifier shims

extension View {
    /// `onGeometryChange` is iOS 16+; on iOS 15 a background geometry
    /// reader reports the same values (its frame is the view's frame).
    @ViewBuilder
    func compatOnGeometryChange<T: Equatable>(
        for type: T.Type,
        of transform: @escaping (GeometryProxy) -> T,
        action: @escaping (T) -> Void
    ) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            onGeometryChange(for: type, of: transform, action: action)
        } else {
            background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { action(transform(proxy)) }
                        .onChange(of: transform(proxy)) { action($0) }
                }
            }
        }
    }

    /// `formStyle(.grouped)` is iOS 16+; iOS 15 keeps the default form style.
    @ViewBuilder
    func compatFormStyleGrouped() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            formStyle(.grouped)
        } else {
            self
        }
    }

    /// `toolbarRole(.navigationStack)` is iOS 16+; no-op on iOS 15.
    @ViewBuilder
    func compatToolbarRoleNavigationStack() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            toolbarRole(.navigationStack)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `toolbar(_:for: .navigationBar)` is iOS 16+; on iOS 15 the bar
    /// follows the default visibility.
    @ViewBuilder
    func compatNavigationBarVisibility(_ visible: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            toolbar(visible ? .visible : .hidden, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// `menuOrder(.fixed)` is iOS 16+; no-op on iOS 15.
    @ViewBuilder
    func compatMenuOrderFixed() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            menuOrder(.fixed)
        } else {
            self
        }
    }

    /// `navigationSplitViewStyle(.balanced)` is iOS 16+; no-op on iOS 15.
    @ViewBuilder
    func compatNavigationSplitViewBalanced() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            navigationSplitViewStyle(.balanced)
        } else {
            self
        }
    }

    /// `Button.bold()` is iOS 16+; iOS 15 approximates with a semibold font.
    @ViewBuilder
    func compatBold() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            bold()
        } else {
            font(.system(size: 17, weight: .semibold))
        }
    }
}

// MARK: - ImageRenderer (iOS 16+)
//
// On iOS 15 the view is hosted in a UIHostingController and drawn with
// UIGraphicsImageRenderer. Views are expected to carry their own frame;
// when they do not, the fitting size is used.

@MainActor
func compatRenderCGImage<Content: View>(_ content: Content, scale: CGFloat) -> CGImage? {
    if #available(iOS 16.0, macOS 13.0, *) {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return renderer.cgImage
    }
    #if os(iOS)
    let host = UIHostingController(rootView: content)
    host.view.backgroundColor = .clear
    var size = host.sizeThatFits(in: CGSize(width: 4096, height: 4096))
    if size.width <= 0 || size.height <= 0 || size.width >= 4096 || size.height >= 4096 {
        size = host.view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
    guard size.width > 0, size.height > 0 else { return nil }
    host.view.bounds = CGRect(origin: .zero, size: size)
    host.view.layoutIfNeeded()
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    format.opaque = false
    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
    }
    return image.cgImage
    #else
    return nil
    #endif
}

@MainActor
func compatRenderPlatformImage<Content: View>(_ content: Content, scale: CGFloat) -> PlatformImage? {
    if #available(iOS 16.0, macOS 13.0, *) {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        #if os(macOS)
        return renderer.nsImage
        #else
        return renderer.uiImage
        #endif
    }
    #if os(iOS)
    guard let cgImage = compatRenderCGImage(content, scale: scale) else { return nil }
    return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    #else
    return nil
    #endif
}

// Build retrigger note: xcode-27 runner acquisition failed twice on
// 2026-12-16 (runs #4 attempt 1 and #5); no code change in this commit.
// Retrigger: run #7 also failed to acquire an xcode-27 runner.
// Retrigger: run #9 also failed to acquire an xcode-27 runner.
// Retrigger: run #15 cancelled in queue, no macos-26 runner acquired.
// Retrigger: run #16 also cancelled in queue, no macos-26 runner acquired.

// MARK: - MainActor.assumeIsolated (iOS 17+ / macOS 14+)
//
// Call sites guarantee they are already on the main actor (main-queue
// callbacks). On newer systems use the real API, which also checks the
// executor; on iOS 15/16 run the closure directly. The bit-cast drops the
// @MainActor isolation the compiler cannot verify statically here; the
// caller's guarantee is the same one assumeIsolated itself relies on.
func compatMainActorAssumeIsolated<T>(_ operation: @MainActor () throws -> T) rethrows -> T {
    if #available(iOS 17.0, macOS 14.0, *) {
        return try MainActor.assumeIsolated(operation)
    }
    return try withoutActuallyEscaping(operation) { escapable in
        let unisolated = unsafeBitCast(escapable, to: (() throws -> T).self)
        return try unisolated()
    }
}
// Retrigger: run #18 cancelled in queue, no macos-26 runner acquired.

// Retrigger CI: run 20 was cancelled while queued (no xcode-27 runner assigned).
