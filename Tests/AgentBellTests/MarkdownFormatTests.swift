import Foundation
import SwiftUI
import Testing
@testable import AgentBell

/// The format buttons of the note editor: what they put around the selection or before
/// its lines, and where the selection lands afterwards.
struct MarkdownFormatTests {
    private func apply(_ style: MarkdownStyle, to text: String, _ location: Int, _ length: Int = 0)
        -> (text: String, selection: NSRange) {
        let edit = style.edit(text, selection: NSRange(location: location, length: length))
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        return (result, edit.selection)
    }

    @Test func boldWrapsTheSelectionAndKeepsItSelected() {
        let out = apply(.bold, to: "先看日志", 1, 2)
        #expect(out.text == "先**看日**志")
        #expect(out.selection == NSRange(location: 3, length: 2))
    }

    @Test func boldAgainUnwrapsWhatItJustWrapped() {
        let out = apply(.bold, to: "先**看日**志", 3, 2)
        #expect(out.text == "先看日志")
        #expect(out.selection == NSRange(location: 1, length: 2))
    }

    @Test func boldWithNothingSelectedLeavesTheCursorBetweenTheMarks() {
        let out = apply(.bold, to: "ab", 1)
        #expect(out.text == "a****b")
        #expect(out.selection == NSRange(location: 3, length: 0))
    }

    @Test func italicAndInlineCodeWrapWithTheirOwnMarks() {
        #expect(apply(.italic, to: "abc", 0, 3).text == "*abc*")
        #expect(apply(.code, to: "make lint", 0, 9).text == "`make lint`")
    }

    @Test func codeOverSeveralLinesBecomesAFencedBlock() {
        let out = apply(.code, to: "a\nb", 0, 3)
        #expect(out.text == "```\na\nb\n```")
        #expect(out.selection == NSRange(location: 4, length: 3))
    }

    @Test func linkPutsTheCursorWhereTheAddressGoes() {
        let out = apply(.link, to: "设计稿", 0, 3)
        #expect(out.text == "[设计稿]()")
        #expect(out.selection == NSRange(location: 6, length: 0))
    }

    @Test func linkOnAnAddressPutsTheCursorWhereTheNameGoes() {
        let out = apply(.link, to: "https://example.com", 0, 19)
        #expect(out.text == "[](https://example.com)")
        #expect(out.selection == NSRange(location: 1, length: 0))
    }

    @Test func bulletsGoBeforeEveryLineTouched() {
        let out = apply(.bulletList, to: "一\n二\n三", 0, 3)
        #expect(out.text == "- 一\n- 二\n三")
        #expect(out.selection == NSRange(location: 0, length: 7))
    }

    @Test func bulletsAgainTakeThemAway() {
        #expect(apply(.bulletList, to: "- 一\n- 二", 0, 7).text == "一\n二")
    }

    @Test func numberedListCountsUp() {
        #expect(apply(.numberedList, to: "a\nb\nc", 0, 5).text == "1. a\n2. b\n3. c")
        #expect(apply(.numberedList, to: "1. a\n2. b", 0, 9).text == "a\nb")
    }

    @Test func headingReplacesAnotherLevelAndTogglesOff() {
        #expect(apply(.heading, to: "背景", 1).text == "## 背景")
        #expect(apply(.heading, to: "# 背景", 3).text == "## 背景")
        #expect(apply(.heading, to: "## 背景", 4).text == "背景")
    }

    @Test func aPrefixWithNothingSelectedMovesTheCursorAlong() {
        let out = apply(.quote, to: "第一行\n第二行", 5)
        #expect(out.text == "第一行\n> 第二行")
        #expect(out.selection == NSRange(location: 7, length: 0))
    }

    @Test func anEmptyNoteGetsThePrefix() {
        let out = apply(.bulletList, to: "", 0)
        #expect(out.text == "- ")
        #expect(out.selection == NSRange(location: 2, length: 0))
    }

    @Test func aSelectionEndingAtALineStartLeavesThatLineAlone() {
        #expect(apply(.bulletList, to: "a\nb", 0, 2).text == "- a\nb")
    }
}

/// Return in the chat field: which presses send and which start a line, for each choice
/// in Settings › 消息.
struct ChatSendKeyTests {
    @Test func returnSendsAndShiftOrOptionReturnStartsALine() {
        let key = ChatSendKey.returnKey
        #expect(key.action(for: []) == .send)
        #expect(key.action(for: .command) == .send)
        #expect(key.action(for: .shift) == .newline)
        #expect(key.action(for: .option) == .newline)
        #expect(key.action(for: .control) == nil)
    }

    @Test func commandReturnSendsAndPlainReturnStartsALine() {
        let key = ChatSendKey.commandReturn
        #expect(key.action(for: .command) == .send)
        #expect(key.action(for: []) == .newline)
        #expect(key.action(for: .shift) == .newline)
        #expect(key.action(for: .option) == .newline)
    }

    @Test func capsLockDoesNotChangeWhatReturnDoes() {
        #expect(ChatSendKey.returnKey.action(for: .capsLock) == .send)
        #expect(ChatSendKey.returnKey.action(for: [.capsLock, .shift]) == .newline)
    }

    @Test func returnSendsUntilSomeonePicksOtherwise() {
        #expect(ChatSendKey.default == .returnKey)
    }
}
