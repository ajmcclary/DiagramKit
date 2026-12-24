import DiagramKitCommon
import DiagramKitModel

// `DiagramDiagnostic` lives in DiagramKitCommon after Phase 4. Re-export
// just that single type so `import DiagramKitImport` still resolves
// `DiagramDiagnostic` without pulling the entire DiagramKitCommon namespace
// in transitively.
public typealias DiagramDiagnostic = DiagramKitCommon.DiagramDiagnostic

/// A successful import: the document, plus what was lost or changed on the way.
///
/// Fatal problems are thrown, so having a result means `document` is usable.
/// Check `diagnostics` before treating the import as complete.
public struct DiagramImportResult: Sendable {
    /// The parsed diagram document, ready for layout.
    public let document: DiagramDocument
    /// Non-fatal issues found during import. Empty means nothing was
    /// reported; some importers skip unrecognized statements silently, so it
    /// is not proof that every statement was understood.
    public let diagnostics: [DiagramDiagnostic]
    /// The format the source was parsed as. `DiagramLoader` and
    /// `DiagramEngine` always set it. It is `nil` only on a result taken
    /// directly from an importer that leaves it out.
    public let formatID: DiagramFormatID?

    /// Creates a result, normally from a `DiagramSourceImporter.parse(_:)`
    /// implementation.
    ///
    /// - Parameters:
    ///   - document: The parsed document.
    ///   - diagnostics: Non-fatal issues to report to the caller.
    ///   - formatID: Leave `nil` to have `DiagramLoader` fill in the
    ///     importer's own `formatID`.
    public init(
        document: DiagramDocument,
        diagnostics: [DiagramDiagnostic] = [],
        formatID: DiagramFormatID? = nil
    ) {
        self.document = document
        self.diagnostics = diagnostics
        self.formatID = formatID
    }
}
