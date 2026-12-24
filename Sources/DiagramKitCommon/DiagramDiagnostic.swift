import Foundation

/// A non-fatal issue discovered during import or export.
/// Returned in `DiagramImportResult.diagnostics` and
/// `DiagramExportResult.diagnostics`.
///
/// Branch on `severity` and `category`. `message` is written for people and
/// its wording can change.
public struct DiagramDiagnostic: Sendable, Hashable, CustomStringConvertible {
    /// What happened to the content. None of these means the operation
    /// failed; failures are thrown. The cases are not declared in order of severity.
    public enum Severity: Sendable, Hashable {
        /// Content was changed or lost, and the output may not mean quite
        /// what the input did.
        case warning
        /// Only the encoding changed; the meaning is intact.
        case info
        /// A feature with no equivalent was dropped; the rest was kept.
        case unsupported
    }

    /// How the issue affected the output.
    public let severity: Severity
    /// Typed category — populated by the static factories on this type.
    /// `nil` when constructed via the public raw `init(severity:message:)`.
    public let category: DiagnosticCategory?
    /// Human-readable English description, for display or logging.
    public let message: String
    /// Where the issue was found, or `nil` when the reporter did not track it.
    public let location: SourceLocation?

    /// A best-effort position hint. Either value can be missing.
    public struct SourceLocation: Sendable, Hashable {
        /// Line number, counted from 1. An importer may count after removing
        /// comments or wrapper lines, so it can differ from the line in the
        /// original source.
        public let line: Int?
        /// Column number, or `nil` when only the line is known.
        public let column: Int?
        /// Creates a hint from whichever values are known.
        public init(line: Int? = nil, column: Int? = nil) {
            self.line = line
            self.column = column
        }
    }

    /// Back-compatible raw init. **Deprecated** — use the
    /// `.lossyTransform` / `.featureDropped` / `.informational`
    /// factories with a `DiagnosticCategory`.
    /// See `docs/diagnostic-severity-discipline.md`.
    @available(*, deprecated,
      message: "Use .lossyTransform/.featureDropped/.informational with a DiagnosticCategory. See docs/diagnostic-severity-discipline.md.")
    public init(severity: Severity,
                message: String,
                location: SourceLocation? = nil) {
        self.severity = severity
        self.category = nil
        self.message = message
        self.location = location
    }

    /// Internal designated init — factories route here.
    internal init(severity: Severity,
                  category: DiagnosticCategory?,
                  message: String,
                  location: SourceLocation? = nil) {
        self.severity = severity
        self.category = category
        self.message = message
        self.location = location
    }

    public var description: String {
        if let loc = location {
            let lineStr = loc.line.map { "line \($0)" } ?? "?"
            return "[\(severity)] \(message) (\(lineStr))"
        }
        return "[\(severity)] \(message)"
    }
}
