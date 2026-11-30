// Emit the semantic editor table and file-qualified inline copy from Swift syntax,
// never by evaluating UI code. Format arguments stay in source order ({1}, {2}…).
import Foundation
import SwiftParser
import SwiftSyntax

func template(_ literal: StringLiteralExprSyntax) -> String? {
    if let value = literal.representedLiteralValue { return value }
    var copy = ""
    var index = 0
    for segment in literal.segments {
        if let part = segment.as(StringSegmentSyntax.self) {
            // Do not silently use an escaped spelling as the runtime catalog key.
            guard !part.content.text.contains("\\") else { return nil }
            copy += part.content.text
        } else if segment.is(ExpressionSegmentSyntax.self) {
            index += 1
            copy += "{\(index)}"
        } else { return nil }
    }
    return copy
}

final class SemanticTable: SyntaxVisitor {
    var entries = [String: String]()
    var errors = [String]()
    override func visit(_ node: SwitchCaseSyntax) -> SyntaxVisitorContinueKind {
        let label = node.label.trimmedDescription
        guard label.hasPrefix("case ."), label.hasSuffix(":") else {
            errors.append("Nonliteral semantic case: " + label)
            return .skipChildren
        }
        let key = "S|" + label.dropFirst(6).dropLast()
        let expr = node.statements.first?.item
        let source: String?
        if let literal = expr?.as(StringLiteralExprSyntax.self) { source = literal.representedLiteralValue }
        else if let sequence = expr?.as(SequenceExprSyntax.self) {
            var pieces = [String]()
            for e in sequence.elements {
                if let lit = e.as(StringLiteralExprSyntax.self)?.representedLiteralValue { pieces.append(lit) }
                else if e.trimmedDescription != "+" { errors.append("Unsupported expression: " + key) }
            }
            source = pieces.joined()
        } else { source = nil }
        if let source, !source.isEmpty {
            if let previous = entries[key], previous != source { errors.append("Conflicting copy: " + key) }
            entries[key] = source
        } else { errors.append("No English text: " + key) }
        return .skipChildren
    }
}

final class Inventory: SyntaxVisitor {
    let file: String
    let location: SourceLocationConverter
    var entries = [String: String]()
    var errors = [String]()
    init(file: String, tree: SourceFileSyntax) {
        self.file = file
        location = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }
    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        if file == "Strings", node.bindings.first?.pattern.trimmedDescription == "english" {
            let collector = SemanticTable(viewMode: .sourceAccurate)
            collector.walk(node)
            entries.merge(collector.entries) { _, new in new }
            errors += collector.errors
        }
        return .visitChildren
    }
    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard ["T", "TDetached"].contains(node.calledExpression.trimmedDescription) else { return .visitChildren }
        guard let literal = node.arguments.first?.expression.as(StringLiteralExprSyntax.self),
              let source = template(literal) else {
            let line = location.location(for: node.positionAfterSkippingLeadingTrivia).line
            errors.append("\(file):\(line): cannot inventory T call")
            return .visitChildren
        }
        entries["\(file)|\(source)"] = source
        return .visitChildren
    }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)!
var entries = [String: String]()
var errors = [String]()
for case let file as URL in enumerator where file.pathExtension == "swift" {
    let tree = Parser.parse(source: try String(contentsOf: file, encoding: .utf8))
    let collector = Inventory(file: file.deletingPathExtension().lastPathComponent, tree: tree)
    collector.walk(tree)
    entries.merge(collector.entries) { _, new in new }
    errors += collector.errors
}
guard errors.isEmpty else {
    for error in errors { FileHandle.standardError.write(Data((error + "\n").utf8)) }
    exit(1)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
FileHandle.standardOutput.write(try encoder.encode(entries))
