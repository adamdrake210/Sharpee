import AppKit
import EditorCore

/// Drawing for `TimelineView`. Everything is drawn with AppKit (`NSBezierPath`, string
/// drawing) in the view's flipped coordinates (y = 0 at the top). Theme colours are dynamic
/// `NSColor`s; `performAsCurrentDrawingAppearance` makes them resolve to the light or dark
/// value for this view while we draw.
extension TimelineView {
    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawTimeline()
        }
    }

    private func drawTimeline() {
        let m = metrics
        let rows = rowRects()
        let lanes = NSRect(x: lanesX, y: m.rulerHeight, width: lanesWidth, height: max(0, bounds.height - m.rulerHeight))

        Theme.contentBackground.setFill()
        bounds.fill()

        // Lanes: clip so nothing spills into the headers or the ruler.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: lanes).addClip()
        drawLanes(rows: rows)
        drawPastTheEnd(lanes: lanes)
        drawPendingDrop(rows: rows)
        NSGraphicsContext.restoreGraphicsState()

        drawRuler()
        drawRowHeaders(rows: rows)
    }

    /// Shades whatever runs on past the end of the video (e.g. the end of a long voiceover):
    /// it isn't played or exported, but it's shown so it can be trimmed or moved.
    private func drawPastTheEnd(lanes: NSRect) {
        guard data.duration > data.videoEnd + 0.01 else { return }
        let x0 = max(lanes.minX, x(for: data.videoEnd))
        guard x0 < lanes.maxX else { return }
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSRect(x: x0, y: lanes.minY, width: lanes.maxX - x0, height: lanes.height).fill(using: .sourceOver)
        NSColor.white.withAlphaComponent(0.6).setFill()
        NSRect(x: x0, y: lanes.minY, width: 1, height: lanes.height).fill()
        let label = NSAttributedString(string: "End of video", attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        if lanes.maxX - x0 > label.size().width + 10 { label.draw(at: NSPoint(x: x0 + 5, y: lanes.minY + 3)) }
    }

    // MARK: - Lanes

    private func drawLanes(rows: [NSRect]) {
        let selectedIDs = session.selectedItemIDs
        let selectedID: ItemID? = { if case .item(let id) = session.selection { id } else { nil } }()
        let selectedGroup = selectedID.flatMap { id in data.rows.lazy.flatMap(\.clips).first { $0.item.id == id }?.item.groupID }

        for (row, rect) in zip(data.rows, rows) where rect.maxY > metrics.rulerHeight && rect.minY < bounds.maxY {
            if row.kind == .scene {
                Theme.spineTrack.setFill()
                rect.fill()
                drawSpine(in: rect)
                drawSelectedScenes(in: rect)
            } else if let kind = row.layerKind {
                let colors = Theme.layer(kind)
                // An item being resized or moved draws at its new place.
                // (Only copied when something is being dragged, not on every redraw.)
                let clips = fadePreview == nil && itemPreviews.isEmpty ? row.clips : row.clips.map { c -> TimelineData.Clip in
                    if let f = fadePreview, f.id == c.item.id {
                        return TimelineData.Clip(item: f, time: c.time, label: c.label, speechLocked: c.speechLocked,
                                                 anchoredToWord: c.anchoredToWord, filePosition: c.filePosition)
                    }
                    guard let r = itemPreviews[c.item.id] else { return c }
                    var item = c.item
                    item.mediaOffset = r.mediaOffset
                    return TimelineData.Clip(item: item, time: r.time, label: c.label,
                                             speechLocked: c.speechLocked, anchoredToWord: c.anchoredToWord)
                }
                // Sound and music rows are taller and show each clip's waveform.
                let showWave: Bool = { if case .audio = row.kind { true } else { false } }()
                for clip in clips where isVisible(clip.time) && !selectedIDs.contains(clip.item.id) {
                    let sibling = selectedGroup != nil && clip.item.groupID == selectedGroup
                    drawClip(clip, in: rect, colors: colors, selected: false, sibling: sibling, waveform: showWave)
                }
                // The selected clips last, so their rings sit above their neighbours.
                for clip in clips where isVisible(clip.time) && selectedIDs.contains(clip.item.id) {
                    drawClip(clip, in: rect, colors: colors, selected: true, sibling: false, waveform: showWave)
                }
            }
            // Row divider.
            Theme.separatorSubtle.setFill()
            NSRect(x: lanesX, y: rect.maxY - 1, width: lanesWidth, height: 1).fill()
        }

        drawAnchorLine(rows: rows, selectedID: selectedID)
    }

    private func isVisible(_ t: TimeRange) -> Bool {
        t.end >= viewport.visibleStart - 0.001 && t.start <= viewport.visibleEnd
    }

    /// A layer clip: radius 4, inset 3 pt top and bottom, 1 pt border, 11 pt label.
    private func drawClip(_ clip: TimelineData.Clip, in row: NSRect, colors: Theme.LayerColors,
                          selected: Bool, sibling: Bool, waveform: Bool = false) {
        let x0 = x(for: clip.time.start)
        let x1 = max(x(for: clip.time.end), x0 + 4)
        var r = NSRect(x: x0, y: row.minY + 3, width: x1 - x0, height: row.height - 6)
        if selected { r = r.insetBy(dx: 0, dy: -1) }     // the mockup's selected clip is 1 pt taller
        let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)

        if selected {
            colors.stroke.setFill()
            path.fill()
            // 2 pt selection ring, just outside the clip.
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -1, dy: -1), xRadius: 5, yRadius: 5)
            ring.lineWidth = 2
            Theme.accentSelectionRing.setStroke()
            ring.stroke()
            // 3 pt trim grips on both edges.
            colors.onSolid.withAlphaComponent(0.6).setFill()
            if r.width > 14 {
                NSBezierPath(roundedRect: NSRect(x: r.minX + 1, y: r.minY + 3, width: 3, height: r.height - 6), xRadius: 1.5, yRadius: 1.5).fill()
                NSBezierPath(roundedRect: NSRect(x: r.maxX - 4, y: r.minY + 3, width: 3, height: r.height - 6), xRadius: 1.5, yRadius: 1.5).fill()
            }
        } else {
            colors.fill.setFill()
            path.fill()
            let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            border.lineWidth = 1
            colors.stroke.setStroke()
            border.stroke()
        }
        if sibling {
            // Combo siblings of the selected item: a 1 pt accent ring.
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -0.5, dy: -0.5), xRadius: 4.5, yRadius: 4.5)
            ring.lineWidth = 1
            Theme.accentSelectionRing.setStroke()
            ring.stroke()
        }

        // The label sits at the top of a waveform clip, centred otherwise.
        let labelBand: CGFloat = 16
        if waveform {
            let wave = NSRect(x: r.minX, y: r.minY + labelBand, width: r.width, height: r.height - labelBand - 2)
            drawItemWaveform(clip, in: wave, color: selected ? colors.onSolid.withAlphaComponent(0.75) : colors.stroke)
            if selected, r.width >= 30, clip.item.speechSync == nil { drawFades(clip, clip: r, row: row, color: colors.onSolid) }
        }

        // Label, kept in view when the clip starts off the left edge.
        guard r.width > 12 else { return }
        let labelMidY = waveform ? r.minY + labelBand / 2 + 1 : r.midY
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r.insetBy(dx: selected ? 4 : 1, dy: 0)).addClip()
        var tx = max(r.minX, lanesX) + (selected ? 8 : 7)
        let textColor = selected ? colors.onSolid : Theme.label
        // Link icon for speech-locked media, and for the selected item when anchored to a word.
        if clip.speechLocked || (selected && clip.anchoredToWord) {
            let iconColor = selected ? colors.onSolid : colors.stroke
            if let icon = Self.linkIcon(color: iconColor) {
                let s = icon.size
                icon.draw(in: NSRect(x: tx, y: labelMidY - s.height / 2, width: s.width, height: s.height))
                tx += s.width + 4
            }
        }
        let font = NSFont.systemFont(ofSize: metrics.layerRow > 24 ? 12 : 11, weight: selected ? .semibold : .regular)
        drawText(clip.label, x: tx, midY: labelMidY, font: font, color: textColor)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A selected sound's fades: a line from each bottom corner up to its round handle.
    private func drawFades(_ clip: TimelineData.Clip, clip r: NSRect, row: NSRect, color: NSColor) {
        let (a, b) = fadeHandles(clip, row: row)
        let lines = NSBezierPath()
        lines.lineWidth = 1.5
        if a.x > r.minX + 5.5 { lines.move(to: NSPoint(x: r.minX + 1, y: r.maxY - 2)); lines.line(to: a) }
        if b.x < r.maxX - 5.5 { lines.move(to: NSPoint(x: r.maxX - 1, y: r.maxY - 2)); lines.line(to: b) }
        color.setStroke()
        lines.stroke()
        for h in [a, b] {
            let dot = NSBezierPath(ovalIn: NSRect(x: h.x - 4, y: h.y - 4, width: 8, height: 8))
            color.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.35).setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }
    }

    /// The loudness of a sound or music clip's file, as bars like the scene's waveform. The
    /// clip plays its file from `mediaOffset`, so the bars start there too. Bars are quieter
    /// (shorter) where the clip's volume is turned down, and flat when it's muted.
    private func drawItemWaveform(_ clip: TimelineData.Clip, in rect: NSRect, color: NSColor) {
        guard case .media(let id, _) = clip.item.content, rect.height > 4,
              let waveform = session.waveforms[id] else { return }
        let fileLength = session.project.source(id)?.duration ?? .infinity
        let offset = clip.filePosition ?? clip.item.mediaOffset ?? 0
        let volume = min(1, clip.item.volume ?? 1)
        // Fades and turning down under speech shape the bars too, as they'll be heard.
        let playing = TimeRange(clip.time.start, min(clip.time.end, clip.time.start + fileLength - offset))
        let shaped = AudioEnvelope.varies(clip.item)
        let step: CGFloat = 2
        let secondsPerBar = Double(step / pixelsPerSecond)
        let left = max(rect.minX, lanesX), right = min(rect.maxX, bounds.maxX)
        guard right > left else { return }
        let bars = NSBezierPath()
        // Bars sit on a fixed grid in timeline time, so they don't shimmer while panning.
        var t = (time(for: left) / secondsPerBar).rounded(.down) * secondsPerBar
        while x(for: t) <= right {
            defer { t += secondsPerBar }
            let fileTime = offset + (t - clip.time.start)
            guard t >= clip.time.start, fileTime < fileLength else { continue }
            let envelope = shaped ? AudioEnvelope.gain(at: t, span: playing, item: clip.item, speech: data.talking) : 1
            let level = volume == 0 ? 0 : (0.04 + 0.96 * waveform.level(from: fileTime, to: fileTime + secondsPerBar))
                * (0.3 + 0.7 * volume) * envelope
            let h = max(1, (rect.height - 2) * CGFloat(min(level, 1)))
            bars.appendRect(NSRect(x: x(for: t).rounded(), y: rect.midY - h / 2, width: 1, height: h))   // (one shape, not one object per bar)
        }
        color.setFill()
        bars.fill()
    }

    /// SF Symbol "link", tinted.
    private static func linkIcon(color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: "link", accessibilityDescription: "Anchored")?
            .withSymbolConfiguration(config)
    }

    // MARK: - Spine

    /// A ring around each scene picked with ⇧-click (to copy or save as a combo with items).
    private func drawSelectedScenes(in row: NSRect) {
        for id in session.selectedSceneIDs {
            guard let i = session.video.spine.firstIndex(where: { $0.id == id }) else { continue }
            let time = session.resolved.sceneTime(of: i)
            guard isVisible(time) else { continue }
            let x0 = x(for: time.start) + 3, x1 = x(for: time.end) - 3
            guard x1 - x0 > 1 else { continue }
            let r = NSRect(x: x0, y: row.minY + 3, width: x1 - x0, height: row.height - 6)
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -1, dy: -1), xRadius: 6, yRadius: 6)
            ring.lineWidth = 2
            Theme.accentSelectionRing.setStroke()
            ring.stroke()
        }
    }

    private func drawSpine(in row: NSRect) {
        let m = metrics
        let top = row.minY + 3, height = row.height - 6

        for run in data.runs where isVisible(run.time) {
            // 3 pt in from each end, so scenes are separated by a clear 6 pt gap (EDIT-007).
            // Two takes joined into one scene touch, with just their borders between them.
            let x0 = x(for: run.time.start) + (run.joinsPrevious ? 0 : 3)
            let x1 = x(for: run.time.end) - (run.joinsNext ? 0 : 3)
            guard x1 - x0 > 1 else { continue }
            let r = NSRect(x: x0, y: top, width: x1 - x0, height: height)
            let shape = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            Theme.clipBackground.setFill()
            shape.fill()

            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let film = NSRect(x: r.minX, y: r.minY + m.clipLabelHeight, width: r.width,
                              height: r.height - m.clipLabelHeight - m.wordsHeight - m.waveformHeight)
            if run.isBlank {
                NSColor.black.setFill()
                film.fill()
            } else {
                drawFilmstrip(run, in: film, runStart: x0)
                drawSpeeds(over: film, run: run)
            }
            Theme.spineTrack.setFill()
            NSRect(x: r.minX, y: film.maxY, width: r.width, height: m.wordsHeight + m.waveformHeight).fill()
            if !run.isBlank && session.project.source(run.source)?.kind != .image {   // blank scenes and images are silent
                let wave = NSRect(x: r.minX, y: film.maxY + m.wordsHeight, width: r.width, height: m.waveformHeight)
                drawWaveform(run, in: wave)
                drawVolumes(over: wave, run: run)
            }
            // Label strip: file name (semibold) + "Recording N".
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            // The label stays in view when the run starts off screen, and steps around zoom
            // markers (which share the top strip) so they never overlap.
            // (Clear of the "Insert scene" button at the scene's start: centred on a cut, or
            // just inside the start of the video.)
            var labelX = max(r.minX, lanesX) + (run.time.start > 0 ? 12 : r.minX >= lanesX - 1 ? Self.insertButtonSize + 8 : 7)
            var labelEnd = r.maxX
            for z in data.zooms where z.time.overlaps(run.time) {
                let zx0 = x(for: z.time.start), zx1 = x(for: z.time.end)
                if zx0 - 4 <= labelX && labelX < zx1 { labelX = zx1 + 6 }
            }
            for z in data.zooms where z.time.overlaps(run.time) && x(for: z.time.start) > labelX {
                labelEnd = min(labelEnd, x(for: z.time.start) - 4)
            }
            let midY = r.minY + m.clipLabelHeight / 2 + 0.5
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: labelX, y: r.minY, width: max(0, labelEnd - labelX), height: m.clipLabelHeight)).addClip()
            let w = drawText(run.name, x: labelX, midY: midY, font: font, color: Theme.label)
            if run.recordingNumber > 0 {
                drawText("Recording \(run.recordingNumber)", x: labelX + w + 6, midY: midY,
                         font: .systemFont(ofSize: 11), color: Theme.secondaryLabel)
            }
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.restoreGraphicsState()

            let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
            Theme.clipBorder.setStroke()
            border.lineWidth = 1
            border.stroke()
        }

        // The strip of words, and each pause's length, between the filmstrip and the waveform.
        let wordsY = top + height - metrics.waveformHeight - metrics.wordsHeight
        let visibleGaps = data.gaps.filter(isVisible)
        let gapRects = visibleGaps.map {
            NSRect(x: x(for: $0.start), y: wordsY, width: x(for: $0.end) - x(for: $0.start),
                   height: metrics.wordsHeight + metrics.waveformHeight)
        }
        // Words never run into a pause's label.
        drawWords(y: wordsY, avoiding: zip(gapRects, visibleGaps).compactMap {
            gapLabelRect($1.duration, in: $0)
        })

        // Selected words, gap or range: highlight that span.
        if let span = session.selectedWordSpan ?? session.selectedGapSpan ?? session.selectedRange, isVisible(span) {
            Theme.accentFill.setFill()
            NSRect(x: x(for: span.start), y: row.minY, width: max(2, x(for: span.end) - x(for: span.start)), height: row.height - 1).fill()
            if session.selectedRange != nil {
                // A range gets edges too, so a thin one is easy to see.
                Theme.accentSelectionRing.setFill()
                NSRect(x: x(for: span.start) - 0.5, y: row.minY, width: 1.5, height: row.height - 1).fill()
                NSRect(x: x(for: span.end) - 1, y: row.minY, width: 1.5, height: row.height - 1).fill()
            }
        }

        for (r, gap) in zip(gapRects, visibleGaps) {
            drawGap(r)
            drawGapLabel(gap.duration, in: r)
        }
        if let trim = trimPreview, isVisible(trim.removed) {
            // Dragging a clip edge: shade what will be trimmed away (or added back).
            (trim.adding ? Theme.accentFill : Theme.cutMarker.withAlphaComponent(0.25)).setFill()
            NSRect(x: x(for: trim.removed.start), y: top, width: x(for: trim.removed.end) - x(for: trim.removed.start),
                   height: height).fill()
            Theme.cutMarker.setFill()
            NSRect(x: x(for: trim.edge) - 1, y: row.minY, width: 2, height: row.height - 1).fill()
        }
        for zoom in data.zooms where isVisible(zoom.time) {
            drawZoomMarker(zoom.amount, x0: x(for: zoom.time.start) + 2, x1: x(for: zoom.time.end) - 2, top: top + 1)
        }
        Theme.cutMarker.setFill()
        for cut in data.cuts where isVisible(TimeRange(cut, cut)) {
            drawCutMarker(at: x(for: cut).rounded(), row: row)
        }
        drawTransitionButtons(in: row)
    }

    /// Sped-up, slowed and frozen stretches: a tinted band along the bottom of the picture
    /// with "2×" or "Freeze 2.0 s".
    private func drawSpeeds(over film: NSRect, run: TimelineData.SpineRun) {
        for s in data.speeds where s.time.overlaps(run.time) {
            let x0 = max(film.minX, x(for: s.time.start)), x1 = min(film.maxX, x(for: s.time.end))
            guard x1 > x0 else { continue }
            let band = NSRect(x: x0, y: film.maxY - 16, width: x1 - x0, height: 16)
            Theme.accent.withAlphaComponent(0.75).setFill()
            band.fill(using: .sourceOver)
            let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            let size = (s.label as NSString).size(withAttributes: [.font: font])
            if size.width + 8 < band.width {
                drawText(s.label, x: max(band.minX, x(for: s.time.start)) + 4, midY: band.midY, font: font, color: .white)
            }
        }
    }

    /// Quieter or muted stretches (AUD-001): the waveform is dimmed there, with the level.
    private func drawVolumes(over wave: NSRect, run: TimelineData.SpineRun) {
        for v in data.volumes where v.time.overlaps(run.time) {
            let x0 = max(wave.minX, x(for: v.time.start)), x1 = min(wave.maxX, x(for: v.time.end))
            guard x1 > x0 else { continue }
            let band = NSRect(x: x0, y: wave.minY, width: x1 - x0, height: wave.height)
            // Quieter: dimmed (muted the most). Louder: tinted with the accent colour.
            (v.level > 1 ? Theme.accent.withAlphaComponent(0.25)
                         : NSColor.black.withAlphaComponent(v.level == 0 ? 0.55 : 0.35 * (1 - v.level) + 0.1)).setFill()
            band.fill(using: .sourceOver)
            (v.level > 1 ? Theme.accent : Theme.cutMarker).setFill()
            NSRect(x: x0, y: band.minY, width: x1 - x0, height: 1.5).fill()
            if x1 - x0 > 46 {
                let text = v.level == 0 ? "Muted" : "\(Int((v.level * 100).rounded()))%"
                drawText(text, x: x0 + 4, midY: band.midY, font: .systemFont(ofSize: 10, weight: .semibold), color: .white)
            }
        }
    }

    /// Source time at a timeline time inside a run (nil in no segment).
    private func sourceTime(at t: Double, in run: TimelineData.SpineRun) -> Double? {
        guard let seg = run.segments.first(where: { $0.timeline.contains(t) }) ?? run.segments.last.flatMap({
            t >= $0.timeline.start && t <= $0.timeline.end ? $0 : nil
        }) else { return nil }
        return seg.sourceTime(forTimeline: t)
    }

    /// A row of 16:9 frames from the recording. Tiles are laid out from the start of the run
    /// so they don't crawl when panning; each shows the frame at its middle (on a grid that
    /// depends on the zoom, see `ThumbnailCache`). Tiles whose frame isn't ready yet show a
    /// quiet placeholder.
    private func drawFilmstrip(_ run: TimelineData.SpineRun, in rect: NSRect, runStart: CGFloat) {
        guard rect.height > 4 else { return }
        let frameWidth = (rect.height * 16 / 9).rounded()
        let first = max(0, Int(((max(rect.minX, lanesX) - runStart) / frameWidth).rounded(.down)))
        let last = Int(((min(rect.maxX, bounds.maxX) - runStart) / frameWidth).rounded(.up))
        guard last >= first else { return }
        let url = mediaURL(run.source)
        let quantum = ThumbnailCache.quantum(forTileSeconds: Double(frameWidth / pixelsPerSecond))
        thumbnails.frameHeight = (rect.height * (window?.backingScaleFactor ?? 2)).rounded()
        let tile = Theme.secondaryLabel.withAlphaComponent(0.13)
        let divider = Theme.clipBorder
        for i in first...last {
            let f = NSRect(x: runStart + CGFloat(i) * frameWidth, y: rect.minY, width: frameWidth, height: rect.height)
            let image: NSImage? = url.flatMap { url in
                sourceTime(at: time(for: f.midX), in: run).flatMap {
                    thumbnails.image(source: run.source, url: url, time: $0, quantum: quantum)
                }
            }
            if let image {
                drawAspectFill(image, in: f)
            } else {
                tile.setFill()
                f.fill()
            }
            divider.setFill()
            NSRect(x: f.maxX - 1, y: f.minY, width: 1, height: f.height).fill()
        }
    }

    /// Draws an image filling the rect, cropping the overflow (portrait clips show their middle).
    private func drawAspectFill(_ image: NSImage, in rect: NSRect) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = max(rect.width / size.width, rect.height / size.height)
        let crop = NSSize(width: rect.width / scale, height: rect.height / scale)
        let from = NSRect(x: (size.width - crop.width) / 2, y: (size.height - crop.height) / 2,
                          width: crop.width, height: crop.height)
        image.draw(in: rect, from: from, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The recording's real loudness as bars (1 pt wide every 2 pt), each showing the loudest
    /// moment it covers. Until the waveform is measured, a made-up stable one stands in.
    private func drawWaveform(_ run: TimelineData.SpineRun, in rect: NSRect) {
        let step: CGFloat = 2
        let bars = NSBezierPath()
        let waveform = session.waveforms[run.source]
        let words = data.speech[run.source]
        let seed = Self.seed(run.source)
        let secondsPerBar = Double(step / pixelsPerSecond)
        let left = max(rect.minX, lanesX), right = min(rect.maxX, bounds.maxX)
        guard right > left else { return }
        // Bars sit on a fixed grid in timeline time, so they don't shimmer while panning.
        var t = (time(for: left) / secondsPerBar).rounded(.down) * secondsPerBar
        var segIndex = 0
        while true {
            let bx = x(for: t)
            if bx > right { break }
            defer { t += secondsPerBar }
            while segIndex < run.segments.count - 1 && run.segments[segIndex].timeline.end <= t { segIndex += 1 }
            let seg = run.segments[segIndex]
            guard seg.timeline.contains(t) || (segIndex == run.segments.count - 1 && t < run.time.end) else { continue }
            // A freeze frame is silent.
            if seg.segment.hold != nil { continue }
            let sourceTime = seg.sourceTime(forTimeline: t)
            let level: Double
            if let waveform {
                // One bar covers more of the recording when it's sped up.
                level = 0.04 + 0.96 * waveform.level(from: sourceTime, to: sourceTime + secondsPerBar * seg.segment.rate)
            } else if let words {
                let loud = Self.speechLevel(at: sourceTime, words: words)
                level = 0.08 + loud * (0.35 + 0.6 * Self.noise(sourceTime, seed: seed)) + 0.06 * Self.noise(sourceTime * 3.1, seed: seed &+ 7)
            } else {
                level = 0.2 + 0.45 * Self.noise(sourceTime, seed: seed)   // not measured yet
            }
            let h = max(1, (rect.height - 4) * CGFloat(min(level, 1)))
            bars.appendRect(NSRect(x: bx.rounded(), y: rect.midY - h / 2, width: 1, height: h))
        }
        Theme.waveform.setFill()
        bars.fill()
    }

    /// 1 inside a word, fading to 0 within 60 ms outside it.
    private static func speechLevel(at t: Double, words: [TimeRange]) -> Double {
        // Binary search for the last word starting at or before t.
        var lo = 0, hi = words.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if words[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        var distance = Double.infinity
        if found >= 0 { distance = words[found].end > t ? 0 : t - words[found].end }
        if found + 1 < words.count { distance = min(distance, words[found + 1].start - t) }
        return max(0, 1 - distance / 0.06)
    }

    /// Smooth pseudo-random value in 0…1 for a time (20 values per second, interpolated).
    private static func noise(_ t: Double, seed: UInt64) -> Double {
        let p = t * 20
        let i = Int64(p.rounded(.down))
        let f = p - Double(i)
        func h(_ n: Int64) -> Double {
            var z = UInt64(bitPattern: n) &+ seed &* 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z % 10_000) / 10_000
        }
        return h(i) * (1 - f) + h(i + 1) * f
    }

    /// A per-recording seed from the ID's bytes (stable, unlike `hashValue`).
    private static func seed(_ source: SourceID) -> UInt64 {
        withUnsafeBytes(of: source.uuid.uuid) { $0.loadUnaligned(as: UInt64.self) }
    }

    /// Gap region: 135° hatching (2 pt on, 4 pt off) with 1 pt edges.
    /// Spoken words in a strip, starting at each word's start. A word that would run into the
    /// previous one is skipped, so zoomed out you see every few words, zoomed in all of them.
    private func drawWords(y: CGFloat, avoiding labels: [NSRect]) {
        let font = NSFont.systemFont(ofSize: metrics.wordsHeight > 15 ? 11 : 10)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.secondaryLabel]
        let left = time(for: lanesX), right = time(for: bounds.maxX)
        var lastEnd = -CGFloat.infinity
        // Binary search for the first visible word.
        var lo = 0, hi = data.words.count
        while lo < hi { let mid = (lo + hi) / 2; if data.words[mid].time.end < left { lo = mid + 1 } else { hi = mid } }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: lanesX, y: y, width: bounds.maxX - lanesX, height: metrics.wordsHeight)).addClip()
        for i in lo..<data.words.count {
            let w = data.words[i]
            if w.time.start > right { break }
            let wx = max(x(for: w.time.start), lanesX) + 2
            guard wx >= lastEnd + 4 else { continue }
            let text = w.text as NSString
            let size = text.size(withAttributes: attrs)
            if labels.contains(where: { $0.minX - 3 < wx + size.width && wx < $0.maxX + 3 }) { continue }
            // Fit within the word's own span when possible; otherwise let it run on until the
            // next word that gets drawn (skipped words make room).
            text.draw(at: NSPoint(x: wx, y: y + (metrics.wordsHeight - size.height) / 2), withAttributes: attrs)
            lastEnd = wx + size.width
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static let gapLabelAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: Theme.label]

    /// Where a pause's "1.2s" label goes (nil when the pause is too narrow for it).
    private func gapLabelRect(_ seconds: Double, in r: NSRect) -> NSRect? {
        let size = (String(format: "%.1fs", seconds) as NSString).size(withAttributes: Self.gapLabelAttrs)
        guard r.width >= size.width + 8 else { return nil }
        return NSRect(x: r.midX - size.width / 2 - 4, y: r.minY + (metrics.wordsHeight - 13) / 2,
                      width: size.width + 8, height: 13)
    }

    /// "1.2s" in the middle of a pause, when it fits.
    private func drawGapLabel(_ seconds: Double, in r: NSRect) {
        let label = String(format: "%.1fs", seconds) as NSString
        let attrs = Self.gapLabelAttrs
        let size = label.size(withAttributes: attrs)
        guard let pill = gapLabelRect(seconds, in: r) else { return }
        Theme.controlBackground.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6.5, yRadius: 6.5).fill()
        label.draw(at: NSPoint(x: pill.minX + 4, y: pill.midY - size.height / 2), withAttributes: attrs)
    }

    private func drawGap(_ r: NSRect) {
        guard r.width > 0.5 else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r).addClip()
        let stripes = NSBezierPath()
        stripes.lineWidth = 2
        let period: CGFloat = 6 * 1.4142   // 6 pt measured across the stripes
        var sx = r.minX - r.height
        while sx < r.maxX {
            stripes.move(to: NSPoint(x: sx, y: r.maxY))
            stripes.line(to: NSPoint(x: sx + r.height, y: r.minY))
            sx += period
        }
        Theme.gapHatch.setStroke()
        stripes.stroke()
        Theme.gapHatch.setFill()
        NSRect(x: r.minX, y: r.minY, width: 1, height: r.height).fill()
        NSRect(x: r.maxX - 1, y: r.minY, width: 1, height: r.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Zoom marker: a 12–14 pt bar at the top of the spine, "Z 111%".
    private func drawZoomMarker(_ amount: Double, x0: CGFloat, x1: CGFloat, top: CGFloat) {
        guard x1 - x0 > 2 else { return }
        let r = NSRect(x: x0, y: top, width: x1 - x0, height: metrics.zoomMarkerHeight)
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        Theme.zoomMarkerFill.setFill()
        path.fill()
        Theme.zoomMarker.setStroke()
        path.lineWidth = 1
        path.stroke()
        let text = "Z \(Int((amount * 100).rounded()))%"
        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        guard size.width + 6 < r.width else { return }
        let visible = r.intersection(NSRect(x: lanesX, y: r.minY, width: lanesWidth, height: r.height))
        drawText(text, x: visible.midX - size.width / 2, midY: r.midY, font: font, color: Theme.label)
    }

    /// Cut marker: a 2 pt line through the spine with an 8×8 tab at the top (rounded at the
    /// bottom). The fill colour is set by the caller.
    private func drawCutMarker(at cx: CGFloat, row: NSRect) {
        NSRect(x: cx - 1, y: row.minY, width: 2, height: row.height - 1).fill()
        let tab = NSRect(x: cx - 4, y: row.minY, width: 8, height: 8)
        NSBezierPath(roundedRect: tab, xRadius: 4, yRadius: 4).fill()
        NSRect(x: tab.minX, y: tab.minY, width: 8, height: 4).fill()
    }

    // MARK: - Anchor line

    /// When a layer item is selected: a 1.5 pt dashed line in its layer colour from its start
    /// to the spine, ending in a 7 pt dot.
    private func drawAnchorLine(rows: [NSRect], selectedID: ItemID?) {
        guard let selectedID,
              let rowIndex = data.rows.firstIndex(where: { $0.clips.contains { $0.item.id == selectedID } }),
              let clip = data.rows[rowIndex].clips.first(where: { $0.item.id == selectedID }),
              let kind = data.rows[rowIndex].layerKind else { return }
        let spine = rows[data.sceneRowIndex]
        let itemRow = rows[rowIndex]
        let ax = x(for: clip.time.start).rounded() + 0.25
        let above = itemRow.minY < spine.minY
        let from = above ? itemRow.maxY - 2 : itemRow.minY + 2
        let to = above ? spine.minY : spine.maxY - 1
        let color = Theme.layer(kind).stroke

        let line = NSBezierPath()
        line.move(to: NSPoint(x: ax, y: from))
        line.line(to: NSPoint(x: ax, y: to))
        line.lineWidth = 1.5
        line.setLineDash([3, 2], count: 2, phase: 0)
        color.setStroke()
        line.stroke()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: ax - 3.5, y: to - 3.5, width: 7, height: 7)).fill()
    }

    // MARK: - Ruler

    /// Mono 10 pt labels; the tick spacing adapts so labels are at least ~120 pt apart
    /// (the mockup: every 5 s at 40 s across).
    private func drawRuler() {
        let m = metrics
        let ruler = NSRect(x: lanesX, y: 0, width: lanesWidth, height: m.rulerHeight)
        Theme.contentBackground.setFill()
        ruler.fill()
        Theme.separatorSubtle.setFill()
        NSRect(x: lanesX, y: ruler.maxY - 1, width: lanesWidth, height: 1).fill()

        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { CGFloat($0) * pixelsPerSecond >= 120 } ?? 3600
        let minor = step / 5
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: ruler).addClip()
        // Minor ticks: short marks at the bottom.
        Theme.separator.setFill()
        var t = (viewport.visibleStart / minor).rounded(.down) * minor
        while t <= viewport.visibleEnd {
            NSRect(x: x(for: t).rounded(), y: ruler.maxY - 5, width: 1, height: 4).fill()
            t += minor
        }
        // Major ticks: full-height line and a label.
        t = (viewport.visibleStart / step).rounded(.down) * step
        while t <= viewport.visibleEnd {
            let tx = x(for: t).rounded()
            Theme.separator.setFill()
            NSRect(x: tx, y: 0, width: 1, height: ruler.height - 1).fill()
            drawText(Timecode.string(t, decimals: step < 1 ? 1 : 0), x: tx + 5, midY: ruler.midY,
                     font: font, color: Theme.secondaryLabel)
            t += step
        }
        drawMarkers(in: ruler)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Markers with instructions (FLOW-002): a small flag on the ruler at each, coloured by
    /// state (to do, done, couldn't do), with the start of its note beside it when there's room.
    private func drawMarkers(in ruler: NSRect) {
        let placed = session.placedMarkers
        let font = NSFont.systemFont(ofSize: 10, weight: .medium)
        for (i, (marker, time)) in placed.enumerated() where time >= viewport.visibleStart - 1 && time <= viewport.visibleEnd {
            let mx = x(for: time).rounded()
            let color: NSColor = switch marker.status {
            case .todo: Theme.marker
            case .done: .systemGreen
            case .failed: .systemOrange
            }
            color.setFill()
            NSRect(x: mx, y: 2, width: 1.5, height: ruler.height - 3).fill()      // the pole
            let flag = NSBezierPath()                                               // the flag
            flag.move(to: NSPoint(x: mx + 1.5, y: 2))
            flag.line(to: NSPoint(x: mx + 10, y: 5.5))
            flag.line(to: NSPoint(x: mx + 1.5, y: 9))
            flag.close()
            flag.fill()
            // The note, up to the next marker (or 160 pt).
            let next = i + 1 < placed.count ? x(for: placed[i + 1].time) : mx + 170
            let room = min(next - mx - 18, 160)
            guard room > 24 else { continue }
            // On a backdrop, so it reads over the ruler's time labels.
            let width = min(room, (marker.note as NSString).size(withAttributes: [.font: font]).width + 4)
            Theme.contentBackground.setFill()
            NSRect(x: mx + 10, y: 0, width: width + 2, height: 13).fill()
            let label = NSRect(x: mx + 12, y: 0, width: width, height: 13)
            (marker.note as NSString).draw(with: label, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                           attributes: [.font: font, .foregroundColor: color])
        }
    }

    // MARK: - Row headers

    private func drawRowHeaders(rows: [NSRect]) {
        let m = metrics
        let column = NSRect(x: 0, y: 0, width: lanesX, height: bounds.height)
        Theme.sidebarBackground.setFill()
        column.fill()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 0, y: m.rulerHeight, width: lanesX, height: bounds.height)).addClip()
        let nameFont = NSFont.systemFont(ofSize: m.layerRow > 24 ? 12.5 : 11.5)
        let numberFont = NSFont.systemFont(ofSize: m.layerRow > 24 ? 11.5 : 10.5)
        for (row, rect) in zip(data.rows, rows) where rect.maxY > m.rulerHeight && rect.minY < bounds.maxY {
            let square = row.layerKind.map { Theme.layer($0).stroke } ?? Theme.secondaryLabel
            square.setFill()
            NSBezierPath(roundedRect: NSRect(x: 14, y: (rect.midY - 4).rounded(), width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
            let numberWidth = (row.number as NSString).size(withAttributes: [.font: numberFont]).width
            let numberX = lanesX - 10 - numberWidth
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: 29, y: rect.minY, width: numberX - 33, height: rect.height)).addClip()
            drawText(row.name, x: 29, midY: rect.midY, font: nameFont, color: Theme.label)
            NSGraphicsContext.restoreGraphicsState()
            drawText(row.number, x: numberX, midY: rect.midY, font: numberFont, color: Theme.secondaryLabel)
            Theme.separatorSubtle.setFill()
            NSRect(x: 0, y: rect.maxY - 1, width: lanesX, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Bottom of the ruler corner, and the column's right edge.
        Theme.separatorSubtle.setFill()
        NSRect(x: 0, y: m.rulerHeight - 1, width: lanesX, height: 1).fill()
        NSRect(x: lanesX - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    // MARK: - Text

    /// Draws one line of text vertically centred on `midY`; returns its width.
    @discardableResult
    private func drawText(_ s: String, x: CGFloat, midY: CGFloat, font: NSFont, color: NSColor) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (s as NSString).size(withAttributes: attrs)
        (s as NSString).draw(at: NSPoint(x: x, y: (midY - size.height / 2).rounded()), withAttributes: attrs)
        return size.width
    }
}
