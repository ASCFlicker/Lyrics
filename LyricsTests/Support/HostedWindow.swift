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
    private static func setAccessibility(_ isOn: Bool) {
        NSApp.accessibilitySetValue(isOn, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    /// Lets SwiftUI lay out, and gestures finish.
    func settle(_ time: Duration = .milliseconds(150)) async {
        try? await Task.sleep(for: time)
    }

    // MARK: Mouse

    func click(_ point: CGPoint) async {
        await drag(from: point, by: .zero)
    }

    /// Presses at `start`, moves by `distance` in steps, and lets go.
    func drag(from start: CGPoint, by distance: CGSize) async {
        send(.leftMouseDown, at: start)
        await settle(.milliseconds(10))
        if distance != .zero {
            for step in 1...8 {
                let share = CGFloat(step) / 8
                send(.leftMouseDragged, at: CGPoint(x: start.x + distance.width * share, y: start.y + distance.height * share))
                await settle(.milliseconds(10))
            }
        }
        send(.leftMouseUp, at: CGPoint(x: start.x + distance.width, y: start.y + distance.height))
        await settle()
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
