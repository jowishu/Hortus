import AppKit
import HortusCore
import ImageIO
import Testing
@testable import Hortus

@MainActor private func waitForMedia(_ predicate: () -> Bool) async throws {
    for _ in 0..<500 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("等待媒体视图超时")
}

@Suite(.serialized) @MainActor
struct MediaTests {
    static let table = "| 中文 | Description |\n| :--- | ---: |\n| 短 | **Long text** and `code` |\n"
    static func writeImage(_ url: URL, width: Int = 320, height: Int = 120, type: String = "public.png") throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func closingMediaClearsProjectionBeforeReusingTextView() async throws {
        let f = try EditingTests.Fixture("前文\n\n" + Self.table)
        try await f.ready()
        #expect(!f.view.mediaProjection.isEmpty)
        let old = try #require(f.view.mediaProjection.first)
        f.coordinator.detach()
        #expect(f.view.mediaProjection.isEmpty)
        f.view.string = ""
        #expect(!f.view.mediaReplacesParagraph(old))
        f.view.install([])
        await f.close()
    }

    @Test func sourceProjectionSelectionCompositionAndSingleUndo() async throws {
        let source = "前文😀\n\n" + Self.table + "\n![说明](a.png)\n\n结尾\n"
        let f = try EditingTests.Fixture(source)
        try Self.writeImage(f.vault.appendingPathComponent("a.png"))
        try await f.ready()
        f.view.layoutSubtreeIfNeeded()
        #expect(f.view.mediaBlocks.count == 2)
        #expect(f.view.mediaProjection.count == 2)
        #expect(f.view.string == source)
        let table = try #require(f.view.mediaBlocks.first)
        f.view.setSelectedRange(NSRange(location: table.range.location + 2, length: 0))
        f.coordinator.mediaSelectionChanged()
        #expect(!f.view.mediaProjection.contains(table.range))
        f.coordinator.alignTable()
        try await waitForMedia { f.view.string != source }
        let aligned = f.view.string
        #expect(aligned.contains("| 中文 |"))
        #expect(try await f.text() == aligned)
        f.view.undoManager?.undo()
        try await waitForMedia { f.view.string == source }
        #expect(try await f.text() == source)
        f.view.undoManager?.redo()
        try await waitForMedia { f.view.string == aligned }
        try await f.ready()
        // 原生重做可能选中替换后的范围；组合输入放在正文，保留表格与图片间的空行。
        f.view.setSelectedRange(NSRange(location: 0, length: 0))
        f.coordinator.mediaSelectionChanged()
        let originalProjection = f.view.mediaProjection
        f.view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(f.view.hasMarkedText())
        #expect(f.view.mediaProjection.count == originalProjection.count)
        f.view.insertText("中", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!f.view.hasMarkedText())
        #expect(f.view.string == "中" + aligned)
        #expect(try await f.text() == f.view.string)
        f.view.setSelectedRange(NSRange(location: f.view.sourceUTF16Length, length: 0))
        try await f.ready()
        #expect(f.view.mediaProjection.count == 2)
        await f.close()
    }

    @Test func compositionOnTheSeparatorBetweenTableAndImageMatchesFullBuild() async throws {
        let source = Self.table + "\n![说明](a.png)\n"
        let f = try EditingTests.Fixture(source)
        try Self.writeImage(f.vault.appendingPathComponent("a.png"))
        try await f.ready()
        #expect(f.view.mediaBlocks.count == 2)
        let separator = (source as NSString).range(of: "\n\n").location + 1
        f.view.setSelectedRange(NSRange(location: separator, length: 0))
        f.coordinator.mediaSelectionChanged()
        let originalProjection = f.view.mediaProjection
        f.view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(f.view.hasMarkedText())
        #expect(f.view.mediaProjection.count == originalProjection.count)
        #expect(f.view.mediaProjection.first == originalProjection.first)
        let image = try #require(f.view.mediaProjection.last)
        #expect((f.view.string as NSString).substring(with: image) == "![说明](a.png)")
        f.view.insertText("中", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!f.view.hasMarkedText())
        let expected = (source as NSString).replacingCharacters(in: NSRange(location: separator, length: 0), with: "中")
        #expect(f.view.string == expected)
        #expect(try await f.text() == expected)
        f.view.setSelectedRange(NSRange(location: f.view.sourceUTF16Length, length: 0))
        try await f.ready()
        #expect(f.view.mediaBlocks.count == 1)
        #expect(f.view.mediaProjection.count == 1)
        let full = try EditingTests.Fixture(expected)
        try Self.writeImage(full.vault.appendingPathComponent("a.png"))
        try await full.ready()
        #expect(full.view.mediaBlocks.count == 1)
        #expect(full.view.mediaBlocks.map { $0.range } == f.view.mediaBlocks.map { $0.range })
        await full.close()
        await f.close()
    }

