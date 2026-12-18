import Foundation
import SwiftParser
import SwiftSyntax

struct Entry: Codable {
    let file: String
    let line: Int
    let english: String
    let simplified: String
    let traditional: String
    let expressions: [String]
}

func template(_ literal: StringLiteralExprSyntax) -> (String, [String]) {
    var copy = literal.representedLiteralValue ?? ""
    var expressions: [String] = []
    if literal.representedLiteralValue == nil {
        for segment in literal.segments {
            if let string = segment.as(StringSegmentSyntax.self) {
                copy += string.content.text
            } else if let expression = segment.as(ExpressionSegmentSyntax.self) {
                expressions.append(expression.expressions.trimmedDescription)
                copy += "{\(expressions.count)}"
            }
        }
    }
    return (copy, expressions)
}

final class Collector: SyntaxVisitor {
    let file: String
    let map: SourceLocationConverter
    var entries = [Entry]()
    var skipped = [Int]()
    var directCopy = [(line: Int, control: String, value: String)]()
    private static let visibleCalls: Set<String> = [
        "Text", "Label", "Button", "Toggle", "Picker", "Menu", "Section",
        "ContentUnavailableView", "TextField", "accessibilityLabel", "accessibilityHint",
        "accessibilityValue", "navigationTitle", "confirmationDialog", "alert"
    ]
    init(file: String, tree: SourceFileSyntax) {
        self.file = file
        self.map = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }
    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let called = node.calledExpression.trimmedDescription
        let line = map.location(for: node.positionAfterSkippingLeadingTrivia).line
        guard ["T", "TDetached"].contains(called) else {
            let method = node.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text ?? called
            if Self.visibleCalls.contains(method), let first = node.arguments.first,
               first.label == nil, let literal = first.expression.as(StringLiteralExprSyntax.self) {
                let (value, _) = template(literal)
                if value.unicodeScalars.contains(where: CharacterSet.letters.contains) {
                    directCopy.append((line, method, value))
                }
            }
            return .visitChildren
        }
        let values = node.arguments.prefix(3).compactMap { $0.expression.as(StringLiteralExprSyntax.self) }.map(template)
        if values.count == 3 {
            entries.append(Entry(file: file, line: line, english: values[0].0, simplified: values[1].0, traditional: values[2].0, expressions: values[0].1))
        } else if file != "MobileStrings.swift" {
            skipped.append(line)
        }
        return .visitChildren
    }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let additionalSources = CommandLine.arguments.dropFirst(2).filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
let sources = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
let files = (sources.filter { $0.pathExtension == "swift" } + additionalSources).sorted { $0.lastPathComponent < $1.lastPathComponent }
var entries = [Entry]()
var unexpectedDirectCopy = false
// Product names, file types and physical units are not authored locale strings.
let literalAllowlist: Set<String> = [
    "Fotufilm", "Layerlight", "Silverphase", "RAW", "JPEG", "HEIF", "12 MP",
    "{1} MP", "{1} × {2} px",
]
for file in files {
    let tree = Parser.parse(source: try String(contentsOf: file, encoding: .utf8))
    let collector = Collector(file: file.lastPathComponent, tree: tree)
    collector.walk(tree)
    for line in collector.skipped {
        FileHandle.standardError.write(Data("\(file.lastPathComponent):\(line): non-literal T call needs review\n".utf8))
    }
    for entry in collector.directCopy {
        let allowed = literalAllowlist.contains(entry.value)
        unexpectedDirectCopy = unexpectedDirectCopy || !allowed
        if !allowed || CommandLine.arguments.contains("--audit-ui-literals") {
            FileHandle.standardError.write(Data("\(file.lastPathComponent):\(entry.line): direct \(entry.control) copy: \(entry.value.debugDescription)\n".utf8))
        }
    }
    entries += collector.entries
}
if unexpectedDirectCopy && CommandLine.arguments.contains("--strict-ui-literals") { exit(1) }
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
FileHandle.standardOutput.write(try encoder.encode(entries))
