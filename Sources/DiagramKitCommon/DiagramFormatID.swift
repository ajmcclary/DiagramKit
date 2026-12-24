/// Canonical identifier for a diagram source format.
///
/// Used to look up exporters by format in `ExporterRegistry` and importers
/// by format in `ImporterRegistry`. Matches the canonical lowercase IDs
/// already used in `CorpusEntry` (`DiagramKitTestSupport`) and the
/// `ProbeCollisionMatrixTests` collision matrix.
///
/// The constants cover the built-in formats. A custom importer can declare
/// its own with `init(rawValue:)`; any string is accepted here, and an ID that
/// no importer declares fails at parse time with
/// `DiagramError.unrecognizedFormat`.
public struct DiagramFormatID: Sendable, Hashable, RawRepresentable, CustomStringConvertible {
    /// The identifier text. Compared exactly, including case.
    public let rawValue: String
    /// Creates an identifier without checking that any importer declares it.
    public init(rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }

    public static let mermaid     = DiagramFormatID(rawValue: "mermaid")
    public static let d2          = DiagramFormatID(rawValue: "d2")
    public static let graphviz    = DiagramFormatID(rawValue: "graphviz")
    public static let structurizr = DiagramFormatID(rawValue: "structurizr")
    public static let plantuml    = DiagramFormatID(rawValue: "plantuml")
}
