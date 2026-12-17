import Testing
@testable import T3Store

/// `liveThoughtLine` at T3 6347 (presentation.test.ts:30-82, #49176, #48673, #50788, #50858).
@Suite struct LiveThoughtLineTests {
    @Test(arguments: [
        ("Use **bold**, ***both***, 这是**重点**内容 and **Read**/**Write**.", "Use bold, both, 这是重点内容 and Read/Write."),
        ("Use foo**bar**baz now.", "Use foobarbaz now."),
        ("Use **API**s, (**a note**) and **npm test**(ci) now.", "Use APIs, (a note) and npm test(ci) now."),
        ("Check **/usr/bin/** now.", "Check /usr/bin/ now."),
        ("Check **/usr/bin** now.", "Check /usr/bin now."),
        ("Check **/path with spaces/** now, then **/my dir/**.", "Check /path with spaces/ now, then /my dir/."),
        ("**Exploring apps/web/**\n\nI need to look at the rows.", "Exploring apps/web/"),
        ("Use **multiple\nlines** now.", "Use multiple lines now."),
        ("**Inspecting the repo\n\nCheck packages/**", "Inspecting the repo Check packages/**"),
        ("Compare **/*.ts, packages/**/src/**/*.ts, and dist/**.", "Compare **/*.ts, packages/**/src/**/*.ts, and dist/**."),
        ("Compare **/*.ts, **/foo/**, and dist/**, then verify **bold**/path and (a+b)**2 = 4.",
         "Compare **/*.ts, **/foo/**, and dist/**, then verify bold/path and (a+b)**2 = 4."),
        ("Ignore **\\node_modules and build\\** here.", "Ignore **\\node_modules and build\\** here."),
        ("Compute 2**3 = 8, (a+b)**(n-1), arr[i]**2, and 2 ** 3.", "Compute 2**3 = 8, (a+b)**(n-1), arr[i]**2, and 2 ** 3."),
        ("Square (a+b)**2 and (c)**(d), then f(**opts).", "Square (a+b)**2 and (c)**(d), then f(**opts)."),
        ("Redacted ****1234 here.", "Redacted ****1234 here."),
        ("Search `**/foo/**` and `2**3` next.", "Search **/foo/** and 2**3 next."),
        ("Check **the `**/*.ts` glob** in dist/** now.", "Check the **/*.ts glob in dist/** now."),
        // Links keep only their label, through parentheses and escapes in the URL.
        ("See [Foo](https://en.wikipedia.org/wiki/Foo_(bar)) now.", "See Foo now."),
        ("See [Foo](https://example.com/a\\)b) now.", "See Foo now."),
        ("See ![diagram](img_(1).png) and [docs](https://x.dev).", "See diagram and docs."),
        // Spaced asterisks and snake_case names stay; real emphasis goes.
        ("Multiply a * b * c now.", "Multiply a * b * c now."),
        ("Read snake_case_name and _the_answer_ now.", "Read snake_case_name and the_answer now."),
        ("This is *really* _very_ done.", "This is really very done."),
        ("我们完成了。然后继续", "我们完成了。"),
    ])
    func line(_ thought: String, _ expected: String) {
        #expect(liveThoughtLine(thought) == expected)
    }
}
