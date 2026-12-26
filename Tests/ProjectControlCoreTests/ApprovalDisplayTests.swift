import Foundation
import Testing
@testable import ProjectControlCore

@Suite("What the owner reads before a yes")
struct ApprovalDisplayTests {
    @Test("Invisible, control, and direction-changing characters are written out")
    func hiddenCharacters() {
        let shown = ApprovalDisplay.visible("rm -rf ~/\u{202E}txt.safe\u{200B}\r\nnext\tline\u{FEFF}")
        #expect(shown.hadHidden)
        #expect(shown.text == "rm -rf ~/\\u{202E}txt.safe\\u{200B}\\u{D}\nnext\tline\\u{FEFF}")
        let plain = ApprovalDisplay.visible("git status\n")
        #expect(!plain.hadHidden && plain.text == "git status\n")
    }

    @Test("A path that leaves the folder is told apart, however it is written")
    func outside() {
        let folder = "/tmp/project-control-approval-tests/work"
        #expect(!ApprovalDisplay.isOutside("src/main.swift", workspacePath: folder))
        #expect(!ApprovalDisplay.isOutside(folder + "/a/b", workspacePath: folder))
        #expect(ApprovalDisplay.isOutside("../elsewhere", workspacePath: folder))
        #expect(ApprovalDisplay.isOutside(folder + "-sibling/file", workspacePath: folder))
        #expect(ApprovalDisplay.isOutside("~/.zshrc", workspacePath: folder))
    }
}
