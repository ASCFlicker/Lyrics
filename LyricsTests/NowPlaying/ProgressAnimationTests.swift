import SwiftUI
import Testing
@testable import Lyrics

@MainActor
struct ProgressAnimationTests {
    @Test func aTickUsesTheActualWidthAndDisplayScale() {
        let small = ProgressAnimation(fraction: 0.251, width: 320)
        #expect(small.animation(from: 0.25, scale: 3) == nil)
        let wider = ProgressAnimation(fraction: 0.251, width: 500)
        #expect(wider.animation(from: 0.25, scale: 1) == nil)
        #expect(wider.animation(from: 0.25, scale: 2) == .linear(duration: 0.2))
        #expect(wider.animation(from: 0.25, scale: 3) == .linear(duration: 0.2))
    }

    @Test func jumpsAnimateInEitherDirectionButScrubbingIsImmediate() {
        let jump = ProgressAnimation(fraction: 0.5, width: 320)
        #expect(jump.animation(from: nil, scale: 2) == nil)
        #expect(jump.animation(from: 0.1, scale: 2) == .linear(duration: 0.2))
        #expect(jump.animation(from: 0.9, scale: 2) == .linear(duration: 0.2))
        let scrub = ProgressAnimation(fraction: 0.5, width: 320, isScrubbing: true)
        #expect(scrub.animation(from: 0.1, scale: 2) == nil)
    }
}
