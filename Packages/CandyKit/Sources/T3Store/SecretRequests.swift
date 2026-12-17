import Foundation
import T3Protocol

/// A `secret_request` turn item's card (packages/client-runtime/src/secretRequest.ts): the agent asked for a
/// secret through T3's `request_secret` tool. The value travels only in `secrets.answerRequest`.
public enum SecretRequests {
    /// Shown under the field: the one promise the card makes about the value. A `file` request lets the
    /// agent's commands read it, so its card promises less (`secretRequestPrivacyNote`, secretRequest.ts:9-12).
    /// A `file` request with `fields` writes one file per value (5258 secretRequest.ts:22-35).
    public static func privacyNote(delivery: String?, multiple: Bool = false) -> String {
        delivery != "file" ? "Stored securely, never shown to the agent"
            : multiple ? "Kept out of chat, in private files this agent's commands can read for 24 hours"
            : "Kept out of chat, in a private file this agent's commands can read for 24 hours"
    }

    /// `SecretRequestInput` (5258 client-runtime secretRequest.ts:38-45): `key` is the field name, or "" on a card
    /// without fields. `secret` inputs are masked.
    public struct Input: Equatable, Sendable {
        public var key: String
        public var label: String
        public var placeholder: String
        public var secret: Bool
        /// May be left empty; the answer then omits it (6316 client-runtime secretRequest.ts:54, 73-79).
        public var optional = false
        public init(key: String, label: String, placeholder: String, secret: Bool, optional: Bool = false) {
            self.key = key; self.label = label; self.placeholder = placeholder; self.secret = secret; self.optional = optional
        }
    }

    /// `secretRequestInputs` (6316 :60-82): one masked input for a single-secret card, else one per field. An optional
    /// field's label reads "<label> (optional)".
    public static func inputs(label: String, placeholder: String?, fields: [TurnItem.SecretRequestField]?) -> [Input] {
        guard let fields else { return [Input(key: "", label: label, placeholder: placeholder ?? defaultPlaceholder, secret: true)] }
        return fields.map {
            let optional = $0.optional == true
            return Input(key: $0.name, label: optional ? "\($0.label) (optional)" : $0.label, placeholder: $0.placeholder ?? "",
                         secret: $0.secret != false, optional: optional)
        }
    }
    /// `secretRequestPageUrl` (5258 packages/contracts/src/secretRequest.ts:7-15): only an http(s) page with a host,
    /// so an agent cannot make the card open another scheme. `href` follows the URL standard's spelling for what
    /// tells two pages apart here: lowercase scheme and host, and "/" for an empty path.
    // ponytail: no IDNA or percent-encoding pass; add one if a card shows a host that differs from the web's.
    public static func pageURL(_ value: String) -> (href: String, host: String)? {
        guard var parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        parts.scheme = scheme; parts.host = host
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard var href = parts.string else { return nil }
        // URLComponents encodes "[]" in a query, where WHATWG's `URL.href` keeps them: "?scope[]=repo" (#44810).
        if let query = parts.percentEncodedQuery, value.contains("["), query.contains("%5B") || query.contains("%5D"),
           let range = href.range(of: "?" + query) {
            href.replaceSubrange(range, with: "?" + query.replacing("%5B", with: "[").replacing("%5D", with: "]"))
        }
        return (href, parts.port.map { "\(host):\($0)" } ?? host)
    }

    /// `secretRequestLink` (5258 client-runtime/src/secretRequest.ts:116-120): the request's `url`, else the one
    /// distinct link in its reason, for the card's "Open {host}" button.
    public static func link(url: String?, reason: String) -> (href: String, host: String)? {
        requestLink(url, url == nil ? reasonLinks(reason) : [])
    }

    /// `requestLink` (6347 :142-147): the request's `url`, else the reason's link when every one names the same page.
    private static func requestLink(_ url: String?, _ links: [ReasonLink]) -> (href: String, host: String)? {
        let first = links.first?.href
        guard let raw = url ?? (links.allSatisfy { $0.href == first } ? first : nil) else { return nil }
        return pageURL(raw)
    }

