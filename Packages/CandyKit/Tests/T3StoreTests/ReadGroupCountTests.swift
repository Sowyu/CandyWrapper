import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// A file read in chunks counts once in the read summary (T3 #44115, presentation.ts toolGroupActionCount).
@Suite struct ReadGroupCountTests {
    static func read(_ id: String, _ input: String) -> WorkLogEntry {
        let data = try! JSONDecoder().decode(JSONValue.self, from: Data(#"{"input":\#(input)}"#.utf8))
        return WorkLogEntry(id: id, createdAt: InlineSubagentRowsTests.at(1), label: "Read", tone: .tool, toolData: data)
    }

    @Test(arguments: [
        // (inputs, count)
        ([#"{"file_path":"a.swift","offset":1}"#, #"{"file_path":"a.swift","offset":200}"#], 1),
        ([#"{"file_path":"a.swift"}"#, #"{"file_path":"b.swift"}"#], 2),
        ([#"{"file_path":"a.swift"}"#, #"{}"#], 2),
    ])
    func chunkedReadsCountOnce(inputs: [String], count: Int) {
        let entries = inputs.enumerated().map { Self.read("r\($0.offset)", $0.element) }
        #expect(WorkLog.toolGroupActionCount(.read, entries) == count)
    }
}
