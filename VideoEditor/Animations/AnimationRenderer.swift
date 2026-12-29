import AppKit
import WebKit
import AVFoundation
import VideoToolbox

/// Plays an animation page (written by the AI, ANIM-001) frame by frame in WebKit and writes
/// the frames into a video with a transparent background (HEVC with alpha), so it can sit on
/// a layer like any clip and be exported with everything else.
///
/// The page's clock is set for every frame: CSS animations and the Web Animations API by
/// pausing every animation and setting its time; SVG animation by pausing each <svg> and
/// setting its time; and a page's own `window.render(t)` if it has one. The page never runs
/// in real time, so every frame comes out the same each time.
///
/// The web view sits in a borderless window far off screen (WebKit only draws views that are
/// in a window). Nothing is loaded from the internet: a content rule blocks http(s).
@MainActor
final class AnimationRenderer: NSObject, WKNavigationDelegate {
    enum Failure: LocalizedError {
        case loadFailed(String), noFrame, writer(String)
        var errorDescription: String? {
            switch self {
            case .loadFailed(let why): "The animation page couldn't be opened: \(why)"
            case .noFrame: "The animation page couldn't be drawn."
            case .writer(let why): "The animation video couldn't be written: \(why)"
            }
        }
    }

    /// Problems found while playing the page, in words for the AI (empty: fine).
    struct Report { var problems: [String] }

    private var loaded: CheckedContinuation<Void, Error>?

    /// Renders `page` (an .html file) into `output` (a .mov): `width`×`height` pixels, `fps`
    /// frames a second, `duration` seconds. Files next to the page, up to `readAccess`, can
    /// be used by it (the project's pictures). Problems that make the page unusable (it moves
    /// past its edges, a script error) are reported before any frame is written; a page that
    /// draws nothing at all is reported after.
    func render(page: URL, readAccess: URL, to output: URL, width: Int, height: Int, fps: Int, duration: Double,
                progress: @escaping (Double) -> Void) async throws -> Report {
        let web = try await makeWebView(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            web.loadFileURL(page, allowingReadAccessTo: readAccess)
        }
        // Fonts installed on the Mac load asynchronously; wait for them before measuring.
        _ = try? await web.callAsyncJavaScript("await document.fonts.ready; return 0", arguments: [:], contentWorld: .page)

        var problems: [String] = []
        if let size = try? await web.callAsyncJavaScript(
            "return [document.documentElement.scrollWidth, document.documentElement.scrollHeight]",
            arguments: [:], contentWorld: .page) as? [Int], size.count == 2,
           size[0] > width + 2 || size[1] > height + 2 {
            problems.append("Something extends past the edges: the page is \(size[0])×\(size[1]) instead of \(width)×\(height). Keep everything inside, with overflow hidden.")
        }
        if let errors = try? await web.callAsyncJavaScript("return window.__sharpeeErrors || []", arguments: [:], contentWorld: .page) as? [String],
           !errors.isEmpty {
            problems.append("The page's script failed: " + errors.prefix(3).joined(separator: "; "))
        }
        guard problems.isEmpty else { return Report(problems: problems) }

        // The writer: HEVC with an alpha channel, from 8-bit BGRA frames.
        try? FileManager.default.removeItem(at: output)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: output, fileType: .mov) } catch { throw Failure.writer(error.localizedDescription) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.8,
                                              kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.9,
                                              AVVideoExpectedSourceFrameRateKey: fps],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writer(writer.error?.localizedDescription ?? "unknown") }
        writer.startSession(atSourceTime: .zero)

        let frames = max(1, Int((duration * Double(fps)).rounded()))
        let scale = window.backingScaleFactor
        var drewSomething = false
        do {
            for i in 0..<frames {
                try Task.checkCancellation()
                let t = Double(i) / Double(fps)
                _ = try await web.callAsyncJavaScript(Self.seekScript, arguments: ["t": t], contentWorld: .page)
                let config = WKSnapshotConfiguration()
                // Points × the screen's scale = pixels: ask for exactly `width` pixels.
                config.snapshotWidth = NSNumber(value: Double(width) / scale)
                let image = try await web.takeSnapshot(configuration: config)
                var rect = NSRect(x: 0, y: 0, width: width, height: height)
                guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { throw Failure.noFrame }
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                guard let pool = adaptor.pixelBufferPool else { throw Failure.writer(writer.error?.localizedDescription ?? "no buffers") }
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                guard let buffer = made else { throw Failure.noFrame }
                // The snapshot is drawn premultiplied, which is what the encoder expects.
                CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
                let drawn = Self.draw(cg, into: buffer, width: width, height: height, checkForPaint: !drewSomething && i % 5 == 0)
                drewSomething = drewSomething || drawn
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
                progress(Double(i + 1) / Double(frames))
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writer(writer.error?.localizedDescription ?? "unknown") }
        return Report(problems: drewSomething ? [] : ["Nothing is drawn: every frame is empty."])
    }

    /// Sets the page's clock to `t` seconds (see the type's comment).
    static let seekScript = """
        const ms = t * 1000;
        for (const a of document.getAnimations()) { a.pause(); a.currentTime = ms; }
        for (const s of document.querySelectorAll('svg')) {
            if (s.pauseAnimations) { s.pauseAnimations(); s.setCurrentTime(t); }
        }
        if (typeof window.render === 'function') { window.render(t); }
        return 0;
        """

    /// Draws a frame into a BGRA buffer. With `checkForPaint`, says whether any pixel isn't
    /// fully transparent (a sample of them), to catch a page that draws nothing.
    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer, width: Int, height: Int, checkForPaint: Bool) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return false }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(all)
        context.interpolationQuality = .high
        context.draw(image, in: all)
        guard checkForPaint else { return false }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) where pixels[y * row + x * 4 + 3] > 8 { return true }
        }
        return false
    }

    /// A web view that draws on a transparent background, can't reach the internet, and
    /// collects the page's script errors (`window.__sharpeeErrors`).
    private func makeWebView(width: Int, height: Int) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = true
        let errors = WKUserScript(source: """
            window.__sharpeeErrors = [];
            window.addEventListener('error', e => window.__sharpeeErrors.push(String(e.message)));
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(errors)
        if let rules = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "SharpeeAnimationOffline",
            // (Content rules have no "a|b" in their patterns, hence one rule per scheme.)
            encodedContentRuleList: #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]"#) {
            config.userContentController.add(rules)
        }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
        // No white page behind the animation: its own background (or none) is all that's drawn.
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        return web
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume(); loaded = nil
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: Failure.loadFailed(error.localizedDescription)); loaded = nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: Failure.loadFailed(error.localizedDescription)); loaded = nil
    }
}
