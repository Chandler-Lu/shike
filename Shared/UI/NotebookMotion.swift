import SwiftUI
import UIKit

/// Animate user actions, never a timer tick or an entire store revision.
enum NotebookMotion {
    static let feedbackDuration = 0.6
    static func state(_ reduced: Bool) -> Animation { .easeInOut(duration: reduced ? 0.12 : 0.18) }
    static func layout(_ reduced: Bool) -> Animation? { reduced ? nil : .easeInOut(duration: 0.24) }
    static func page(_ reduced: Bool) -> Animation { .easeInOut(duration: reduced ? 0.12 : 0.28) }
    static func reveal(_ reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .opacity.combined(with: .offset(y: -6))
    }
}

struct PaperPressEffect: ViewModifier {
    let pressed: Bool
    var scale: CGFloat = 0.98
    @Environment(\.notebookReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(enabled && pressed && !reduced ? scale : 1)
            .opacity(!enabled ? 0.45 : pressed ? 0.82 : hovered ? 0.94 : 1)
            .animation(reduced ? nil : pressed ? .easeOut(duration: 0.12) : .spring(response: 0.26, dampingFraction: 0.9), value: pressed)
            .animation(NotebookMotion.state(reduced), value: hovered)
            .onHover { hovered = $0 }
    }
}

struct PaperButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minHeight: 44).contentShape(Rectangle())
            .modifier(PaperPressEffect(pressed: configuration.isPressed, scale: 0.995))
    }
}

extension View {
    func protectUnsavedChanges(_ changed: Bool, confirmation: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        modifier(UnsavedChangesProtection(changed: changed, confirmation: confirmation, discard: discard))
    }
}

private struct UnsavedChangesProtection: ViewModifier {
    let changed: Bool
    @Binding var confirmation: Bool
    let discard: () -> Void

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(changed)
            .background(DismissAttemptObserver(changed: changed) { confirmation = true })
            .alert("放弃未保存的修改？", isPresented: $confirmation) {
                Button("放弃修改", role: .destructive, action: discard)
                Button("继续编辑", role: .cancel) {}
            }
    }
}

/// Observe attempted sheet dismissal without losing SwiftUI's presentation callbacks.
private struct DismissAttemptObserver: UIViewControllerRepresentable {
    let changed: Bool
    let attempt: () -> Void
    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.changed = changed; probe.attempt = attempt
        DispatchQueue.main.async { [weak probe] in probe?.attach() }
    }
    final class Probe: UIViewController, UIAdaptivePresentationControllerDelegate {
        var changed = false
        var attempt: (() -> Void)?
        private weak var original: UIAdaptivePresentationControllerDelegate?
        private weak var observed: UIPresentationController?
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); attach() }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); attach() }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); attach() }
        func attach() {
            // Child controllers can inherit presentingViewController while exposing their
            // own (unused) presentation controller. Only the presented container owns the sheet.
            var container: UIViewController = self
            while let parent = container.parent { container = parent }
            guard container.presentingViewController != nil, let presentation = container.presentationController else { return }
            if presentation.delegate !== self {
                original = presentation.delegate; observed = presentation; presentation.delegate = self
            }
        }
        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            if changed {
                DispatchQueue.main.async { [weak self] in self?.attempt?() }
                return false
            }
            return original?.presentationControllerShouldDismiss?(presentationController) ?? true
        }
        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            if changed { attempt?() }
            else { original?.presentationControllerDidAttemptToDismiss?(presentationController) }
        }
        func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
            original?.presentationControllerWillDismiss?(presentationController)
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            original?.presentationControllerDidDismiss?(presentationController)
        }
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            if original?.responds(to: selector) == true { return original }
            return super.forwardingTarget(for: selector)
        }
        deinit { if observed?.delegate === self { observed?.delegate = original } }
    }
}

extension EnvironmentValues {
    /// Production follows system accessibility; tests can exercise the same branch deterministically.
    var notebookReduceMotion: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-ui-testing") && arguments.contains("-reduce-motion") { return true }
        #endif
        return accessibilityReduceMotion
    }
}
