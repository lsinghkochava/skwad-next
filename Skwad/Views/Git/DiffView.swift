import HighlightSwift
import SwiftUI

/// Displays a file diff with syntax highlighting
struct DiffView: View {
    let diff: FileDiff
    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: [DiffLine.ID: AttributedString] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if diff.isBinary {
                    binaryFileView
                } else if diff.hunks.isEmpty {
                    emptyDiffView
                } else {
                    ForEach(diff.hunks) { hunk in
                        HunkView(hunk: hunk, highlighted: highlighted)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.surfaceLow)
        .task(id: "\(diff.id)|\(colorScheme)") {
            highlighted = await DiffHighlighter.highlight(diff, dark: colorScheme == .dark)
        }
    }

    private var binaryFileView: some View {
        HStack {
            Image(systemName: "doc.fill")
            Text("Binary file")
        }
        .foregroundColor(Theme.secondaryText)
        .padding()
    }

    private var emptyDiffView: some View {
        Text("No changes")
            .foregroundColor(Theme.secondaryText)
            .padding()
    }
}

/// Highlights each hunk's old and new side as whole blocks, so multi-line strings and comments color correctly, then maps the result back to diff lines.
enum DiffHighlighter {
    private static let engine = Highlight()

    struct Sides {
        var old: [String] = []
        var new: [String] = []
        var positions: [DiffLine.ID: (isOld: Bool, index: Int)] = [:]

        init(_ hunk: DiffHunk) {
            for line in hunk.lines {
                switch line.kind {
                case .deletion:
                    positions[line.id] = (true, old.count)
                    old.append(line.content)
                case .addition:
                    positions[line.id] = (false, new.count)
                    new.append(line.content)
                case .context:
                    positions[line.id] = (false, new.count)
                    old.append(line.content)
                    new.append(line.content)
                case .header, .hunkHeader:
                    break
                }
            }
        }
    }

    /// The file extension, or the bare file name (Dockerfile, Makefile), as a highlight.js language alias.
    static func languageAlias(for path: String) -> String {
        let name = (path as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? name : ext
    }

    /// Splits highlighted text on newlines; nil when it does not yield `count` lines.
    static func lines(of text: AttributedString, count: Int) -> [AttributedString]? {
        var result: [AttributedString] = []
        var lineStart = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            if text.characters[index] == "\n" {
                result.append(AttributedString(text[lineStart..<index]))
                lineStart = text.characters.index(after: index)
            }
            index = text.characters.index(after: index)
        }
        result.append(AttributedString(text[lineStart..<text.endIndex]))
        return result.count == count ? result : nil
    }

    static func highlight(_ diff: FileDiff, dark: Bool) async -> [DiffLine.ID: AttributedString] {
        guard !diff.isBinary else { return [:] }
        let alias = languageAlias(for: diff.path)
        let colors: HighlightColors = dark ? .dark(.github) : .light(.github)
        var result: [DiffLine.ID: AttributedString] = [:]
        for hunk in diff.hunks {
            let sides = Sides(hunk)
            let old = await highlightBlock(sides.old, alias: alias, colors: colors)
            let new = await highlightBlock(sides.new, alias: alias, colors: colors)
            for (id, position) in sides.positions {
                if let line = (position.isOld ? old : new)?[position.index] { result[id] = line }
            }
        }
        return result
    }

    private static func highlightBlock(_ lines: [String], alias: String, colors: HighlightColors) async -> [AttributedString]? {
        guard !lines.isEmpty,
              let text = try? await engine.request(lines.joined(separator: "\n"), mode: .languageAliasIgnoreIllegal(alias), colors: colors).attributedText
        else { return nil }
        return Self.lines(of: text, count: lines.count)
    }
}

/// Displays a single hunk of changes
struct HunkView: View {
    let hunk: DiffHunk
    var highlighted: [DiffLine.ID: AttributedString] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(hunk.lines) { line in
                DiffLineView(line: line, highlighted: highlighted[line.id])
            }
        }
    }
}

/// Displays a single line in the diff: tinted row and +/- marker for the change, syntax colors for the code.
struct DiffLineView: View {
    let line: DiffLine
    var highlighted: AttributedString?

    private var backgroundColor: Color {
        switch line.kind {
        case .addition: return Theme.success.opacity(0.14)
        case .deletion: return Theme.error.opacity(0.14)
        case .hunkHeader: return Theme.primaryContainer
        case .context, .header: return .clear
        }
    }

    private var markerColor: Color {
        switch line.kind {
        case .addition: return Theme.success
        case .deletion: return Theme.error
        default: return Theme.secondaryText
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(spacing: 0) {
                Text(line.oldLineNumber.map { String($0) } ?? "")
                    .frame(width: 40, alignment: .trailing)
                    .foregroundColor(.gray.opacity(0.6))

                Text(line.newLineNumber.map { String($0) } ?? "")
                    .frame(width: 40, alignment: .trailing)
                    .foregroundColor(.gray.opacity(0.6))
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(.trailing, 8)

            if line.kind == .hunkHeader {
                Text(line.content)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Theme.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(line.kind.prefix)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(markerColor)
                    .frame(width: 14, alignment: .leading)
                Text(highlighted ?? AttributedString(line.content))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Theme.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
        .background(backgroundColor)
    }
}

// MARK: - Preview

#Preview {
    DiffView(diff: FileDiff(
        path: "test.swift",
        oldPath: nil,
        isBinary: false,
        hunks: [
            DiffHunk(
                header: "@@ -1,5 +1,7 @@",
                oldStart: 1,
                oldCount: 5,
                newStart: 1,
                newCount: 7,
                lines: [
                    DiffLine(kind: .hunkHeader, content: "@@ -1,5 +1,7 @@", oldLineNumber: nil, newLineNumber: nil),
                    DiffLine(kind: .context, content: "import Foundation", oldLineNumber: 1, newLineNumber: 1),
                    DiffLine(kind: .deletion, content: "let old = true", oldLineNumber: 2, newLineNumber: nil),
                    DiffLine(kind: .addition, content: "let new = true", oldLineNumber: nil, newLineNumber: 2),
                    DiffLine(kind: .addition, content: "let another = false", oldLineNumber: nil, newLineNumber: 3),
                    DiffLine(kind: .context, content: "", oldLineNumber: 3, newLineNumber: 4),
                ]
            )
        ]
    ))
    .frame(width: 500, height: 300)
}