    /// The short "Hidden from agent" or "Agent access for 24h" beside the card's title (`secretRequestPrivacyLabel`, 6347 :22-28).
    public static func privacyLabel(delivery: String?) -> String { delivery == "file" ? "Agent access for 24h" : "Hidden from agent" }

    /// The reason with its page link cut out, so the card names the link once as a host link in place
    /// (`secretRequestReasonParts`, 6347 :152-176, #53631). Without the link in the reason it goes after it.
    public static func reasonParts(url: String?, reason raw: String) -> (before: String, link: (href: String, host: String)?, after: String) {
        let reason = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let links = reasonLinks(reason)
        guard let link = requestLink(url, links) else { return (reason, nil, "") }
        let ns = reason as NSString
        guard let span = links.first(where: { $0.href == link.href && !(ns.substring(from: $0.end)).hasPrefix("](") }) else {
            return (reason.isEmpty ? "" : reason + " ", link, "")
        }
        let after = ns.substring(from: span.end)
        let before = ns.substring(to: span.start)
        if span.target != nil {
            let open = (before as NSString).range(of: "[", options: .backwards)
            if open.location != NSNotFound {
                let label = (before as NSString).substring(from: open.location + 1)
                let prefix = (before as NSString).substring(to: open.location)
                return !label.isEmpty && label.lowercased() != link.host && pageURL(label)?.href != link.href
                    ? (prefix + label + " (", link, ")" + after) : (prefix, link, after)
            }
        }
        return (before, link, after)
    }

    /// A label written as an environment variable name, repeated before a single value (`VARIABLE_NAME`, 6347
    /// SecretRequestCard.tsx, #53632).
    public static func variablePrefix(_ label: String) -> String? {
        label.wholeMatch(of: /[A-Z_][A-Z0-9_]{0,47}/) != nil ? label : nil
    }

    // Backticks, <angle brackets> and markdown link targets keep their exact text; a bare link drops trailing
    // sentence punctuation and keeps balanced square brackets (`REASON_LINK`, 6347 secretRequest.ts:84-85, #44810).
    nonisolated(unsafe) private static let reasonLinkPattern = try! NSRegularExpression(
        pattern: #"`(https?://[^`\s]+)`|<(https?://[^>\s]+)>|\]\((https?://(?:[^()\s]|\([^()\s]*\))+)\)|(https?://(?:[^\s<>"'`\[\]]|\[[^\s<>"'`\[\]]*\])+)"#,
        options: [.caseInsensitive])

    /// A link in a reason: its UTF-16 span, the page it names and, for a Markdown link, its target.
    struct ReasonLink { let start: Int; let end: Int; let href: String; let target: String? }

    /// `reasonLinks` (6347 :123-140).
    static func reasonLinks(_ reason: String) -> [ReasonLink] {
        let ns = reason as NSString
        return reasonLinkPattern.matches(in: reason, range: NSRange(location: 0, length: ns.length)).map { match in
            func group(_ i: Int) -> String? { match.range(at: i).location == NSNotFound ? nil : ns.substring(with: match.range(at: i)) }
            let start = match.range.location
            var link = group(1) ?? group(2) ?? group(3) ?? ""
            var end = start + match.range.length
            if let bare = group(4) {
                let before = ns.substring(to: start)
                link = trimPunctuation(bare)
                while true {
                    let next = trimEmphasis(link, before: before)
                    if next == link { break }
                    link = next
                }
                end = start + (link as NSString).length
            }
            return ReasonLink(start: start, end: end, href: pageURL(link)?.href ?? link, target: group(3))
        }
    }

    /// `trimPunctuation` (6347 :87-101): a `)` stays when the link opened a matching `(`.
    static func trimPunctuation(_ link: String) -> String {
        var chars = Array(link)
        var extraClosers = 0
        for c in chars { if c == "(" { extraClosers -= 1 } else if c == ")" { extraClosers += 1 } }
        while let last = chars.last, ".,;:!?)".contains(last) {
            if last == ")" {
                if extraClosers <= 0 { break }
                extraClosers -= 1
            }
            chars.removeLast()
        }
        return String(chars)
    }

