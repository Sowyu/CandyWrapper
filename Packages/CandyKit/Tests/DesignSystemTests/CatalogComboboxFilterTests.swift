import Testing
@testable import DesignSystem

/// `CatalogCombobox` at 6360: a typed query matches an entry's name or its id, such as an OpenRouter model slug.
@MainActor
struct CatalogComboboxFilterTests {
    @Test func matchesNameOrId() {
        let names = ["Whisper Large v3", "GPT-4o Transcribe", "Voxtral"]
        let ids = ["openai/whisper-large-v3", "openai/gpt-4o-transcribe", "mistralai/voxtral-small"]
        #expect(ComboboxView.filter(names, "mistral", keys: ids) == [2])
        #expect(ComboboxView.filter(names, "WHISPER", keys: ids) == [0])
        #expect(ComboboxView.filter(names, "openai/", keys: ids) == [0, 1])
        #expect(ComboboxView.filter(names, "", keys: ids) == [0, 1, 2])
        #expect(ComboboxView.filter(names, "mistral") == [])
        #expect(ComboboxView.filter(names, "vox", keys: ["only-one"]) == [2])
    }
}
