import Testing
@testable import Features

@MainActor @Suite struct SpeechModelBrowserTests {
    /// #52648: the language filter folds accents and case, as T3's `foldSearchText` does.
    @Test func languageFilterIgnoresAccents() {
        let needle = SettingsScopeAxis.fold("bokmal")
        #expect(SpeechModelBrowserView.languageMatches("nb", needle))
        #expect(!SpeechModelBrowserView.languageMatches("fr", needle))
        #expect(SpeechModelBrowserView.languageMatches("fr", SettingsScopeAxis.fold("FR")))
        #expect(SpeechModelBrowserView.languageMatches("fr", ""))
    }
}
