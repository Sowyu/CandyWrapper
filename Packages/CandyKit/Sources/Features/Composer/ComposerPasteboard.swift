import AppKit

/// A file handed to the composer by the picker, a drop or a paste.
public struct ComposerIncomingFile: Sendable {
    public var url: URL
    public var name: String
    public var mimeType: String
    public init(url: URL, name: String? = nil, mimeType: String? = nil) {
        self.url = url
        let given = mimeType ?? ComposerAttachmentRules.mimeType(for: url)
        // A name of only spaces uploads as "file", or "image" for an image (useComposerAttachmentIntake.ts:229, 432 at 6360).
        let raw = name ?? url.lastPathComponent
        self.name = raw.contains { !$0.isWhitespace } ? raw : given.hasPrefix("image/") ? "image" : "file"
        self.mimeType = ComposerAttachmentRules.fileMimeType(name: self.name, mimeType: given)
    }
}

public enum ComposerPasteboard {
    /// `readPastedPlainText` (composerInlineTokenPaste.ts at 4928): CRLF and lone CR read as LF.
    public static func normalizedLineBreaks(_ text: String) -> String {
        text.utf16.contains(13) ? text.replacingOccurrences(of: "\r\n?", with: "\n", options: .regularExpression) : text
    }
    /// Files on a pasteboard: file URLs first, else raw image data (a copied screenshot) written
    /// to a PNG in `tempDir` named `image.png`, as Chromium names a pasted image.
    public static func files(_ pboard: NSPasteboard, tempDir: URL) -> [ComposerIncomingFile] {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.map { ComposerIncomingFile(url: $0) } }
        let png = pboard.data(forType: .png) ?? pboard.data(forType: .tiff).flatMap {
            NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
        }
        guard let png else { return [] }
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent(UUID().uuidString + ".png")
        guard (try? png.write(to: url)) != nil else { return [] }
        return [ComposerIncomingFile(url: url, name: "image.png", mimeType: "image/png")]
    }

    /// True when the drag carries files.
    static func hasFiles(_ pboard: NSPasteboard) -> Bool {
        pboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
}

/// Files dragged over the composer (ChatComposer.tsx `onDrop`, `isDragOverComposer`): the
/// surface lights up while they hover and takes them on drop.
@MainActor
final class ComposerFileDrop {
    var onHighlight: ((Bool) -> Void)?
    var onFiles: (([URL]) -> Void)?

    static func hasFiles(_ info: any NSDraggingInfo) -> Bool { ComposerPasteboard.hasFiles(info.draggingPasteboard) }

    func entered(_ info: any NSDraggingInfo) -> NSDragOperation {
        onHighlight?(true)
        return .copy
    }

    func exited() { onHighlight?(false) }

    func perform(_ info: any NSDraggingInfo) -> Bool {
        onHighlight?(false)
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }
}

/// T3 3814, client-runtime/src/threadReference.ts:27-81. PR references remain URLs; thread
/// references carry both canonical Markdown and the context fragment for rich paste.
public struct ThreadReferenceClipboard {
    public let value: String
    public let description: String
    public let title: String
    public let html: String?

    public init(threadId: String, title: String, environmentId: String, pullRequestURL: String? = nil, pullRequestTitle: String = "PR link copied") {
        if let pullRequestURL {
            value = pullRequestURL; description = pullRequestURL; self.title = pullRequestTitle; html = nil
        } else {
            let record = ComposerContext.threadRecord(threadId: threadId, title: title, environmentId: environmentId)
            value = ComposerContext.reference(ComposerContext.threadReference(threadId: threadId, title: title))
            description = record["title"]?.stringValue ?? title
            self.title = "Thread copied"
            html = ComposerContext.clipboardHTML(text: value, records: [record], environmentId: environmentId)
        }
    }

    /// A plain reference to a panel tab: a URL or a path, copied as text (copyThreadReference.ts:191-300 at 6316).
    public init(value: String, title: String) {
        self.value = value; description = value; self.title = title; html = nil
    }

    @MainActor @discardableResult public func write(to pasteboard: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        if let html { item.setString(html, forType: .html) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
