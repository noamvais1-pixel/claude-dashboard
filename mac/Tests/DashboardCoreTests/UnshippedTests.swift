import Testing
@testable import DashboardCore

struct UnshippedTests {
    @Test(arguments: [
        "The fix is committed on the branch but not merged yet.",
        "Changes haven't been merged into main.",
        "Nothing is merged or deployed.",
        "It isn't deployed to production yet.",
        "The site has not yet been deployed.",
        "Nothing has been deployed",
        "The PR is waiting to be merged.",
        "Ready to merge whenever you are.",
        "Deploy is still pending.",
        "Built and tested; unmerged.",
        "Not deployed: the store theme is still the old one.",
        "Changes aren’t merged.",
        "Committed locally, not pushed.",
        "PR #12 is open and waiting for review.",
        "Want me to open a pull request?",
        "The pull request is ready.",
    ])
    func flagsUnshipped(_ text: String) {
        #expect(Unshipped.says(text))
    }

    @Test(arguments: [
        "Merged into main and deployed.",
        "All 37 tests pass; the change is merged.",
        "Deployed to production, live now.",
        "I didn't change the pill.",
        "Do not merge the old branch.",
        "Pushed, merged and deployed.",
        "The PR was merged.",
        "",
    ])
    func leavesShippedAlone(_ text: String) {
        #expect(!Unshipped.says(text))
    }

    @Test(arguments: ["Run: git push origin main", "Run: Deploy the store theme to production", "Run: gh pr create --fill", "Run: git merge feature"])
    func flagsShippingAsks(_ s: String) { #expect(Unshipped.asks(s)) }

    @Test(arguments: ["Run: npm test", "Edit: Views.swift", "Choose: which color?"])
    func leavesOtherAsksAlone(_ s: String) { #expect(!Unshipped.asks(s)) }
}
