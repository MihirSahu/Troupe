import Foundation
import Testing
@testable import PersonalBots

struct ConversationScrollTests {
    @Test func `native animation corrections do not cancel or restart a pending jump`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -800))
        state.resumeFollowing()
        // A lazy-layout correction can move content upward during the native
        // animation. Offset-only updates should let that animation continue.
        #expect(state.update(metrics(top: -700), isAnimatingProgrammatically: true) == false)
        #expect(state.jumpRequested && state.followsLatest)
        #expect(state.update(metrics(top: -700, contentHeight: 1700), isAnimatingProgrammatically: true) == true)
        #expect(state.update(metrics(top: -900, contentHeight: 1700), isAnimatingProgrammatically: true) == false)
        #expect(state.jumpRequested)
        // Once native motion finishes, retry if the remeasured bottom is still
        // out of view rather than abandoning the explicit request.
        #expect(state.update(metrics(top: -900, contentHeight: 1700)) == true)
        #expect(state.update(metrics(top: -1100, contentHeight: 1700), isAnimatingProgrammatically: true) == false)
        #expect(!state.jumpRequested && !state.isAwayFromLatest)
    }

    @Test func `an explicit jump survives lazy layout and desktop viewport changes until the bottom`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000), scrollOnViewportChange: false)
        _ = state.update(metrics(top: -800), scrollOnViewportChange: false)
        state.resumeFollowing()
        #expect(state.update(metrics(top: -800), scrollOnViewportChange: false) == true)
        // Lazy estimates may move content down while rows are being realized.
        #expect(state.update(metrics(top: -700, contentHeight: 1700), scrollOnViewportChange: false) == true)
        #expect(state.update(metrics(top: -700, contentHeight: 1700, viewport: 550), scrollOnViewportChange: false) == true)
        #expect(state.jumpRequested)
        #expect(state.update(metrics(top: -1150, contentHeight: 1700, viewport: 550), scrollOnViewportChange: false) == false)
        #expect(!state.jumpRequested)
        #expect(!state.isAwayFromLatest)
    }

    @Test(arguments: [false, true])
    func `a genuine user scroll cancels a pending jump`(animating: Bool) {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -800))
        state.resumeFollowing()
        #expect(state.update(metrics(top: -700), isInteracting: true, isAnimatingProgrammatically: animating) == false)
        #expect(!state.jumpRequested)
        #expect(!state.followsLatest)
    }

    @Test(arguments: [false, true])
    func `interrupting a jump stays paused when keyboard resizing masks scroll movement`(phaseCallback: Bool) {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -800))
        state.resumeFollowing()
        if phaseCallback { state.cancelJump() }
        #expect(state.update(metrics(top: -800, viewport: 320), isInteracting: true) == false)
        #expect(!state.jumpRequested)
        #expect(!state.followsLatest)
        // Ending the gesture must not jump again simply because the visible
        // content is still away from the bottom.
        #expect(state.update(metrics(top: -800, viewport: 320)) == false)
        #expect(state.update(metrics(top: -800, contentHeight: 1700, viewport: 320)) == false)
    }

    @Test func `scrolling up with unchanged layout cancels a jump without native phase callbacks`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -800))
        state.resumeFollowing()
        #expect(state.update(metrics(top: -700)) == false)
        #expect(!state.jumpRequested)
        #expect(!state.followsLatest)
        #expect(state.update(metrics(top: -700, contentHeight: 1700)) == false)
    }

    @Test func `desktop composer resizing keeps the offset until message content changes`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000), scrollOnViewportChange: false)
        #expect(state.update(metrics(top: -1000, viewport: 556), scrollOnViewportChange: false) == false)
        #expect(state.update(metrics(top: -1000, viewport: 556), scrollOnViewportChange: false) == false)
        #expect(state.followsLatest)
        #expect(state.isAwayFromLatest)
        #expect(state.update(metrics(top: -1000), scrollOnViewportChange: false) == false)
        #expect(state.update(metrics(top: -1000, contentHeight: 1700), scrollOnViewportChange: false) == true)
    }

    @Test func `desktop composer resizing never resumes following while reading history`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000), scrollOnViewportChange: false)
        _ = state.update(metrics(top: -800), scrollOnViewportChange: false)
        #expect(state.update(metrics(top: -800, viewport: 556), scrollOnViewportChange: false) == false)
        #expect(state.update(metrics(top: -800, contentHeight: 1700, viewport: 556), scrollOnViewportChange: false) == false)
        #expect(!state.followsLatest)
    }

    private func metrics(top: CGFloat, contentHeight: CGFloat = 1600, viewport: CGFloat = 600) -> ConversationScrollMetrics {
        ConversationScrollMetrics(content: CGRect(x: 0, y: top, width: 320, height: contentHeight), viewportHeight: viewport)
    }

    @Test func `initial long history follows the latest message`() {
        var state = ConversationScrollState()
        #expect(state.update(metrics(top: 0)) == true)
        #expect(state.update(metrics(top: -1000)) == false)
        #expect(!state.isAwayFromLatest)
    }

    @Test func `reading older messages stays paused across streaming and completion layouts`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000))
        #expect(state.update(metrics(top: -800)) == false)
        #expect(!state.followsLatest)
        #expect(state.isAwayFromLatest)
        #expect(state.update(metrics(top: -800, contentHeight: 1800)) == false)
        #expect(state.update(metrics(top: -800, contentHeight: 1760)) == false)
        #expect(state.isAwayFromLatest)
        state.resumeFollowing()
        #expect(state.update(metrics(top: -800, contentHeight: 1760)) == true)
        #expect(state.update(metrics(top: -1160, contentHeight: 1760)) == false)
        #expect(!state.isAwayFromLatest)
    }

    @Test func `stream growth and keyboard changes keep an anchored conversation following`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000))
        #expect(state.update(metrics(top: -1000, contentHeight: 1700)) == true)
        _ = state.update(metrics(top: -1100, contentHeight: 1700))
        #expect(state.update(metrics(top: -1100, contentHeight: 1700, viewport: 320)) == true)
        _ = state.update(metrics(top: -1380, contentHeight: 1700, viewport: 320))
        #expect(state.update(metrics(top: -1100, contentHeight: 1700)) == false)
        #expect(state.followsLatest)
    }

    @Test func `reaching the bottom manually resumes following`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000))
        _ = state.update(metrics(top: -800))
        _ = state.update(metrics(top: -1000))
        #expect(state.followsLatest)
        #expect(state.update(metrics(top: -1000, contentHeight: 1700)) == true)
    }

    @Test func `short content and incomplete geometry do not request a jump`() {
        var state = ConversationScrollState()
        #expect(state.update(ConversationScrollMetrics()) == false)
        #expect(state.update(metrics(top: 0, contentHeight: 300)) == false)
        #expect(!state.isAwayFromLatest)
        #expect(state.followsLatest)
    }

    @Test func `scrolling up during a growing reply pauses following`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000))
        #expect(state.update(metrics(top: -800, contentHeight: 1700)) == false)
        #expect(!state.followsLatest)
        #expect(state.isAwayFromLatest)
    }

    @Test func `keyboard resizing and streaming never jump during a user drag`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1000))
        #expect(state.update(metrics(top: -1000, viewport: 320), isInteracting: true) == false)
        #expect(state.update(metrics(top: -1000, contentHeight: 1700, viewport: 320), isInteracting: true) == false)
        #expect(state.followsLatest)
        #expect(state.update(metrics(top: -1000, contentHeight: 1700, viewport: 320)) == true)
    }

    @Test func `reading history during dismissal stays paused when the drag ends`() {
        var state = ConversationScrollState()
        _ = state.update(metrics(top: -1280, viewport: 320))
        _ = state.update(metrics(top: -1000), isInteracting: true)
        _ = state.update(metrics(top: -800), isInteracting: true)
        #expect(!state.followsLatest)
        #expect(state.update(metrics(top: -800)) == false)
    }

    #if os(macOS)
    @Test func `desktop updates with external geometry match the stored-geometry decisions`() {
        // Upward scrolling, growth, a jump, interaction and an animated correction.
        let steps: [(ConversationScrollMetrics, Bool, Bool, Bool)] = [
            (metrics(top: -1000), false, false, false), (metrics(top: -900), false, false, false),
            (metrics(top: -1000), false, false, true), (metrics(top: -900, contentHeight: 1700), false, true, false),
            (metrics(top: -1100, contentHeight: 1700), false, false, false), (metrics(top: -1000, contentHeight: 1700), true, false, false),
            (metrics(top: -1100, contentHeight: 1900), false, false, false), (metrics(top: -1300, contentHeight: 1900), false, false, false)
        ]
        var stored = ConversationScrollState(), external = ConversationScrollState()
        var previous: ConversationScrollMetrics?
        for (step, interacting, animating, jump) in steps {
            if jump { stored.resumeFollowing(); external.resumeFollowing() }
            let expected = stored.update(step, isInteracting: interacting, isAnimatingProgrammatically: animating)
            let actual = external.update(step, previous: &previous, isInteracting: interacting, isAnimatingProgrammatically: animating)
            #expect(actual == expected)
            #expect(external.followsLatest == stored.followsLatest)
            #expect(external.isAwayFromLatest == stored.isAwayFromLatest)
            #expect(external.jumpRequested == stored.jumpRequested)
            #expect(previous == step)
        }
        // Geometry alone leaves the view's state unchanged, so it is not re-rendered.
        var moved = external
        _ = moved.update(metrics(top: -1310, contentHeight: 1900), previous: &previous)
        #expect(moved == external)
    }
    #endif
}
