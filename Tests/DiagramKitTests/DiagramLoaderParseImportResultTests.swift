import Testing
// Only the public umbrella: the README example must compile with this import.
import DiagramKit

@Suite("DiagramLoader.parseImportResult")
struct DiagramLoaderParseImportResultTests {

    @Test("Returns full DiagramImportResult including diagnostics from C4 $boundary mismatch")
    func returnsFullImportResultWithDiagnostics() throws {
        let source = """
        C4Context
        Boundary(other, "Other")
        Boundary(outer, "Outer") {
          System(s, "S") $boundary=other
        }
        """
        let result = try DiagramLoader.parseImportResult(
            source,
            registry: DiagramPipeline.defaultRegistry
        )
        #expect(result.document.type == .c4)
        #expect(result.diagnostics.contains { $0.severity == .warning })
    }

    @Test("parseDocument returns only the document portion")
    func parseDocumentRoutesThrough() throws {
        let source = "flowchart TD\nA --> B"
        let document = try DiagramLoader.parseDocument(
            source,
            registry: DiagramPipeline.defaultRegistry
        )
        #expect(document.type == .flowchart)
    }

    @Test("Empty source throws DiagramError.unrecognizedFormat")
    func emptySourceThrows() {
        #expect(throws: DiagramError.self) {
            _ = try DiagramLoader.parseImportResult(
                "",
                registry: DiagramPipeline.defaultRegistry
            )
        }
    }

    @Test("DiagramEngine.parseImportResult surfaces diagnostics async")
    func engineParseImportResult() async throws {
        let source = """
        C4Context
        Boundary(other, "Other")
        Boundary(outer, "Outer") {
          System(s, "S") $boundary=other
        }
        """
        let result = try await DiagramEngine.parseImportResult(source: source)
        #expect(result.document.type == .c4)
        #expect(result.diagnostics.contains { $0.severity == .warning })
    }

    @Test("DiagramPipeline.parseImportResult routes through the centralized boundary")
    func pipelineParseImportResultRoutes() throws {
        let source = """
        C4Context
        Boundary(other, "Other")
        Boundary(outer, "Outer") {
          System(s, "S") $boundary=other
        }
        """
        let viaPipeline = try DiagramPipeline.parseImportResult(source)
        let viaLoader = try DiagramLoader.parseImportResult(source, registry: DiagramPipeline.defaultRegistry)
        // Result equivalence — DiagramPipeline.parseImportResult is the
        // documented entry point and must match DiagramLoader directly
        // while additionally applying font registration / issue reporting.
        #expect(viaPipeline.document.type == viaLoader.document.type)
        #expect(viaPipeline.diagnostics == viaLoader.diagnostics)
    }

    @Test("DiagramPipeline.parseImportResult honors explicit sourceFormat")
    func pipelineParseImportResultRespectsSourceFormat() throws {
        let source = "flowchart TD\nA --> B"
        let result = try DiagramPipeline.parseImportResult(source, sourceFormat: .mermaid)
        #expect(result.document.type == .flowchart)
    }

    // MARK: - README "Import a diagram and check for problems"

    private static let d2Source = """
    A -> B
    B: {
      near: top-center
    }
    """

    @Test("README: detection reports the format and a typed diagnostic", arguments: ["\n", "\r\n"])
    func readmeDetectedImport(lineEnding: String) async throws {
        let source = Self.d2Source.split(separator: "\n").joined(separator: lineEnding)
        let result = try await DiagramEngine.parseImportResult(source: source)

        #expect(result.formatID == .d2)
        #expect(result.document.type == .flowchart)
        #expect(result.diagnostics.count == 1)
        let issue = try #require(result.diagnostics.first)
        #expect(issue.severity == .unsupported)
        #expect(issue.category == .slotUnsupported)
        #expect(issue.location?.line == 3)
    }

    @Test("README: naming the wrong format throws malformedSource, with no retry")
    func readmeMismatchedFormat() async throws {
        // Detection accepts this source, so a retry would have succeeded.
        do {
            _ = try await DiagramEngine.parseImportResult(source: Self.d2Source, sourceFormat: .graphviz)
            Issue.record("expected DiagramError.malformedSource")
        } catch DiagramError.malformedSource {
            // Expected.
        }
    }

    @Test("Unknown text is unrecognized only when the registry has no fallback")
    func unknownTextDependsOnFallback() throws {
        let source = "hello world"
        let narrow = ImporterRegistry(
            importers: DiagramPipeline.defaultRegistry.importers.filter { !$0.isFallback }
        )
        do {
            _ = try DiagramLoader.parseImportResult(source, registry: narrow)
            Issue.record("expected DiagramError.unrecognizedFormat")
        } catch DiagramError.unrecognizedFormat {
            // Expected.
        }

        // The Mermaid fallback claims the text, so its parser rejects it.
        do {
            _ = try DiagramLoader.parseImportResult(source, registry: DiagramPipeline.defaultRegistry)
            Issue.record("expected the Mermaid parser to reject the source")
        } catch DiagramError.unrecognizedFormat {
            Issue.record("the fallback importer should have claimed the source")
        } catch {
            // Expected. The concrete error type is not public contract.
        }
    }
}
