import AppKit
import HortusCore
import Testing
@testable import Hortus

@Suite(.serialized) @MainActor
struct EditingTests {
    @MainActor final class Fixture {
        let directory: URL
        let vault: URL
        let core: WorkspaceCore
        let document: NoteDocument
        let scroll: DiagramScrollView
        let view: DiagramTextView
        let window: NSWindow
        let path: String
        let coordinator = NoteText.EditorCoordinator()
        let service = DiagramService()
        init(_ source: String, path: String = "note.md", showCaret: Bool = false) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            vault = directory.appendingPathComponent("vault")
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
            let url = vault.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(source.utf8).write(to: url)
            self.path = path
            core = try WorkspaceCore.inDirectories(config: directory.appendingPathComponent("config").path,
                                                   cache: directory.appendingPathComponent("cache").path)
            let session = try core.openDocument(vault: vault.path, path: path)
            document = NoteDocument(io: DocumentIO(session: session, url: url), initial: try session.initial(), prepareSourceStyles: true)
            scroll = DiagramScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 540))
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            view = DiagramTextView(diagramLayout: true)
            view.frame = scroll.bounds; view.allowsUndo = true; view.isRichText = false
            view.isVerticallyResizable = true; view.textContainer?.widthTracksTextView = true
            view.autoresizingMask = [.width]
            view.textContainerInset = NSSize(width: 30, height: 24)
            view.minimumDocumentHeightForTesting = 100_000
            window = showCaret
                ? NonIntrusiveTestWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
                : NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
            (window as? NonIntrusiveTestWindow)?.simulatesKeyWindow = showCaret
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            scroll.documentView = view
            scroll.layoutSubtreeIfNeeded()
            TestWindowSupport.present(window, firstResponder: view)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            coordinator.view = view
            coordinator.update(NoteText(text: source, path: self.path, vault: vault.path, fontSize: 15,
                                        service: service, core: nil, document: document) { _, _ in })
        }
        func ready() async throws {
            for _ in 0..<500 {
                self.layoutHost()
                if !self.view.diagramPending && self.view.isEditable && self.hostReady { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("编辑视图宿主未就绪: \(layoutDiagnostics(target: .zero))")
        }
        var hostReady: Bool {
            guard view.window === window, window.isVisible,
                  let clip = view.enclosingScrollView?.contentView,
                  clip.documentView === view else { return false }
            return clip.bounds.height > 0
        }
        /// 先完成窗口显示、TextKit 全文布局和滚动视图排版，再开始测试可见位置。
        func layoutHost() {
            if window.isMiniaturized { window.deminiaturize(nil) }
            if !window.isVisible {
                TestWindowSupport.present(window, firstResponder: view)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            scroll.layoutSubtreeIfNeeded()
            if view.sourceUTF16Length < 65_536,
               let manager = view.textLayoutManager,
               let content = manager.textContentManager {
                manager.ensureLayout(for: content.documentRange)
            }
            // TextKit 的全文排版和滚动区视口排版是两套状态；公式附件只有在前者
            // 完成后再同步后者，才能在无交互的 CI 宿主中取得可命中的 frame。
            for _ in 0..<2 {
                view.textLayoutManager?.textViewportLayoutController.layoutViewport()
                view.needsLayout = true
                view.layoutSubtreeIfNeeded()
            }
            // displayIfNeeded 在不可见或未被系统标记的 CI 窗口中可能不会建立
            // 位图缓存；测试宿主需要真实绘制，但不要求应用必须处于前台。
            window.display()
        }
        func layoutDiagnostics(target: CGRect) -> String {
            let clip = scroll.contentView
            let occlusion = window.occlusionState.contains(.visible) ? "visible" : "not-visible"
            return """
                window=visible:\(window.isVisible),key:\(window.isKeyWindow),main:\(window.isMainWindow),occlusion:\(occlusion),app-active:\(NSApp.isActive),frame:\(NSStringFromRect(window.frame))
                scroll=bounds:\(NSStringFromRect(scroll.bounds)),content:\(NSStringFromSize(scroll.contentSize))
                clip=bounds:\(NSStringFromRect(clip.bounds)),origin:\(clip.bounds.origin),document:\(clip.documentView === view)
                view=frame:\(NSStringFromRect(view.frame)),bounds:\(NSStringFromRect(view.bounds)),visibleRect:\(NSStringFromRect(view.visibleRect)),min:\(NSStringFromSize(view.minSize)),max:\(NSStringFromSize(view.maxSize)),autoresizing:\(view.autoresizingMask.rawValue),vertical:\(view.isVerticallyResizable),height-tracks:\(view.textContainer?.heightTracksTextView ?? false),utf16:\((view.string as NSString).length),blocks:\(view.blocks.count),usage:\(NSStringFromRect(view.textLayoutManager?.usageBoundsForTextContainer ?? .zero))
                layout=needs:\(view.needsLayout),display:\(view.needsDisplay),clip-needs:\(clip.needsLayout),scroll-needs:\(scroll.needsLayout),pending:\(view.diagramPending),refreshes:\(view.layoutRefreshCount),renders:\(view.layoutRenderCount),minimum-height:\(view.minimumDocumentHeightForTesting)
                target=\(NSStringFromRect(target))
                """
        }
        func close() async {
            _ = await document.prepareToClose()
            coordinator.detach(); document.onReload = nil
            view.delegate = nil; view.textStorage?.delegate = nil
            view.enclosingScrollView?.isFindBarVisible = false
            window.makeFirstResponder(nil)
            window.contentView = nil
            window.resignKey(); window.resignMain(); window.orderOut(nil)
            window.close()
            try? FileManager.default.removeItem(at: directory)
        }
        func text() async throws -> String { try await document.io.perform { try $0.snapshot().text } }
    }
    static let source = "前文😀\n\n```mermaid\nflowchart TB\nR[Root] --> A[Branch]\nA --> B[Leaf]\n```\n\n末尾\n"

    @Test func typewriterCentersCommittedTextAndScrollSpaceUpdatesLive() async throws {
        let original = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = original }
        let text = (1...140).map { "段落 \($0) 里面的正文" }.joined(separator: "\n\n")
        let fixture = try Fixture(text)
        let view = fixture.view
        view.minimumDocumentHeightForTesting = 0
        try await fixture.ready()
        var settings = defaultWritingSettings()
        settings.scrollPastEnd = false
        ReadingColumnLayout.writing = settings
        try await fixture.ready()
        let base = view.frame.height
        settings.scrollPastEnd = true
        settings.scrollPastEndRatio = 0.7
        settings.typewriterMode = true
        ReadingColumnLayout.writing = settings
        try await fixture.ready()
        let extra = floor(view.effectiveVisibleRect.height * 0.7) - view.textContainerInset.height
        #expect(abs(view.frame.height - base - extra) < 2)

        let target = (text as NSString).range(of: "段落 91")
        try #require(target.location != NSNotFound)
        view.revealCharacter(at: target.location, viewportOffset: 70)
        view.insertText("新", replacementRange: view.selectedRange())
        try await Task.sleep(for: .milliseconds(150))
        try await fixture.ready()
        let line = try #require(view.characterLineRect(at: target.location + 1, ensureLayout: true))
        #expect(abs(line.midY - view.effectiveVisibleRect.midY) < 15)
        #expect(view.selectedRange().location == target.location + 1)
        #expect(try await fixture.text() == view.string)
        settings.typewriterMode = false
        ReadingColumnLayout.writing = settings
        view.revealCharacter(at: target.location, viewportOffset: 70)
        view.insertText("再", replacementRange: view.selectedRange())
        try await Task.sleep(for: .milliseconds(150))
        let offset = try #require(view.viewportOffsetForCharacter(at: target.location + 1))
        #expect(abs(offset - 70) < 15)
        await fixture.close()
    }

    @Test func writingSpacingRefreshesOpenReadingAndEditingViews() async throws {
        let original = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = original }
        let text = "测试正文。\n\n第二段文字。"
        let editor = try Fixture(text)
        let reading = try ReadingTests.Fixture(text)
        try await editor.ready()
        try await reading.start()
        var next = defaultWritingSettings()
        next.lineHeight = 2
        next.paragraphSpacing = 18
        ReadingColumnLayout.writing = next
        try await reading.ready()
        try await editor.ready()
        for view in [editor.view, reading.view] {
            let paragraph = try #require(view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            #expect(paragraph.paragraphSpacing == 18)
            #expect(abs(paragraph.lineSpacing - 13) < 0.1)
        }
        #expect(!editor.document.dirty)
        await editor.close()
        await reading.close()
    }

    @Test func typingOnFinalEmptyLineDoesNotAccumulateExtraLines() async throws {
        let fence = "```sh\necho hello\n```\n"
        for source in ["正文\n", fence, fence + "\n"] {
            let fixture = try Fixture(source)
            let view = fixture.view
            view.minimumDocumentHeightForTesting = 0
            try await fixture.ready()
            let end = NSRange(location: source.utf16.count, length: 0)
            let implicit = NSRange(location: NSNotFound, length: 0)
            view.setSelectedRange(end)
            fixture.layoutHost()
            let scrollY = fixture.scroll.contentView.bounds.minY
            var inputY: CGFloat?
            let manager = try #require(view.textLayoutManager)
            let content = try #require(manager.textContentManager)

            for text in ["其", "a", "其", "b"] {
                if text == "其" {
                    view.setMarkedText("qi", selectedRange: NSRange(location: 2, length: 0), replacementRange: implicit)
                    #expect(view.hasMarkedText())
                }
                view.insertText(text, replacementRange: implicit)
                try await fixture.ready()
                #expect(view.string == source + text)
                let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
                #expect(caret.height > 0)
                if let inputY {
                    #expect(abs(caret.minY - inputY) <= 1)
                } else {
                    inputY = caret.minY
                }

                view.deleteBackward(nil)
                try await fixture.ready()
                #expect(view.selectedRange() == end)
                #expect(view.string == source)
                #expect(abs(fixture.scroll.contentView.bounds.minY - scrollY) <= 1)
                let newline = try #require(content.location(content.documentRange.endLocation, offsetBy: -1))
                let fragment = try #require(manager.textLayoutFragment(for: newline))
                let emptyLines = fragment.textLineFragments.filter { $0.characterRange.length == 0 }
                #expect(emptyLines.count == 1)
            }
            #expect(try await fixture.text() == source)
            await fixture.close()
        }
    }

    @Test(arguments: [120, 720])
    func sidebarResizeKeepsEditingViewport(_ count: Int) async throws {
        let paragraph = String(repeating: "正文随侧栏宽度自动折行，Hello Markdown。", count: 5)
        let source = (1...count).map { "第\($0)段 \(paragraph)" }.joined(separator: "\n\n")
        let f = try Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try await f.ready()
        let target = "第\(count - 31)段"
        let caret = NSRange(location: (source as NSString).range(of: target).location + 50, length: 0)
        view.setSelectedRange(caret)
        f.layoutHost()
        view.restoreViewportAnchor(location: caret.location, offset: 208)
        f.layoutHost()
        let offset = try #require(view.viewportOffsetForCharacter(at: caret.location))
        for width: CGFloat in [620, 500, 675, 940, 1080, 760] {
            f.window.setContentSize(NSSize(width: width, height: 540))
            f.layoutHost()
            try await f.ready()
            let line = try #require(view.characterLineRect(at: caret.location))
            let actual = line.minY - view.effectiveVisibleRect.minY
            #expect(abs(actual - offset) < 3, "width \(width) offset \(actual) expected \(offset) scroll \(view.effectiveVisibleRect.minY)")
            #expect(view.selectedRange() == caret)
        }
        // 用户把光标滚出屏幕后，拖动侧栏应保留正在看的段落。
        let other = (source as NSString).range(of: "第50段").location
        view.restoreViewportAnchor(location: other, offset: 0)
        f.layoutHost()
        let anchor = try #require(view.visibleViewportAnchor())
        #expect(view.viewportOffsetForCharacter(at: caret.location) == nil)
        for width: CGFloat in [680, 625, 570, 515] {
            f.window.setContentSize(NSSize(width: width, height: 540))
        }
        try await f.ready()
        let visible = try #require(view.characterLineRect(at: anchor.location))
        #expect(abs(visible.minY - view.effectiveVisibleRect.minY - anchor.offset) < 3)
        #expect(view.selectedRange() == caret)
        #expect(!f.document.dirty)
        await f.close()
    }

    @Test func continuousTypingAtEndOfRichNoteKeepsViewportStable() async throws {
        let section = "## 小节\n\n$a+b$ 公式\n\n$$\nx=y\n$$\n\n"
            + String(repeating: "正文 **示例**\n连续文字\n\n- 甲\n- 乙\n\n", count: 4)
        let code = "~~~python\n" + String(repeating: "a = 1\n", count: 18) + "~~~\n\n"
        let source = String(repeating: section + code + "![说明](figure.png)\n\n", count: 6)
            + section + String(repeating: "长正文内容中间一段\n\n", count: 24) + "## 末尾\n\n正文\n"
        let fixture = try Fixture(source)
        let view = fixture.view
        view.minimumDocumentHeightForTesting = 0
        try MediaTests.writeImage(fixture.vault.appendingPathComponent("figure.png"), width: 960, height: 850)
        fixture.window.setContentSize(NSSize(width: 1350, height: 1090))
        // 只排可见区域。fixture.ready() 会提前排完整篇，掩盖离屏图文重新测量造成的滚动。
        func waitForPreview() async throws {
            for _ in 0..<500 {
                if view.isEditable && !view.diagramPending && !fixture.coordinator.styling.pending { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("编辑预览未就绪")
        }
        try await waitForPreview()
        #expect(!view.inlineMath.isEmpty && !view.editingMathBlocks.isEmpty && !view.mediaViews.isEmpty)
        let clip = fixture.scroll.contentView
        view.setSelectedRange(NSRange(location: view.sourceUTF16Length, length: 0))
        for step in 1...12 {
            clip.scroll(to: CGPoint(x: 0, y: view.maxScrollY * CGFloat(step) / 12))
            fixture.scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(60))
        }
        let implicit = NSRange(location: NSNotFound, length: 0)
        view.insertText("开始", replacementRange: implicit)
        try await waitForPreview()
        let startY = clip.bounds.minY
        let first = try #require(view.characterLineRect(at: view.sourceUTF16Length - 1))
        #expect(view.effectiveVisibleRect.contains(first))
        // 同时检查中间帧。下一次输入会把跳走的视口拉回来，只检查最终位置会漏报。
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
        ) { _ in
            MainActor.assumeIsolated { #expect(abs(clip.bounds.minY - startY) <= 2) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let expected = source + "开始" + String(repeating: "\n中文输入", count: 6)
        for _ in 0..<6 {
            view.insertNewline(nil)
            try await waitForPreview()
            for input in ["z", "zh", "zhong"] {
                view.setMarkedText(input, selectedRange: NSRange(location: input.utf16.count, length: 0),
                                   replacementRange: implicit)
                #expect(view.hasMarkedText())
                try await Task.sleep(for: .milliseconds(10))
            }
            view.insertText("中文输入", replacementRange: implicit)
            try await waitForPreview()
            let line = try #require(view.characterLineRect(at: view.sourceUTF16Length - 1))
            #expect(view.effectiveVisibleRect.contains(line))
        }
        #expect(view.selectedRange() == NSRange(location: expected.utf16.count, length: 0))
        #expect(try await fixture.text() == expected)
        await fixture.close()
    }

    @Test func scrollPastEndRequiresManualScrollingToShowBlankSpace() async throws {
        let original = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = original }
        var settings = defaultWritingSettings()
        settings.scrollPastEnd = true
        settings.scrollPastEndRatio = 0.5
        settings.typewriterMode = false
        ReadingColumnLayout.writing = settings
        let source = String(repeating: "段落正文\n\n", count: 48) + "末行"
        let fixture = try Fixture(source)
        let view = fixture.view
        view.minimumDocumentHeightForTesting = 0
        try await fixture.ready()
        let clip = fixture.scroll.contentView
        let end = source.utf16.count
        view.revealCharacter(at: end, alignTop: true)
        fixture.layoutHost()
        let height = view.effectiveVisibleRect.height
        #expect(view.maxScrollY - clip.bounds.minY > height * 0.4)

        // 模拟光标刚好越过底边 8 点。原生居中会多滚接近半屏。
        let line = try #require(view.characterLineRect(at: end - 1, ensureLayout: true))
        clip.scroll(to: CGPoint(x: 0, y: line.maxY - height - view.scrollTopInset - 8))
        fixture.scroll.reflectScrolledClipView(clip)
        fixture.layoutHost()
        let startY = clip.bounds.minY
        view.insertText("A", replacementRange: view.selectedRange())
        #expect(clip.bounds.minY - startY <= 10)
        try await fixture.ready()
        #expect(abs(clip.bounds.minY - startY - 8) <= 2)

        let implicit = NSRange(location: NSNotFound, length: 0)
        for _ in 0..<3 {
            let before = clip.bounds.minY
            view.insertNewline(nil)
            try await fixture.ready()
            let afterReturn = clip.bounds.minY
            #expect(afterReturn > before && afterReturn - before < 50)
            view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: implicit)
            #expect(view.hasMarkedText())
            #expect(abs(clip.bounds.minY - afterReturn) <= 1)
            view.insertText("中", replacementRange: implicit)
            try await fixture.ready()
            let current = try #require(view.characterLineRect(at: view.sourceUTF16Length - 1, ensureLayout: true))
            #expect(abs(clip.bounds.minY - afterReturn) <= 1)
            #expect(abs(view.effectiveVisibleRect.maxY - current.maxY) <= 2)
        }
        #expect(try await fixture.text() == source + "A\n中\n中\n中")
        // 用户手动滚到一半留白后，后续输入不能把视口拉回底边。
        clip.scroll(to: CGPoint(x: 0, y: view.maxScrollY))
        fixture.scroll.reflectScrolledClipView(clip)
        fixture.layoutHost()
        let manualY = clip.bounds.minY
        let last = try #require(view.characterLineRect(at: view.sourceUTF16Length - 1, ensureLayout: true))
        #expect(abs(view.effectiveVisibleRect.midY - last.midY) < 36)
        view.insertText("文", replacementRange: implicit)
        try await fixture.ready()
        #expect(abs(clip.bounds.minY - manualY) <= 1)
        await fixture.close()
    }

    @Test(arguments: [1.6, 2.0])
    func bodyAndBlankLineCaretGeometry(_ lineHeight: Double) async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.lineHeight = lineHeight
        let source = "Local Cache 混排\n\n## 标题\n\n解决\n"
        let f = try Fixture(source)
        f.view.minimumDocumentHeightForTesting = 0
        try await f.ready()
        let view = f.view
        let blank = (source as NSString).range(of: "\n\n").location + 1
        func caret(at position: Int) -> CGRect {
            let selected = NSRange(location: position, length: 0)
            view.setSelectedRange(selected)
            f.layoutHost()
            return view.firstRect(forCharacterRange: selected, actualRange: nil)
        }
        let body = caret(at: 0)
        #expect(body.height > 0)
        for position in [source.utf16.count - 3, source.utf16.count, blank] {
            #expect(abs(caret(at: position).height - body.height) <= 1)
        }
        let before = caret(at: blank)
        view.insertText("中", replacementRange: view.selectedRange())
        try await f.ready()
        let typed = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        #expect(abs(typed.height - before.height) <= 1)
        #expect(abs(typed.minY - before.minY) <= 1)
        await f.close()
    }

    @Test(arguments: ["- Client: 负责和 Store Server 通信。\n", "- Client: 负责和 Store Server 通信。\n\n",
                      "正文和 Store Server 通信。\n"])
    func clickingBelowFinalListKeepsCaretAndViewportStable(_ last: String) async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.chineseFont = "PingFang SC"
        let source = String(repeating: "前文\n\n", count: 72)
            + "![架构](figure.png)\n\n下面有两个角色：\n\n- Master Service\n" + last
        let f = try Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try MediaTests.writeImage(f.vault.appendingPathComponent("figure.png"), width: 960, height: 850)
        try await f.ready()
        f.coordinator.update(NoteText(text: source, path: f.path, vault: f.vault.path, fontSize: 15,
            service: f.service, core: f.core, document: f.document, remember: { _, _ in }, bodyFont: "Helvetica"))
        try await f.ready()
        let end = source.utf16.count
        let item = (source as NSString).range(of: "Store Server").location
        let clip = f.scroll.contentView
        view.setSelectedRange(NSRange(location: item, length: 0))
        f.layoutHost()
        clip.scroll(to: CGPoint(x: 0, y: view.maxScrollY - 92))
        f.scroll.reflectScrolledClipView(clip)
        f.layoutHost()
        let initial = clip.bounds.minY
        let y = try #require(view.viewportOffsetForCharacter(at: item))
        func caret() -> CGRect { view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil) }
        let height = caret().height
        // 先点入留白，再点一次同一空行，随后反复切回列表项。
        var blankY: CGFloat?
        for blank in [true, true, false, true, false, true, false, true, false, true] {
            let target = blank ? end : item
            let rect = view.firstRect(forCharacterRange: NSRange(location: target, length: 0), actualRange: nil)
            let point = f.window.convertPoint(fromScreen: CGPoint(x: rect.minX + (blank ? 200 : 0), y: rect.midY - (blank ? 54 : 0)))
            let hit = view.characterIndexForInsertion(at: view.convert(point, from: nil))
            if blank { try #require(hit == end) }
            else { try #require((source as NSString).lineRange(for: NSRange(location: item, length: 0)).contains(hit)) }
            // 按下与松开分两次更新选区。只检查松开后的高度会漏掉按住期间的跳动。
            let ranges = [NSValue(range: NSRange(location: hit, length: 0))]
            view.setSelectedRanges(ranges, affinity: .downstream, stillSelecting: true)
            // 未选中时合成行的矩形可能含有额外行距，以实际显示的插入点为准。
            if blank && blankY == nil { blankY = caret().minY }
            let expectedY = blank && abs(rect.height - height) > 1 ? try #require(blankY) : rect.minY
            #expect(abs(caret().height - height) <= 1)
            #expect(abs(caret().minY - expectedY) <= 1)
            #expect(abs(clip.bounds.minY - initial) <= 1)
            try await Task.sleep(for: .milliseconds(25))
            f.layoutHost()
            #expect(abs(caret().height - height) <= 1)
            #expect(abs(caret().minY - expectedY) <= 1)
            view.setSelectedRanges(ranges, affinity: .downstream, stillSelecting: false)
            #expect(abs(caret().height - height) <= 1)
            try await Task.sleep(for: .milliseconds(35))
            f.layoutHost()
            let offset = try #require(view.viewportOffsetForCharacter(at: item))
            #expect(abs(caret().minY - expectedY) <= 1)
            #expect(view.selectedRange().location == hit)
            #expect(abs(caret().height - height) <= 1)
            #expect(abs(clip.bounds.minY - initial) <= 1)
            #expect(abs(offset - y) <= 1)
        }
        #expect(view.string == source)
        #expect(!f.document.dirty)
        f.layoutHost()
        let before = caret()
        view.setSelectedRange(NSRange(location: item, length: 0))
        f.layoutHost()
        view.setSelectedRange(NSRange(location: end, length: 0))
        f.layoutHost()
        #expect(abs(clip.bounds.minY - initial) <= 1)
        #expect(abs(caret().minY - before.minY) <= 1)
        if last.hasSuffix("\n\n") {
            for _ in 0..<3 {
                view.moveUp(nil)
                f.layoutHost()
                #expect(view.selectedRange().location == end - 1)
                #expect(abs(caret().height - height) <= 1)
                #expect(abs(clip.bounds.minY - initial) <= 1)
                view.moveDown(nil)
                f.layoutHost()
                #expect(view.selectedRange().location == end)
                #expect(abs(caret().height - height) <= 1)
                #expect(abs(clip.bounds.minY - initial) <= 1)
                #expect(abs(caret().minY - before.minY) <= 1)
            }
        }
        view.insertText("继续", replacementRange: view.selectedRange())
        try await f.ready()
        #expect(abs(caret().minY - before.minY) <= 1)
        #expect(abs(clip.bounds.minY - initial) <= 1)
        #expect(view.string == source + "继续")
        await f.close()
    }

    @Test func jumpingToEndOfUnmeasuredNoteKeepsEntireCaretVisible() async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.chineseFont = "PingFang SC"
        ReadingColumnLayout.writing.lineHeight = 1.6
        let source = String(repeating: "## 章节\n\n- item 1.\n- 中文 abc\n\n", count: 100)
        let f = try Fixture(source, showCaret: true)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        // ready() 会预排整篇，掩盖首次跳转时视口外的估算高度。
        try await eventually { view.isEditable && !view.diagramPending && !f.coordinator.styling.pending }
        view.moveToBeginningOfDocument(nil)
        f.window.displayIfNeeded()
        let height = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil).height
        try #require(height > 0)
        view.moveToEndOfDocument(nil)
        for step in 0..<3 {
            try await Task.sleep(for: .milliseconds(80))
            let range = view.selectedRange()
            let rect = view.firstRect(forCharacterRange: range, actualRange: nil)
            let indicator = try #require(view.subviews.compactMap { $0 as? NSTextInsertionIndicator }.first)
            #expect(abs(rect.height - height) <= 1)
            #expect(indicator.frame.height == height)
            #expect(indicator.frame.maxY <= view.effectiveVisibleRect.maxY + 1)
            if step == 0 { view.moveUp(nil) }
            if step == 1 { view.moveDown(nil) }
        }
        #expect(view.selectedRange() == NSRange(location: source.utf16.count, length: 0))
        await f.close()
    }

    @Test func caretHeightAcrossEndOfFinalHeading() async throws {
        let source = "正文\n\n# Final"
        let f = try Fixture(source, showCaret: true)
        try await f.ready()
        let view = f.view
        func caret() -> CGRect {
            f.layoutHost()
            return view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        }
        view.moveToBeginningOfDocument(nil)
        let body = caret()
        view.moveToEndOfDocument(nil)
        let end = caret()
        view.moveLeft(nil)
        let previous = caret()
        view.moveRight(nil)
        let next = caret()
        #expect(body.height > 0)
        #expect(view.selectedRange().location == source.utf16.count)
        for rect in [previous, next] {
            #expect(abs(rect.minY - end.minY) <= 1)
            #expect(abs(rect.height - body.height) <= 1)
        }
        await f.close()
    }

    @Test func caretHeightAcrossListExitAndNavigation() async throws {
        let saved = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = saved }
        ReadingColumnLayout.writing.chineseFont = "PingFang SC"
        let source = "普通正文 Mixed\n\n# 标题\n\n> 引用\n\n~~~swift\nlet value = 1\n~~~\n\n"
            + "有 **强调**、[链接](note.md) 和 $x$。\n\n- Master Service\n- Client: 用户和 Store Server."
        let f = try Fixture(source, showCaret: true)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try await f.ready()
        f.coordinator.update(NoteText(text: source, path: f.path, vault: f.vault.path, fontSize: 15,
            service: f.service, core: f.core, document: f.document, remember: { _, _ in }, bodyFont: "Helvetica"))
        try await f.ready()
        func caret() -> CGRect { view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil) }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        f.layoutHost()
        let body = caret().height
        try #require(body > 0)
        func check(_ name: String) {
            let rect = caret()
            view.updateInsertionPointStateAndRestartTimer(true)
            f.window.displayIfNeeded()
            let native = view.subviews.compactMap { $0 as? NSTextInsertionIndicator }.first
            #expect(native?.frame.height == body, "\(name)")
            #expect(view.selectedRange().length == 0)
            #expect(abs(rect.height - body) <= 1, "\(name) \(rect.height) vs \(body)")
        }
        view.moveToEndOfDocument(nil)
        check("end")
        view.insertNewline(nil)
        try await f.ready()
        #expect(view.string == source + "\n- ")
        check("list")
        let listY = caret().minY
        view.insertNewline(nil)
        check("exit-now")
        try await f.ready()
        #expect(view.string == source + "\n")
        check("exit")
        #expect(abs(caret().minY - listY) <= 1)
        view.insertNewline(nil)
        try await f.ready()
        check("second-newline")
        view.moveUp(nil)
        check("up-blank")
        view.moveUp(nil)
        check("up-item")
        view.moveDown(nil)
        check("down-blank")
        view.moveDown(nil)
        check("down-end")
        view.moveLeft(nil)
        check("left")
        view.moveRight(nil)
        check("right")
        view.moveToBeginningOfDocument(nil)
        check("start")
        view.moveWordRight(nil)
        check("word-right")
        view.moveWordLeft(nil)
        check("word-left")
        view.moveToEndOfParagraph(nil)
        check("paragraph-end")
        view.moveToBeginningOfParagraph(nil)
        check("paragraph-start")
        view.moveRightAndModifySelection(nil)
        #expect(view.selectedRange().length > 0)
        view.moveRight(nil)
        check("collapse")
        for needle in ["普通正文", "\n\n", "标题", "引用", "value", "强调", "链接", "$x$", "Client"] {
            let range = (source as NSString).range(of: needle)
            let pos = range.location + 1
            view.setSelectedRange(NSRange(location: pos, length: 0))
            f.layoutHost()
            check(needle)
            view.moveToBeginningOfLine(nil)
            check("home")
            view.moveToEndOfLine(nil)
            check("line-end")
        }
        let drag = NSRange(location: 0, length: (source as NSString).range(of: "引用").location + 1)
        view.setSelectedRanges([NSValue(range: drag)], affinity: .downstream, stillSelecting: true)
        view.setSelectedRanges([NSValue(range: drag)], affinity: .downstream, stillSelecting: false)
        #expect(view.selectedRange() == drag)
        view.moveLeft(nil)
        check("after-drag")
        #expect(view.string == source + "\n\n")
        await f.close()
    }

    @Test func movingBetweenLastParagraphAndEmptyLineKeepsManualScroll() async throws {
        let source = String(repeating: "前文\n\n", count: 72) + "![说明](figure.png)\n\n## 标题\n解决\n"
        let f = try Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try MediaTests.writeImage(f.vault.appendingPathComponent("figure.png"), width: 960, height: 850)
        try await f.ready()
        let end = source.utf16.count
        let clip = f.scroll.contentView
        view.setSelectedRange(NSRange(location: end - 3, length: 0))
        f.layoutHost()
        clip.scroll(to: CGPoint(x: 0, y: view.maxScrollY - 92))
        f.scroll.reflectScrolledClipView(clip)
        f.layoutHost()
        let initial = clip.bounds.minY
        let heading = (source as NSString).range(of: "## 标题").location
        let y = try #require(view.viewportOffsetForCharacter(at: heading))
        for i in 0..<10 {
            if i.isMultiple(of: 2) { view.moveDown(nil) } else { view.moveUp(nil) }
            try await Task.sleep(for: .milliseconds(35))
            f.layoutHost()
            let offset = try #require(view.viewportOffsetForCharacter(at: heading))
            #expect(abs(clip.bounds.minY - initial) <= 1)
            #expect(view.selectedRange().location == (i.isMultiple(of: 2) ? end : end - 3))
            #expect(abs(offset - y) <= 1)
        }
        #expect(view.string == source)
        #expect(!f.document.dirty)
        await f.close()
    }

    @Test func scrollPastEndKeepsLastLineNearCenterWhileTyping() async throws {
        // 确保最大测试窗口仍有足够的滚动空间。
        let body = (0..<100).map { "正文第\($0)行，连续输入时大纲跟随光标。" }.joined(separator: "\n")
        let source = "## 第一节\n\n" + body + "\n\n## 最后一节\n\n正文"
        let lastHeading = (source as NSString).range(of: "## 最后一节").location
        let fixture = try Fixture(source)
        let view = fixture.view
        view.minimumDocumentHeightForTesting = 0
        try await fixture.ready()
        for _ in 0..<300 where fixture.document.outlineRevision != fixture.document.revision {
            try await Task.sleep(for: .milliseconds(10))
        }
        let clip = fixture.scroll.contentView
        let end = (source as NSString).length
        view.setSelectedRange(NSRange(location: end, length: 0))
        for height: CGFloat in [540, 780, 400] {
            fixture.window.setContentSize(NSSize(width: 760, height: height))
            fixture.scroll.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
            #expect(view.maxScrollY > view.minScrollY)
            clip.scroll(to: CGPoint(x: 0, y: view.maxScrollY))
            fixture.scroll.reflectScrolledClipView(clip)
            fixture.layoutHost()
            let line = try #require(view.characterLineRect(at: end - 1, ensureLayout: true))
            #expect(abs(line.midY - view.effectiveVisibleRect.midY) < 36)
            #expect(view.string == source)
        }
        let position = clip.bounds.minY
        view.insertText("继续输入", replacementRange: view.selectedRange())
        try await fixture.ready()
        #expect(abs(clip.bounds.minY - position) <= 2)
        view.insertNewline(nil)
        view.insertText("新的一行", replacementRange: view.selectedRange())
        try await fixture.ready()
        #expect(abs(clip.bounds.minY - position) <= 2)
        try await Task.sleep(for: .milliseconds(180))
        #expect(fixture.document.activeHeadingStart == lastHeading)
        #expect(try await fixture.text() == source + "继续输入\n新的一行")

        view.insertText("只剩一行", replacementRange: NSRange(location: 0, length: view.sourceUTF16Length))
        try await fixture.ready()
        #expect(abs(view.maxScrollY - view.minScrollY) <= 1)
        await fixture.close()
    }

    @Test func scrollPastEndIsSharedByReadingAndEditingWithoutForcingScroll() async throws {
        let original = ReadingColumnLayout.writing
        defer { ReadingColumnLayout.writing = original }
        var settings = defaultWritingSettings()
        settings.scrollPastEnd = true
        settings.scrollPastEndRatio = 0.5
        settings.typewriterMode = false
        ReadingColumnLayout.writing = settings
        let short = try Fixture("一行正文")
        short.view.minimumDocumentHeightForTesting = 0
        try await short.ready()
        #expect(abs(short.view.maxScrollY - short.view.minScrollY) <= 1)
        await short.close()

        let reading = try ReadingTests.Fixture(String(repeating: "正文\n\n", count: 80) + "末行")
        reading.view.minimumDocumentHeightForTesting = 0
        try await reading.start()
        let view = reading.view
        let height = view.effectiveVisibleRect.height
        let bottom = try #require(view.textLayoutManager?.usageBoundsForTextContainer.maxY) + view.textContainerInset.height
        #expect(abs(view.frame.height - bottom - floor(height / 2)) <= 1)
        #expect(abs(view.effectiveVisibleRect.minY) <= 1)
        reading.coordinator.reveal(source: reading.coordinator.sourceLength)
        reading.editing.layoutHost()
        #expect(view.maxScrollY - reading.editing.scroll.contentView.bounds.minY > height * 0.4)
        #expect(reading.coordinator.atDocumentBottom())

        settings.scrollPastEnd = false
        ReadingColumnLayout.writing = settings
        view.needsLayout = true
        try await reading.ready()
        let usage = try #require(view.textLayoutManager?.usageBoundsForTextContainer.maxY)
        #expect(abs(view.frame.height - usage - 2 * view.textContainerInset.height) <= 1)
        await reading.close()
    }

    @Test func reattachingAfterEditsLoadsCurrentRevisionInsteadOfInitialText() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        #expect(fixture.document.textRevision == fixture.document.revision)
        #expect(fixture.document.initialSourceStyles == nil)
        fixture.view.insertText("新内容😀", replacementRange: NSRange(location: 0, length: 0))
        #expect(fixture.document.textRevision != fixture.document.revision)
        fixture.coordinator.detach()
        fixture.coordinator.update(NoteText(text: Self.source, path: "note.md", vault: fixture.vault.path, fontSize: 15,
            service: fixture.service, core: nil, document: fixture.document) { _, _ in })
        try await fixture.ready()
        #expect(fixture.view.string == "新内容😀" + Self.source)
        #expect(try await fixture.text() == fixture.view.string)
        await fixture.close()
    }

    @Test func renamePreservesUndoSelectionAndScrollAcrossNoteAndFolder() async throws {
        let source = (0..<200).map { "Line \($0)\n" }.joined()
        let fixture = try Fixture(source, path: "folder/note.md")
        try await fixture.ready()
        fixture.view.setSelectedRange(NSRange(location: 0, length: 0))
        fixture.view.insertText("可撤销 ", replacementRange: NSRange(location: 0, length: 0))
        let expected = "可撤销 " + source
        let selection = NSRange(location: 5, length: 3)
        fixture.view.setSelectedRange(selection)
        fixture.scroll.contentView.scroll(to: CGPoint(x: 0, y: 140))
        fixture.scroll.reflectScrolledClipView(fixture.scroll.contentView)
        let origin = fixture.scroll.contentView.bounds.origin
        #expect(fixture.view.undoManager?.canUndo == true)

        let workspace = Workspace()
        let handle = try fixture.core.openVault(path: fixture.vault.path)
        let context = VaultContext(handle: handle)
        defer { handle.close() }
        workspace.context = context
        workspace.tabs = [NoteTab(path: fixture.path, document: fixture.document, loading: false)]
        workspace.selected = fixture.path

        let note = fixture.vault.appendingPathComponent("folder/note.md")
        let renamed = fixture.vault.appendingPathComponent("folder/renamed.md")
        try FileManager.default.moveItem(at: note, to: renamed)
        workspace.applyRename(oldPath: "folder/note.md",
                              entry: TreeEntry(path: "folder/renamed.md", parent: "folder",
                                               name: "renamed.md", directory: false))
        for _ in 0..<300 where fixture.document.io.url.lastPathComponent != "renamed.md" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.document.io.url.lastPathComponent == "renamed.md")

        try FileManager.default.moveItem(at: fixture.vault.appendingPathComponent("folder"),
                                         to: fixture.vault.appendingPathComponent("papers"))
        workspace.applyRename(oldPath: "folder",
                              entry: TreeEntry(path: "papers", parent: "", name: "papers", directory: true))
        for _ in 0..<300 where fixture.document.io.url.lastPathComponent != "renamed.md"
            || !fixture.document.io.url.path.contains("/papers/") {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.document.io.url.path.contains("/papers/renamed.md"))
        #expect(workspace.tabs.map(\.path) == ["papers/renamed.md"])

        // SwiftUI 下一次 body 求值会把新路径送入编辑表面；它只能更新路径，不能整篇重载。
        fixture.coordinator.update(NoteText(text: expected, path: "papers/renamed.md", vault: fixture.vault.path,
                                            fontSize: 15, service: fixture.service, core: nil,
                                            document: fixture.document) { _, _ in })
        #expect(fixture.view.string == expected)
        #expect(fixture.view.selectedRange() == selection)
        #expect(fixture.scroll.contentView.bounds.origin == origin)
        #expect(fixture.view.undoManager?.canUndo == true)
        await fixture.close()
    }

    @Test func seededNativeEditsStayEqualToCoreAndDiskFor1200Steps() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        var seed: UInt64 = 0x104ed17
        func random(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(max(1, upper)))
        }
        let inserts = ["中", "😀", "\n", "```", "~~~", "mermaid", " --> ", "", "根\n分支"]
        var reference = Self.source as NSString
        var fenceEdits = 0
        for step in 0..<1200 {
            let boundaries = Array((reference as String).indices).map { $0.utf16Offset(in: reference as String) } + [reference.length]
            let a = random(boundaries.count), b = min(boundaries.count - 1, a + random(min(8, boundaries.count - a)))
            let range = NSRange(location: boundaries[a], length: boundaries[b] - boundaries[a])
            let replacement = inserts[random(inserts.count)]
            let fence = reference.range(of: "```")
            if fence.location != NSNotFound, NSIntersectionRange(range, fence).length > 0 { fenceEdits += 1 }
            fixture.view.insertText(replacement, replacementRange: range)
            reference = reference.replacingCharacters(in: range, with: replacement) as NSString
            let mirrored = try await fixture.text()
            try #require(fixture.view.string == reference as String, "原生内容，step=\(step)")
            try #require(mirrored == fixture.view.string, "内核内容，step=\(step)")
            if step % 100 == 0 { await Task.yield() }
        }
        await fixture.document.saveNow()
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == fixture.view.string)
        #expect(!fixture.document.dirty)
        #expect(fenceEdits > 0)
        print("固定种子编辑：steps=1200 fence_edits=\(fenceEdits)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.vault.path) == ["note.md"])
        await fixture.close()
    }

    @Test func chineseCompositionFreezesProjectionAndSavingUntilCommit() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        let original = fixture.view.diagramStorage?.diagrams
        fixture.view.setSelectedRange(NSRange(location: 0, length: 0))
        fixture.view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        fixture.view.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(fixture.view.hasMarkedText())
        await fixture.document.saveNow()
        try await Task.sleep(for: .milliseconds(1150))
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == Self.source)
        #expect(fixture.view.diagramStorage?.diagrams.map(\.length) == original?.map(\.length))
        #expect(fixture.view.expanded.isEmpty)
        #expect(fixture.view.diagramViews.count == 1)
        fixture.view.insertText("中文", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!fixture.view.hasMarkedText())
        #expect(try await fixture.text() == fixture.view.string)
        #expect(fixture.view.string == "中文" + Self.source)
        try await eventually { !fixture.document.dirty }
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == fixture.view.string)
        await fixture.close()
    }

    @Test func undoCommandDoesNotUndoCommittedEditDuringComposition() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        fixture.view.insertText("新增", replacementRange: NSRange(location: 0, length: 0))
        fixture.view.breakUndoCoalescing()
        try await eventually { !fixture.document.dirty }
        try #require(fixture.view.undoManager?.canUndo == true)

        fixture.view.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0),
                                   replacementRange: fixture.view.selectedRange())
        try #require(fixture.view.hasMarkedText())
        let markedText = fixture.view.string
        let markedRevision = fixture.document.revision
        UndoCommandRouter.undo(in: fixture.window)
        try await Task.sleep(for: .milliseconds(100))

        #expect(fixture.view.string == markedText)
        #expect(fixture.view.hasMarkedText())
        #expect(fixture.document.revision == markedRevision)
        fixture.view.unmarkText()
        await fixture.close()
    }

    @Test func undoRouterUsesNativeFieldEditorOwnUndoManager() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        window.contentView = field
        TestWindowSupport.present(window, firstResponder: field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("note", replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        let manager = try #require(editor.undoManager)
        #expect(manager.canUndo)
        #expect(UndoCommandRouter.canUndo(in: window))
        UndoCommandRouter.undo(in: window)

        #expect(editor.string.isEmpty)
        #expect(editor.undoManager === manager)
        #expect(manager.canRedo)
        window.close()
    }

    @Test func undoRouterRejectsReadingAndTerminalResponders() async throws {
        final class TerminalProbe: NSView {
            override var acceptsFirstResponder: Bool { true }
        }
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        fixture.view.insertText("新增", replacementRange: NSRange(location: 0, length: 0))
        fixture.view.breakUndoCoalescing()
        try await eventually { !fixture.document.dirty }
        try #require(fixture.view.undoManager?.canUndo == true)
        let committed = fixture.view.string

        fixture.view.isReading = true
        fixture.view.isEditable = false
        fixture.window.makeFirstResponder(fixture.view)
        #expect(!UndoCommandRouter.canUndo(in: fixture.window))
        UndoCommandRouter.undo(in: fixture.window)
        #expect(fixture.view.string == committed)

        let terminal = TerminalProbe(frame: fixture.window.contentView?.bounds ?? .zero)
        fixture.window.contentView = terminal
        fixture.window.makeFirstResponder(terminal)
        #expect(!UndoCommandRouter.canUndo(in: fixture.window))
        UndoCommandRouter.undo(in: fixture.window)
        #expect(fixture.view.string == committed)

        fixture.view.isReading = false
        fixture.view.isEditable = true
        await fixture.close()
    }

    @Test func selectionPreviewBrokenFencesAndNativeUndoRedo() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        let block = try #require(fixture.view.blocks.first)
        fixture.view.setSelectedRange(NSRange(location: block.range.location - 1, length: 0))
        fixture.view.moveDown(nil)
        #expect(fixture.view.expanded == [block.ordinal])
        fixture.view.setSelectedRange(NSRange(location: fixture.view.sourceUTF16Length, length: 0))
        #expect(fixture.view.expanded.isEmpty)
        // M17：DiagramView 不再包含悬停 Edit Source 按钮，保留 Focus 按钮与编辑态双击空白区展开源码。
        let diagram = try #require(fixture.view.diagramViews[block.ordinal])
        let diagramButtons = diagram.subviews.compactMap { $0 as? NSButton }
        #expect(diagramButtons.allSatisfy { $0.title != L10n.string("Edit Source") })
        #expect(diagram.canEditSource)
        fixture.view.isEditable = false
        #expect(!diagram.canEditSource)
        fixture.view.isEditable = true
        fixture.view.isReading = true
        #expect(!diagram.canEditSource)
        fixture.view.isReading = false
        fixture.view.onEditSource?(block.ordinal)
        #expect(fixture.view.expanded == [block.ordinal])
        let nodeRange = (fixture.view.string as NSString).range(of: "Branch")
        fixture.view.setSelectedRange(NSRange(location: nodeRange.location, length: 0))
        #expect(fixture.view.expanded == [block.ordinal])
        #expect(fixture.view.diagramStorage?.diagrams.isEmpty == true)
        fixture.view.breakUndoCoalescing()
        fixture.view.insertText("Changed", replacementRange: nodeRange)
        fixture.view.breakUndoCoalescing()
        try await fixture.ready()
        #expect(fixture.view.diagramViews[1]?.prepared.scene.hitRegions.contains(where: { $0.label == "Changed" }) == true)
        fixture.view.undoManager?.undo()
        try await fixture.ready()
        #expect(fixture.view.string == Self.source)
        #expect(try await fixture.text() == Self.source)
        fixture.view.undoManager?.redo()
        try await fixture.ready()
        #expect(fixture.view.string.contains("Changed"))
        let closing = (fixture.view.string as NSString).range(of: "```", options: .backwards)
        fixture.view.breakUndoCoalescing()
        fixture.view.insertText("", replacementRange: closing)
        fixture.view.breakUndoCoalescing()
        try await fixture.ready()
        #expect(fixture.view.diagramViews.count == 1)
        #expect(fixture.view.diagramViews[1]?.prepared.acceptsInteraction == false)
        #expect(fixture.view.blocks.first?.reason != nil)
        #expect(try await fixture.text() == fixture.view.string)
        fixture.view.undoManager?.undo()
        try await fixture.ready()
        #expect(fixture.view.string.contains("```\n\n末尾"))
        #expect(fixture.view.diagramViews.count == 1)
        let bad = (fixture.view.string as NSString).range(of: "flowchart TB")
        fixture.view.insertText("flowchart ???", replacementRange: bad)
        try await fixture.ready()
        #expect(fixture.view.diagramViews.count == 1)
        #expect(fixture.view.diagramViews[1]?.prepared.acceptsInteraction == false)
        #expect(fixture.view.blocks.first?.reason != nil)
        fixture.view.setSelectedRange(NSRange(location: fixture.view.sourceUTF16Length, length: 0))
        await fixture.close()
    }

    @Test func externalSavePreservesCaretAndManuallyScrolledViewport() async throws {
        let source = (1...130).map { "第\($0)段 中文 🙂 字符与 English" }.joined(separator: "\n\n")
        let f = try Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try MediaTests.writeImage(f.vault.appendingPathComponent("figure.png"), width: 720, height: 420)
        try await f.ready()

        func saveExternally(_ text: String, anchor: Int, expected: CGFloat) async throws {
            let reload = try #require(f.document.onReload)
            defer { f.document.onReload = reload }
            var firstOffset: CGFloat?
            f.document.onReload = { value in
                reload(value)
                if let line = view.characterLineRect(at: anchor, ensureLayout: true) {
                    firstOffset = line.minY - view.effectiveVisibleRect.minY
                }
            }
            try Data(text.utf8).write(to: f.document.io.url, options: .atomic)
            f.document.refresh()
            try await eventually { view.string == text && !f.coordinator.styling.pending && !view.diagramPending }
            try await f.ready()
            f.layoutHost()
            let initial = try #require(firstOffset)
            #expect(abs(initial - expected) < 3, "first offset \(initial), expected \(expected)")
            #expect(!f.coordinator.hasPendingInitialAnchor)
            #expect(!f.document.dirty)
        }
        func checkPosition(_ position: Int, _ expected: CGFloat) throws {
            let line = try #require(view.characterLineRect(at: position))
            let actual = line.minY - view.effectiveVisibleRect.minY
            #expect(abs(actual - expected) < 3, "offset \(actual), expected \(expected)")
        }
        let needle = "第85段 中文 🙂"
        let caret = NSMaxRange((source as NSString).range(of: needle))
        view.setSelectedRange(NSRange(location: caret, length: 0))
        f.layoutHost()
        view.restoreViewportAnchor(location: caret, offset: 183)
        f.layoutHost()
        let offset = try #require(view.viewportOffsetForCharacter(at: caret))
        let prefix = "## 新增章节\n\n![图](figure.png)\n\n$$\nx+y\n$$\n\n"
        let extended = prefix + source
        let shifted = caret + prefix.utf16.count
        try await saveExternally(extended, anchor: shifted, expected: offset)
        #expect(view.selectedRange() == NSRange(location: shifted, length: 0))
        try checkPosition(shifted, offset)

        let selected = (extended as NSString).range(of: needle)
        view.setSelectedRange(selected)
        view.restoreViewportAnchor(location: (extended as NSString).range(of: "第36段").location, offset: 30)
        f.layoutHost()
        let visible = try #require(view.visibleViewportAnchor())
        #expect(view.viewportOffsetForCharacter(at: selected.location) == nil)
        try await saveExternally(source, anchor: visible.location - prefix.utf16.count, expected: visible.offset)
        #expect(view.selectedRange() == (source as NSString).range(of: needle))
        try checkPosition(visible.location - prefix.utf16.count, visible.offset)
        #expect(view.viewportOffsetForCharacter(at: view.selectedRange().location) == nil)
        await f.close()
    }

    @Test func externalSaveMapsMultipleChangesAndAllowsImmediateInteraction() async throws {
        let source = (1...100).map { "行\($0) 中文 🥑 正文" }.joined(separator: "\n")
        let f = try Fixture(source)
        try await f.ready()
        let view = f.view
        let selection = "行60 中文 🥑"
        let range = (source as NSString).range(of: selection)
        view.setSelectedRange(range)
        view.restoreViewportAnchor(location: range.location, offset: 170)
        f.layoutHost()
        let changed = "新增前言\n" + source + "\n结尾也修改了"
        try Data(changed.utf8).write(to: f.document.io.url)
        f.document.refresh()
        try await eventually { view.string == changed && !f.coordinator.styling.pending && !view.diagramPending }
        f.layoutHost()
        let mapped = (changed as NSString).range(of: selection)
        #expect(view.selectedRange() == mapped)
        let offset = try #require(view.viewportOffsetForCharacter(at: mapped.location))
        #expect(abs(offset - 170) < 3)

        // 相同内容的通知不重建排版，也不清空撤销历史。
        let count = view.layoutRefreshCount
        f.document.onReload?(changed)
        #expect(view.selectedRange() == mapped)
        #expect(view.layoutRefreshCount == count)
        #expect(!f.coordinator.hasPendingInitialAnchor)

        let originalReload = try #require(f.document.onReload)
        let next = "另一次保存\n" + changed
        let moved = NSRange(location: (next as NSString).range(of: "行30 ").location, length: 0)
        f.document.onReload = { text in
            originalReload(text)
            view.setSelectedRange(moved)
            view.restoreViewportAnchor(location: moved.location, offset: 140)
        }
        try Data(next.utf8).write(to: f.document.io.url, options: .atomic)
        f.document.refresh()
        try await eventually { view.string == next && !f.coordinator.styling.pending && !view.diagramPending }
        f.layoutHost()
        #expect(view.selectedRange() == moved)
        #expect(!f.coordinator.hasPendingInitialAnchor)
        #expect(!f.document.dirty)
        await f.close()
    }

    @Test func automaticSaveFailureRetryExternalReloadAndConflictChoices() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        fixture.view.insertText("本地", replacementRange: NSRange(location: 0, length: 0))
        try await eventually { !fixture.document.dirty }
        #expect(fixture.document.issue == .none)
        fixture.document.refresh()
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.document.issue == .none)
        // 从阅读视图进入编辑后，外部载入必须保留当前选择，不能重用进入时的锚点。
        fixture.document.sourceAnchor = 8
        let selection = NSRange(location: 1, length: 1)
        fixture.view.setSelectedRange(selection)
        let external = "外部\n"
        try Data(external.utf8).write(to: fixture.document.io.url)
        fixture.document.refresh()
        try await eventually { fixture.view.string == external }
        #expect(fixture.view.selectedRange() == selection)
        #expect(fixture.view.undoManager?.canUndo != true)
        fixture.view.insertText("我的", replacementRange: NSRange(location: 0, length: 0))
        try Data("其他版本\n".utf8).write(to: fixture.document.io.url)
        await fixture.document.saveNow()
        #expect(fixture.document.issue == .conflict)
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == "其他版本\n")
        await fixture.document.saveNow(.keepMine)
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == fixture.view.string)
        fixture.view.insertText("新输入", replacementRange: NSRange(location: 0, length: 0))
        try Data("用磁盘\n".utf8).write(to: fixture.document.io.url)
        fixture.document.refresh()
        try await eventually { fixture.document.issue == .conflict }
        await fixture.document.useDisk()
        #expect(fixture.view.string == "用磁盘\n")
        fixture.view.insertText("副本", replacementRange: NSRange(location: 0, length: 0))
        let mine = fixture.view.string
        try Data("保留外部\n".utf8).write(to: fixture.document.io.url)
        await fixture.document.saveNow()
        await fixture.document.saveNow(.conflictCopy)
        let copy = fixture.vault.appendingPathComponent("note (conflict copy).md")
        #expect(try String(contentsOf: copy, encoding: .utf8) == mine)
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == "保留外部\n")
        fixture.view.insertText("失败后保留", replacementRange: NSRange(location: 0, length: 0))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fixture.document.io.url.path)
        await fixture.document.saveNow()
        #expect(fixture.document.issue == .saveFailed)
        #expect(fixture.document.dirty)
        let recovery = fixture.directory.appendingPathComponent("cache/recovery")
        #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).count == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.document.io.url.path)
        try await eventually { !fixture.document.dirty }
        #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
        await fixture.close()
    }

    @Test func emptyMarkedTextCompletionRestoresSaving() async throws {
        let fixture = try Fixture(Self.source)
        try await fixture.ready()
        fixture.view.insertText("待保存", replacementRange: NSRange(location: 0, length: 0))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fixture.document.io.url.path)
        await fixture.document.saveNow()
        #expect(fixture.document.issue == .saveFailed)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.document.io.url.path)
        fixture.view.setSelectedRange(NSRange(location: 0, length: 0))
        fixture.view.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(fixture.document.marked)
        fixture.view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!fixture.view.hasMarkedText())
        #expect(!fixture.document.marked)
        await fixture.document.saveNow()
        #expect(fixture.document.issue == .none)
        #expect(!fixture.document.dirty)
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == fixture.view.string)
        await fixture.close()
    }

    @Test func nativeSaveRetainsAllEncodingCombinationsAndCurrentPermissions() async throws {
        for bom in [false, true] {
            for crlf in [false, true] {
                for trailing in [false, true] {
                    let canonical = "正文😀\n末尾" + (trailing ? "\n" : "")
                    let prefix = bom ? "\u{feff}" : ""
                    let source = prefix + (crlf ? canonical.replacingOccurrences(of: "\n", with: "\r\n") : canonical)
                    let fixture = try Fixture(source)
                    try await fixture.ready()
                    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fixture.document.io.url.path)
                    fixture.view.insertText("新增", replacementRange: NSRange(location: 0, length: 0))
                    await fixture.document.saveNow()
                    let content = "新增" + canonical
                    let expected = prefix + (crlf ? content.replacingOccurrences(of: "\n", with: "\r\n") : content)
                    #expect(try Data(contentsOf: fixture.document.io.url) == Data(expected.utf8))
                    #expect(try FileManager.default.attributesOfItem(atPath: fixture.document.io.url.path)[.posixPermissions] as? Int == 0o640)
                    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.vault.path) == ["note.md"])
                    await fixture.close()
                }
            }
        }
    }
    @Test func externalRefreshInterleavedWithEditingConflictsInsteadOfLosingInput() async throws {
        let fixture = try Fixture("OLD\n")
        try await fixture.ready()
        var reloaded: [String] = []
        fixture.document.onReload = { reloaded.append($0) }
        try Data("EXTERNAL\n".utf8).write(to: fixture.document.io.url)

        fixture.document.refresh()
        waitForQueuedWork(fixture.document.io.queue)
        // 刷新只完成读取提议，主线程回调尚未执行时提交一次原生编辑。
        fixture.view.insertText("LOCAL ", replacementRange: NSRange(location: 0, length: 0))
        let edited = fixture.view.string
        try await eventually { fixture.document.issue == .conflict }
        #expect(fixture.document.text == "OLD\n")
        #expect(!reloaded.contains("EXTERNAL\n"))
        #expect(try await fixture.text() == edited)
        #expect(try String(contentsOf: fixture.document.io.url, encoding: .utf8) == "EXTERNAL\n")
        fixture.document.onReload = nil
        await fixture.close()
    }

    @Test func externalRefreshDuringCompositionWaitsForCommit() async throws {
        let fixture = try Fixture("OLD\n")
        try await fixture.ready()
        var reloaded: [String] = []
        fixture.document.onReload = { reloaded.append($0) }
        try Data("EXTERNAL\n".utf8).write(to: fixture.document.io.url)

        fixture.document.refresh()
        waitForQueuedWork(fixture.document.io.queue)
        fixture.document.compositionChanged(true)
        #expect(try await fixture.text() == "OLD\n")
        #expect(fixture.document.text == "OLD\n")
        #expect(!reloaded.contains("EXTERNAL\n"))

        fixture.document.compositionChanged(false)
        try await eventually { fixture.document.text == "EXTERNAL\n" }
        #expect(try await fixture.text() == "EXTERNAL\n")
        #expect(reloaded.contains("EXTERNAL\n"))
        fixture.document.onReload = nil
        await fixture.close()
    }

    @Test func discardRecoveryLoadsLatestDiskText() async throws {
        let fixture = try Fixture("磁盘\n")
        try await fixture.ready()
        fixture.document.edited(range: NSRange(location: 0, length: 0), replacement: "草稿")
        await fixture.document.checkpoint()
        let session = try fixture.core.openDocument(vault: fixture.vault.path, path: "note.md")
        let reopened = NoteDocument(io: DocumentIO(session: session, url: fixture.document.io.url),
                                    initial: try session.initial())
        #expect(reopened.issue == .recovery)
        try Data("外部\n".utf8).write(to: fixture.document.io.url)
        await reopened.recover(false)
        try await eventually { reopened.text == "外部\n" && reopened.issue == .none }
        reopened.stopForShutdown()
        await fixture.close()
    }

    @Test func permissionAndDeletionRefreshDriveReadOnlyAndRecreate() async throws {
        let fixture = try Fixture("权限\n")
        try await fixture.ready()
        let url = fixture.document.io.url
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        fixture.document.refresh()
        try await eventually { fixture.document.readOnlyReason != nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        fixture.document.refresh()
        try await eventually { fixture.document.readOnlyReason == nil }
        try FileManager.default.removeItem(at: url)
        fixture.document.refresh()
        try await eventually { fixture.document.issue == .missing && fixture.document.readOnlyReason == nil }
        await fixture.document.saveNow(.recreate)
        try await eventually { fixture.document.issue == .none && !fixture.document.dirty }
        #expect(try String(contentsOf: url, encoding: .utf8) == fixture.view.string)
        await fixture.close()
    }
}

/// 在测试中阻塞主线程，直到文档队列处理完当前已排队的操作，用于制造外部刷新与输入交错。
@MainActor private func waitForQueuedWork(_ queue: DispatchQueue) {
    let gate = DispatchSemaphore(value: 0)
    queue.async { gate.signal() }
    _ = gate.wait(timeout: .now() + 5)
}

@MainActor private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<500 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("等待条件超时")
}
