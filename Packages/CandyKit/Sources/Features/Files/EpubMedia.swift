import Foundation

/// epubMedia.ts at 6360: SMIL clock values and the TTML (DFXP) captions an EPUB video may carry, turned into WebVTT
/// for WebKit's `<track>`.
enum EpubMedia {
    /// `mediaTime`: a SMIL clock value (`1:02:03.5`, `02:03`) or an offset (`3s`, `1.5min`, `250ms`), in seconds.
    static func mediaTime(_ value: String?) -> Double? {
        guard var time = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if time.hasPrefix("npt=") { time.removeFirst(4) }
        guard !time.isEmpty else { return nil }
        var seconds = Double.nan
        if let clock = time.wholeMatch(of: /(?:(\d+):)?([0-5]?\d):([0-5]?\d(?:\.\d+)?)/) {
            seconds = (clock.1.flatMap { Double($0) } ?? 0) * 3600 + Double(clock.2)! * 60 + Double(clock.3)!
        } else if let offset = time.wholeMatch(of: /(\d+(?:\.\d+)?)(h|min|m|s|ms)?/) {
            let scale: Double = switch offset.2 { case "h": 3600; case "min", "m": 60; case "ms": 0.001; default: 1 }
            seconds = Double(offset.1)! * scale
        }
        return seconds.isFinite ? seconds : nil
    }

    static let content: Set<String> = ["ttml:tt", "ttml:body", "ttml:div", "ttml:p"]
    static let parameterNamespaces = ["{http://www.w3.org/ns/ttml#parameter}", "{http://www.w3.org/2006/04/ttaf1#parameter}",
                                      "{http://www.w3.org/2006/10/ttaf1#parameter}"]
    static let maxCues = 4096

    static func vttTime(_ seconds: Double) -> String {
        let ms = Int((seconds * 1000).rounded())
        func pad(_ n: Int, _ width: Int) -> String { String(repeating: "0", count: max(0, width - String(n).count)) + String(n) }
        return "\(pad(ms / 3_600_000, 2)):\(pad(ms / 60_000 % 60, 2)):\(pad(ms / 1000 % 60, 2)).\(pad(ms % 1000, 3))"
    }

