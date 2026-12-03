import Foundation

extension Video {
    /// An exact copy of this video under a new name, to try a different edit and compare
    /// (Duplicate Video, the AI's `duplicate_video`). Scenes, layers and items get new IDs so
    /// the two are edited independently; the recordings and their transcripts are shared, so
    /// words, anchors and locks to takes work the same in both.
    public func duplicated(name: String) -> Video {
        var copy = self
        copy.id = VideoID()
        copy.name = name
        for i in copy.spine.indices { copy.spine[i].id = SegmentID() }
        for i in copy.markers.indices { copy.markers[i].id = MarkerID() }
        // Items of one combo stay together, in a new combo of their own.
        var groups: [GroupID: GroupID] = [:]
        for l in copy.layers.indices {
            let old = copy.layers[l].id
            copy.layers[l].id = LayerID()
            if transcriptLayer == old { copy.transcriptLayer = copy.layers[l].id }
            for i in copy.layers[l].items.indices {
                copy.layers[l].items[i].id = ItemID()
                if let g = copy.layers[l].items[i].groupID {
                    let new = groups[g] ?? GroupID()
                    groups[g] = new
                    copy.layers[l].items[i].groupID = new
                }
            }
        }
        return copy
    }

    /// The speech comes from a voiceover: the transcript shows a sound layer's words, or a
    /// recorded sound plays on a layer free of any take (not a take's camera or computer
    /// sound). Then the scenes' own pauses aren't the pauses heard, and shortening them would
    /// cut footage under the voiceover and push it out of sync.
    public func hasVoiceover(in project: Project) -> Bool {
        !voiceoverLayers(in: project).isEmpty
    }

    /// The layers the speech is heard from when it's a voiceover: the one the transcript shows
    /// (`transcriptLayer`), or else every sound layer with a recording made in the app on it.
    public func voiceoverLayers(in project: Project) -> [LayerID] {
        if let transcriptLayer { return [transcriptLayer] }
        return layers.filter { layer in
            layer.kind == .sound && layer.items.contains { item in
                guard case .media(let id, _) = item.content, item.speechSync == nil,
                      let source = project.source(id), source.kind == .audio,
                      case .recorded = source.location else { return false }
                return true
            }
        }.map(\.id)
    }
}
