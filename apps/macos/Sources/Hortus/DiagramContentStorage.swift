import AppKit

/// NSTextContentStorage 默认按物理行填充这两个范围。跨行元素需要显式给出末行分隔符。
final class ProseParagraph: NSTextParagraph {
    var content: NSTextRange?
    var separator: NSTextRange?
    override var paragraphContentRange: NSTextRange? { content }
    override var paragraphSeparatorRange: NSTextRange? { separator }
}

/// 保留原始文本与位置；仅在显示元素中使用等长的不可见字符，避免排版隐藏源码。
final class DiagramContentStorage: NSTextContentStorage, @preconcurrency NSTextContentStorageDelegate {
    weak var editor: DiagramTextView?
    var diagrams: [NSRange] = [] {
        didSet {
            if oldValue != diagrams {
                projections = [:]
                mergedDiagrams = Self.mergeSorted(diagrams)
            }
        }
    }
    var inlineMedia: [NSRange] = [] {
        didSet {
            if oldValue != inlineMedia {
                projections = [:]
                sortedInlineMedia = inlineMedia.filter { $0.length > 0 }.sorted { $0.location < $1.location }
            }
        }
    }
    private var mergedDiagrams: [NSRange] = []
    private var sortedInlineMedia: [NSRange] = []
    private var projections: [NSRange: NSTextParagraph] = [:]
    override init() { super.init(); delegate = self }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func mergeSorted(_ ranges: [NSRange]) -> [NSRange] {
        let nonEmpty = ranges.filter { $0.length > 0 }
        guard nonEmpty.count > 1 else { return nonEmpty }
        let sorted = nonEmpty.sorted {
            $0.location != $1.location ? $0.location < $1.location : $0.length < $1.length
        }
        var merged: [NSRange] = []
        merged.reserveCapacity(sorted.count)
        for range in sorted {
            // 每个折叠块的首段都是独立的布局锚点。相邻公式没有空行时范围首尾相接，只合并真正重叠的范围。
            if let last = merged.last, range.location < NSMaxRange(last) {
                let end = max(NSMaxRange(last), NSMaxRange(range))
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private func diagramContaining(_ location: Int) -> NSRange? {
        guard !mergedDiagrams.isEmpty else { return nil }
        var low = 0, high = mergedDiagrams.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(mergedDiagrams[mid]) <= location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < mergedDiagrams.count, NSLocationInRange(location, mergedDiagrams[low]) else { return nil }
        return mergedDiagrams[low]
    }

    private func overlappingInlineMedia(for range: NSRange) -> [NSRange] {
        guard !sortedInlineMedia.isEmpty, range.length > 0 else { return [] }
        var low = 0, high = sortedInlineMedia.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(sortedInlineMedia[mid]) <= range.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let rangeEnd = NSMaxRange(range)
        var result: [NSRange] = []
        var idx = low
        while idx < sortedInlineMedia.count && sortedInlineMedia[idx].location < rangeEnd {
            let inter = NSIntersectionRange(sortedInlineMedia[idx], range)
            if inter.length > 0 {
                result.append(inter)
            }
            idx += 1
        }
        return result
    }

    @MainActor
    func textContentStorage(_ storage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard diagramContaining(range.location) != nil else {
            guard let view = editor, let styling = view.sourceStyling, let storage = textStorage,
                  NSMaxRange(range) <= storage.length else { return nil }
            if view.isPlainTextDocument {
                let plain = styling.plainTextParagraph(storage.attributedSubstring(from: range), range: range, in: view)
                return NSTextParagraph(attributedString: plain)
            }
            guard !styling.runs.isEmpty else { return nil }
            let documentText: NSString = storage.mutableString
            let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let increasedContrast = view.increasedContrast
            let styled = styling.paragraph(storage.attributedSubstring(from: range), range: range, in: view)
            let useLivePreview = view.shouldUseLivePreview(for: range)
            let inlineMathAttachments = useLivePreview ? view.editingInlineMathAttachments(in: range) : []
            let inlineMathRanges = inlineMathAttachments.map(\.item.range)
            let live = useLivePreview
                ? LivePreviewProjection.project(
                    styled,
                    range: range,
                    styling: styling,
                    fontSize: view.bodyFontSize,
                    documentText: documentText,
                    skipInlineRanges: inlineMathRanges,
                    footnotes: view.editingTypography.footnotes,
                    dark: dark,
                    increasedContrast: increasedContrast
                )
                : styled
            let withMath = useLivePreview && !inlineMathAttachments.isEmpty
                ? view.projectEditingInlineMath(into: live, range: range, attachments: inlineMathAttachments)
                : live
            let laidOut = MacTypography.applyParagraphLayout(
                to: withMath,
                range: range,
                styling: styling,
                isReading: view.isReading,
                isMmd: view.isMermaidDocument,
                fontSize: view.bodyFontSize,
                availableWidth: view.layoutContentWidth,
                documentText: documentText,
                isLivePreview: useLivePreview,
                followsTypedBreak: view.isLivePreviewDocument && range.location > 0
                    && view.typedLineBreaks.contains(range.location - 1),
                sourceMode: view.sourceMode,
                dark: dark,
                increasedContrast: increasedContrast
            )
            let hidden = overlappingInlineMedia(for: range)
            guard !hidden.isEmpty else { return NSTextParagraph(attributedString: laidOut) }
            let projected = NSMutableAttributedString(attributedString: laidOut)
            for item in hidden {
                let local = NSRange(location: item.location - range.location, length: item.length)
                projected.replaceCharacters(in: local, with: String(repeating: "\u{2060}", count: local.length))
                projected.setAttributes([.font: NSFont.systemFont(ofSize: 1)], range: local)
            }
            return NSTextParagraph(attributedString: projected)
        }
        // 文末的空行由 TextKit 附在最后一个段落内。只改变 fragment 高度会让插入点
        // 仍然落在 1 pt 占位符下方，被图片遮住。保留原生空行，按图片实际高度排占位行。
        if let view = editor, view.isLivePreviewDocument, let text = textStorage?.mutableString,
           NSMaxRange(range) == text.length, range.length > 0,
           [0x0A, 0x0D].contains(text.character(at: text.length - 1)),
           let index = view.mediaIndices(at: range.location).first, index < view.mediaViews.count {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = view.mediaViews[index].preferredSize.height
                + MacTypography.bodyLineSpacing(fontSize: view.bodyFontSize)
            let placeholder = String(repeating: "\u{2060}", count: range.length - 1) + "\n"
            return NSTextParagraph(attributedString: NSAttributedString(string: placeholder, attributes: [
                .font: NSFont.systemFont(ofSize: 1), .paragraphStyle: style
            ]))
        }
        if let paragraph = projections[range] { return paragraph }
        let paragraph = NSTextParagraph(attributedString: NSAttributedString(string: String(repeating: "\u{2060}", count: max(0, range.length - 1)) + "\n",
                                                                            attributes: [.font: NSFont.systemFont(ofSize: 1)]))
        projections[range] = paragraph
        return paragraph
    }

    // TextKit 只弱引用枚举出的元素。每个物理行入口均指向同一段落，反向枚举亦然。
    private var paragraphs: [Int: ProseParagraph] = [:]

    func invalidateProse() {
        paragraphs.removeAll(keepingCapacity: true)
    }

    @MainActor
    private func cacheProseParagraph(at offset: Int) {
        guard let view = editor, view.isLivePreviewDocument, let styling = view.sourceStyling,
              let storage = textStorage, offset >= 0, offset < storage.length else { return }
        let text: NSString = storage.mutableString
        func joins(at end: Int) -> Bool {
            guard end > 0, end < text.length, !view.typedLineBreaks.contains(end - 1),
                  SourceStyleMask(rawValue: styling.mask(at: end - 1)).containsAny(.proseBreaks)
            else { return false }
            let unit = text.character(at: end - 1)
            return (unit == 10 || unit == 13) && diagramContaining(end) == nil
        }
        func line(at index: Int) -> NSRange {
            text.paragraphRange(for: NSRange(location: index, length: 0))
        }
        let current = line(at: offset)
        guard joins(at: current.location) || joins(at: NSMaxRange(current)) else { return }

        // 超长的无空行文档不能交给 Core Text 一次排版。仅在超出预算时，
        // 以源码行首所在的固定区间分批，保证从任意行正向和反向查找结果一致。
        func group(bounded: Bool) -> [NSRange]? {
            var first = current
            let batchSize = 384  // UTF-16 单元，限制光标切行时需要重新投影的文本量
            let bucket = current.location / batchSize
            var count = 1
            while joins(at: first.location) {
                let previous = line(at: first.location - 1)
                if bounded && previous.location / batchSize != bucket { break }
                count += 1
                if !bounded && (count > 128 || NSMaxRange(current) - previous.location > 16384) { return nil }
                first = previous
            }
            var lines = [first]
            while let last = lines.last, joins(at: NSMaxRange(last)) {
                let next = line(at: NSMaxRange(last))
                if next.length == 0 || (bounded && next.location / batchSize != bucket) { break }
                if !bounded && (lines.count >= 128 || NSMaxRange(next) - first.location > 16384) { return nil }
                lines.append(next)
            }
            return lines
        }
        guard let lines = group(bounded: false) ?? group(bounded: true), lines.count > 1,
              let first = lines.first, let last = lines.last else { return }
        let start = first.location
        let end = NSMaxRange(last)
        let range = NSRange(location: start, length: end - start)
        var contentEnd = 0
        text.getParagraphStart(nil, end: nil, contentsEnd: &contentEnd, for: last)
        guard let a = location(documentRange.location, offsetBy: start),
              let b = location(documentRange.location, offsetBy: contentEnd),
              let c = location(documentRange.location, offsetBy: end) else { return }

        // 分行应用活动行、行内公式及标记投影，最后再把软换行替换成等长的显示字符。
        let display = NSMutableAttributedString()
        for item in lines {
            guard let part = textContentStorage(self, textParagraphWith: item),
                  part.attributedString.length == item.length else { return }
            display.append(part.attributedString)
        }
        styling.overlapping(range) { run, span in
            let mask = SourceStyleMask(rawValue: run.mask)
            guard mask.containsAny(.proseBreaks), NSMaxRange(span) <= contentEnd,
                  text.substring(with: span).utf16.allSatisfy({ [9, 10, 13, 32].contains($0) }) else { return }
            let replacement = String(repeating: "\u{2060}", count: span.length - 1)
                + (mask.contains(.spacedBreak) ? " " : "\u{200B}")
            display.replaceCharacters(in: NSRange(location: span.location - start, length: span.length), with: replacement)
        }
        let paragraph = ProseParagraph(attributedString: display)
        paragraph.textContentManager = self
        paragraph.elementRange = NSTextRange(location: a, end: c)
        paragraph.content = NSTextRange(location: a, end: b)
        paragraph.separator = NSTextRange(location: b, end: c)
        for item in lines { paragraphs[item.location] = paragraph }
    }

    /// 枚举直接越过图内源码；反向枚举仍返回图块首段，边界覆盖被跳过的范围。
    override func enumerateTextElements(from location: (any NSTextLocation)?, options: NSTextContentManager.EnumerationOptions = [],
                                        using block: (NSTextElement) -> Bool) -> (any NSTextLocation)? {
        let view = editor
        let flow = Thread.isMainThread && MainActor.assumeIsolated { view?.isLivePreviewDocument == true }
        guard flow || !mergedDiagrams.isEmpty else { return super.enumerateTextElements(from: location, options: options, using: block) }
        let reverse = options.contains(.reverse)
        var position = location ?? (reverse ? documentRange.endLocation : documentRange.location)
        var edge: (any NSTextLocation)?
        while true {
            var next: (any NSTextLocation)?
            var stopped = false
            let currentEdge = super.enumerateTextElements(from: position, options: options) { element in
                guard let range = element.elementRange else { return block(element) }
                let offset = self.offset(from: self.documentRange.location, to: range.location)
                if let diagram = self.diagramContaining(offset), offset > diagram.location {
                    let target: Int
                    if reverse, let text: NSString = self.textStorage?.mutableString {
                        target = NSMaxRange(text.paragraphRange(for: NSRange(location: diagram.location, length: 0)))
                    } else { target = NSMaxRange(diagram) }
                    next = self.location(self.documentRange.location, offsetBy: target)
                    return false
                }
                if flow, self.paragraphs[offset] == nil {
                    MainActor.assumeIsolated { view?.diagramStorage?.cacheProseParagraph(at: offset) }
                }
                if flow, let paragraph = self.paragraphs[offset],
                   let group = paragraph.elementRange {
                    next = reverse ? group.location : group.endLocation
                    stopped = !block(paragraph)
                    return false
                }
                if !block(element) { stopped = true; return false }
                return true
            }
            if let currentEdge { edge = currentEdge }
            if stopped { return next ?? edge }
            if next == nil { return edge }
            // 原生组合或跨围栏替换可能暂时使范围落在段落中间，不能在同一位置反复枚举。
            let direction = next!.compare(position)
            if direction != (reverse ? .orderedAscending : .orderedDescending) { return edge }
            position = next!
            edge = position
        }
    }
}
