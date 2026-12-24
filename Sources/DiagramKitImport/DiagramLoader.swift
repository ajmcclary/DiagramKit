import DiagramKitCommon
import DiagramKitModel

/// Synchronous parsing against an `ImporterRegistry`.
///
/// Two decisions pick the method:
///
/// - **Who names the format?** `parseImportResult(_:registry:)` probes the
///   source and lets the first matching importer claim it. Use
///   `parse(_:as:registry:)` when the format is already known (a file
///   extension, a user's menu choice): it skips probing and never tries
///   another importer.
/// - **Do you need the diagnostics?** A parse can succeed and still have
///   dropped or changed something. The methods returning
///   `DiagramImportResult` report that; the `parseDocument` shorthands
///   discard it.
///
/// ## Errors
/// `DiagramError.unrecognizedFormat` means no importer was selected. Once an
/// importer is selected, its own error passes through unchanged, and it is
/// not always a `DiagramError`: the Mermaid importer throws error types
/// specific to each diagram family, and `DiagramInputLimitError` reports
/// input that is nested too deeply or out of range. Keep a general `catch`
/// after any typed ones.
///
/// ## Concurrency
/// Available on every platform the package supports, Linux included. Parsing
/// runs on the calling thread and uses its stack, so prefer
/// `DiagramEngine.parseImportResult(source:sourceFormat:registry:)` from
/// `DiagramKit` for large or untrusted sources: it runs the same parse on a
/// dedicated thread with a larger stack.
public enum DiagramLoader {

    /// Detect the format of `rawSource` and parse it, keeping diagnostics.
    ///
    /// Probes each importer in registry order; the first whose
    /// `supports(source:)` returns `true` parses the source. If that parse
    /// fails, the error is thrown; later importers are not tried. Read
    /// `DiagramImportResult.formatID` to learn which format was chosen.
    ///
    /// A registry that ends in a fallback importer, as
    /// `DiagramPipeline.defaultRegistry` does with Mermaid, claims any source
    /// that is not blank. Text in no known format then fails with the
    /// fallback's parse error, not `DiagramError.unrecognizedFormat`.
    ///
    /// - Parameters:
    ///   - rawSource: Diagram source text. CRLF line endings are accepted.
    ///   - registry: The importers to probe, in order.
    /// - Returns: The parsed document, its diagnostics, and its format.
    /// - Throws: `DiagramError.unrecognizedFormat` when no importer claims the
    ///   source; otherwise whatever the chosen importer throws.
    public static func parseImportResult(
        _ rawSource: String,
        registry: ImporterRegistry
    ) throws -> DiagramImportResult {
        // Probe and parse the `\n` form: importer probes match on whole
        // lines (a Mermaid `---` frontmatter fence, a format keyword), and a
        // CRLF line never equals them, so a CRLF document could be claimed
        // by the wrong importer.
        let source = DiagramSourceNormalizer.normalizedLineEndings(rawSource)
        guard let importer = registry.importer(for: source) else {
            let preview = source.prefix(40).trimmingCharacters(in: .whitespacesAndNewlines)
            throw DiagramError.unrecognizedFormat(
                preview.isEmpty
                    ? "source is empty or whitespace-only"
                    : "no importer matched: \"\(preview)…\""
            )
        }
        return try withImporterFormat(importer.parse(source), importer: importer)
    }

    /// Alias for `parseImportResult(_:registry:)` retained for callers that
    /// adopted the original name. Keeps diagnostics.
    public static func parse(
        _ source: String,
        registry: ImporterRegistry
    ) throws -> DiagramImportResult {
        try parseImportResult(source, registry: registry)
    }

    /// Detect the format of `source` and return only the document.
    ///
    /// Discards diagnostics, so the caller cannot tell a complete import from
    /// one that dropped content. Selects an importer and throws exactly as
    /// `parseImportResult(_:registry:)` does.
    public static func parseDocument(
        _ source: String,
        registry: ImporterRegistry
    ) throws -> DiagramDocument {
        try parseImportResult(source, registry: registry).document
    }

    /// Parse `source` using the importer registered under `formatID`.
    ///
    /// Bypasses content-driven probing: the caller has asserted the format,
    /// and a wrong assertion is never corrected by trying another importer.
    /// A mismatch usually throws, but formats overlap and a lenient importer
    /// may accept another format's text, so success does not confirm that
    /// `formatID` was right.
    ///
    /// - Parameters:
    ///   - source: Diagram source text. CRLF line endings are accepted.
    ///   - formatID: The format to parse as.
    ///   - registry: The importers to search. The first one declaring
    ///     `formatID` is used.
    /// - Returns: The parsed document, its diagnostics, and its format.
    /// - Throws: `DiagramError.unrecognizedFormat` when no importer in the
    ///   registry declares `formatID`; otherwise whatever the matched
    ///   importer's `parse(_:)` throws on malformed input.
    public static func parse(
        _ source: String,
        as formatID: DiagramFormatID,
        registry: ImporterRegistry
    ) throws -> DiagramImportResult {
        guard let importer = registry.importer(for: formatID) else {
            throw DiagramError.unrecognizedFormat(
                "no importer registered for format '\(formatID.rawValue)' in registry"
            )
        }
        let source = DiagramSourceNormalizer.normalizedLineEndings(source)
        return try withImporterFormat(importer.parse(source), importer: importer)
    }

    /// Parse `source` as `formatID` and return only the document.
    ///
    /// Discards diagnostics. Selects an importer and throws exactly as
    /// `parse(_:as:registry:)` does.
    public static func parseDocument(
        _ source: String,
        as formatID: DiagramFormatID,
        registry: ImporterRegistry
    ) throws -> DiagramDocument {
        try parse(source, as: formatID, registry: registry).document
    }

    private static func withImporterFormat(
        _ result: DiagramImportResult,
        importer: any DiagramSourceImporter
    ) throws -> DiagramImportResult {
        try _checkModelNestingDepth(result.document)
        // Every importer's model gets the containment invariants the
        // layouts, renderers and exporters rely on (see ModelInvariants).
        var (document, repairs) = _enforceModelInvariants(result.document)
        if document.sourceFormat == nil {
            document.sourceFormat = result.formatID ?? importer.formatID
        }
        return DiagramImportResult(
            document: document,
            diagnostics: result.diagnostics + repairs,
            formatID: result.formatID ?? importer.formatID
        )
    }
}
