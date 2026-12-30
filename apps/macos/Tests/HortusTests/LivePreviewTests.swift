import AppKit
import HortusCore
import Testing
@testable import Hortus

@Suite(.serialized) @MainActor
struct LivePreviewTests {
    private func ready(_ fixture: EditingTests.Fixture) async throws {
        try await fixture.ready()
        for _ in 0..<500 {
            if !fixture.coordinator.styling.pending {
                fixture.layoutHost()
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("样式更新超时")
    }

    private func paragraphAttributedString(in view: DiagramTextView, forLineContaining needle: String) throws -> NSAttributedString {
        let source = view.string as NSString
        let found = source.range(of: needle)
        try #require(found.location != NSNotFound, "未找到目标片段: \(needle)")
        let line = source.lineRange(for: NSRange(location: found.location, length: 0))
        let storage = try #require(view.diagramStorage)
        let paragraph = try #require(storage.textContentStorage(storage, textParagraphWith: line))
        return paragraph.attributedString
    }

    private func visibleText(_ attributed: NSAttributedString) -> String {
        attributed.string
            .replacingOccurrences(of: "\u{2060}", with: "")
            .trimmingCharacters(in: .newlines)
    }

    private func lineHeight(in view: DiagramTextView, at offset: Int) throws -> CGFloat {
        let manager = try #require(view.textLayoutManager)
        let content = try #require(manager.textContentManager)
        let location = try #require(content.location(content.documentRange.location, offsetBy: offset))
        manager.ensureLayout(for: content.documentRange)
        let fragment = try #require(manager.textLayoutFragment(for: location))
        return fragment.layoutFragmentFrame.height
    }

    private func sendClick(
        to view: DiagramTextView,
        in window: NSWindow,
        at point: CGPoint,
        modifiers: NSEvent.ModifierFlags = [],
        timestamp: TimeInterval = 0,
        eventNumber: Int = 1
    ) throws {
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1
        ))
        let before = view.suppressedSuperMouseDownCountForTesting
        view.suppressSuperMouseDownForTesting = true
        defer { view.suppressSuperMouseDownForTesting = false }
        view.mouseDown(with: down)
        #expect(view.suppressedSuperMouseDownCountForTesting == before,
                "sendClick 未命中自定义拦截，已阻止落入 NSTextView.mouseDown 模态死等 (point=\(point))")
    }

    @Test func linkDraftRemainsVisibleUntilDestinationIsFilled() async throws {
        let line = "[标题]() 与 [空白](  ) 和 [正常](https://example.org/a_(b))"
        let f = try EditingTests.Fixture(line + "\n\n结尾")
        try await ready(f)
        f.view.setSelectedRange(NSRange(location: f.view.sourceUTF16Length, length: 0))
        f.layoutHost()
        let inactive = try paragraphAttributedString(in: f.view, forLineContaining: "标题")
        #expect(visibleText(inactive) == "[标题]() 与 [空白](  ) 和 正常")
        f.view.setSelectedRange(NSRange(location: line.utf16.count, length: 0))
        f.layoutHost()
        let active = try paragraphAttributedString(in: f.view, forLineContaining: "标题")
        #expect(visibleText(active) == line)
        await f.close()
    }

    @Test func diagramSourceStaysOpenThroughClosingFenceAtEOF() async throws {
        let source = "开头\n\n```mermaid\nflowchart TD\nA --> B\n```"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let view = f.view
        let block = try #require(view.blocks.first)
        let diagram = try #require(view.diagramViews[block.ordinal])
        view.setSelectedRange(NSRange(location: (source as NSString).range(of: "A -->").location, length: 0))
        f.layoutHost()
        #expect(view.expanded.contains(block.ordinal))
        #expect(diagram.isHidden)
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        f.layoutHost()
        #expect(view.expanded.contains(block.ordinal))
        #expect(diagram.isHidden)
        view.insertNewline(nil)
        try await ready(f)
        #expect(view.string == source + "\n")
        #expect(view.selectedRange() == NSRange(location: source.utf16.count + 1, length: 0))
        #expect(view.expanded.isEmpty)
        #expect(!diagram.isHidden)
        await f.close()
    }

    @Test func physicalLinesSurvivePasteUndoAndModeChanges() async throws {
        let source = "标题下面\n\n## 下一节"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let view = f.view
        let paste = "\n第一行😀\n第二行\n第三行"
        let offset = "标题下面".utf16.count
        let expected = "标题下面" + paste + "\n\n## 下一节"
        view.setSelectedRange(NSRange(location: offset, length: 0))
        view.insertText(paste, replacementRange: view.selectedRange())
        view.breakUndoCoalescing()
        try await ready(f)
        func check() throws {
            #expect(view.string == expected)
            let text = view.string as NSString
            var previous = -CGFloat.infinity
            for token in ["标题下面", "第一行", "第二行", "第三行", "下一节"] {
                let index = text.range(of: token).location
                let rect = try #require(view.characterLineRect(at: index))
                #expect(rect.minY > previous)
                previous = rect.minY
            }
        }
        try check()
        #expect(view.selectedRange().location == offset + paste.utf16.count)
        view.undoManager?.undo()
        try await ready(f)
        #expect(view.string == source)
        view.undoManager?.redo()
        try await ready(f)
        try check()
        view.setSourceMode(true)
        try await ready(f)
        view.setSourceMode(false)
        try await ready(f)
        try check()
        #expect(try await f.text() == expected)
        await f.close()
    }

    @Test func singleEditSchedulesPreviewOnlyOnce() async throws {
        let f = try EditingTests.Fixture("写作中\n\n$$\nx = y\n$$\n")
        try await ready(f)
        let view = f.view
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let before = view.layoutRefreshCount
        view.insertText("！", replacementRange: view.selectedRange())
        try await ready(f)
        #expect(view.layoutRefreshCount - before == 1)
        #expect(view.selectedRange().location == 4)
        #expect(!view.editingMathBlocks.isEmpty)
        #expect(try await f.text() == view.string)
        await f.close()
    }

    @Test func singleEditDefersPreviewUntilCompositionCommits() async throws {
        let f = try EditingTests.Fixture("前文\n\n$$\nx = y\n$$\n")
        try await ready(f)
        let view = f.view
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let before = view.layoutRefreshCount
        let implicit = NSRange(location: NSNotFound, length: 0)
        for candidate in ["p", "pi", "pin"] {
            view.setMarkedText(candidate, selectedRange: NSRange(location: candidate.utf16.count, length: 0),
                               replacementRange: implicit)
            await Task.yield()
            #expect(f.document.marked && view.hasMarkedText())
            #expect(view.layoutRefreshCount == before)
        }
        view.insertText("拼", replacementRange: implicit)
        try await ready(f)
        #expect(!f.document.marked && !view.hasMarkedText())
        #expect(view.layoutRefreshCount - before == 1)
        #expect(view.selectedRange() == NSRange(location: 3, length: 0))
        #expect(try await f.text() == "前文拼\n\n$$\nx = y\n$$\n")
        await f.close()
    }

    @Test func proseKeepsSourceLinesAndPreservesEditingOffsets() async throws {
        let source = """
        ### 传输接口

        从宏观层面来看，使用 KVSender 和 KVReceiver 来管理数据的发送与接收。 实际的数据传输在后台线程中进行，
        提供了一套 Python 接口，用于与该线程进行交互。 所有操作均为非阻塞式，且支持轮询传输过程的状态。

        ~~~python
        first()
        second()
        ~~~
        """
        let f = try EditingTests.Fixture(source)
        f.window.setContentSize(NSSize(width: 590, height: 540))
        try await ready(f)
        let ns = source as NSString
        let offset = ns.range(of: "提供").location
        func rect(_ needle: String) -> CGRect {
            let pos = (f.view.string as NSString).range(of: needle).location
            return f.view.firstRect(forCharacterRange: NSRange(location: pos, length: 1), actualRange: nil)
        }
        let left = rect("进行")
        let right = rect("提供")
        #expect(left.height > 0 && left.minY > right.minY)
        #expect(abs(rect("从宏").minX - right.minX) < 1)
        #expect(rect("状态").minY < right.minY)
        #expect(rect("first").minY > rect("second").minY)
        #expect(f.view.string == source)

        f.view.setSelectedRange(NSRange(location: offset, length: 0))
        f.layoutHost()
        #expect(rect("进行").minY > rect("提供").minY)
        f.view.insertText("新", replacementRange: f.view.selectedRange())
        f.view.breakUndoCoalescing()
        try await ready(f)
        let expected = ns.replacingCharacters(in: NSRange(location: offset, length: 0), with: "新")
        #expect(f.view.selectedRange().location == offset + 1)
        #expect(f.view.string == expected)
        #expect(try await f.text() == expected)
        #expect(rect("进行").minY > rect("新提供").minY)
        f.view.undoManager?.undo()
        try await ready(f)
        #expect(f.view.string == source)
        #expect(try await f.text() == source)
        await f.close()
    }

    @Test func proseKeepsParagraphBoundariesAndSupportsReverseEnumeration() async throws {
        let source = "首行\n次行\n末行\n\none\ntwo  \nthree\n\n末\n尾"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let storage = try #require(f.view.diagramStorage)
        func elements(_ reverse: Bool) -> [String] {
            var result: [String] = []
            _ = storage.enumerateTextElements(from: nil, options: reverse ? [.reverse] : []) { item in
                if let paragraph = item as? NSTextParagraph {
                    result.append(paragraph.attributedString.string)
                }
                return true
            }
            return result
        }
        let expected = ["首行\n", "次行\n", "末行\n", "\n", "one\n", "two  \n", "three\n", "\n", "末\n", "尾"]
        #expect(elements(false) == expected)
        #expect(elements(true) == Array(expected.reversed()))
        f.view.setSourceMode(true)
        try await ready(f)
        #expect(elements(false).joined() == source)
        f.view.setSourceMode(false)
        try await ready(f)
        #expect(elements(false) == expected)
        await f.close()
    }

    @Test func proseTypingBeforeHeadingKeepsNewLineFromFirstKeystroke() async throws {
        let intro = "## 3.1 整体设计\n\n请求到达 tokenizer 后，执行以下步骤："
        let suffix = "\n\n## 调度设计"
        let f = try EditingTests.Fixture(intro + suffix)
        try await ready(f)
        let view = f.view
        let end = intro.utf16.count
        let implicit = NSRange(location: NSNotFound, length: 0)
        view.setSelectedRange(NSRange(location: end, length: 0))
        view.insertNewline(nil)
        try await ready(f)
        func y(_ position: Int) -> CGFloat {
            view.firstRect(forCharacterRange: NSRange(location: position, length: 0), actualRange: nil).minY
        }
        let newLine = y(end + 1)
        #expect(newLine < y(end - 1))
        var expected = intro + "\n"
        for part in ["1", ".", "方大化工"] {
            if part == "方大化工" {
                view.setMarkedText("fang", selectedRange: NSRange(location: 4, length: 0), replacementRange: implicit)
                #expect(view.hasMarkedText())
                #expect(abs(y(view.markedRange().location) - newLine) <= 1)
            }
            view.insertText(part, replacementRange: implicit)
            expected += part
            try await ready(f)
            #expect(view.selectedRange() == NSRange(location: expected.utf16.count, length: 0))
            #expect(abs(y(view.selectedRange().location) - newLine) <= 1)
            #expect(view.string == expected + suffix)
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        try await ready(f)
        #expect(y(end + 1) < y(end - 1))
        #expect(try await f.text() == expected + suffix)
        await f.close()
    }

    @Test func proseTypingIntoBlankLinePreservesBothBoundaries() async throws {
        let f = try EditingTests.Fixture("前文\n\n后文")
        try await ready(f)
        let view = f.view
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertText("中间", replacementRange: view.selectedRange())
        try await ready(f)
        func y(_ index: Int) -> CGFloat {
            view.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil).minY
        }
        #expect(y(0) > y(3))
        #expect(y(3) > y(6))
        #expect(try await f.text() == "前文\n中间\n后文")
        await f.close()
    }

    @Test func proseTypingOnSuccessiveFinalLinesKeepsCaretBelowPreviousText() async throws {
        var expected = "## 标题\n\n// TODO:\n\nhh"
        let f = try EditingTests.Fixture(expected)
        try await ready(f)
        f.view.setSelectedRange(NSRange(location: expected.utf16.count, length: 0))
        func y(_ offset: Int) -> CGFloat {
            f.view.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil).minY
        }
        let first = expected.utf16.count - 1
        for word in ["hh", "继续"] {
            let previous = expected.utf16.count - 1
            f.view.insertNewline(nil)
            try await ready(f)
            let start = expected.utf16.count + 1
            #expect(y(start) < y(previous))
            if word == "继续" {
                f.view.setMarkedText("jixu", selectedRange: NSRange(location: 4, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
                #expect(f.view.hasMarkedText())
            }
            f.view.insertText(word, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await ready(f)
            expected += "\n" + word
            #expect(f.view.selectedRange() == NSRange(location: expected.utf16.count, length: 0))
            #expect(y(expected.utf16.count) < y(previous))
            #expect(y(start) < y(previous))
            if previous != first { #expect(y(previous) < y(first)) }
            #expect(f.view.string == expected)
        }
        #expect(try await f.text() == expected)
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        try await ready(f)
        #expect(y(expected.utf16.count - 1) < y(first))
        await f.close()
    }

    @Test func proseTypingAtEndKeepsLinesAfterScrollingAndEditingEarlierText() async throws {
        let source = "## 标题\n\n" + String(repeating: "中间段落\n\n", count: 55) + "原有\n正文\n\n// TODO:\n\n"
        let f = try EditingTests.Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try await ready(f)
        let clip = f.scroll.contentView
        func scroll(to y: CGFloat) {
            clip.scroll(to: CGPoint(x: 0, y: y))
            f.scroll.reflectScrolledClipView(clip)
            f.layoutHost()
        }
        let lines = ["第一行", "第二行", "第三行", "第四行", "第五行"]
        func checkLines() throws {
            let text = view.string as NSString
            func y(_ word: String) throws -> CGFloat {
                let range = text.range(of: word)
                try #require(range.location != NSNotFound)
                return try #require(view.characterLineRect(at: range.location)).minY
            }
            #expect(try y("原有") < y("正文"))
            for (a, b) in zip(lines, lines.dropFirst()) {
                #expect(try y(a) < y(b))
            }
        }
        scroll(to: view.maxScrollY)
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        for (index, line) in lines.enumerated() {
            if index > 0 { view.insertNewline(nil) }
            view.insertText(line, replacementRange: view.selectedRange())
        }
        try await ready(f)
        try checkLines()
        scroll(to: view.minScrollY)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        try await ready(f)
        scroll(to: view.maxScrollY)
        try checkLines()
        scroll(to: view.minScrollY)
        view.insertText("🍃", replacementRange: view.selectedRange())
        view.breakUndoCoalescing()
        try await ready(f)
        scroll(to: view.maxScrollY)
        try checkLines()
        view.undoManager?.undo()
        try await ready(f)
        scroll(to: view.maxScrollY)
        try checkLines()
        #expect(try await f.text() == source + lines.joined(separator: "\n"))
        await f.close()
    }

    @Test func proseTypingOnExistingEmptyLastLinePreservesIMEAndUndo() async throws {
        let source = "正文\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let end = NSRange(location: source.utf16.count, length: 0)
        let implicit = NSRange(location: NSNotFound, length: 0)
        f.view.setSelectedRange(end)
        f.view.setMarkedText("zi", selectedRange: NSRange(location: 2, length: 0), replacementRange: implicit)
        #expect(f.view.hasMarkedText())
        f.view.insertText("字", replacementRange: implicit)
        f.view.breakUndoCoalescing()
        try await ready(f)
        let first = NSRange(location: 0, length: 1)
        func y(_ range: NSRange) -> CGFloat {
            f.view.firstRect(forCharacterRange: range, actualRange: nil).minY
        }
        #expect(y(f.view.selectedRange()) < y(first))
        #expect(try await f.text() == source + "字")
        f.view.undoManager?.undo()
        try await ready(f)
        #expect(f.view.string == source)
        #expect(f.view.selectedRange() == end)
        f.view.insertText("末行", replacementRange: implicit)
        try await ready(f)
        #expect(y(end) < y(first))
        f.view.setSourceMode(true)
        try await ready(f)
        #expect(y(end) < y(first))
        f.view.setSourceMode(false)
        try await ready(f)
        #expect(y(end) < y(first))
        #expect(try await f.text() == source + "末行")
        await f.close()
    }

    @Test func proseReflowsAfterSplittingAndJoiningDuringEditing() async throws {
        let f = try EditingTests.Fixture("开头，\n继续\n\n下一段")
        try await ready(f)
        func y(_ needle: String) -> CGFloat {
            let position = (f.view.string as NSString).range(of: needle)
            return f.view.firstRect(forCharacterRange: position, actualRange: nil).minY
        }
        #expect(y("开头") > y("继续"))
        f.view.setSelectedRange(NSRange(location: 4, length: 0))
        f.view.insertNewline(nil)
        try await ready(f)
        #expect(f.view.string == "开头，\n\n继续\n\n下一段")
        #expect(y("开头") > y("继续"))
        f.view.deleteBackward(nil)
        try await ready(f)
        #expect(y("开头") > y("继续"))
        f.view.setMarkedText("zai", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(f.view.hasMarkedText())
        f.view.insertText("再", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await ready(f)
        #expect(try await f.text() == "开头，\n再继续\n\n下一段")
        #expect(y("开头") > y("再继续"))
        #expect(y("再继续") > y("下一段"))
        f.view.setSelectedRange(NSRange(location: 4, length: 0))
        f.view.deleteBackward(nil)
        try await ready(f)
        #expect(try await f.text() == "开头，再继续\n\n下一段")
        #expect(abs(y("开头") - y("再继续")) < 1)
        await f.close()
    }

    // MARK: - A1：按行实时预览投影与白名单完整度

    @Test func whitelistProjectionHidesAndTransformsInactiveLinesWhileKeepingLengthsEqual() async throws {
        let source = """
        ---
        title: LivePreview
        ---
        # 一级标题
        ## 闭合标题 ##
        ###### 六级标题
        # 
        正文含 **加粗**、__双下划线__、*斜体*、_单下划线_、***粗斜体***、~~删除线~~、`行内代码`、``含 `反引号` 的代码`` 与 ==高亮==。
        链接：[公开链接](https://example.org/docs) 与 [相邻A](https://a.test)[相邻B](https://b.test)%%紧邻注释%%。
        双链：[[目标笔记]]、[[长目标路径|友好别名]]、[[含\\|转义|真别名]]、[[纯转义\\|无别名]] 与 [[空别名|]]。
        - 无序一
          * 缩进无序二
        + 无序三
        - [ ] 待办一
          * [x] 已完成二
        + [X] 大写已完成三
        1. 有序一
        2) 有序二
        > 引用正文

        > [!note] 自定义提示标题

        > [!warning]

        > [!tip]
        ---
        ***
        ___
        保留元素：#标签/嵌套、脚注[^fn1]、%%行内注释%%、<!--HTML注释-->、![图片](missing.png)、![[未解析嵌入]]。
        ```swift
        let x = "**代码内不隐藏**"
        ```
        [^fn1]: 脚注定义正文
        尾行光标停靠点
        """
        let f = try EditingTests.Fixture(source)
        try await ready(f)

        // 将光标停在最末行，确保前面的全部示例行都处于非活动状态。
        let ns = source as NSString
        let tail = ns.range(of: "尾行光标停靠点")
        f.view.setSelectedRange(NSRange(location: tail.location, length: 0))
        f.layoutHost()

        // 1. 等长不变量：每一行投影的 UTF-16 长度必须严格等于原始行长度。
        var lineStart = 0
        let storage = try #require(f.view.diagramStorage)
        while lineStart < ns.length {
            let line = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            if let paragraph = storage.textContentStorage(storage, textParagraphWith: line) {
                #expect(paragraph.attributedString.length == line.length)
            }
            lineStart = NSMaxRange(line)
        }

        // 2. 标题隐藏 `# ` 与闭合 ` ##`，空白标题 `# ` 行高不坍缩。
        let h1 = try paragraphAttributedString(in: f.view, forLineContaining: "# 一级标题")
        #expect(visibleText(h1) == "一级标题")
        #expect((h1.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == NSColor.clear)
        #expect((h1.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 27)

        let h2 = try paragraphAttributedString(in: f.view, forLineContaining: "## 闭合标题 ##")
        #expect(visibleText(h2) == "闭合标题")

        let h6 = try paragraphAttributedString(in: f.view, forLineContaining: "###### 六级标题")
        #expect(visibleText(h6) == "六级标题")

        let blankHeadingRange = ns.range(of: "# \n")
        let blankHeadingHeight = try lineHeight(in: f.view, at: blankHeadingRange.location)
        #expect(blankHeadingHeight >= 24)

        // 3. 行内格式标记隐藏且保留语义样式。
        let inline = try paragraphAttributedString(in: f.view, forLineContaining: "**加粗**")
        #expect(visibleText(inline) == "正文含 加粗、双下划线、斜体、单下划线、粗斜体、删除线、行内代码、含 `反引号` 的代码 与 高亮。")
        let highlightPos = (inline.string as NSString).range(of: "高亮").location
        #expect(inline.attribute(.backgroundColor, at: highlightPos, effectiveRange: nil) == nil)
        #expect((inline.attribute(.inlinePill, at: highlightPos, effectiveRange: nil) as? Int) == InlinePillMask.highlight.rawValue)
        #expect(inline.attribute(.inlinePill, at: highlightPos - 1, effectiveRange: nil) == nil)
        #expect(inline.attribute(.backgroundColor, at: highlightPos - 1, effectiveRange: nil) == nil)

        // 4. 普通链接隐藏 `[` 与 `](url)`，相邻链接与紧邻注释不串扰。
        let links = try paragraphAttributedString(in: f.view, forLineContaining: "[公开链接]")
        #expect(visibleText(links) == "链接：公开链接 与 相邻A相邻B。")

        // 5. 双链隐藏 `[[`、`target|` 与 `]]`，正确处理 `\|` 转义，并保留 `1 << 18` 掩码供 ⌘+点击。
        let wikis = try paragraphAttributedString(in: f.view, forLineContaining: "[[长目标路径|友好别名]]")
        #expect(visibleText(wikis) == "双链：目标笔记、友好别名、真别名、纯转义\\|无别名 与 空别名。")
        let aliasRange = ns.range(of: "友好别名")
        #expect((f.coordinator.styling.mask(at: aliasRange.location) & (1 << 18)) != 0)

        // 6. 无序列表按层级转换为 `•`/`◦`/`▪` 并保留前导缩进，任务列表转换为 `☐`/`☑`，有序列表保持可见。
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "- 无序一")) == "• 无序一")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "  * 缩进无序二")) == "  ◦ 缩进无序二")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "+ 无序三")) == "• 无序三")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "- [ ] 待办一")) == "☐ 待办一")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "  * [x] 已完成二")) == "  ☑ 已完成二")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "+ [X] 大写已完成三")) == "☑ 大写已完成三")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "1. 有序一")) == "1. 有序一")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "2) 有序二")) == "2) 有序二")

        // 7. 引用与 Callout 标题。
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "> 引用正文")) == "引用正文")
        let customCallout = try paragraphAttributedString(in: f.view, forLineContaining: "> [!note] 自定义提示标题")
        #expect(visibleText(customCallout) == "自定义提示标题")
        let warningCallout = try paragraphAttributedString(in: f.view, forLineContaining: "> [!warning]")
        #expect(visibleText(warningCallout) == "Warning")
        let tipCallout = try paragraphAttributedString(in: f.view, forLineContaining: "> [!tip]")
        #expect(visibleText(tipCallout) == "Tip")

        // 8. 水平分隔线源码隐藏且行高不坍缩，渲染表面覆盖整行宽度。
        for rule in ["---\n***", "***\n___", "___\n保留"] {
            let loc = ns.range(of: rule).location
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            let projected = try #require(storage.textContentStorage(storage, textParagraphWith: line)).attributedString
            #expect(visibleText(projected).isEmpty)
            #expect(try lineHeight(in: f.view, at: loc) >= 16)
            let manager = try #require(f.view.textLayoutManager)
            let content = try #require(manager.textContentManager)
            let textLoc = try #require(content.location(content.documentRange.location, offsetBy: loc))
            let fragment = try #require(manager.textLayoutFragment(for: textLoc) as? NoteLayoutFragment)
            #expect((fragment.sourceMask & 32768) != 0)
            #expect(fragment.renderingSurfaceBounds.width >= fragment.noticeWidth - 1)
        }

        // 9. 属性头、围栏与注释折叠，脚注用阅读态编号，媒体投影继续沿用既有路径。
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "title: LivePreview")) == "")
        let fmOpen = try #require(storage.textContentStorage(storage, textParagraphWith: ns.lineRange(for: NSRange(location: 0, length: 0)))).attributedString
        #expect(visibleText(fmOpen) == "")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "```swift")) == "")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "let x =")) == "let x = \"**代码内不隐藏**\"")
        let preservedLine = ns.lineRange(for: ns.range(of: "保留元素："))
        let styledPreserved = f.coordinator.styling.paragraph(
            try #require(f.view.textStorage?.attributedSubstring(from: preservedLine)),
            range: preservedLine,
            in: f.view
        )
        let livePreserved = LivePreviewProjection.project(
            styledPreserved,
            range: preservedLine,
            styling: f.coordinator.styling,
            fontSize: f.view.bodyFontSize,
            footnotes: f.view.editingTypography.footnotes
        )
        #expect(visibleText(livePreserved) == "保留元素：#标签/嵌套、脚注[1]、、、![图片](missing.png)、![[未解析嵌入]]。")
        // 含图片/嵌入的行在 DiagramContentStorage 中仍正常走现有 mediaProjection，不冲突。
        #expect(!f.view.mediaBlocks.isEmpty)
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "[^fn1]:")) == "[1] 脚注定义正文")

        // 10. 光标进入任意行立即展开源码，离开即恢复实时预览。
        let h1Loc = ns.range(of: "# 一级标题").location
        f.view.setSelectedRange(NSRange(location: h1Loc + 3, length: 0))
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 一级标题")) == "# 一级标题")
        let calloutLoc = ns.range(of: "> [!warning]").location
        f.view.setSelectedRange(NSRange(location: calloutLoc + 2, length: 0))
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 一级标题")) == "一级标题")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "> [!warning]")) == "> [!warning]")

        // 11. 选区末尾恰好落在下一行行首时，不误展开下一行。
        let firstHeadingLine = ns.lineRange(for: NSRange(location: h1Loc, length: 0))
        f.view.setSelectedRange(firstHeadingLine)
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 一级标题")) == "# 一级标题")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "## 闭合标题 ##")) == "闭合标题")

        await f.close()
    }

    @Test func mermaidFilesAreExemptFromLivePreviewHiding() async throws {
        let source = "flowchart TB\nA[**NotBold**] --> B[[Node]]\n"
        let f = try EditingTests.Fixture(source, path: "diagram.mmd")
        try await ready(f)
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        let secondLine = try paragraphAttributedString(in: f.view, forLineContaining: "A[**NotBold**]")
        #expect(visibleText(secondLine) == "A[**NotBold**] --> B[[Node]]")
        await f.close()
    }

    // MARK: - A2-①：鼠标点击非活动行正文文字后展开源码且光标落在正确位置

    @Test func clickingInactiveLineTextExpandsSourceAndPlacesCaretOnClickedBodyCharacter() async throws {
        let source = "# 顶行\n前缀 **目标文字** 后缀\n链接 [[超长目标笔记名称|短别名]] 结尾\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        // 光标停在顶行，第二行与第三行处于非活动实时预览态。
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "**目标文字**")) == "前缀 目标文字 后缀")

        // 点击非活动行中“目标文字”的“文”字：验证 TextKit 2 命中非活动投影行后给出真实正文偏移，
        // 选区落点随即展开源码且光标准确停在该正文字符处。
        let targetChar = ns.range(of: "文")
        let screenRect = f.view.firstRect(forCharacterRange: targetChar, actualRange: nil)
        #expect(!screenRect.isEmpty)
        let windowPoint = f.window.convertPoint(fromScreen: CGPoint(x: screenRect.minX + 1, y: screenRect.midY))
        let localPoint = f.view.convert(windowPoint, from: nil)
        let hitIndex = f.view.characterIndexForInsertion(at: localPoint)
        #expect(hitIndex == targetChar.location || hitIndex == targetChar.location + 1)

        f.view.setSelectedRange(NSRange(location: hitIndex, length: 0))
        f.layoutHost()

        let caret = f.view.selectedRange().location
        #expect(caret == targetChar.location || caret == targetChar.location + 1)
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "**目标文字**")) == "前缀 **目标文字** 后缀")

        // 再点击第三行非活动双链别名里的“别”字。
        let aliasChar = ns.range(of: "别")
        let aliasRect = f.view.firstRect(forCharacterRange: aliasChar, actualRange: nil)
        #expect(!aliasRect.isEmpty)
        let aliasWinPt = f.window.convertPoint(fromScreen: CGPoint(x: aliasRect.minX + 1, y: aliasRect.midY))
        let aliasLocalPt = f.view.convert(aliasWinPt, from: nil)
        let aliasHit = f.view.characterIndexForInsertion(at: aliasLocalPt)
        #expect(aliasHit == aliasChar.location || aliasHit == aliasChar.location + 1)

        f.view.setSelectedRange(NSRange(location: aliasHit, length: 0))
        f.layoutHost()

        let aliasCaret = f.view.selectedRange().location
        #expect(aliasCaret == aliasChar.location || aliasCaret == aliasChar.location + 1)
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "[[超长目标笔记名称|短别名]]")) == "链接 [[超长目标笔记名称|短别名]] 结尾")
        // 离开第二行后，第二行自动折叠回实时预览。
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "**目标文字**")) == "前缀 目标文字 后缀")

        await f.close()
    }

    // MARK: - A2-②：非活动行复选框直接点击切换 [ ] ↔ [x]

    @Test func clickingCheckboxOnInactiveTaskLineTogglesWithoutExpandingSource() async throws {
        let source = "# 顶部标题\n- [ ] 非活动任务一\n  * [x] 缩进已完成任务\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        // 光标留在第一行，第二、三行处于非活动实时预览态。
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "非活动任务一")) == "☐ 非活动任务一")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "缩进已完成任务")) == "  ☑ 缩进已完成任务")

        // 点击第二行非活动复选框 `☐`（位于行首 `-` 处）。
        let task1Line = ns.range(of: "- [ ] 非活动任务一")
        let box1Rect = f.view.firstRect(forCharacterRange: NSRange(location: task1Line.location, length: 1), actualRange: nil)
        try #require(!box1Rect.isEmpty)
        let point1 = f.window.convertPoint(fromScreen: CGPoint(x: box1Rect.midX, y: box1Rect.midY))
        try sendClick(to: f.view, in: f.window, at: point1, timestamp: 0, eventNumber: 1)
        f.layoutHost()

        #expect(f.view.string.contains("- [x] 非活动任务一"))
        #expect(f.view.selectedRange() == NSRange(location: 0, length: 0))
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "非活动任务一")) == "☑ 非活动任务一")

        // 再次点击切回 `[ ]`。
        let box1AgainRect = f.view.firstRect(forCharacterRange: NSRange(location: task1Line.location, length: 1), actualRange: nil)
        try #require(!box1AgainRect.isEmpty)
        let point1Again = f.window.convertPoint(fromScreen: CGPoint(x: box1AgainRect.midX, y: box1AgainRect.midY))
        try sendClick(to: f.view, in: f.window, at: point1Again, timestamp: 0.1, eventNumber: 2)
        f.layoutHost()
        #expect(f.view.string.contains("- [ ] 非活动任务一"))
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "非活动任务一")) == "☐ 非活动任务一")

        // 点击第三行带缩进的 `* [x]` 复选框。
        let task2Marker = (f.view.string as NSString).range(of: "* [x]")
        let box2Rect = f.view.firstRect(forCharacterRange: NSRange(location: task2Marker.location, length: 1), actualRange: nil)
        try #require(!box2Rect.isEmpty)
        let point2 = f.window.convertPoint(fromScreen: CGPoint(x: box2Rect.midX, y: box2Rect.midY))
        try sendClick(to: f.view, in: f.window, at: point2, timestamp: 0.2, eventNumber: 3)
        f.layoutHost()
        #expect(f.view.string.contains("  * [ ] 缩进已完成任务"))
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "缩进已完成任务")) == "  ☐ 缩进已完成任务")

        // 单步撤销恢复第三行勾选状态。
        f.view.undoManager?.undo()
        f.layoutHost()
        #expect(f.view.string.contains("  * [x] 缩进已完成任务"))
        #expect(try await f.text() == f.view.string)

        await f.close()
    }

    // MARK: - A2-③：跨行选择 + ⌘C 复制得到完整原始 Markdown 源码

    @Test func multiLineSelectionExpandsTouchedLinesAndCopiesRawMarkdownSource() async throws {
        let source = "# 标题\n**加粗**与[链接](https://example.org)\n- [ ] 待办与[[目标|别名]]\n> 引用行\n尾行\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        let start = ns.range(of: "# 标题").location
        let end = NSMaxRange(ns.range(of: "> 引用行"))
        let selection = NSRange(location: start, length: end - start)
        f.view.setSelectedRange(selection)
        f.layoutHost()

        // 选区覆盖的全部行均展开源码，未被选中的尾行不展开。
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 标题")) == "# 标题")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "**加粗**")) == "**加粗**与[链接](https://example.org)")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "[[目标|别名]]")) == "- [ ] 待办与[[目标|别名]]")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "> 引用行")) == "> 引用行")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes(f.view.writablePasteboardTypes, owner: nil)
        #expect(f.view.writeSelection(to: pasteboard, types: f.view.writablePasteboardTypes))
        let copied = try #require(pasteboard.string(forType: .string))
        #expect(copied == ns.substring(with: selection))
        #expect(!copied.contains("\u{2060}"))
        #expect(!copied.contains("☐"))
        #expect(!copied.contains("•"))

        await f.close()
    }

    // MARK: - A2-④：切行与投影刷新零污染 UndoManager

    @Test func lineSwitchingAndLivePreviewRefreshNeverPolluteUndoManager() async throws {
        let source = "# 第一行\n**第二行**\n- [ ] 第三行\n> 第四行\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        // 纯切行不能产生撤销记录，也不标脏文档。
        #expect(f.view.undoManager?.canUndo != true)
        f.view.setSelectedRange(NSRange(location: ns.range(of: "**第二行**").location, length: 0))
        f.view.setSelectedRange(NSRange(location: ns.range(of: "- [ ] 第三行").location, length: 0))
        f.view.setSelectedRange(NSRange(location: ns.range(of: "> 第四行").location, length: 0))
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(f.view.undoManager?.canUndo != true)
        #expect(!f.document.dirty)

        // 输入 -> 移走多行 -> 移回 -> ⌘Z 准确撤销输入。
        let insertAt = NSMaxRange(ns.range(of: "# 第一行"))
        f.view.setSelectedRange(NSRange(location: insertAt, length: 0))
        f.view.breakUndoCoalescing()
        f.view.insertText("新增文字", replacementRange: NSRange(location: insertAt, length: 0))
        f.view.breakUndoCoalescing()
        try await ready(f)
        #expect(f.view.string.contains("# 第一行新增文字"))

        let afterInsert = f.view.string as NSString
        f.view.setSelectedRange(NSRange(location: afterInsert.range(of: "**第二行**").location, length: 0))
        f.view.setSelectedRange(NSRange(location: afterInsert.range(of: "> 第四行").location, length: 0))
        f.view.setSelectedRange(NSRange(location: 0, length: 0))

        #expect(f.view.undoManager?.canUndo == true)
        f.view.undoManager?.undo()
        try await ready(f)
        #expect(f.view.string == source)
        #expect(f.view.undoManager?.canUndo != true)
        #expect(try await f.text() == source)

        await f.close()
    }

    // MARK: - A2-⑤：⌘F 搜索命中隐藏 URL / 标记内部关键词时自动展开该行并精准选中

    @Test func findExpandsInactiveLineWhenMatchIsInsideHiddenURLOrWikiTarget() async throws {
        let source = "起始行\n见 [文档标题](https://hidden-host.example/secret-token) 与 [[hidden-wiki-note|显示别名]]。\n末尾行\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "文档标题")) == "见 文档标题 与 显示别名。")

        // 通过系统 NSTextFinder 查找栏搜索隐藏 URL 中的关键词。
        func findAction(_ action: NSTextFinder.Action) {
            let item = NSMenuItem()
            item.tag = action.rawValue
            f.view.performFindPanelAction(item)
        }
        func textFields(in view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { textFields(in: $0) }
        }
        findAction(.showFindInterface)
        #expect(f.view.enclosingScrollView?.isFindBarVisible == true)
        let findBar = try #require(f.view.enclosingScrollView?.findBarView)
        let searchField = try #require(textFields(in: findBar).first { $0.isEditable })

        searchField.stringValue = "secret-token"
        if let action = searchField.action {
            NSApp.sendAction(action, to: searchField.target, from: searchField)
        }
        findAction(.nextMatch)
        f.layoutHost()

        let expectedURL = ns.range(of: "secret-token")
        #expect(f.view.selectedRange() == expectedURL)
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "文档标题"))
            == "见 [文档标题](https://hidden-host.example/secret-token) 与 [[hidden-wiki-note|显示别名]]。")

        // 切回起始行折叠后，再搜索隐藏双链目标名中的关键词。
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "文档标题")) == "见 文档标题 与 显示别名。")

        searchField.stringValue = "hidden-wiki-note"
        if let action = searchField.action {
            NSApp.sendAction(action, to: searchField.target, from: searchField)
        }
        findAction(.nextMatch)
        f.layoutHost()

        let expectedTarget = ns.range(of: "hidden-wiki-note")
        #expect(f.view.selectedRange() == expectedTarget)
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "文档标题"))
            == "见 [文档标题](https://hidden-host.example/secret-token) 与 [[hidden-wiki-note|显示别名]]。")

        await f.close()
    }

    // MARK: - A2-⑥：中文 IME 组合输入期间不破坏 markedRange() 与提交

    // 行框和插入点一致时字形仍可能错位，直接检查 TextKit 实际绘制的底边。
    @Test(arguments: [15.0, 16.0, 20.0])
    func mixedBodyGlyphsAlignAcrossScripts(_ size: Double) async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.chineseFont = "PingFang SC"
        let source = "KVCache 重用 Prefill"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        f.coordinator.update(NoteText(
            text: source, path: f.path, vault: f.vault.path, fontSize: size,
            service: f.service, core: f.core, document: f.document,
            remember: { _, _ in }, bodyFont: "Helvetica Neue", codeFont: "Menlo"
        ))
        try await ready(f)
        let manager = try #require(f.view.textLayoutManager)
        let fragment = try #require(manager.textLayoutFragment(for: manager.documentRange.location))
        let line = try #require(fragment.textLineFragments.first)
        let scale: CGFloat = 4
        let width = Int(ceil(fragment.layoutFragmentFrame.width * scale))
        let height = Int(ceil(fragment.layoutFragmentFrame.height * scale))
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        fragment.draw(at: .zero, in: bitmap)
        NSGraphicsContext.restoreGraphicsState()
        let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
        func bottom(_ word: String) throws -> Int {
            let range = (source as NSString).range(of: word)
            let left = max(0, Int((line.typographicBounds.minX + line.locationForCharacter(at: range.location).x) * scale))
            let right = min(width, Int((line.typographicBounds.minX + line.locationForCharacter(at: NSMaxRange(range)).x) * scale))
            try #require(right > left)
            return try #require((0..<height).last { row in
                (left..<right).contains { x in pixels[(row * width + x) * 4 + 3] >= 128 }
            })
        }
        let han = try bottom("重用")
        for word in ["KVCache", "Prefill"] {
            let latin = try bottom(word)
            #expect(abs(latin - han) <= 2, "\(word) 与中文底边偏差 \(CGFloat(latin - han) / scale) pt")
        }
        await f.close()
    }

    @Test(arguments: [15.0, 16.0, 20.0])
    func mixedBodyLineKeepsHeightWhileTypingChinese(_ size: Double) async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.chineseFont = "PingFang SC"
        let source = "4. Decoding\n\nhello\n\n## 四、调度设计"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        f.coordinator.update(NoteText(
            text: source, path: f.path, vault: f.vault.path, fontSize: size,
            service: f.service, core: f.core, document: f.document,
            remember: { _, _ in }, bodyFont: "Helvetica Neue", codeFont: "Menlo"
        ))
        try await ready(f)
        let view = f.view
        let start = (source as NSString).range(of: "hello").location
        view.setSelectedRange(NSRange(location: start + 5, length: 0))
        f.layoutHost()
        let implicit = NSRange(location: NSNotFound, length: 0)
        func metrics() throws -> [CGFloat] {
            let heading = (view.string as NSString).range(of: "调度设计").location
            let text = try #require(view.characterLineRect(at: start))
            let next = try #require(view.characterLineRect(at: heading))
            let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
            let manager = try #require(view.textLayoutManager)
            let content = try #require(manager.textContentManager)
            let location = try #require(content.location(content.documentRange.location, offsetBy: start))
            let fragment = try #require(manager.textLayoutFragment(for: location))
            let line = try #require(fragment.textLineFragments.first)
            return [text.minY, text.height, next.minY, caret.minY, caret.height,
                    fragment.layoutFragmentFrame.minY + line.glyphOrigin.y]
        }
        let initial = try metrics()
        func check() throws {
            let current = try metrics()
            #expect(zip(current, initial).allSatisfy { abs($0 - $1) <= 0.01 }, "排版度量 \(initial) → \(current)")
        }
        view.insertText("，", replacementRange: implicit)
        try await ready(f)
        try check()
        view.deleteBackward(nil)
        try await ready(f)
        try check()
        view.insertText(" ", replacementRange: implicit)
        view.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: implicit)
        f.layoutHost()
        #expect(view.hasMarkedText())
        try check()
        view.insertText("你好", replacementRange: implicit)
        try await ready(f)
        try check()
        #expect(try await f.text() == source.replacingOccurrences(of: "hello", with: "hello 你好"))
        // 反向输入也保持同样的行框和基线。
        view.setSelectedRange(NSRange(location: start, length: "hello ".utf16.count))
        view.deleteBackward(nil)
        try await ready(f)
        try check()
        view.setSelectedRange(NSRange(location: start + 2, length: 0))
        view.insertText(" hello", replacementRange: implicit)
        try await ready(f)
        try check()
        #expect(try await f.text() == source.replacingOccurrences(of: "hello", with: "你好 hello"))
        await f.close()
    }

    @Test func mixedBodyFontsKeepCodeAndDocumentIntact() async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        let source = "Start\n\n👨‍💻 中文，SGLang 42 **加粗** `行内code`\n\n~~~swift\n// 代码\n~~~\n"
        let f = try ReadingTests.Fixture(source)
        try await ready(f.editing)
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        func font(_ token: String) throws -> NSFont {
            let paragraph = try paragraphAttributedString(in: f.view, forLineContaining: token)
            let index = (paragraph.string as NSString).range(of: token).location
            try #require(index != NSNotFound)
            return try #require(paragraph.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
        }

        let regular = try font("SGLang")
        let mono = try font("行内")
        let family = "Songti SC"
        let chinese = AppFonts.bodyFont(family: family, size: regular.pointSize)
        #expect(chinese.familyName != regular.familyName)
        ReadingColumnLayout.writing.chineseFont = family
        f.editing.layoutHost()
        func checkFonts() throws {
            #expect(try font("中文").fontName == chinese.fontName)
            #expect(try font("，").fontName == chinese.fontName)
            #expect(try font("SGLang").fontName == regular.fontName)
            #expect(try font("42").fontName == regular.fontName)
            let bold = AppFonts.bodyFont(family: family, size: regular.pointSize, weight: .bold)
            #expect(try font("加粗").fontName == bold.fontName)
            #expect(try font("行内").fontName == mono.fontName)
            #expect(try font("代码").fontName == mono.fontName)
        }
        try checkFonts()
        #expect(f.view.string == source)
        #expect(f.view.selectedRange().location == 0)
        try await f.start()
        try checkFonts()
        ReadingColumnLayout.writing.chineseFont = "Missing-Hortus-Family"
        #expect(try font("中文").fontName == regular.fontName)
        #expect(try await f.editing.text() == source)
        #expect(!f.document.dirty)
        await f.close()
    }

    @Test func chineseRangesRespectUTF16AndGraphemeBoundaries() {
        let text = "👩‍💻𠀀中\u{E0100}，API 12。"
        let ranges = AppFonts.chineseRanges(in: text)
        #expect(ranges.map { (text as NSString).substring(with: $0) } == ["𠀀中\u{E0100}，", "。"])
    }

    @Test func chineseIMECompositionFreezesLivePreviewInvalidationAndPreservesMarkedRange() async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.chineseFont = "Songti SC"
        let source = "# 标题\n正文 **加粗** 词\n- 列表项\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        let bodyLine = ns.range(of: "正文 **加粗** 词")
        f.view.setSelectedRange(NSRange(location: bodyLine.location + 2, length: 0))
        f.layoutHost()
        let invalidationsBefore = f.view.livePreviewInvalidationCount

        f.view.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(f.view.hasMarkedText())
        let marked = f.view.markedRange()
        #expect(marked.length == 8)
        let storedMarked = try #require(f.view.textStorage?.attributedSubstring(from: marked))
        // 组合期间不触发实时预览属性失效，且组合所在行保持展开与原生标记属性。
        #expect(f.view.livePreviewInvalidationCount == invalidationsBefore)
        let activeParagraph = try paragraphAttributedString(in: f.view, forLineContaining: "zhongwen")
        #expect(visibleText(activeParagraph).contains("**加粗**"))
        let localMarked = (activeParagraph.string as NSString).range(of: "zhongwen")
        #expect(localMarked.location != NSNotFound)
        #expect(activeParagraph.attributedSubstring(from: localMarked).isEqual(to: storedMarked))

        // 提交中文后自然同步内容与样式，切行后正常恢复实时预览。
        f.view.insertText("中文", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await ready(f)
        #expect(!f.view.hasMarkedText())
        #expect(f.view.string.contains("正文中文 **加粗** 词"))
        #expect(try await f.text() == f.view.string)

        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "**加粗**")) == "正文中文 加粗 词")

        await f.close()
    }

    @Test func leftRightCrossLineAndCommandClickOnInactiveWikiAliasWork() async throws {
        let source = "# 标题\n见 [[长目标笔记|友好别名]] 文本\n"
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        // 光标从第一行末尾右移跨入第二行，第一行折叠、第二行展开；再左移回到第一行。
        let line0End = ns.range(of: "# 标题").length
        f.view.setSelectedRange(NSRange(location: line0End, length: 0))
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 标题")) == "# 标题")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "友好别名")) == "见 友好别名 文本")

        f.view.moveRight(nil)
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 标题")) == "标题")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "友好别名")) == "见 [[长目标笔记|友好别名]] 文本")

        f.view.moveLeft(nil)
        f.layoutHost()
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "# 标题")) == "# 标题")
        #expect(visibleText(try paragraphAttributedString(in: f.view, forLineContaining: "友好别名")) == "见 友好别名 文本")

        // 非活动行上 ⌘+点击 双链别名可直接触发跳转回调。
        var clickedPosition: Int?
        f.view.onCommandLink = { clickedPosition = $0 }
        let aliasChar = ns.range(of: "友")
        let aliasRect = f.view.firstRect(forCharacterRange: aliasChar, actualRange: nil)
        try #require(!aliasRect.isEmpty)
        let winPt = f.window.convertPoint(fromScreen: CGPoint(x: aliasRect.midX, y: aliasRect.midY))
        try sendClick(to: f.view, in: f.window, at: winPt, modifiers: [.command], timestamp: 0, eventNumber: 20)
        let hit = try #require(clickedPosition)
        let wikiRange = ns.range(of: "长目标笔记|友好别名")
        #expect(NSLocationInRange(hit, wikiRange))

        await f.close()
    }

    // MARK: - A2-⑦：切行仅做受影响行局部属性失效，不触发全篇重排

    @Test func lineSwitchOnlyInvalidatesSymmetricDifferenceRangesInLongDocument() async throws {
        var lines: [String] = []
        lines.reserveCapacity(8000)
        for index in 0..<8000 {
            lines.append("第 \(index) 行：**加粗\(index)** 与 [链接\(index)](https://example.org/doc/\(index)) 和 [[目标笔记\(index)|别名\(index)]] 保持流畅编辑体验。")
        }
        let source = lines.joined(separator: "\n") + "\n"
        #expect(source.utf8.count >= 1_000_000)
        let f = try EditingTests.Fixture(source)
        try await ready(f)
        let ns = source as NSString

        let line10 = ns.lineRange(for: ns.range(of: "第 10 行"))
        let line11 = ns.lineRange(for: ns.range(of: "第 11 行"))
        let line6000 = ns.lineRange(for: ns.range(of: "第 6000 行"))

        f.view.setSelectedRange(NSRange(location: line10.location, length: 0))
        let countAfterLine10 = f.view.livePreviewInvalidationCount
        let styleAppsBefore = f.coordinator.styling.applications

        // 同一行内移动光标：零属性失效。
        f.view.setSelectedRange(NSRange(location: line10.location + 8, length: 0))
        #expect(f.view.livePreviewInvalidationCount == countAfterLine10)

        // 跨 5990 行跳转：仅失效 line10 与 line6000 两行，绝不失效全篇。
        let charsBeforeJump = f.view.livePreviewInvalidatedCharacters
        f.view.setSelectedRange(NSRange(location: line6000.location, length: 0))
        #expect(f.view.livePreviewInvalidationCount == countAfterLine10 + 1)
        #expect(f.view.lastLivePreviewInvalidatedRanges == [line10, line6000])
        let deltaChars = f.view.livePreviewInvalidatedCharacters - charsBeforeJump
        #expect(deltaChars == line10.length + line6000.length)
        #expect(deltaChars < ns.length / 500)

        // 跳到 line11 后连续上下移动 100 次，验证零重算及单步耗时，给 CI 调度抖动留出余量。
        f.view.setSelectedRange(NSRange(location: line11.location, length: 0))
        f.view.maximumMainWorkMilliseconds = 0
        for step in 0..<50 {
            let target = ns.lineRange(for: ns.range(of: "第 \(12 + step) 行"))
            f.view.setSelectedRange(NSRange(location: target.location, length: 0))
        }
        for step in (0..<50).reversed() {
            let target = ns.lineRange(for: ns.range(of: "第 \(12 + step) 行"))
            f.view.setSelectedRange(NSRange(location: target.location, length: 0))
        }
        #expect(f.coordinator.styling.applications == styleAppsBefore)
        let budgetMs = ProcessInfo.processInfo.environment["CI"] != nil ? 32.0 : 16.0
        #expect(f.view.maximumMainWorkMilliseconds < budgetMs)
        #expect(!f.document.dirty)
        #expect(f.view.undoManager?.canUndo != true)
        print("1 MiB 局部切行失效：utf8=\(source.utf8.count) utf16=\(ns.length) jump_chars=\(deltaChars) max_main_ms=\(String(format: "%.3f", f.view.maximumMainWorkMilliseconds))")

        await f.close()
    }

    @Test(arguments: ["math", "code", "diagram", "link", "inline"])
    func previewExitKeepsDestinationLineStable(_ kind: String) async throws {
        let block: String
        switch kind {
        case "math": block = "$$\n" + String(repeating: "a +\n", count: 9) + "b\n$$"
        case "code": block = "~~~swift\nlet x = 1\n~~~"
        case "diagram": block = "~~~mermaid\nflowchart TD\nA --> B --> C --> D\n~~~"
        case "link": block = "[正文](https://example.com/" + String(repeating: "link/", count: 90) + ")"
        default: block = "$" + String(repeating: "x + ", count: 90) + "y$"
        }
        let padding = String(repeating: "前后正文\n\n", count: 24)
        let source = padding + block + "\n\n输入位置\n\n" + padding
        let f = try EditingTests.Fixture(source)
        f.view.minimumDocumentHeightForTesting = 0
        try await ready(f)
        let target = (source as NSString).range(of: "输入位置").location
        f.view.setSelectedRange(NSRange(location: padding.utf16.count + 1, length: 0))
        f.layoutHost()
        f.view.restoreViewportAnchor(location: target, offset: 290)
        f.layoutHost()
        let before = try #require(f.view.viewportOffsetForCharacter(at: target))
        f.view.setSelectedRange(NSRange(location: target, length: 0))
        f.layoutHost()
        let after = try #require(f.view.characterLineRect(at: target)).minY - f.view.effectiveVisibleRect.minY
        #expect(abs(after - before) <= 3, "\(kind) before=\(before), after=\(after)")
        #expect(f.view.selectedRange() == NSRange(location: target, length: 0))
        #expect(f.view.string == source)
        await f.close()
    }

    @Test(arguments: [false, true])
    func previewInstallInsideViewportKeepsTypingLineStable(moveDuringRender: Bool) async throws {
        let padding = String(repeating: "前后正文\n\n", count: 20)
        let source = padding + "$$\na + b\n$$\n\n输入位置\n\n" + padding
        let f = try EditingTests.Fixture(source)
        f.view.minimumDocumentHeightForTesting = 0
        try await ready(f)
        let target = (source as NSString).range(of: "输入位置").location
        f.view.setSelectedRange(NSRange(location: target, length: 0))
        f.view.clearAttachedContent()
        f.layoutHost()
        f.view.restoreViewportAnchor(location: target, offset: 320)
        f.layoutHost()
        f.coordinator.schedule(force: true)
        let caret = moveDuringRender ? target + 1 : target
        if moveDuringRender {
            f.coordinator.userDidInteract()
            f.view.setSelectedRange(NSRange(location: caret, length: 0))
        }
        let before = try #require(f.view.viewportOffsetForCharacter(at: caret))
        try await ready(f)
        #expect(f.view.mathViews.count == 1)
        #expect(f.view.selectedRange() == NSRange(location: caret, length: 0))
        let after = try #require(f.view.characterLineRect(at: caret)).minY - f.view.effectiveVisibleRect.minY
        #expect(abs(after - before) <= 3, "before=\(before), after=\(after)")
        await f.close()
    }

    @Test func previewDelayedCodeFoldingPreservesVisibleCaretOnly() async throws {
        let padding = String(repeating: "正文\n\n", count: 30)
        let source = padding + "~~~swift\nlet number = 42\n~~~\n\n输入位置\n\n" + padding
        let f = try EditingTests.Fixture(source)
        f.view.minimumDocumentHeightForTesting = 0
        try await ready(f)
        let target = (source as NSString).range(of: "输入位置").location
        let styles = f.view.editingTypography
        try #require(styles.blocks.contains(where: { $0.isFencedCode }))
        f.view.setSelectedRange(NSRange(location: target, length: 0))
        f.view.installEditingTypography(EditingTypography())
        f.layoutHost()
        f.view.restoreViewportAnchor(location: target, offset: 300)
        f.layoutHost()
        let before = try #require(f.view.viewportOffsetForCharacter(at: target))
        f.coordinator.willApplyStyles()
        f.view.installEditingTypography(styles)
        f.coordinator.didApplyStyles()
        f.layoutHost()
        let after = try #require(f.view.viewportOffsetForCharacter(at: target))
        #expect(abs(after - before) <= 3, "before=\(before), after=\(after)")

        // 主动滚到文首时，下一次重排不能追到屏幕之外的插入点。
        f.scroll.contentView.scroll(to: .zero)
        f.scroll.reflectScrolledClipView(f.scroll.contentView)
        f.layoutHost()
        let top = f.scroll.contentView.bounds.minY
        #expect(f.view.viewportOffsetForCharacter(at: target) == nil)
        f.coordinator.willApplyStyles()
        f.view.installEditingTypography(EditingTypography())
        f.coordinator.didApplyStyles()
        f.layoutHost()
        #expect(abs(f.scroll.contentView.bounds.minY - top) <= 1)
        #expect(f.view.selectedRange() == NSRange(location: target, length: 0))
        await f.close()
    }

    @Test func previewWrappedLineStartBelongsToNextVisualLine() async throws {
        let f = try EditingTests.Fixture(String(repeating: "换行位置", count: 70))
        try await ready(f)
        let manager = try #require(f.view.textLayoutManager)
        let start = try #require(manager.textContentManager?.documentRange.location)
        let fragment = try #require(manager.textLayoutFragment(for: start))
        let next = try #require(fragment.textLineFragments.dropFirst().first)
        let boundary = next.characterRange.location
        let previous = try #require(f.view.characterLineRect(at: boundary - 1))
        let first = try #require(f.view.characterLineRect(at: boundary))
        let second = try #require(f.view.characterLineRect(at: boundary + 1))
        #expect(first.minY > previous.minY)
        #expect(first.minY == second.minY)
        await f.close()
    }

    @Test func previewImageExitToEmptyFinalLineKeepsInsertionVisible() async throws {
        let source = String(repeating: "正文\n\n", count: 32) + "![长图](tall.png)\n"
        let f = try EditingTests.Fixture(source)
        f.view.minimumDocumentHeightForTesting = 0
        try MediaTests.writeImage(f.vault.appendingPathComponent("tall.png"), width: 480, height: 1600)
        try await ready(f)
        let image = try #require(f.view.mediaBlocks.first)
        f.view.revealCharacter(at: image.range.location, viewportOffset: 350)
        f.layoutHost()
        let end = NSRange(location: source.utf16.count, length: 0)
        let before = f.view.firstRect(forCharacterRange: end, actualRange: nil)
        try #require(before.height > 0)
        f.view.setSelectedRange(end)
        f.layoutHost()
        let after = f.view.firstRect(forCharacterRange: end, actualRange: nil)
        #expect(abs(before.midY - after.midY) <= 3)
        let local = f.view.convert(f.window.convertFromScreen(after), from: nil)
        #expect(f.view.effectiveVisibleRect.contains(local))
        #expect(f.view.selectedRange() == end)
        let preview = try #require(f.view.mediaViews.first)
        #expect(local.minY >= preview.frame.maxY - 1)
        f.view.insertText("继续", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await ready(f)
        let typed = f.view.firstRect(forCharacterRange: f.view.selectedRange(), actualRange: nil)
        #expect(abs(typed.midY - after.midY) <= 3)
        #expect(f.view.string == source + "继续")
        await f.close()
    }

    @Test func htmlReadmeInReadingAndEditingPreservesSourceAndLinks() async throws {
        let source = """
        <div align='center'>
            <h1>🌿 Garden</h1>
            <p><em>Read &amp; learn</em></p>
            <a href="./中文.md"><img alt="切换中文" src="https://example.org/badge.svg"></a>
            <table>
              <tr>
                <td align="center"><img src="./群.png" alt="社群" width="280"><br>社群</td>
              </tr>
            </table>
        </div>

        &emsp;&emsp;正文 <strong>重要</strong> &#x1F33F;

        <details>
        <summary><b>问题</b></summary>

        答案
        </details>

        ~~~html
        <strong>&amp; sample</strong>
        ~~~
        """
        let f = try ReadingTests.Fixture(source)
        try MediaTests.writeImage(f.editing.vault.appendingPathComponent("群.png"), width: 640, height: 240)
        try await ready(f.editing)
        let view = f.view
        let ns = source as NSString
        view.setSelectedRange(NSRange(location: ns.range(of: "答案").location, length: 0))
        f.editing.layoutHost()
        let heading = try paragraphAttributedString(in: view, forLineContaining: "Garden")
        #expect(visibleText(heading) == "🌿 Garden")
        let style = heading.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.alignment == .center)
        #expect(visibleText(try paragraphAttributedString(in: view, forLineContaining: "Read &")) == "Read & learn")
        #expect(visibleText(try paragraphAttributedString(in: view, forLineContaining: "切换中文")) == "切换中文")
        let body = try paragraphAttributedString(in: view, forLineContaining: "正文")
        #expect(visibleText(body) == "\u{2003}\u{2003}正文 重要 🌿")
        #expect(body.length == ns.lineRange(for: ns.range(of: "正文")).length)
        let badge = ns.range(of: "切换中文")
        let hit = extractMarkdownLinkAtUtf16(text: source, utf16Offset: UInt64(badge.location))
        #expect(hit?.destination == "./中文.md")
        #expect(view.mediaBlocks.count == 1)
        let media = try #require(view.mediaViews.first)
        #expect(media.imageFrame.width == 280)
        #expect(abs(media.frame.midX - view.textContainerInset.width - view.layoutContentWidth / 2) < 2)
        view.setSelectedRange(NSRange(location: badge.location, length: 0))
        let active = try paragraphAttributedString(in: view, forLineContaining: "切换中文")
        #expect(active.string == ns.substring(with: ns.lineRange(for: badge)))
        #expect(view.string == source)
        #expect(!f.document.dirty)
        try await f.start()
        #expect(view.string.contains("🌿 Garden"))
        #expect(view.string.contains("切换中文"))
        #expect(view.string.contains("问题") && view.string.contains("答案"))
        #expect(view.string.contains("<strong>&amp; sample</strong>"))
        #expect(!view.string.contains("<div") && !view.string.contains("<img") && !view.string.contains("<summary"))
        #expect(view.mediaViews.count == 1)
        #expect(try await f.editing.text() == source)
        await f.close()
    }
}
