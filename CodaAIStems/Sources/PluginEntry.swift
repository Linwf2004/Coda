import Combine
import SwiftUI
import UIKit

/// CodaAIStems plugin controller: owns the on/off state, the floating
/// 「伴奏」 button overlay, the settings gesture, and presentation of the
/// SwiftUI pages. Injected into the Coda host; no host source changes.
///
/// Entry points:
/// - Three-finger long press anywhere opens the plugin settings page
///   (two-finger long press is already CodaTweak's settings gesture, so
///   this plugin deliberately uses three fingers to coexist).
/// - While enabled, a draggable floating 「伴奏」 button is shown: tap
///   opens the dual-track page, long press opens settings.
/// - While disabled there is no button and no background work at all;
///   only the three-finger gesture remains so the plugin can be turned
///   back on.
@MainActor
final class PluginController: ObservableObject {
    static let shared = PluginController()

    @Published private(set) var isEnabled: Bool = PluginPrefs.isEnabled

    private var overlayWindow: PassthroughWindow?
    private var floatingButton: UIButton?
    private var gestureInstalledOn: UIWindow?
    private var settingsGesture: UILongPressGestureRecognizer?
    private var trackPollTimer: Timer?
    private var lastTrackIdentity: String?
    private var mixerStateCancellable: AnyCancellable?

    private init() {}

    func start() {
        _ = codaAIStemsVersionMarker // keep the marker string in the binary
        installSettingsGesture()
        if isEnabled {
            showFloatingButton()
            startTrackPolling()
        }
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.installSettingsGesture()
                if self?.isEnabled == true { self?.showFloatingButton() }
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        PluginPrefs.setEnabled(enabled)
        if enabled {
            PluginDirs.ensureCreated()
            showFloatingButton()
            startTrackPolling()
        } else {
            hideFloatingButton()
            stopTrackPolling()
            AccompanimentCoordinator.shared.handlePluginDisabled()
            StemModelManager.shared.cancelAllDownloads()
        }
    }

    // MARK: - Settings gesture (three-finger long press)

