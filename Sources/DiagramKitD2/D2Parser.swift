import Foundation
import DiagramKitModel
import DiagramKitImport

/// Line-oriented recursive-descent parser for d2 source.
/// Consumes raw source text, returns `(D2Document, [DiagramDiagnostic])`.
public struct D2Parser {

    public init() {}

    public func parse(_ source: String) throws -> (document: D2Document, diagnostics: [DiagramDiagnostic]) {
        let (lines, preDiagnostics) = preprocess(source)
        var (document, diagnostics) = try parseLines(lines)
        diagnostics.insert(contentsOf: preDiagnostics, at: 0)
        return (document, diagnostics)
    }

    // MARK: - Preprocessing

    /// Returns the range of the first comment marker that appears OUTSIDE a
    /// double-quoted string (with `\` escapes) and at line-start or after
    /// whitespace. D2 comments are `#` only — `//` is not a D2 comment
    /// marker, so it never strips.
    private func _commentMarkerRange(_ line: String, marker: String) -> String.Index? {
        var inString = false
        var escaping = false
        var i = line.startIndex
        while i < line.endIndex {
            let ch = line[i]
            if inString {
                if escaping {
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else if ch == "\"" {
                    inString = false
                }
                i = line.index(after: i)
                continue
            }
            if ch == "\"" {
                inString = true
                i = line.index(after: i)
                continue
            }
            if ch == marker.first,
               line[i...].hasPrefix(marker),
               i == line.startIndex || line[line.index(before: i)] == " " {
                return i
            }
            i = line.index(after: i)
        }
        return nil
    }

    /// Strips comments. Returns one line per source line, blank where a
    /// comment was removed, so later line numbers still match the source.
    private func preprocess(_ source: String) -> (lines: [String], diagnostics: [DiagramDiagnostic]) {
        var result: [String] = []
        var diagnostics: [DiagramDiagnostic] = []
        var inBlockComment = false
        var lineNo = 0
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            lineNo += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inBlockComment {
                if trimmed.contains("\"\"\"") {
                    inBlockComment = false
                }
                result.append("")
                continue
            }
            if trimmed.hasPrefix("\"\"\"") {
                result.append("")
                if trimmed.dropFirst(3).contains("\"\"\"") {
                    // Single-line block comment
                    continue
                }
                inBlockComment = true
                continue
            }
            if trimmed.hasPrefix("#") {
                result.append("")
                continue
            }
            // Strip inline `#` comments — quote-aware, so labels like
            // `A["Item #1"]` survive. D2 has no `//` comment syntax; a `//`
            // inside or outside quotes is content.
            var cleanLine = String(line)
            if let hashRange = _commentMarkerRange(cleanLine, marker: "#") {
                cleanLine = String(cleanLine[..<hashRange])
                diagnostics.append(.lossyTransform(
                    .d2InlineCommentStripped,
                    message: "D2 inline comment stripped from line \(lineNo); the comment value is not preserved in the parsed document.",
                    location: DiagramDiagnostic.SourceLocation(line: lineNo)
                ))
            }
            result.append(cleanLine)
        }
        return (result, diagnostics)
    }

    // MARK: - Parse

    private func parseLines(_ lines: [String]) throws -> (document: D2Document, diagnostics: [DiagramDiagnostic]) {
        var statements: [D2Statement] = []
        var diagnostics: [DiagramDiagnostic] = []
        var i = 0

        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                i += 1
                continue
            }

            // Container close
            if line == "}" {
                statements.append(.containerClose)
                i += 1
                continue
            }

            // Check for edge syntax: contains ->, <->, or --
            if let (edge, consumed) = try parseEdge(line, lineNumber: i + 1) {
                statements.append(.edgeDefinition(edge))
                i += consumed
                continue
            }

            // Check for container open: `id {` or `id: label {`
            if line.hasSuffix("{") {
                let open = parseContainerOpen(line)
                statements.append(.containerOpen(open))
                i += 1
                continue
            }

            // Check for a one-line attribute block: `id: label { shape: circle }`
            if let definition = parseAttributeBlock(line, lineNumber: i + 1, diagnostics: &diagnostics) {
                statements.append(.nodeDefinition(definition))
                i += 1
                continue
            }

            // Check for node definition: `id: value` or `id.shape: value`
            if let statement = try parseNodeOrProperty(line, lineNumber: i + 1, diagnostics: &diagnostics) {
                statements.append(statement)
                // Property-only statements (like style.*, vars.*) already emitted as diagnostics
            }

