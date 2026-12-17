import Foundation
import Testing
import T3Protocol
@testable import Features

/// threadContextAttachment.test.ts at 6360.
struct ThreadTranscriptAttachmentTests {
    @Test func transcriptBecomesAHeaderAndOneLinePerItem() throws {
        let transcript: JSONValue = .object([
            "threadId": .string("t1"), "title": .string("Fix / build?"), "updatedAt": .string("2026-12-17T10:00:00.000Z"),
            "items": .array([.object(["type": .string("message"), "text": .string("hi")]), .object(["type": .string("tool")])]),
        ])
        let file = try #require(ThreadTranscriptAttachment.file(environmentId: "env-a", transcript: transcript))
        #expect(file.name.hasPrefix("Fix _ build_-"))
        #expect(file.name.hasSuffix(".jsonl"))
        let lines = String(decoding: file.data, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 3)
        let header = try JSONDecoder().decode(JSONValue.self, from: Data(lines[0].utf8))
        #expect(header["environmentId"]?.stringValue == "env-a")
        #expect(header["threadId"]?.stringValue == "t1")
        #expect(header["description"]?.stringValue?.hasPrefix("Saved thread history from another environment.") == true)
        #expect(ThreadTranscriptAttachment.file(environmentId: "env-a", transcript: .object([:])) == nil)
    }

    /// c20f77934f: vowel signs and accents stay in the name.
    @Test func fileTitleKeepsMarksAndCapsLength() {
        #expect(ThreadTranscriptAttachment.fileTitle("किताबें") == "किताबें")
        #expect(ThreadTranscriptAttachment.fileTitle("Cafe\u{301}") == "Cafe\u{301}")
        #expect(ThreadTranscriptAttachment.fileTitle("a/b:c") == "a_b_c")
        #expect(ThreadTranscriptAttachment.fileTitle("") == "Thread")
        #expect(ThreadTranscriptAttachment.fileTitle(String(repeating: "x", count: 63) + "\u{20000}").utf16.count == 63)
        #expect(ThreadTranscriptAttachment.fileTitle(String(repeating: "x", count: 80)).utf16.count == 64)
    }
}