    /// `trimEmphasis` (:85-96): drops a closing `*` or `_` run only when the same run opened emphasis before the link
    /// and is still open.
    static func trimEmphasis(_ link: String, before: String) -> String {
        guard let run = link.firstMatch(of: /(\*{1,3}|_{1,3})$/)?.1 else { return link }
        let escaped = NSRegularExpression.escapedPattern(for: String(run))
        guard let opener = try? NSRegularExpression(pattern: "(?:^|[\\s(*_])\(escaped)(?=\\S|$)"),
              let last = opener.matches(in: before, range: NSRange(location: 0, length: (before as NSString).length)).last else { return link }
        let rest = (before as NSString).substring(from: last.range.location + last.range.length)
        let closed = rest.range(of: "\\S\(escaped)(?:[\\s.,;:!?)]|$)", options: .regularExpression) != nil
        return closed ? link : trimPunctuation(String(link.dropLast(run.count)))
    }

    public static let defaultPlaceholder = "Paste the secret"
    public static let genericFailure = "Could not answer the request. Try again."

    public enum Display: Equatable, Sendable {
        case pending
        case pendingElsewhere(label: String)
        case answered(outcome: Outcome, label: String)
    }
    public enum Outcome: Sendable { case saved, declined, ended }

    /// `secretRequestDisplay` (:47-61): a request inherited from another thread (a fork) can only be answered
    /// where it was asked.
    public static func display(status: String?, visibility: String) -> Display {
        switch status {
        case "saved": .answered(outcome: .saved, label: "Saved securely and kept private")
        case "declined": .answered(outcome: .declined, label: "Declined")
        case "cancelled": .answered(outcome: .ended, label: "Request ended")
        default: visibility == "local" ? .pending : .pendingElsewhere(label: "Waiting for an answer in the original thread")
        }
    }

    /// `values` is keyed by `Input.key`; `save(text)` is the single-secret card's one value.
    public enum Answer: Sendable {
        case values([String: String]), decline
        public static func save(_ secret: String) -> Answer { .values(["": secret]) }
    }

    /// `secretRequestAnswerInput` (5258 secretRequest.ts:261-284): nil until every input has a value, since the server
    /// rejects a blank one. A card without `fields` answers `secret`, which every server takes; one with `fields`
    /// answers `values` keyed by field name, or a 5258 server refuses it with `fields_mismatch`.
    public static func answerInput(threadId: ThreadId, itemId: TurnItemId, fields: [TurnItem.SecretRequestField]? = nil,
                                   _ answer: Answer) -> JSONValue? {
        let reply: JSONValue
        switch answer {
        case .decline: reply = .object(["type": .string("decline")])
        case .values(let typed):
            // 6316 secretRequest.ts:327-333: every required input needs a value, an empty optional one is left out,
            // and at least one value goes.
            var entries: [(String, String)] = []
            for input in inputs(label: "", placeholder: nil, fields: fields) {
                let value = (typed[input.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { entries.append((input.key, value)) } else if !input.optional { return nil }
            }
            guard !entries.isEmpty else { return nil }
            reply = fields == nil
                ? .object(["type": .string("save"), "secret": .string(entries[0].1)])
                : .object(["type": .string("save"), "values": .object(Dictionary(entries.map { ($0.0, JSONValue.string($0.1)) }, uniquingKeysWith: { a, _ in a }))])
        }
        return .object(["threadId": .string(threadId.rawValue), "turnItemId": .string(itemId.rawValue), "answer": reply])
    }

    /// `secretRequestFailureMessage` (:87-101): only known server errors pass their message through, so the
    /// typed value can never surface in the UI.
    public static func failureMessage(tag: String?, message: String?) -> String {
        guard let tag, ["SecretRequestError", "EnvironmentAuthorizationError"].contains(tag),
              let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return genericFailure }
        return message
    }
}
