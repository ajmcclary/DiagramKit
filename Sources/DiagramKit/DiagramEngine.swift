import Foundation
import DiagramKitCommon
import DiagramKitModel
#if canImport(CoreGraphics)
import DiagramKitRenderingCG
import CoreGraphics
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Main entry point for parsing, layout, and rendering diagrams.
public struct DiagramEngine {
    /// Library version. Reads the `VERSION` resource bundled with
    /// `DiagramKitCommon` (Linux + Apple). To update the version, edit
    /// `Sources/DiagramKitCommon/Resources/VERSION` (or tag a release commit
    /// if a build-time script regenerates it).
    public static let version: String = DiagramKitVersion.current
    public static let supportedDiagramTypes: [DiagramType] = DiagramType.allCases

    /// Returns whether `family` is supported on Linux, and if not, the
    /// human-readable reason. On non-Linux platforms always returns
    /// `(true, nil)` — the contract is "would a renderSVG/renderASCII call
    /// for this family throw `DiagramError.unsupportedOnPlatform` on Linux?"
    public static func linuxSupport(for family: DiagramType) -> (supported: Bool, reason: String?) {
        guard let descriptor = DiagramRegistry.all.first(where: { $0.type == family }) else {
            return (true, nil)
        }
        return (descriptor.linuxSupport, descriptor.linuxUnsupportedReason)
    }

    #if canImport(CoreGraphics)
    /// Eagerly trigger the view-preparer bootstrap.
    ///
    /// Every public `DiagramEngine.*` API calls this implicitly before
    /// doing work, so end users normally never need to invoke it
    /// directly. Call it explicitly only when consuming
    /// `DiagramPreparation` / `DiagramViewPreparerEnvironment` /
    /// `DiagramKitViews` symbols without first going through a
    /// `DiagramEngine` entry point — for example, in test fixtures
    /// that exercise `DiagramPreparation.prepare(...)` directly.
    public static func bootstrap() {
        _ = _DiagramPreparerBootstrap.didInstall
    }
    #endif