    private func checkCenteredCaption(_ media: MediaView, expected: String) throws {
        let caption = try #require(media.imageCaption)
        #expect(caption.text.string == expected)
        #expect(caption.frame.minY > media.imageFrame.maxY)
        #expect(caption.frame.midX == media.imageFrame.midX)
        #expect(media.preferredSize.height == caption.frame.maxY + 12)
        // 直接检查图注区域内的字形，避免仅容器居中而文字仍靠左。
        let bitmap = try #require(media.bitmapImageRepForCachingDisplay(in: caption.frame))
        media.effectiveAppearance.performAsCurrentDrawingAppearance {
            media.cacheDisplay(in: caption.frame, to: bitmap)
        }
        let background = try #require(bitmap.colorAt(x: 0, y: 0))
        let ink = (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { y in bitmap.colorAt(x: x, y: y) != background }
        }
        let left = try #require(ink.first)
        let right = bitmap.pixelsWide - 1 - (try #require(ink.last))
        #expect(left > bitmap.pixelsWide / 4)
        #expect(abs(left - right) <= 6)
    }

    @Test(arguments: [false, true])
    func clickingImageRevealsItsSourceAfterLayoutChanges(inline: Bool) async throws {
        let paragraphs = String(repeating: "正文段落\n\n", count: 55)
        let target = "![长图](tall.png)"
        let lineText = inline ? "前文 \(target) 后文" : target
        let source = paragraphs + "![前图](tall.png)\n\n" + paragraphs + lineText + "\n\n目标段落\n\n" + paragraphs
        let f = try EditingTests.Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try Self.writeImage(f.vault.appendingPathComponent("tall.png"), width: 480, height: 1600)
        try await f.ready()
        try #require(view.mediaBlocks.count == 2)
        let clip = f.scroll.contentView
        let location = (source as NSString).range(of: target).location
        for expandPrevious in [false, true] {
            // 首次点击时图顶已滚出视口。再次点击时，前一张图从源码恢复为大图。
            let oldLocation = expandPrevious ? view.mediaBlocks[0].range.location : 0
            view.setSelectedRange(NSRange(location: oldLocation, length: 0))
            f.coordinator.mediaSelectionChanged()
            f.layoutHost()
            let frame = try #require(view.characterLineRect(at: location, ensureLayout: true))
            let offset: CGFloat = expandPrevious ? 128 : -740
            clip.scroll(to: CGPoint(x: 0, y: frame.minY - offset - view.scrollTopInset))
            f.scroll.reflectScrolledClipView(clip)
            f.layoutHost()
            let image = view.mediaViews[1]
            let imageTop = image.frame.minY - view.effectiveVisibleRect.minY
            let visible = image.frame.intersection(view.effectiveVisibleRect)
            try #require(!image.isHidden && !visible.isEmpty)
            let point = view.convert(CGPoint(x: visible.midX, y: visible.midY), to: nil)
            let click = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: f.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            image.mouseDown(with: click)
            let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
            let localCaret = view.convert(f.window.convertFromScreen(caret), from: nil)
            #expect(caret.height > 0 && view.effectiveVisibleRect.contains(localCaret))
            try await f.ready()
            #expect(f.window.firstResponder === view)
            #expect(view.selectedRange() == NSRange(location: location, length: 0))
            #expect(!view.mediaProjection.contains(view.mediaBlocks[1].range))
            let line = try #require(view.characterLineRect(at: location))
            #expect(view.effectiveVisibleRect.contains(line))
            if expandPrevious { #expect(abs(line.minY - view.effectiveVisibleRect.minY - imageTop) < 3) }

            // 在图片源码下方命中正文，再用原生选区通知恢复图片。图片高度超过整个视口。
            let targetChar = (source as NSString).range(of: "标")
            let rect = view.firstRect(forCharacterRange: targetChar, actualRange: nil)
            try #require(!rect.isEmpty)
            let windowPoint = f.window.convertPoint(fromScreen: CGPoint(x: rect.minX + 1, y: rect.midY))
            let hit = view.characterIndexForInsertion(at: view.convert(windowPoint, from: nil))
            try #require(hit == targetChar.location || hit == targetChar.location + 1)
            let caretRange = NSRange(location: hit, length: 0)
            view.setSelectedRange(caretRange)
            try await f.ready()
            #expect(view.mediaProjection.contains(view.mediaBlocks[1].range))
            #expect(view.selectedRange() == caretRange)
            let restored = view.firstRect(forCharacterRange: caretRange, actualRange: nil)
            #expect(restored.height > 0 && abs(restored.midY - rect.midY) < 3)
            let bodyLine = try #require(view.characterLineRect(at: hit))
            #expect(view.effectiveVisibleRect.contains(bodyLine))
            #expect(view.string == source)
        }
        await f.close()
    }

    @Test func movingFromImageSourceToBlankLineKeepsCaretVisible() async throws {
        let paragraphs = String(repeating: "正文段落\n\n", count: 32)
        let source = paragraphs + "![长图](tall.png)\n\n下一段\n\n" + paragraphs
        let f = try EditingTests.Fixture(source)
        let view = f.view
        view.minimumDocumentHeightForTesting = 0
        try Self.writeImage(f.vault.appendingPathComponent("tall.png"), width: 480, height: 1600)
        try await f.ready()
        let image = try #require(view.mediaBlocks.first?.range)
        view.revealCharacter(at: image.location, viewportOffset: 120)
        try await f.ready()
        let blank = NSRange(location: NSMaxRange(image) + 1, length: 0)
        let before = view.firstRect(forCharacterRange: blank, actualRange: nil)
        try #require(before.height > 0)
        view.moveDown(nil)
        try await f.ready()
        #expect(view.selectedRange() == blank)
        #expect(view.mediaProjection.contains(image))
        let after = view.firstRect(forCharacterRange: blank, actualRange: nil)
        #expect(after.height > 0)
        #expect(abs(after.midY - before.midY) < 3)
        #expect(try await f.text() == source)
        await f.close()
    }

    @Test func editingImageCaptionWrapsAndClearsWithoutChangingImageOrSource() async throws {
        let source = "前文\n\n![示例图](a.png)\n\n![](a.png)\n\n末尾\n"
        let f = try EditingTests.Fixture(source)
        try Self.writeImage(f.vault.appendingPathComponent("a.png"), width: 200, height: 80)
        try await f.ready()
        try await waitForMedia { f.view.mediaViews.first?.hasDecodedImage == true }
        let first = try #require(f.view.mediaViews.first)
        try checkCenteredCaption(first, expected: "示例图")
        let second = try #require(f.view.mediaViews.last)
        #expect(second.imageCaption == nil)
        #expect(second.preferredSize == CGSize(width: 200, height: 92))
        #expect(f.view.string == source)
        let longCaption = String(repeating: "长说明自动换行", count: 6)
        func replaceCaption(_ old: String, with new: String) async throws {
            let range = (f.view.string as NSString).range(of: old)
            try #require(range.location != NSNotFound)
            f.view.setSelectedRange(range)
            f.coordinator.mediaSelectionChanged()
            f.view.insertText(new, replacementRange: range)
            f.view.setSelectedRange(NSRange(location: 0, length: 0))
            f.coordinator.mediaSelectionChanged()
            try await f.ready()
            try await waitForMedia { f.view.mediaViews.first?.prepared.block.imageAlt == new }
            f.layoutHost()
        }
        try await replaceCaption("示例图", with: longCaption)
        let wrapped = try #require(f.view.mediaViews.first)
        #expect(wrapped.imageCaption?.text.string == longCaption)
        #expect(wrapped.imageFrame == first.imageFrame)
        #expect(wrapped.preferredSize.height > first.preferredSize.height)
        let next = try #require(f.view.mediaViews.last)
        #expect(next.frame.minY >= wrapped.frame.maxY - 1)
        try await replaceCaption(longCaption, with: "")
        #expect(f.view.mediaViews.first?.preferredSize == second.preferredSize)
        #expect(try await f.text() == source.replacingOccurrences(of: "示例图", with: ""))
        await f.close()
    }

    @Test func readingGeometryCacheQuickLookAndExternalReplacement() async throws {
        let source = "![Local](a.png)\n\n" + Self.table + "\n![Remote](https://example.invalid/a.png)\n"
        let f = try ReadingTests.Fixture(source)
        let url = f.editing.vault.appendingPathComponent("a.png")
        try Self.writeImage(url)
        try await f.start()
        try await waitForMedia { f.view.mediaViews.first?.hasDecodedImage == true }
        #expect(f.view.mediaBlocks.count == 3)
        let first = try #require(f.view.mediaViews.first)
        try checkCenteredCaption(first, expected: "Local")
        #expect(first.imageFrame.size == CGSize(width: 320, height: 120))
        let remote = try #require(f.view.mediaViews.last)
        #expect(remote.prepared.reason == "image.remote")
        #expect(remote.imageCaption == nil)
        #expect(!remote.imagePending)
        let decodeCount = await LocalImageCache.shared.decodes
        let path = first.prepared.block.imagePath
        let cached = await LocalImageCache.shared.decode(path, vault: f.editing.vault.path)
        #expect(cached != nil)
        #expect(await LocalImageCache.shared.decode(path, vault: "/") != nil)
        #expect(await LocalImageCache.shared.decode(path, vault: f.editing.vault.path + "-other") == nil)
        #expect(await LocalImageCache.shared.decodes == decodeCount)
        #expect(await LocalImageCache.shared.mainThreadDecodes == 0)
        let manager = try #require(f.view.textLayoutManager), content = try #require(manager.textContentManager)
        manager.ensureLayout(for: content.documentRange)
        var sizes: [CGSize] = []
        manager.enumerateTextLayoutFragments(from: content.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let size = (fragment as? NoteLayoutFragment)?.replacement { sizes.append(size) }
            return true
        }
        #expect(sizes.count == 3)
        #expect(sizes.allSatisfy { $0.width <= f.view.bounds.width - 2 * f.view.textContainerInset.width })
        #expect(first.numberOfPreviewItems(in: nil) == 1)
        #expect(first.previewPanel(nil, previewItemAt: 0)?.previewItemURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
        try Self.writeImage(url, width: 320, height: 200)
        try await waitForMedia {
            f.view.mediaViews.first?.imageFrame.height == 200 && f.view.mediaViews.first?.hasDecodedImage == true
        }
        let updated = try #require(f.view.mediaViews.first)
        #expect(updated.preferredSize.height == first.preferredSize.height + 80)
        try checkCenteredCaption(updated, expected: "Local")
        #expect(await LocalImageCache.shared.decodes == decodeCount + 1)
        f.view.layoutSubtreeIfNeeded()
        #expect(f.view.mediaViews[1].frame.minY >= f.view.mediaViews[0].frame.maxY - 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.editing.vault.path).sorted() == ["a.png", "note.md"])
        await f.close()
    }

    @Test func inlineImagesKeepSurroundingTextAndIndentedTablesProject() async throws {
        let source = "前文 ![One](a.png) 中间 ![[a.png]] 后文\n\n" + Self.table.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n") + "\n\n结尾\n"
        let f = try EditingTests.Fixture(source)
        try Self.writeImage(f.vault.appendingPathComponent("a.png"))
        try await f.ready()
        f.view.setSelectedRange(NSRange(location: f.view.sourceUTF16Length, length: 0))
        f.coordinator.mediaSelectionChanged()
        f.view.layoutSubtreeIfNeeded()
        #expect(f.view.mediaBlocks.count == 3)
        #expect(f.view.mediaViews.allSatisfy { !$0.isHidden })
        #expect(f.view.mediaViews[1].frame.minY >= f.view.mediaViews[0].frame.maxY)
        #expect(f.view.string == source)
        let content = try #require(f.view.diagramStorage)
        var displayed = ""
        _ = content.enumerateTextElements(from: content.documentRange.location) { element in
            if let paragraph = element as? NSTextParagraph { displayed += paragraph.attributedString.string }
            return true
        }
        #expect(displayed.contains("前文"))
        #expect(displayed.contains("中间"))
        #expect(displayed.contains("后文"))
        #expect(!displayed.contains("!["))
        let image = f.view.mediaBlocks[0].range
        f.view.setSelectedRange(NSRange(location: image.location + 3, length: 0))
        f.coordinator.mediaSelectionChanged()
        #expect(!f.view.mediaProjection.contains(image))
        #expect(f.view.mediaProjection.count == 2)
        #expect(try await f.text() == source)
        await f.close()
    }

    @Test func nativeSVGAndMetadataEventsDoNotRefreshUnchangedPixels() async throws {
        let f = try ReadingTests.Fixture("![[sample.svg]]\n")
        let url = f.editing.vault.appendingPathComponent("sample.svg")
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"240\" height=\"80\"><rect width=\"240\" height=\"80\" fill=\"green\"/></svg>".utf8).write(to: url)
        try await f.start()
        try await waitForMedia { f.view.mediaViews.first?.hasDecodedImage == true }
        let first = try #require(f.view.mediaViews.first)
        #expect(first.preferredSize == CGSize(width: 240, height: 92))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try await Task.sleep(for: .milliseconds(400))
        #expect(f.view.mediaViews.first === first)
        #expect(await LocalImageCache.shared.mainThreadDecodes == 0)
        await f.close()
    }

    @Test func rasterFormatsDecodeAndInvalidFilesExplainTheFailure() async throws {
        let formats = [("png", "public.png"), ("jpg", "public.jpeg"), ("jpeg", "public.jpeg"),
                       ("gif", "com.compuserve.gif"), ("heic", "public.heic")]
        let source = (formats.map { $0.0 } + ["webp", "broken.png", "broken.svg"])
            .map { "![[sample.\($0)]]\n\n" }.joined()
        let f = try ReadingTests.Fixture(source)
        for (ext, type) in formats {
            try Self.writeImage(f.editing.vault.appendingPathComponent("sample.\(ext)"), type: type)
        }
        // 单像素公开格式夹具，不依赖额外的 WebP 编码器。
        let webp = try #require(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        try webp.write(to: f.editing.vault.appendingPathComponent("sample.webp"))
        for name in ["broken.png", "broken.svg"] {
            try Data("invalid image".utf8).write(to: f.editing.vault.appendingPathComponent("sample.\(name)"))
        }
        try await f.start()
        #expect(f.view.mediaViews.count == 8)
        for media in f.view.mediaViews {
            let path = media.prepared.block.imagePath
            if path.contains("broken") {
                #expect(media.prepared.reason == (path.hasSuffix(".svg") ? "image.svg_unsupported" : "image.decode_failed"))
            } else {
                #expect(media.prepared.reason.isEmpty)
                #expect(await LocalImageCache.shared.decode(path, vault: f.editing.vault.path) != nil)
            }
        }
        #expect(await LocalImageCache.shared.mainThreadDecodes == 0)
        await f.close()
    }

    @Test func attachmentFallbackWidthAndEmbeddedNotesUseNativeMediaViews() async throws {
        let source = "![[nested.png|160x999]]\n\n![300](nested.png)\n\n![[Another note]]\n\n![[document.pdf]]\n"
        let f = try ReadingTests.Fixture(source)
        let folder = f.editing.vault.appendingPathComponent("attachments")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.writeImage(folder.appendingPathComponent("nested.png"))
        try await f.start()
        let blocks = f.view.mediaBlocks.map { $0.prepared.block }
        #expect(blocks.count == 4)
        #expect(blocks[0].imagePath.hasSuffix("/attachments/nested.png"))
        #expect(blocks[0].imageWidth == 160)
        #expect(f.view.mediaViews[0].preferredSize == CGSize(width: 160, height: 72))
        #expect(blocks[1].imageWidth == nil)
        #expect(f.view.mediaViews[1].imageFrame.size == CGSize(width: 320, height: 120))
        #expect(f.view.mediaViews[1].imageCaption?.text.string == "300")
        #expect(blocks[2].imageReason == "embed.note")
        #expect(blocks[3].imageReason == "embed.file")
        #expect(f.view.mediaViews[2].preferredSize.height == 36)
        #expect(f.view.mediaViews[2].accessibilityLabel() == L10n.string("embed.note", "Another note"))
        let metrics = try await f.document.io.perform { $0.attachmentMetrics() }
        #expect(metrics.builds == 1)
        #expect(metrics.files == 2)
        #expect(await LocalImageCache.shared.mainThreadDecodes == 0)
        await f.close()
    }
}
