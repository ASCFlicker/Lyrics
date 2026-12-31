#if os(macOS)
import AppKit
import SwiftUI

/// A view in a window of its own, out of sight, for tests that click it, drag across it, or
/// press its buttons as VoiceOver does (`readsAccessibility`). Points are from the view's top
/// left corner. Close it when done.
@MainActor
final class HostedWindow {
    private let window: NSWindow
    private let hosting: NSView
    private let size: CGSize
    private let readsAccessibility: Bool

    init(size: CGSize, readsAccessibility: Bool = false, @ViewBuilder _ content: () -> some View) async {
        self.size = size
        self.readsAccessibility = readsAccessibility
        if readsAccessibility { Self.setAccessibility(true) }
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        hosting = NSHostingView(rootView: content().frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        await settle()
    }

    func close() {
        window.orderOut(nil)
        if readsAccessibility { Self.setAccessibility(false) }
    }

    /// SwiftUI only describes its views once an assistive app such as VoiceOver asks for them,
    /// which it does by setting this on the app.
    private static var accessibilityWindows = 0

    private static func setAccessibility(_ isOn: Bool) {
        // The switch belongs to the whole test host. Closing one window mustn't silence
        // another suite that's still reading its elements.
        accessibilityWindows += isOn ? 1 : -1
        guard accessibilityWindows == (isOn ? 1 : 0) else { return }
        NSApp.accessibilitySetValue(isOn, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    /// The AppKit views of this kind, such as a list's scroll view.
    func views<View: NSView>(_ kind: View.Type) -> [View] {
        func all(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(in: hosting).compactMap { $0 as? View }
    }

    /// Lets SwiftUI lay out, and gestures finish.
    func settle(_ time: Duration = .milliseconds(150)) async {
        try? await Task.sleep(for: time)
    }

    // MARK: Mouse

    /// The latest gesture in any of these windows. Tests run at the same time, and SwiftUI loses
    /// a press that comes right after one in another window, which one mouse can't do.
    private static var lastGesture: Task<Void, Never>?

    /// Waits for the gestures before it, then runs `gesture` and lets it finish.
    private func inTurn(_ gesture: @escaping @MainActor () async -> Void) async {
        let previous = Self.lastGesture
        let turn = Task {
            await previous?.value
            await gesture()
            await settle()
        }
        Self.lastGesture = turn
        await turn.value
    }

    /// Presses and lets go without a pause, as other tests could keep the main thread busy in
    /// one, and a tap held for most of a second doesn't count.
    /// `first` is done right before, as by what the app has look at events on their way.
    /// With `isHeld`, the app gets to whatever it left for right after the press before the release.
    func click(_ point: CGPoint, isHeld: Bool = false, first: @escaping @MainActor () -> Void = {}) async {
        await inTurn { [self] in
            first()
            send(.leftMouseDown, at: point)
            if isHeld {
                await withCheckedContinuation { held in RunLoop.main.perform(inModes: [.common]) { held.resume() } }
                await settle(.milliseconds(30))
            }
            send(.leftMouseUp, at: point)
        }
    }

    /// Presses at `start`, moves by `distance` in steps, and lets go.
    func drag(from start: CGPoint, by distance: CGSize) async {
        await inTurn { [self] in
            send(.leftMouseDown, at: start)
            await settle(.milliseconds(10))
            for step in 1...8 {
                let share = CGFloat(step) / 8
                send(.leftMouseDragged, at: CGPoint(x: start.x + distance.width * share, y: start.y + distance.height * share))
                await settle(.milliseconds(10))
            }
            send(.leftMouseUp, at: CGPoint(x: start.x + distance.width, y: start.y + distance.height))
        }
    }

    private func send(_ type: NSEvent.EventType, at point: CGPoint) {
        let event = NSEvent.mouseEvent(
            with: type,
            location: CGPoint(x: point.x, y: size.height - point.y),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        )
        if let event { window.sendEvent(event) }
    }

    // MARK: VoiceOver

    /// What VoiceOver finds in the view, in its order.
    var elements: [Element] {
        Self.descendants(of: hosting).compactMap { object in
            // Plain text has its words as its value, on the Mac.
            let words = [Self.read("accessibilityLabel", of: object), Self.read("accessibilityValue", of: object)]
            guard let label = words.lazy.compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) else { return nil }
            let frame = window.convertFromScreen((Self.read("accessibilityFrame", of: object) as? CGRect) ?? .zero)
            return Element(
                label: label,
                value: Self.read("accessibilityValueDescription", of: object) as? String,
                frame: CGRect(x: frame.minX, y: size.height - frame.maxY, width: frame.width, height: frame.height),
                object: object
            )
        }
    }

    /// Presses the element with this label, as VoiceOver does. False when there's none, or it
    /// has no press.
    @discardableResult
    func press(_ label: String) async -> Bool {
        guard let element = elements.first(where: { $0.label == label }) else { return false }
        let pressed = Self.read("accessibilityPerformPress", of: element.object) as? Bool
        await settle()
        return pressed == true
    }

    struct Element {
        let label: String
        let value: String?
        let frame: CGRect
        fileprivate let object: NSObject
    }

    private static func descendants(of object: NSObject) -> [NSObject] {
        let children = read("accessibilityChildren", of: object) as? [NSObject] ?? []
        return children.flatMap { [$0] + descendants(of: $0) }
    }

    /// By name, since SwiftUI's elements have the accessibility protocol's methods without
    /// declaring that they do.
    private static func read(_ name: String, of object: NSObject) -> Any? {
        object.responds(to: Selector(name)) ? object.value(forKey: name) : nil
    }
}
#endif
