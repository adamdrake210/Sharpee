import Foundation

/// Splitting a sound or video on a layer in two (e.g. a voiceover), so its parts can be
/// deleted or moved on their own without touching the scenes under them.
extension ResolvedVideo {
    /// The two halves of `item` cut at `time` (a timeline time inside it), or nil if it can't be
    /// split there: only sounds and videos on layers (not ones locked to speech), and not
    /// within 0.05 s of an end.
    ///
    /// The first half keeps the item's ID, start and fade-in; the second gets a new ID, the end
    /// and the fade-out, and starts that much further into the file (`mediaOffset`), so
    /// together they play exactly as before. Both halves meet at the same place, attached to
    /// the speech there like any item.
    public func split(_ item: Item, at time: Double) -> (first: Item, second: Item)? {
        guard case .media = item.content, item.speechSync == nil,
              let range = itemTimes[item.id],
              time > range.start + 0.05, time < range.end - 0.05 else { return nil }
        // An item at a fixed time (e.g. music from 0:00) stays at fixed times.
        let cut: Anchor = if case .absolute = item.start { .absolute(time) } else { anchor(at: time) }
        var first = item, second = item
        second.id = ItemID()
        first.end = cut
        second.start = cut
        second.mediaOffset = (item.mediaOffset ?? 0) + (time - range.start)
        first.fadeOut = nil
        second.fadeIn = nil
        return (first, second)
    }
}
