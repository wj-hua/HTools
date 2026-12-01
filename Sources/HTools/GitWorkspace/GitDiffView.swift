import AppKit
import SwiftUI

/// 带统一 Diff 着色的只读等宽视图，基于 NSTextView 懒排版以支持大段变更预览。
struct GitDiffTextView: NSViewRepresentable {
    let diff: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 10)
        applyDiff(to: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != diff {
            applyDiff(to: textView)
            textView.scrollToBeginningOfDocument(nil)
        }
    }

    private func applyDiff(to textView: NSTextView) {
        let baseSize = max(11.5, NSFont.preferredFont(forTextStyle: .callout).pointSize - 0.5)
        let regularFont = NSFont.monospacedSystemFont(ofSize: baseSize, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: baseSize, weight: .semibold)

        let attributed = NSMutableAttributedString()
        let lines = diff.components(separatedBy: "\n")

        let addedBg = NSColor.systemGreen.withAlphaComponent(0.12)
        let removedBg = NSColor.systemRed.withAlphaComponent(0.12)
        let hunkBg = NSColor.systemBlue.withAlphaComponent(0.10)

        for (index, line) in lines.enumerated() {
            let chunk = index < lines.count - 1 ? line + "\n" : line
            var attrs: [NSAttributedString.Key: Any] = [
                .font: regularFont,
                .foregroundColor: NSColor.labelColor
            ]

            if line.hasPrefix("diff --git ") {
                attrs[.font] = boldFont
                attrs[.foregroundColor] = NSColor.labelColor
            } else if line.hasPrefix("+++ ") || line.hasPrefix("--- ") || line.hasPrefix("index ") {
                attrs[.foregroundColor] = NSColor.secondaryLabelColor
            } else if line.hasPrefix("@@") {
                attrs[.font] = boldFont
                attrs[.foregroundColor] = NSColor.systemBlue
                attrs[.backgroundColor] = hunkBg
            } else if line.hasPrefix("+") {
                attrs[.foregroundColor] = NSColor.systemGreen
                attrs[.backgroundColor] = addedBg
            } else if line.hasPrefix("-") {
                attrs[.foregroundColor] = NSColor.systemRed
                attrs[.backgroundColor] = removedBg
            }

            attributed.append(NSAttributedString(string: chunk, attributes: attrs))
        }

        textView.textStorage?.setAttributedString(attributed)
    }
}