    /// Wraps bootstrap + worker-thread dispatch in one place. Every
    /// non-MainActor public entry point on `DiagramEngine` funnels
    /// through this helper so the invariant "register fonts and install
    /// the view preparer before doing real work, on a fresh 8 MB-stack
    /// worker thread" cannot be skipped accidentally when a new entry
    /// point is added (the CLAUDE.md "never introduce a thread pool"
    /// constraint is preserved — `_runOnWorker` still routes through
    /// `DiagramWorkerThread.run` on Apple and a fresh `Thread` on Linux).
    private static func _runEngine<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        #if canImport(CoreGraphics)
        _ = _DiagramPreparerBootstrap.didInstall
        #endif
        return try await _runOnWorker(operation)
    }

    /// Parse a diagram, auto-detecting its source format.
    ///
    /// Returns the document only. Use
    /// `parseImportResult(source:sourceFormat:registry:)` to also learn which
    /// format was detected and what the import dropped; it throws the same
    /// errors.
    public static func parse(_ source: String) async throws -> DiagramDocument {
        try await _runEngine {
            try DiagramPipeline.parse(source)
        }
    }

    /// Parse a diagram using an authoritative source format.
    ///
    /// Skips detection and never falls back to another format. Returns the
    /// document only; use `parseImportResult(source:sourceFormat:registry:)`
    /// to keep diagnostics.
    public static func parse(
        _ source: String,
        as sourceFormat: DiagramFormatID
    ) async throws -> DiagramDocument {
        try await _runEngine {
            try DiagramPipeline.parse(source, as: sourceFormat)
        }
    }

    /// Parse and layout a diagram.
    public static func layout(
        _ source: String,
        config: LayoutConfig = LayoutConfig(),
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> PositionedGraph {
        try await _runEngine {
            try DiagramPipeline.layout(source, config: config, sourceFormat: sourceFormat)
        }
    }

    #if canImport(CoreGraphics)
    /// Prepare a diagram for direct CGContext rendering.
    public static func prepare(
        source: String,
        theme: DiagramTheme = .default,
        layoutConfig: LayoutConfig = LayoutConfig(),
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> PreparedDiagram {
        try await _runEngine {
            try DiagramPipeline.prepare(
                source: source,
                theme: theme,
                layoutConfig: layoutConfig,
                sourceFormat: sourceFormat
            )
        }
    }

    /// Render directly to a CGContext.
    @MainActor
    public static func render(
        source: String,
        in context: CGContext,
        bounds: CGRect,
        theme: DiagramTheme = .default,
        sourceFormat: DiagramFormatID? = nil
    ) async throws {
        let prepared = try await prepare(source: source, theme: theme, sourceFormat: sourceFormat)
        prepared.render(in: context, bounds: bounds)
    }

    /// Render a diagram to a native image.
    @MainActor
    public static func renderImage(
        source: String,
        theme: DiagramTheme = .default,
        scale: CGFloat = 2.0,
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> BMImage? {
        _ = _DiagramPreparerBootstrap.didInstall
        let renderer = DiagramImageRenderer(theme: theme)
        renderer.sourceFormat = sourceFormat
        renderer.scale = scale
        return try await renderer.renderImage(from: source)
    }

    /// Render a diagram to a native image with specific size.
    @MainActor
    public static func renderImage(
        source: String,
        size: CGSize,
        theme: DiagramTheme = .default,
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> BMImage? {
        _ = _DiagramPreparerBootstrap.didInstall
        let renderer = DiagramImageRenderer(theme: theme)
        renderer.sourceFormat = sourceFormat
        return try await renderer.renderImage(from: source, size: size)
    }
    #endif

    /// Render a diagram to an SVG string.
    public static func renderSVG(
        source: String,
        theme: DiagramTheme = .default,
        layoutConfig: LayoutConfig = LayoutConfig(),
        idPolicy: SVGIDPolicy = .unique,
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> String {
        try await _runEngine {
            try DiagramPipeline.renderSVG(
                source: source,
                theme: theme,
                layoutConfig: layoutConfig,
                idPolicy: idPolicy,
                sourceFormat: sourceFormat
            )
        }
    }

    /// Render a diagram to an ASCII/Unicode string paired with any
    /// diagnostics emitted during parse / layout / ASCII rendering. Callers
    /// that only want the rendered text can access `.text`.
    ///
    /// `registry` mirrors `renderSVG(source:…)` so non-Mermaid sources can
    /// be resolved by a custom `ImporterRegistry`. Closes the source-side
    /// half of audit P1; the structured document-aware path (audit A1) is
    /// still open.
    public static func renderASCII(
        source: String,
        theme: DiagramTheme = .default,
        sourceFormat: DiagramFormatID? = nil,
        registry: ImporterRegistry = DiagramPipeline.defaultRegistry
    ) async throws -> AsciiRenderOutput {
        try await _runEngine {
            try DiagramPipeline.renderASCII(
                source: source,
                theme: theme,
                sourceFormat: sourceFormat,
                registry: registry
            )
        }
    }

    /// Parse `source` and return the full `DiagramImportResult`, including
    /// any diagnostics surfaced by the matched importer. Use this when you
    /// need the diagnostics without going through `prepare(...)`.
    ///
    /// Available on Linux and Apple platforms. The parse runs on its own
    /// thread, so the caller's actor is not blocked.
    ///
    /// - Parameters:
    ///   - source: Diagram source text.
    ///   - sourceFormat: The format to parse as, or `nil` (the default) to
    ///     detect it. A named format is authoritative: a mismatch is never
    ///     retried as another format.
    ///   - registry: The importers to choose from. Defaults to all five
    ///     built-in formats, with Mermaid as the fallback for any source that
    ///     is not blank.
    /// - Returns: The parsed document, its diagnostics, and the format used.
    /// - Throws: `DiagramError.unrecognizedFormat` when no importer is
    ///   selected, `CancellationError` when the task is cancelled before the
    ///   parse starts (on Apple platforms, also during it), or the selected
    ///   importer's error. That last one is often
    ///   `DiagramError.malformedSource`, but Mermaid sources can throw
    ///   family-specific error types, so keep a general `catch`.
    public static func parseImportResult(
        source: String,
        sourceFormat: DiagramFormatID? = nil,
        registry: ImporterRegistry = DiagramPipeline.defaultRegistry
    ) async throws -> DiagramImportResult {
        try await _runEngine {
            try DiagramPipeline.parseImportResult(
                source,
                sourceFormat: sourceFormat,
                registry: registry
            )
        }
    }

    /// Forwarding shim onto `DiagramWorkerThread.run` (defined in
    /// `DiagramKitRenderingCG`). The canonical worker now lives in the
    /// lower target so view code can dispatch through it without
    /// importing the umbrella; this shim preserves the existing
    /// internal call sites and the test surface
    /// (`Tests/DiagramKitTests/DiagramPreparationWorkerTests.swift`).
    #if canImport(CoreGraphics)
    static func _runOnWorker<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await DiagramWorkerThread.run(work)
    }
    #else
    static func _runOnWorker<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        // Match the CG path's entry-point cancellation check; Linux has
        // no view layer driving keystroke-rate renders, so the
        // thread.cancel forwarding is not mirrored here.
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            thread.name = "DiagramKit worker"
            thread.stackSize = DiagramWorkerConfig.stackSize
            thread.start()
        }
    }
    #endif
}

extension String {
    /// Parse this string as diagram source, optionally forcing a
    /// specific `sourceFormat`. Convenience wrapper over
    /// `DiagramEngine.parse(_:)` / `parse(_:as:)`.
    public func parseDiagram(sourceFormat: DiagramFormatID? = nil) async throws -> DiagramDocument {
        if let sourceFormat {
            return try await DiagramEngine.parse(self, as: sourceFormat)
        }
        return try await DiagramEngine.parse(self)
    }

    #if canImport(CoreGraphics)
    /// Parse + lay out + render this string to a `BMImage`. Apple-only.
    /// Convenience wrapper over `DiagramEngine.renderImage(source:…)`.
    @MainActor
    public func renderDiagramImage(
        theme: DiagramTheme = .default,
        scale: CGFloat = 2.0,
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> BMImage? {
        try await DiagramEngine.renderImage(
            source: self,
            theme: theme,
            scale: scale,
            sourceFormat: sourceFormat
        )
    }
    #endif

    /// Parse + lay out + render this string to SVG markup. Convenience
    /// wrapper over `DiagramEngine.renderSVG(source:…)`. Available on
    /// Linux as well as Apple.
    public func renderDiagramSVG(
        theme: DiagramTheme = .default,
        layoutConfig: LayoutConfig = LayoutConfig(),
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> String {
        try await DiagramEngine.renderSVG(
            source: self,
            theme: theme,
            layoutConfig: layoutConfig,
            sourceFormat: sourceFormat
        )
    }

    /// Parse + lay out + render this string to ASCII art (just the
    /// text, no diagnostics). Use `DiagramEngine.renderASCII(source:…)`
    /// directly if you need the `AsciiRenderOutput` tuple with
    /// diagnostics.
    public func renderDiagramASCII(
        theme: DiagramTheme = .default,
        sourceFormat: DiagramFormatID? = nil
    ) async throws -> String {
        try await DiagramEngine.renderASCII(
            source: self,
            theme: theme,
            sourceFormat: sourceFormat
        ).text
    }
}