    /// `ttmlCaptions`: WebVTT for a parsed TTML document, or "" when it has no cue WebKit could show. Cues with times
    /// TTML defines but T3 does not support (clock time base, discontinuous SMPTE) are skipped.
    static func ttmlCaptions(_ root: XNode) -> String {
        let attributes = root.children.first { $0.name == "ttml:tt" }?.attrs ?? [:]
        func parameter(_ name: String) -> String? {
            parameterNamespaces.lazy.compactMap { attributes[$0 + name] }.first?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func digits(_ text: String) -> Double { text.wholeMatch(of: /\d+/) != nil ? Double(text) ?? .nan : .nan }
        let rate = parameter("frameRate") ?? "30"
        let nominalFrameRate = digits(rate)
        let ratio = (parameter("frameRateMultiplier") ?? "1 1").wholeMatch(of: /(\d+)\s+(\d+)/)
        let frameRate = nominalFrameRate * ((ratio.flatMap { Double($0.1) } ?? .nan) / (ratio.flatMap { Double($0.2) } ?? .nan))
        let subFrameRate = digits(parameter("subFrameRate") ?? "1")
        var tickRate = parameter("frameRate") == nil ? 1 : frameRate * subFrameRate
        if let tick = parameter("tickRate") { tickRate = digits(tick) }
        let timeBase = parameter("timeBase") ?? "media"
        let continuousSmpte = timeBase == "smpte" && parameter("markerMode") == "continuous"
        let dropMode = parameter("dropMode") ?? "nonDrop"

        /// nil: the value is unusable, and its node is skipped.
        func captionTime(_ value: String) -> Double? {
            let time = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let clockMatch = time.wholeMatch(of: /(\d{2,}:[0-5]\d:[0-5]\d)(?::(\d{2,})(?:\.(\d+))?)?/)
            if timeBase != "media", !(continuousSmpte && clockMatch != nil) { return nil }
            if let tick = time.wholeMatch(of: /(\d+(?:\.\d+)?)t/) {
                let seconds = tickRate.isFinite && tickRate > 0 ? Double(tick.1)! / tickRate : .nan
                return (seconds * 1000).isFinite ? seconds : nil
            }
            let offset = time.wholeMatch(of: /(\d+(?:\.\d+)?)f/)
            let clock = continuousSmpte || clockMatch?.2 != nil ? clockMatch : nil
            if offset == nil, clock == nil { return mediaTime(value) }
            guard frameRate.isFinite, frameRate > 0 else { return nil }
            let frames = Double(clock?.2.map(String.init) ?? offset.map { String($0.1) } ?? "0") ?? .nan
            if clock != nil, frames >= nominalFrameRate { return nil }
            var fractionalFrame = 0.0
            if let sub = clock?.3 {
                let subFrames = Double(sub) ?? .nan
                guard subFrameRate.isFinite, subFrames < subFrameRate else { return nil }
                fractionalFrame = subFrames / subFrameRate
            }
            let clockSeconds = clock.map { mediaTime(String($0.1)) ?? .nan } ?? 0
            var seconds = clockSeconds + (frames + fractionalFrame) / frameRate
            if continuousSmpte {
                guard clockSeconds.isFinite else { return nil }
                let minutes = (clockSeconds / 60).rounded(.down)
                let atMinuteStart = clock?.2 != nil && clockSeconds.truncatingRemainder(dividingBy: 60) == 0
                var dropped = 0.0
                // TTML §N.3 counts skipped labels before applying the effective frame rate.
                switch dropMode {
                case "dropNTSC":
                    if atMinuteStart, minutes.truncatingRemainder(dividingBy: 10) != 0, frames < 2 { return nil }
                    dropped = (minutes - (minutes / 10).rounded(.down)) * 2
                case "dropPAL":
                    if atMinuteStart, minutes.truncatingRemainder(dividingBy: 2) == 0, minutes.truncatingRemainder(dividingBy: 20) != 0, frames < 4 { return nil }
                    dropped = ((minutes / 2).rounded(.down) - (minutes / 20).rounded(.down)) * 4
                case "nonDrop": break
                default: return nil
                }
                seconds = (clockSeconds * nominalFrameRate + frames - dropped + fractionalFrame) / frameRate
            }
            return (seconds * 1000).isFinite ? seconds : nil
        }

        var cues: [String] = []
        func captionText(_ node: XNode, depth: Int) -> String {
            if node.name == "ttml:br" { return "\n" }
            if node.name == "#text" { return node.text.replacing(/\s+/, with: " ") }
            guard node.name == "ttml:p" || node.name == "ttml:span", depth < 128 else { return "" }
            return node.children.map { captionText($0, depth: depth + 1) }.joined()
        }
        // The XML parser caps nesting at 100, and TTML content nests only tt, body, div and p, so this recursion is
        // bounded by the parse.
        func visit(_ node: XNode, _ start: Double, _ end: Double) -> Double {
            // .some(nil): absent; nil: present but unusable.
            func time(_ key: String) -> Double?? {
                guard let raw = node.attrs[key] else { return .some(nil) }
                guard let seconds = captionTime(raw) else { return .none }
                return .some(seconds)
            }
            guard case .some(let offset) = time("begin"), case .some(let until) = time("end"), case .some(let duration) = time("dur") else {
                return start
            }
            let begin = start + (offset ?? 0)
            let finish = min(end, start + (until ?? .infinity), begin + (duration ?? .infinity))
            if begin >= finish || cues.count >= maxCues { return min(end, begin) }
            if node.name == "ttml:p" {
                let lines = captionText(node, depth: 0).split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                // Past 1,000,000 seconds no video follows, and a 20-digit time would overflow `vttTime`.
                if finish.isFinite, finish <= 1_000_000, finish > begin, !lines.isEmpty {
                    let payload = lines.joined(separator: "\n").replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                    cues.append("\(vttTime(begin)) --> \(vttTime(finish))\n\(payload)")
                }
                return finish
            }
            let sequential = node.attrs["timeContainer"] == "seq"
            var childrenEnd = begin
            for child in node.children where content.contains(child.name) {
                childrenEnd = max(childrenEnd, visit(child, sequential ? childrenEnd : begin, finish))
            }
            return until == nil && duration == nil ? childrenEnd : finish
        }
        _ = visit(root, 0, .infinity)
        return cues.isEmpty ? "" : "WEBVTT\n\n\(cues.joined(separator: "\n\n"))\n"
    }
}