    private func installSettingsGesture() {
        guard let window = Self.hostKeyWindow(), window !== gestureInstalledOn else { return }
        if let old = settingsGesture, let oldWindow = gestureInstalledOn {
            oldWindow.removeGestureRecognizer(old)
        }
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleSettingsGesture(_:)))
        gesture.numberOfTouchesRequired = 3
        gesture.minimumPressDuration = 0.6
        gesture.cancelsTouchesInView = false
        gesture.delegate = GestureCoexistence.shared
        window.addGestureRecognizer(gesture)
        settingsGesture = gesture
        gestureInstalledOn = window
    }

    @objc private func handleSettingsGesture(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        presentSettings()
    }

    // MARK: - Floating button

    private func showFloatingButton() {
        guard let scene = Self.activeWindowScene() else { return }
        if overlayWindow == nil {
            let window = PassthroughWindow(windowScene: scene)
            window.windowLevel = .normal + 50
            window.backgroundColor = .clear
            let root = UIViewController()
            root.view.backgroundColor = .clear
            window.rootViewController = root

            // White waveform icon matching the player's bottom icon row
            // (about 20pt, no capsule, no text); the 44pt frame keeps a
            // comfortable tap target around the glyph.
            let button = UIButton(type: .system)
            let symbol = UIImage(
                systemName: "waveform",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
            )
            button.setImage(symbol, for: .normal)
            button.backgroundColor = .clear
            button.accessibilityLabel = "伴奏"
            button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            button.addTarget(self, action: #selector(floatingButtonTapped), for: .touchUpInside)

            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(floatingButtonLongPressed(_:)))
            longPress.minimumPressDuration = 0.6
            button.addGestureRecognizer(longPress)

            let pan = UIPanGestureRecognizer(target: self, action: #selector(floatingButtonPanned(_:)))
            button.addGestureRecognizer(pan)

            root.view.addSubview(button)
            window.passthroughTarget = button
            overlayWindow = window
            floatingButton = button
        }
        overlayWindow?.isHidden = false
        positionFloatingButton()
        updateFloatingButtonTint()
        if mixerStateCancellable == nil {
            mixerStateCancellable = StemMixerPlayer.shared.$isLoaded
                .combineLatest(StemMixerPlayer.shared.$isPlaying)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _, _ in
                    Task { @MainActor in self?.updateFloatingButtonTint() }
                }
        }
    }

    /// Pure white while accompaniment is active (stems loaded / dual-track
    /// playing); 40% white like an unselected icon otherwise.
    private func updateFloatingButtonTint() {
        let active = StemMixerPlayer.shared.isLoaded || StemMixerPlayer.shared.isPlaying
        floatingButton?.tintColor = UIColor.white.withAlphaComponent(active ? 1.0 : 0.4)
    }

    private func hideFloatingButton() {
        overlayWindow?.isHidden = true
    }

    private func positionFloatingButton() {
        guard let button = floatingButton, let window = overlayWindow else { return }
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let fraction = PluginPrefs.buttonPositionFraction
        let center = CGPoint(x: bounds.width * fraction.x, y: bounds.height * fraction.y)
        button.center = Self.clampedButtonCenter(center, in: bounds, buttonSize: button.bounds.size)
    }

    /// Keep the button clear of the Dynamic Island / status bar at the top;
    /// the bottom only keeps it on screen so the default bottom-centre
    /// anchor (y ≈ 92%) and dragging there both work.
    static func clampedButtonCenter(_ center: CGPoint, in bounds: CGRect, buttonSize: CGSize) -> CGPoint {
        let halfW = buttonSize.width / 2
        let halfH = buttonSize.height / 2
        let x = min(max(center.x, halfW + 6), bounds.width - halfW - 6)
        let y = min(max(center.y, 70 + halfH), bounds.height - halfH - 10)
        return CGPoint(x: x, y: y)
    }

    @objc private func floatingButtonTapped() {
        presentDualTrack()
    }

    @objc private func floatingButtonLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        presentSettings()
    }

    @objc private func floatingButtonPanned(_ gesture: UIPanGestureRecognizer) {
        guard let button = floatingButton, let window = overlayWindow else { return }
        let translation = gesture.translation(in: window)
        let proposed = CGPoint(x: button.center.x + translation.x,
                               y: button.center.y + translation.y)
        button.center = Self.clampedButtonCenter(proposed, in: window.bounds, buttonSize: button.bounds.size)
        gesture.setTranslation(.zero, in: window)
        if gesture.state == .ended || gesture.state == .cancelled {
            let bounds = window.bounds
            if bounds.width > 0, bounds.height > 0 {
                PluginPrefs.saveButtonPositionFraction(
                    x: Double(button.center.x / bounds.width),
                    y: Double(button.center.y / bounds.height)
                )
            }
        }
    }

    // MARK: - Track-change polling (only while enabled)

    private func startTrackPolling() {
        stopTrackPolling()
        lastTrackIdentity = HostBridge.nowPlaying()?.identity
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollTrackChange() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackPollTimer = timer
    }

    private func stopTrackPolling() {
        trackPollTimer?.invalidate()
        trackPollTimer = nil
    }

    private func pollTrackChange() {
        guard isEnabled else { return }
        let identity = HostBridge.nowPlaying()?.identity
        guard identity != lastTrackIdentity else { return }
        lastTrackIdentity = identity
        AccompanimentCoordinator.shared.handleTrackChanged()
    }

    // MARK: - Presentation

    func presentSettings() {
        present(UIHostingController(rootView: PluginSettingsView()))
    }

    func presentDualTrack() {
        guard isEnabled else { return }
        present(UIHostingController(rootView: DualTrackView()))
    }

    private func present(_ controller: UIViewController) {
        guard let presenter = Self.topViewController() else { return }
        if presenter.presentedViewController != nil { return }
        controller.modalPresentationStyle = .pageSheet
        presenter.present(controller, animated: true)
    }

    // MARK: - Host window lookup

    static func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    static func hostKeyWindow() -> UIWindow? {
        guard let scene = activeWindowScene() else { return nil }
        return scene.windows.first { $0.isKeyWindow && !($0 is PassthroughWindow) }
            ?? scene.windows.first { !($0 is PassthroughWindow) }
    }

    static func topViewController() -> UIViewController? {
        var top = hostKeyWindow()?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

/// Overlay window that only receives touches on the floating button;
/// everything else falls through to the host app.
final class PassthroughWindow: UIWindow {
    weak var passthroughTarget: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let target = passthroughTarget, !target.isHidden else { return nil }
        let converted = target.convert(point, from: self)
        return target.bounds.contains(converted) ? target : nil
    }
}

/// Lets the three-finger settings gesture coexist with host gestures.
final class GestureCoexistence: NSObject, UIGestureRecognizerDelegate {
    static let shared = GestureCoexistence()

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

@_cdecl("CodaAIStemsPluginStart")
public func codaAIStemsPluginStart() {
    Task { @MainActor in
        PluginController.shared.start()
    }
}
