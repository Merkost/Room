import AppKit
import Observation
import Security
import RoomCore
import SwiftUI
#if ROOM_APP_STORE
import WidgetKit
#endif

@Observable @MainActor
final class RoomHideControl {
    static let preferenceKey = "RoomHideSizes"
    static let shared = RoomHideControl()
    private(set) var state: RoomHideState
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var hold = RoomHidePeek()
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// Tells the widget, which can't read Room's own settings. Tests pass their own.
    @ObservationIgnored private let share: (Bool) -> Void

    init(defaults: UserDefaults = .standard, share: @escaping (Bool) -> Void = RoomHideControl.shareWithWidget) {
        self.defaults = defaults
        self.share = share
        state = RoomHideState(isOn: defaults.bool(forKey: Self.preferenceKey))
        share(state.isOn)
    }

    func toggle() {
        cancelPeek()
        state.isOn.toggle()
        defaults.set(state.isOn, forKey: Self.preferenceKey)
        share(state.isOn)
    }

    /// The App Store edition's widget reads Hide sizes from the shared App Group. The direct download has no widget,
    /// and writing there without the entitlement would make macOS ask the person about another app's data.
    /// Only a build signed with the App Group may touch it. Unsigned test and local builds would make macOS ask
    /// the person about another app's data, so they skip the widget entirely.
    nonisolated static let sharesWithWidget: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil)
                as? [String] else { return false }
        return groups.contains(Glance.appGroup)
    }()

    nonisolated static func shareWithWidget(_ isOn: Bool) {
        #if ROOM_APP_STORE
        guard sharesWithWidget, let shared = UserDefaults(suiteName: Glance.appGroup) else { return }
        guard shared.object(forKey: Glance.hideKey) as? Bool != isOn else { return }
        shared.set(isOn, forKey: Glance.hideKey)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    func beginPress() {
        guard hold.pressedAt == nil else { return }
        _ = hold.press(at: Date())
        guard state.isOn else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int(RoomPure.peekHoldMS))) }
            catch { return }
            guard let self, self.hold.holdElapsed(at: Date(), isOn: self.state.isOn) == .beginPeek else { return }
            self.state.isPeeking = true
        }
    }

    func endPress() {
        timer?.cancel()
        switch hold.release(at: Date()) {
        case .toggle: toggle()
        case .endPeek: state.isPeeking = false
        case .none, .beginPeek: break
        }
    }

    func cancelPeek() {
        timer?.cancel()
        _ = hold.cancel()
        state.isPeeking = false
    }
}

private struct RoomHideKey: EnvironmentKey {
    static let defaultValue = RoomHideState.off
}

extension EnvironmentValues {
    var roomHide: RoomHideState {
        get { self[RoomHideKey.self] }
        set { self[RoomHideKey.self] = newValue }
    }
}

struct RoomHideRoot: ViewModifier {
    var control: RoomHideControl = .shared

    func body(content: Content) -> some View {
        content.environment(\.roomHide, control.state)
    }
}

/// A figure or name that Hide can mask. Toggling Hide dissolves the digits to bullets in 150 ms (a brief blur and a
/// cross-fade of the glyphs in place); geometry never moves. Reduce Motion keeps the cross-fade and drops the blur.
struct RoomMaskable: View {
    let text: String
    let kind: RoomMaskKind
    let spoken: String
    @Environment(\.roomHide) private var hide
    @Environment(\.roomMotion) private var motion
    @Environment(\.roomNumericRoll) private var rolls

    init(_ text: String, kind: RoomMaskKind = .figure, spoken: String? = nil) {
        self.text = text
        self.kind = kind
        self.spoken = spoken ?? text
    }

    private enum Dissolve: CaseIterable { case rest, soft, clear }

    var body: some View {
        Text(verbatim: RoomHideMask.display(text, kind: kind, hide: hide))
            .monospacedDigit()
            .contentTransition(rolls && !hide.masksNow ? .numericText() : .opacity)
            .animation(hide.isPeeking ? nil : RoomTokens.Motion.fade, value: hide.isOn)
            .phaseAnimator(Dissolve.allCases, trigger: motion.isFull && !hide.isPeeking ? hide.isOn : nil) { content, phase in
                content.blur(radius: phase == .soft ? RoomHideMask.dissolveBlur : 0)
            } animation: { _ in
                .timingCurve(RoomTokens.Motion.fadeCurve, duration: RoomHideMask.dissolveDuration / 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(RoomHideSpeech.value(spoken, hide: hide))
    }
}