            i += 1
        }

        // Validate balanced braces
        var depth = 0
        for stmt in statements {
            switch stmt {
            case .containerOpen: depth += 1
            case .containerClose: depth -= 1
            default: break
            }
            if depth < 0 {
                throw DiagramError.malformedSource(message: "Unbalanced braces in d2 source")
            }
        }
        if depth != 0 {
            throw DiagramError.malformedSource(message: "Unterminated block in d2 source")
        }

        return (D2Document(statements: statements), diagnostics)
    }

    // MARK: - Edge parsing

    private func parseEdge(_ line: String, lineNumber: Int) throws -> (D2EdgeDefinition, lines: Int)? {
        // Split by edge operators — but only at occurrences OUTSIDE quoted
        // strings, so a label like `"go -> there"` never parses as an edge.
        // `<-` is D2's reverse arrow; DiagramKit's own architecture exporter
        // writes it for a source-only arrowhead.
        let operators = ["<->", "->", "<-", "--"]
        for op in operators {
            guard let range = _unquotedRange(line, op: op) else { continue }
            let beforeOp = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let afterOp = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)

                // Parse source and target
                // Source might have `<` prefix
                var source = beforeOp
                var sourceArrow = false
                if source.hasPrefix("<") {
                    sourceArrow = true
                    source = String(source.dropFirst()).trimmingCharacters(in: .whitespaces)
                }

                // Target might have `>` suffix or `>` prefix for bidirectional annotations
                var target = afterOp
                var targetArrow = true // default for ->
                var label: String? = nil

                // Check for label after colon
                if let colonIndex = target.firstIndex(of: ":") {
                    label = String(target[target.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                    // Unquote label
                    label = unquote(label!)
                    target = String(target[..<colonIndex]).trimmingCharacters(in: .whitespaces)
                }

                // Handle `>` on target
                if target.hasSuffix(">") {
                    target = String(target.dropLast()).trimmingCharacters(in: .whitespaces)
                } else if target.hasPrefix(">") {
                    target = String(target.dropFirst()).trimmingCharacters(in: .whitespaces)
                }

                // Handle arrow configuration for <-> (bidirectional) and -- (undirected)
                let edgeKind: D2EdgeKind
                switch op {
                case "->": edgeKind = .directional
                case "<->":
                    edgeKind = .bidirectional
                    sourceArrow = true
                    targetArrow = true
                case "--":
                    edgeKind = .undirected
                    targetArrow = false
                case "<-":
                    edgeKind = .directional
                    sourceArrow = true
                    targetArrow = false
                default: edgeKind = .directional
                }

                return (D2EdgeDefinition(
                    source: source,
                    target: target,
                    label: label,
                    sourceArrow: sourceArrow,
                    targetArrow: targetArrow,
                    edgeKind: edgeKind
                ), lines: 1)
        }
        return nil
    }

    /// First range of `op` in `line` outside double-quoted strings.
    private func _unquotedRange(_ line: String, op: String) -> Range<String.Index>? {
        var inString = false
        var escaping = false
        var i = line.startIndex
        while i < line.endIndex {
            let ch = line[i]
            if inString {
                if escaping {
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else if ch == "\"" {
                    inString = false
                }
                i = line.index(after: i)
                continue
            }
            if ch == "\"" {
                inString = true
                i = line.index(after: i)
                continue
            }
            if ch == op.first, line[i...].hasPrefix(op) {
                return i..<line.index(i, offsetBy: op.count)
            }
            i = line.index(after: i)
        }
        return nil
    }

    // MARK: - Container open parsing

    private func parseContainerOpen(_ line: String) -> D2ContainerOpen {
        // Strip trailing `{` and whitespace
        var body = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
        if body.hasSuffix("{") {
            body = String(body.dropLast()).trimmingCharacters(in: .whitespaces)
        }

        // Check for `id: label` format
        if let colonIndex = body.firstIndex(of: ":") {
            let id = String(body[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            var label = String(body[body.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
            label = unquote(label)
            return D2ContainerOpen(id: id, label: label)
        }

        return D2ContainerOpen(id: body, label: nil)
    }

    // MARK: - Node/property parsing

    private func parseNodeOrProperty(_ line: String, lineNumber: Int, diagnostics: inout [DiagramDiagnostic]) throws -> D2Statement? {
        // Support both ':' and '=' as key-value separators
        let separatorIndex: String.Index?
        if let colonIdx = line.firstIndex(of: ":") {
            separatorIndex = colonIdx
        } else if let equalsIdx = line.firstIndex(of: "=") {
            separatorIndex = equalsIdx
        } else {
            separatorIndex = nil
        }

        guard let sepIdx = separatorIndex else {
            throw DiagramError.malformedSource(message: "D2 parser: unparseable line \(lineNumber): \(line)")
        }

        let key = String(line[..<sepIdx]).trimmingCharacters(in: .whitespaces)
        var value = String(line[line.index(after: sepIdx)...]).trimmingCharacters(in: .whitespaces)
        value = unquote(value)

        // Check for unsupported keywords
        if let diag = unsupportedDiagnostic(key: key, value: value, lineNumber: lineNumber) {
            diagnostics.append(diag)
            return nil
        }

        // Handle top-level `direction: <dir>` directive
        if key.lowercased() == "direction" {
            return .direction(value)
        }

        // Check if this is a property on the current node context
        // In this simple parser, we treat key.subkey as a property of key
        if key.contains(".") {
            let parts = key.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, !parts[0].isEmpty else {
                // Invalid dotted key like `.: foo` — treat as a node definition with
                // the raw key as the id rather than trapping on an empty base id.
                return .nodeDefinition(D2NodeDefinition(id: key, label: value))
            }
            let baseId = String(parts[0])
            let property = parts.dropFirst().joined(separator: ".")

            if let definition = attributeDefinition(
                id: baseId, attribute: property, value: value,
                lineNumber: lineNumber, diagnostics: &diagnostics
            ) {
                return .nodeDefinition(definition)
            }

            // Unknown single-level property — store as label if value is non-empty
            if parts.count == 2, property != "width", property != "height" {
                return .nodeDefinition(D2NodeDefinition(id: baseId, label: value))
            }

            // Multi-level dot chain: treat as node definition with the full key as id
            return .nodeDefinition(D2NodeDefinition(id: key, label: value))
        }

        // Simple key: value — node definition
        return .nodeDefinition(D2NodeDefinition(id: key, label: value))
    }

    /// The definition that sets a D2 node attribute, or `nil` when
    /// `attribute` is not one this parser knows. An attribute the importer
    /// cannot represent is reported, and its definition only declares `id`.
    private func attributeDefinition(
        id: String,
        attribute: String,
        value: String,
        lineNumber: Int,
        diagnostics: inout [DiagramDiagnostic]
    ) -> D2NodeDefinition? {
        switch attribute {
        case "shape": return D2NodeDefinition(id: id, shape: value)
        case "direction": return D2NodeDefinition(id: id, direction: value)
        case "tooltip": return D2NodeDefinition(id: id, tooltip: value)
        case "link": return D2NodeDefinition(id: id, link: value)
        case "icon": return D2NodeDefinition(id: id, icon: value)
        case "width": return Double(value).map { D2NodeDefinition(id: id, width: $0) }
        case "height": return Double(value).map { D2NodeDefinition(id: id, height: $0) }
        case "label": return D2NodeDefinition(id: id, label: value)
        default:
            guard ["near", "grid-rows", "grid-columns", "style"].contains(attribute) || attribute.hasPrefix("style."),
                  let diagnostic = unsupportedDiagnostic(key: attribute, value: value, lineNumber: lineNumber)
            else { return nil }
            diagnostics.append(diagnostic)
            return D2NodeDefinition(id: id)
        }
    }

    /// Parses `id: label { shape: circle; near: top-center }`. Returns `nil`,
    /// leaving the line as it was, unless every entry is a known attribute:
    /// braces can also hold child nodes, SQL column constraints, or label text.
    /// The block is one definition, so the mapper does not report its
    /// attributes as overriding an earlier declaration of the same node.
    private func parseAttributeBlock(
        _ line: String,
        lineNumber: Int,
        diagnostics: inout [DiagramDiagnostic]
    ) -> D2NodeDefinition? {
        guard line.hasSuffix("}"), let open = _unquotedRange(line, op: "{") else { return nil }
        let head = parseContainerOpen(String(line[..<open.upperBound]))
        // A glob, variable or board keyword is reported for the whole line.
        guard !head.id.isEmpty,
              unsupportedDiagnostic(key: head.id, value: head.label ?? "", lineNumber: lineNumber) == nil
        else { return nil }

        var definition = D2NodeDefinition(id: head.id, label: head.label.flatMap { $0.isEmpty ? nil : $0 })
        var hasAttributes = false
        var blockDiagnostics: [DiagramDiagnostic] = []
        var rest = String(line[open.upperBound...].dropLast())
        while !rest.isEmpty {
            let end = _unquotedRange(rest, op: ";")
            let entry = end.map { String(rest[..<$0.lowerBound]) } ?? rest
            rest = end.map { String(rest[$0.upperBound...]) } ?? ""
            if entry.allSatisfy(\.isWhitespace) { continue }
            guard let colon = entry.firstIndex(of: ":"),
                  let attribute = attributeDefinition(
                      id: head.id,
                      attribute: entry[..<colon].trimmingCharacters(in: .whitespaces),
                      value: unquote(String(entry[entry.index(after: colon)...])),
                      lineNumber: lineNumber,
                      diagnostics: &blockDiagnostics
                  )
            else { return nil }
            hasAttributes = true
            definition.label = attribute.label ?? definition.label
            definition.shape = attribute.shape ?? definition.shape
            definition.direction = attribute.direction ?? definition.direction
            definition.tooltip = attribute.tooltip ?? definition.tooltip
            definition.link = attribute.link ?? definition.link
            definition.icon = attribute.icon ?? definition.icon
            definition.width = attribute.width ?? definition.width
            definition.height = attribute.height ?? definition.height
        }
        guard hasAttributes else { return nil }
        diagnostics.append(contentsOf: blockDiagnostics)
        return definition
    }

    // MARK: - Unsupported diagnostics

    private func unsupportedDiagnostic(key: String, value: String, lineNumber: Int) -> DiagramDiagnostic? {
        let lowerKey = key.lowercased()

        if lowerKey.hasPrefix("style") {
            return .featureDropped(
                .slotUnsupported,
                message: "style blocks not yet supported for d2 import",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.hasPrefix("vars") {
            return .featureDropped(
                .slotUnsupported,
                message: "variable blocks not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.hasPrefix("layers") || lowerKey.hasPrefix("scenarios") || lowerKey.hasPrefix("steps") {
            return .featureDropped(
                .slotUnsupported,
                message: "board layers not yet supported; map to subgraphs instead",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.hasPrefix("classes") {
            return .featureDropped(
                .slotUnsupported,
                message: "class definitions not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.hasPrefix("constraint") {
            return .featureDropped(
                .slotUnsupported,
                message: "layout constraints not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.hasPrefix("grid-rows") || lowerKey.hasPrefix("grid-columns") {
            return .featureDropped(
                .slotUnsupported,
                message: "grid layout not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey == "near" {
            return .featureDropped(
                .slotUnsupported,
                message: "near placement not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if value.contains("$") || lowerKey.contains("$") {
            return .featureDropped(
                .slotUnsupported,
                message: "variable substitution not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.contains("@import") || value.contains("@import") {
            return .featureDropped(
                .slotUnsupported,
                message: "imports not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.contains("*") || value.contains("*") {
            return .featureDropped(
                .slotUnsupported,
                message: "glob patterns not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        if lowerKey.contains("&") || value.contains("&") {
            return .featureDropped(
                .slotUnsupported,
                message: "filter selectors not yet supported",
                location: DiagramDiagnostic.SourceLocation(line: lineNumber)
            )
        }

        return nil
    }

    // MARK: - Helpers

    private func unquote(_ s: String) -> String {
        var result = s.trimmingCharacters(in: .whitespaces)
        var wasQuoted = false
        if result.hasPrefix("\"") && result.hasSuffix("\"") {
            result = String(result.dropFirst().dropLast())
            wasQuoted = true
        } else if result.hasPrefix("'") && result.hasSuffix("'") {
            result = String(result.dropFirst().dropLast())
            wasQuoted = true
        }
        return wasQuoted ? unescapeD2String(result) : result
    }

    private func unescapeD2String(_ s: String) -> String {
        var result = ""
        var index = s.startIndex

        while index < s.endIndex {
            let ch = s[index]
            if ch == "\\" {
                let nextIndex = s.index(after: index)
                guard nextIndex < s.endIndex else {
                    result.append(ch)
                    break
                }

                switch s[nextIndex] {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                default: result.append(s[nextIndex])
                }
                index = s.index(after: nextIndex)
            } else {
                result.append(ch)
                index = s.index(after: index)
            }
        }

        return result
    }
}
