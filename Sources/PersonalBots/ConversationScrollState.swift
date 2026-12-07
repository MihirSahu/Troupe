import Foundation

/// Content bounds in the scroll viewport's coordinate space. View lifetime in
/// a lazy stack is not evidence that its last row is visible on screen.
struct ConversationScrollMetrics: Equatable {
    var content: CGRect?
    var viewportHeight: CGFloat?
}

struct ConversationScrollState {
    private(set) var followsLatest = true
    private(set) var isAwayFromLatest = false
    private(set) var jumpRequested = false
    private var previous: ConversationScrollMetrics?

    /// Returns whether the view should keep the bottom anchored after a layout
    /// change. Growing replies and keyboard resizing preserve following intent;
    /// scrolling upward pauses it until the bottom is reached or requested.
    mutating func update(_ metrics: ConversationScrollMetrics, isInteracting: Bool = false, scrollOnViewportChange: Bool = true,
                         isAnimatingProgrammatically: Bool = false) -> Bool {
        guard let content = metrics.content, let height = metrics.viewportHeight,
              height > 0, content.height > 0 else { return false }
        let contentChanged = previous?.content?.size != content.size
        let viewportChanged = previous?.viewportHeight != height
        if isInteracting { cancelJump() }
        isAwayFromLatest = content.maxY > height + 2
        if !isAwayFromLatest {
            followsLatest = true
            jumpRequested = false
        } else if !isAnimatingProgrammatically, let old = previous, let oldContent = old.content,
                  let oldHeight = old.viewportHeight,
                  abs(oldHeight - height) < 0.5,
                  abs(oldContent.width - content.width) < 0.5,
                  content.minY > oldContent.minY + 0.5,
                  (!jumpRequested || !contentChanged) {
            // Older systems lack scroll phases. With unchanged layout, upward
            // movement still establishes a user's interruption. A pending jump
            // only protects offset changes caused by content remeasurement.
            pauseFollowing()
        }
        previous = metrics
        // Never move the scroll view under a user's finger, including while
        // keyboard dismissal changes the viewport or a reply keeps growing.
        // A growing desktop composer changes the visible area, not the reply.
        // Keep the offset until actual content grows or the user asks to jump.
        return !isInteracting && followsLatest && isAwayFromLatest
            && (jumpRequested || scrollOnViewportChange || contentChanged)
            && (!isAnimatingProgrammatically || contentChanged || viewportChanged)
    }

    mutating func resumeFollowing() { followsLatest = true; jumpRequested = true }
    mutating func cancelJump() {
        if jumpRequested { followsLatest = false }
        jumpRequested = false
    }
    mutating func pauseFollowing() { followsLatest = false; jumpRequested = false }
}

#if os(macOS)
extension ConversationScrollState: Equatable { }

extension ConversationScrollState {
    /// Same decision as `update`, with the last metrics kept in caller-owned
    /// storage. The desktop transcript stores them outside view state, so a
    /// geometry change re-renders the conversation only when following changes.
    mutating func update(_ metrics: ConversationScrollMetrics, previous stored: inout ConversationScrollMetrics?,
                         isInteracting: Bool = false, isAnimatingProgrammatically: Bool = false) -> Bool {
        previous = stored
        defer { stored = previous; previous = nil }
        return update(metrics, isInteracting: isInteracting, isAnimatingProgrammatically: isAnimatingProgrammatically)
    }
}
#endif
