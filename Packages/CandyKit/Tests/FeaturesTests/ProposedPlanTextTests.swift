import Testing
@testable import Features

/// Plan titles, bodies, previews and file names at T3 6347 (shared/proposedPlanText.test.ts, web/proposedPlan.test.ts).
@Suite struct ProposedPlanTextTests {
    @Test(arguments: [
        ("```bash", "~~~", "```"),
        ("~~~bash", "```", "~~~"),
        ("````bash", "```", "````"),
        ("```html", "<!--", "```"),
        ("```md", "```\u{00a0}", "``` \t"),
    ])
    func titleComesFromHeadingsOutsideCode(_ open: String, _ inner: String, _ close: String) {
        let code = "\(open)\n# Back up database\n\(inner)\n# Still code\n\(close)\n"
        #expect(ProposedPlanText.title("\(code)\n## Real Plan Title\n") == "Real Plan Title")
    }

    @Test(arguments: [
        ("```bash\n# Back up database\n", nil),
        ("\t# Back up database\n\n## Real Plan Title", "Real Plan Title"),
        ("\r\n# My Plan\r\n\r\n## Summary\r\n\r\nBody text", "My Plan"),
        ("# Fix \\*.ts &amp; `a\\*b` in **R&amp;D**", "Fix *.ts & `a\\*b` in **R&D**"),
        ("# &#32;", nil),
        ("#\n\n# Real", "Real"),
        ("Underlined plan\n===============\n\nBody", "Underlined plan"),
    ] as [(String, String?)])
    func title(_ markdown: String, _ expected: String?) {
        #expect(ProposedPlanText.title(markdown) == expected)
    }

    @Test(arguments: [
        ("\r\n# My Plan\r\n\r\n## Summary\r\n\r\nBody text", "Body text"),
        ("# Plan\n\nSummary\n-------\n\nBody", "Body"),
        // proposedPlanText.test.ts at 6360 (#46891): trailing code spaces before the title stay.
        ("Example:\r\n\r\n    value  \r\n\r\n# Rollout", "Example:\n\n    value  "),
        ("Example:\r\n\r\n    value  \r\n\r\n# Rollout\r\n\r\nDeploy.", "Example:\n\n    value  \n\n[0]: <>\n\nDeploy."),
    ])
    func displayedDropsTitleAndSummary(_ markdown: String, _ expected: String) {
        #expect(ProposedPlanText.displayed(markdown) == expected)
    }

    @Test func anExactFitPreviewWithCodeBeforeTheTitle() {
        let body = (1...7).map { "Step \($0)" }.joined(separator: "\n")
        let plan = ["```sh", "node smoke-check.mjs", "```", "", "# Release plan", "", body].joined(separator: "\n")
        let displayed = ProposedPlanText.displayed(plan)
        #expect(ProposedPlanText.collapsedPreview(plan) == displayed)
        #expect(ProposedPlanText.collapsedPreview(plan + "\nAnother step") == displayed + "\n\n...")
    }

    @Test(arguments: [
        (["- Step", "  ```ts", "  const a = 1;", "  const b = 2;", "  ```", "", "Done."], 3, ["- Step", "  ```ts", "  const a = 1;", "  ```"]),
        (["10. ```sh", "    npm i", "    npm test", "    ```", "11. Next"], 2, ["10. ```sh", "    npm i", "    ```"]),
        (["- ```sh", "  npm i", "  ```", "- Next", "- More"], 4, ["- ```sh", "  npm i", "  ```", "- Next"]),
        (["- ~~~sh", "  npm i", "- Next", "", "Step 1", "Step 2"], 4, ["- ~~~sh", "  npm i", "- Next", "", "Step 1"]),
    ])
    func previewClosesACodeBlockItCuts(_ plan: [String], _ maxLines: Int, _ preview: [String]) {
        #expect(ProposedPlanText.collapsedPreview(plan.joined(separator: "\n"), maxLines: maxLines) == (preview + ["", "..."]).joined(separator: "\n"))
    }

    @Test func previewFallsBackToTheTitleAsAuthored() {
        #expect(ProposedPlanText.collapsedPreview("# Fix \\*.ts\n") == "Fix \\*.ts")
    }

    @Test(arguments: [
        ("# Café Résumé Plan\n", "cafe-resume-plan.md"),
        ("# 修复登录问题\n", "修复登录问题.md"),
        ("# Исправить вход\n", "исправить-вход.md"),
        ("# CON\n", "con-plan.md"),
        ("# LPT1\n", "lpt1-plan.md"),
        ("# COM³\n", "com³-plan.md"),
        ("# Console\n", "console.md"),
        ("#\n# Real Name\n", "real-name.md"),
        ("# \(String(repeating: "a", count: 237))𠮷b\n", "\(String(repeating: "a", count: 237)).md"),
    ])
    func filename(_ markdown: String, _ expected: String) {
        #expect(ProposedPlanText.filename(markdown) == expected)
    }
}
