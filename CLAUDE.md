# CLAUDE.md

This file provides guidance to Claude Code when working in this repository.

## What This Is

DiagramKit is a native Swift port of [mermaid-js](https://mermaid.js.org/)
covering roughly 28 diagram families. It parses source into a typed
`DiagramDocument`, lays that into a `PositionedGraph`, and renders through Core
Graphics images, SVG, and ASCII.

## Documentation Map

This file is the source of truth for invariants and conventions. When scopes
overlap, preserve the constraints here and use the other docs for detail.

- [README.md](README.md) - public install and quick-start examples.
- [ARCHITECTURE.md](ARCHITECTURE.md) - layer diagram, pipeline details, drift
  hazards, and import rules.
- [BASELINES.md](BASELINES.md) - current build, test, snapshot, and gate
  metrics.
- [CONTRIBUTING.md](CONTRIBUTING.md) - PR workflow, file-size policy, and
  green/yellow/red `@unchecked Sendable` policy.
- [ATTRIBUTION.md](ATTRIBUTION.md) - upstream Mermaid lineage and licenses.
- [AGENTS.md](AGENTS.md) - terse companion instructions for non-Claude agents.
- [docs/diagnostic-severity-discipline.md](docs/diagnostic-severity-discipline.md) -
  the typed-factory decision tree for parser/exporter diagnostics, enforced by
  `Scripts/check-diagnostic-discipline.sh`.
- Historical record: this repository's `docs/archive/` tree was removed in
  commit `e88a7a09`. The preserved specs, plans, and phase notes live in the
  workspace superproject under `docs/archive/package/DiagramKit/superpowers/`.

The separate macOS-only `DiagramRemoteResources` product fetches remote diagram assets with per-hop address pinning. Consumers opt into it independently of parsing and rendering.

## Commands

```bash
swift build                                         # library targets
swift build --build-tests                           # also compile tests
swift test --filter <NameOrPattern>                 # one suite/test
swift test --filter CorpusSnapshotTests             # corpus snapshots (~5 min; see caveats)
SNAPSHOT_DIAGRAM_IDS=block-1-simple,block-2-columns swift test --filter CorpusSnapshotTests/imageSnapshot
# Sample app: external to this repo — apps/DiagramStudio in the workspace
# superproject (cd apps/DiagramStudio && swift run DiagramStudio).

# Rebaseline snapshots after a renderer change (chunked to avoid signal-10):
Scripts/rebaseline-snapshots.sh                     # all SVG + image
Scripts/rebaseline-snapshots.sh --target svg        # SVG only
Scripts/rebaseline-snapshots.sh --target image --chunk 10  # smaller chunks

# Record/refresh snapshot baselines:
SNAPSHOT_TESTING_RECORD=true swift test --filter CorpusSnapshotTests
SNAPSHOT_TESTING_RECORD=all SNAPSHOT_DIAGRAM_IDS=block-1-simple,block-2-columns swift test --filter CorpusSnapshotTests/imageSnapshot

# After editing Package.swift:
swift package resolve
```

There is no separate lint/format command. Verification is `swift test` plus the
discipline gates below.

## Target Layout

The package ships 14 layered SwiftPM library products, plus two
**unsupported tooling products** (`DiagramKitTestSupport`,
`DiagramKitCorpus`) — round-trip harness + corpus schema/fixture, exempt
from semver stability. Imports flow only
downward; importers/exporters and the `DiagramKitMermaid` slice sit
beside `DiagramKitModel` so they can be consumed without the umbrella.

```text
DiagramKitCommon           (Linux + Apple)  - SVG primitives, theme, text metrics, IssueReporting, StableID, DiagramDiagnostic, BlockRenderConstants, DiagramWorkerConfig
   ^
DiagramKitModel            (Linux + Apple)  - parsers, layouts, SVG/ASCII renderers, payloads
   ^                                           UIKit/AppKit/CoreText files compile to empty on Linux
   +-----------+-----------+-----------+-----------+-----------+
DiagramKitRenderingCG  DiagramKitImport  DiagramKitExport  DiagramKitTestSupport  format slices:
   (Apple-only)        (Linux + Apple)   (Linux + Apple)   (Linux + Apple)        DiagramKitMermaid / D2 / Graphviz / Structurizr / PlantUML
   ^
DiagramKitViews            (Apple-only)     - DiagramView, DiagramNativeView, DiagramLayer
   ^                                           DiagramKitInteractive (Apple-only) — DiagramEditor + mutations
DiagramKit                 (umbrella)       - public API + re-exports (DiagramKitMermaid, Views, RenderingCG, Interactive)
```

`DiagramKit` re-exports the lower targets through `ReExports.swift`. The
package-wide `platforms:` floor is **macOS 15 + iOS 18**
(`.macOS(.v15)` / `.iOS(.v18)`), the lowest floor the package builds and
tests at. `DiagramView`, its `MermaidDiagramView` alias, and the
`DiagramView.init(_: DiagramViewModel)` initialiser sit above it on purpose:
they are `@available(macOS 26.0, *)` / `@available(iOS 26.0, *)`. Keep those
gates, and gate any test that constructs a `DiagramView` the same way (on
the `@Test` function; swift-testing does not accept `@available` on a
suite). Both platforms are proven: `swift build`/`swift test`
for macOS, and `xcodebuild -destination 'generic/platform=iOS'` for iOS,
each at the declared deployment target. Apple-only targets like
`DiagramKitRenderingCG`, `DiagramKitViews`, and `DiagramKitInteractive` are
gated at the source level with `#if canImport(UIKit) || canImport(AppKit)` /
`#if canImport(CoreGraphics)` and compile to empty on Linux.

## Public Surface

- `DiagramEngine` is the public async facade.
- `DiagramPipeline` holds synchronous, nonisolated implementations.
- `DiagramImageRenderer` renders `BMImage` / PNG / JPEG.
- `DiagramDocument` is the canonical parsed model.
- `DiagramView`, `DiagramNativeView`, `DiagramLayer`, and `DiagramViewModel`
  live in `DiagramKitViews`. `DiagramLayer` is a plain `@MainActor` model
  object (historically a `CALayer` subclass; it never drew and was never in
  a layer tree), and `DiagramViewModel` is a `@MainActor` class (formerly a
  value type, whose `mutating prepare()` was an exclusivity trap).
- `String` helpers use format-neutral names:
  `parseDiagram()`, `renderDiagramImage(...)`, `renderDiagramSVG(...)`, and
  `renderDiagramASCII(...)`.
- `AsciiRenderOutput` (`text: String`, `diagnostics: [DiagramDiagnostic]`) is
  the return type of `DiagramEngine.renderASCII(...)` and
  `DiagramPipeline.renderASCII(...)`. The String-returning
  `String.renderDiagramASCII(...)` instance method forwards `.text` for
  backward compatibility.
- `PreparedDiagram.diagnostics` aggregates parse-time
  `DiagramImportResult.diagnostics` and layout-time
  `PositionedGraph.diagnostics`, in that order.
- `DiagramEngine.parseImportResult(source:registry:)` is the
  diagnostic-aware async entry; `DiagramEngine.parse(_:)` and
  `String.parseDiagram()` keep their single-return shape for callers that
  don't need diagnostics.
- `MermaidImporter` populates `DiagramImportResult.diagnostics` for
  diagnostic-emitting families (among them C4 \$boundary mismatch,
  Kanban duplicate-node warnings, block self-nesting and clamped column
  spans, and flowchart/state unclosed subgraphs or composites and
  unrecognised state statements; other Mermaid families surface only
  layout-tier diagnostics via `PositionedGraph`). Parsers that meet
  nesting deeper than `_maxParserNestingDepth` (100) throw the
  recoverable `DiagramInputLimitError`. Layout and ASCII limits, also
  typed `DiagramInputLimitError`s: block nesting lays out to 15 levels in
  a single chain (upstream's sizing doubles per level; 16–100 levels parse
  and then throw `.layoutSize`, an accepted limit); flowchart/state ASCII
  drawing stops at 150 million cell operations or 3 million path-search
  steps (`.textDrawingSize`; SVG and image rendering are unaffected).
- The Mermaid-prefixed public alias cohort (`MermaidParser`,
  `MermaidRenderer`, `MermaidPipeline`, `MermaidImageRenderer`,
  `MermaidStructuralError`, `renderMermaidSVG`, etc.) has been removed,
  along with the free-function SVG entry points (`renderDiagramSVG`,
  `renderDiagramSVGAsync`) and `DiagramPipeline.renderSVG(_:options:)`
  / `_renderDiagramSVG` SPI that were deprecated alongside them. Use
  `DiagramEngine.renderSVG(source:…)`,
  `DiagramPipeline.renderSVG(source:…)`, or the canonical `String`
  instance methods (`parseDiagram()`, `renderDiagramImage(…)`,
  `renderDiagramSVG(…)`, `renderDiagramASCII(…)`).

## Critical Invariants

- **Never introduce a thread pool in production parse/layout/render code.**
  Every public engine/pipeline entry point must dispatch work to a fresh
  8 MB-stack `Thread` via `DiagramEngine._runOnWorker` /
  `DiagramWorkerThread.run`. This was tried and reverted in `ff2622b`; the
  cooperative pool's roughly 512 KB stack cannot handle deeply nested subgraph
  layouts. Scope: this invariant applies to `Sources/DiagramKit*/` production
  code on the parse/layout/render path. Test suites
  (`DiagramPipelineConcurrencyTests` exercises the engine under
  `withThrowingTaskGroup` to validate determinism) and the sample app
  (formerly the in-package `DiagramKitSample` target, now external at
  `apps/DiagramStudio` in the workspace superproject; `Task.detached`,
  `async let` for UI loading) are explicitly out of scope. Narrow `DispatchQueue` caches
  serializing a single regex/formatter cache inside a parser
  (e.g. `_dateFormatterCacheQueue`, `_reqRegexCacheQueue`) are not
  pools and are allowed.
- **Register bundled fonts first.** `DiagramFontRegistry.registerBundledFontsIfNeeded()`
  must run at the start of every pipeline method. Skipping it breaks snapshot
  determinism across OS versions. KNOWN ISSUE: under SwiftPM the bundled
  fonts never actually register (bundle-layout mismatch in
  `DiagramFontRegistry`; see ARCHITECTURE.md "Known deferrals" and the
  CHANGELOG), so rendering currently uses system-font fallbacks everywhere.
  Fixing the lookup would invalidate every image baseline; deferred
  deliberately.
- **Parser dispatch order matters.** `Sources/DiagramKit/DiagramDescriptor.swift`
  uses a cascading `firstLine.hasPrefix(...)` chain (matchers prefer
  `startsWithToken` over raw `hasPrefix` for non-trivial prefixes).
  Narrower prefixes must precede broader prefixes; the fallback handles
  `flowchart`, `graph`, `stateDiagram-v2`, and `state`.
- **Two independent renderers exist.** CG/image renderers live under
  `Sources/DiagramKitRenderingCG/DiagramRenderer+<Type>.swift`; SVG renderers
  live under `Sources/DiagramKitModel/src_<type>_renderer.swift`. They share no
  geometry/text-measurement logic. Snapshot tests are the guardrail.
- **Use `bmColorEquals()` for color comparisons.** Do not compare colors through
  `hexString` round-trips; AppKit normalizes `NSColor` through `.deviceRGB`.
- **`DiagramKitModel` free functions are SPI-equivalent.** `layoutC4Diagram`,
  `renderQuadrantSvg`, `parseIshikawaDiagram`, etc. are implementation hooks for
  the umbrella module, format slices, and tests — not the supported public API.
  Callers that use them directly must handle worker-thread dispatch, font
  registration, and issue-reporting context themselves. The supported public
  surface is `DiagramEngine.*` / `DiagramImageRenderer.*`. See
  [ARCHITECTURE.md](ARCHITECTURE.md#model-layer-free-functions-are-spi-equivalent).

## Pipeline

```text
Source string
  -> DiagramLoader.parseImportResult (registry probe → MermaidImporter / D2 / DOT / …)
  -> DiagramImportResult { document, diagnostics }      # parse-tier diagnostics
  -> _GraphLayout(...).layout   (SPI; DiagramPipeline adds worker dispatch + fonts)
  -> PositionedGraph { …, diagnostics }                  # + layout-tier diagnostics
  -> DiagramRenderer.render (CG) | renderSVG | renderASCII
                              |                      \
                              v                       \-> AsciiRenderOutput { text, diagnostics }
                       PreparedDiagram { diagnostics = import + layout }
```

`DiagramEngine` is defined in `Sources/DiagramKit/DiagramEngine.swift`.
`DiagramPipeline` is defined in `Sources/DiagramKit/DiagramPipeline.swift`.

The view layer uses `DiagramViewPreparer` in `DiagramKitRenderingCG`. The umbrella
registers the canonical prepare closure through `_DiagramPreparerBootstrap`.
Hosts that instantiate views before any `DiagramEngine` call should invoke
`DiagramEngine.bootstrap()` once at startup.

## Type Safety

`DiagramDocument.payload` / `typedPayload` and `PositionedGraph.content` are
enums with one case per diagram family. Do not cast payloads to `Any`; always
pattern-match the typed enum.

Errors and issue reporting flow through the format-neutral helpers in
`DiagramKitCommon`, such as `_withDiagramIssueReporting(operation:)` and
`_reportDiagramIssue(...)`.

Underscore-prefixed top-level symbols are SPI (`_PositionedNodePayload`,
`_renderDiagramSVG`, etc.). Use public typealiases such as `PositionedNode`
outside the defining module.

## What Lives Where

- `Sources/DiagramKitCommon/` - Linux-portable foundations: `SVG`,
  `IssueReportingSupport`, `StableID`, text metrics, themes, Font Awesome /
  HTML-entity tables, multiline utilities, styles, and
  `RecoveryMarker/` (shared `RecoveryMarkerScanner<Kind>` + `DeclarationIndex`
  scaffolding for the comment-encoded recovery-marker pattern used by D2,
  DOT, PlantUML, and Structurizr importers/exporters).
- `Sources/DiagramKitModel/` - JS-ported parsers, layouts, SVG renderers, ASCII
  renderers, payload models, render options/tokens, cross-platform shims,
  frontmatter binding, source preprocessing, `DiagramColorParser`, and
  `DiagramSourceNormalizer`.
- `Sources/DiagramKitRenderingCG/` - Apple-only CG renderer, `PreparedDiagram`,
  `DiagramWorkerThread`, `DiagramPreparation`, `DiagramBitmapRenderer`,
  `DiagramViewPreparer`, `DiagramFontRegistry`, bundled fonts, and version
  resources.
- `Sources/DiagramKitViews/` - Apple-only SwiftUI/UIKit/AppKit wrappers:
  `DiagramView.swift`, `DiagramNativeView.swift`, `DiagramLayer.swift`,
  `DiagramViewModel.swift`.
- `Sources/DiagramKit/` - umbrella public API: `DiagramEngine.swift`,
  `DiagramPipeline.swift`, `DiagramImageRenderer.swift`,
  `DiagramPreparerWiring.swift`, `DiagramDescriptor.swift` (parser
  dispatch), `DiagramRegistry+<Type>.swift` (per-family descriptor
  registration, 28 files), `Layout.swift`, `src_ascii_index.swift`,
  `MermaidImporter.swift`, `SVGRenderRegistry.swift`,
  `AsciiRenderRegistry.swift`, `AsciiDocumentRenderRegistry.swift`,
  `AsciiRenderOutput.swift`, `SVGIDGenerator.swift`, and
  `ReExports.swift`.
- `Sources/DiagramKitImport/` - importer protocol and registry boundary
  (`DiagramSourceImporter`, `ImporterRegistry`, `DiagramLoader`,
  `DiagramImportResult`). `DiagramDiagnostic` lives in `DiagramKitCommon`.
- `Sources/DiagramKitExport/` - exporter protocol, registry, and loader
  (`DiagramExporter`, `ExporterRegistry`, `DiagramExportLoader`,
  `DiagramExportResult`, `DiagramExportError`). Depends only on
  `DiagramKitCommon` and `DiagramKitModel`.
- `Sources/DiagramKitMermaid/` - Mermaid source exporter
  (`MermaidExporter` + per-family `MermaidExport/*.swift`). Split out of
  the umbrella so consumers can construct it without importing
  `DiagramKit`.
- `Sources/DiagramKitD2/` - D2 importer + exporter (`D2Importer`,
  `D2Parser`, `D2Mapper`, `D2Exporter`).
- `Sources/DiagramKitGraphviz/` - Graphviz DOT importer + exporter
  (`GraphvizImporter`, `DOTParser`, `DOTMapper`, `DOTExporter`).
  `DOTExporter` covers the flowchart family; other families surface a
  `.unsupported` diagnostic on `DiagramExportResult` rather than throwing.
- `Sources/DiagramKitStructurizr/` - Structurizr DSL importer + exporter.
- `Sources/DiagramKitPlantUML/` - PlantUML sequence importer + exporter
  (`PlantUMLImporter`, `PlantUMLExporter`, `PlantUMLSequenceExporter`).
- `Sources/DiagramKitInteractive/` - Apple-only `DiagramEditor` plus
  mutation/undo support.
- `Sources/DiagramKitTestSupport/` - Linux-portable test helpers.
  **Unsupported tooling product** — exempt from semver stability (see the
  banner in `DiagramKitTestSupport.swift`). `CorpusEntry`/`CorpusFile` and
  the canonical `test-diagrams.json` moved to `Sources/DiagramKitCorpus/`;
  this target re-exports `DiagramKitCorpus` so existing
  `import DiagramKitTestSupport` call sites still see the corpus types.
- `Sources/DiagramKitCorpus/` - **unsupported tooling product** (not part of
  the supported public API; exempt from semver stability — see the banner in
  `DiagramCorpus.swift`): the corpus schema (`CorpusEntry`/`CorpusFile`,
  `ExpectedDiagnostic`, `CorpusEntryError`) plus the **single canonical**
  `Sources/DiagramKitCorpus/Resources/test-diagrams.json` bundled as a
  SwiftPM resource, reached through `DiagramCorpus.load()` /
  `DiagramCorpus.resourceURL`. Both this package's corpus suites and
  `apps/DiagramStudio` consume it — there is no second copy to sync.
- The SwiftUI sample app (formerly `Sources/DiagramKitSample/`, executable
  target `DiagramKitSample`) is **external to this repo**: it lives at
  `apps/DiagramStudio` in the workspace superproject and consumes DiagramKit
  via a path dependency. It imports `DiagramKitCorpus` for the corpus fixture
  (no local `test-diagrams.json` copy). App
  chrome consumes the external DesignKit package (`DesignKitTokens`/
  `DesignKitThemes`); the code editor is CodeEditorKit's `CodeEditor`
  (diagram-DSL languages mermaid/d2/dot/structurizr/plantuml live there).
  Diagram/canvas theming (`DiagramTheme`) stays in this repo and is
  independent of DesignKit; a consumer that wants the canvas to follow its
  chrome builds a `DiagramTheme` from its own theme.
- `Tests/DiagramKitTests/` - XCTest and swift-testing suites plus corpus
  snapshots. Convention: new suites are swift-testing (`import Testing`)
  unless they need XCTest-only machinery — parameterized corpus snapshot
  cases stay XCTest where the parameterized swift-testing harness hits the
  signal-10 runner crash, and IssueReporting-based expected-issue tracking
  rides the XCTest bridge. Current split: ~264 swift-testing vs ~116
  XCTest-only files.
- `Tests/DiagramKitLinuxTests/` - Linux-portable swift-testing suite that
  pins the `DiagramError.unsupportedOnPlatform` contract mechanism + the
  zero-unsupported-families lockdown, and validates the three formerly
  CoreText-bound families (ishikawa / treeView / eventModeling) parse +
  renderSVG + renderASCII successfully on Linux. Built and run under
  `Dockerfile.linux-check`.

## Testing And Snapshots

Last updated: 2026-10-13. All counts below are measured on this tree.

- Current test source count: 388 Swift files (384 under `Tests/DiagramKitTests`,
  4 under `Tests/DiagramKitLinuxTests`). The 15-file XCUI accessibility bundle
  was removed alongside the 2026-05-18 sample-app relocation; the Xcode-side
  accessibility audit is no longer gated.
- The corpus is `Sources/DiagramKitCorpus/Resources/test-diagrams.json` with
  **435 entries** (406 Mermaid-only + 29 multi-format: D2, DOT, Structurizr,
  PlantUML).
- Corpus baselines under `Tests/DiagramKitTests/__Snapshots__/CorpusSnapshotTests/`
  track **435 SVG, 435 image, and 435 ASCII** snapshots (one of each per corpus
  entry) plus **15 multi-format SVG + 15 multi-format image** snapshots —
  **1,335 tracked files total** (450 PNG + 885 `.txt`;
  `swift-snapshot-testing` writes SVG and ASCII to `.txt`).
- Image snapshots use `precision: 0.99, perceptualPrecision: 0.98` to tolerate
  CoreText rasterization drift across CPU architectures.
- Multi-format snapshot tests use format-suffixed names (`entry-id-format`) to
  avoid collisions between formats sharing the same `diagram.id`.
- The full parameterized `CorpusSnapshotTests` run has a known
  `swift-testing` / `swift-snapshot-testing` signal-10 caveat. Use chunked
  execution with `SNAPSHOT_DIAGRAM_IDS` when recording.

**Round-trip discipline.** Beyond snapshot equality, every importer/exporter
pair the library ships is gated on `parse → export → parse → assert structurally
equal` via the `DiagramKitTestSupport.RoundTripHarness`. The registry pins
**61 same-format cells** and **42 unordered cross-format pairs (84 directed)**
covering every intersecting family; fixtures live under
`Tests/DiagramKitTests/RoundTrip/Resources/roundtrip/` (61 same-format
fixtures + 84 cross-format pair directories). Allowed losses are typed and
closed — `RoundTripLoss` admits no `case other(_)`, and every observed loss
must have a paired `.warning`/`.unsupported` diagnostic on the export step
that produced it. `CorpusRoundTripTests` additionally walks the whole Mermaid
corpus through the harness; its 8 known pre-existing divergences are tracked
via portable explicit divergence assertions (see `CorpusRoundTripTests.knownIssues`).
Run with `swift test --filter "RoundTrip"`.

**Diagnostic discipline.** Emission sites use the typed
`DiagramDiagnostic.lossyTransform(.<category>, ...)` /
`.featureDropped(.<category>, ...)` / `.informational(.<category>, ...)`
factories; raw `DiagramDiagnostic(severity:message:)` is deprecated.
Decision tree, category table, silent-drop policy, and throw boundary
live in [docs/diagnostic-severity-discipline.md](docs/diagnostic-severity-discipline.md).
Enforced by `Scripts/check-diagnostic-discipline.sh`. The harness pairs
`RoundTripLoss` to diagnostics by typed `DiagnosticCategory` equality —
no keyword matching.

## Discipline Gates

`Scripts/bootstrap-smoke-check.sh` is the local merge gate. It chains
`swift package dump-package`, `swift test`, the governance scripts below,
`linux-check.sh`, and a multiplatform `xcodebuild` sweep.

- `Scripts/check-file-sizes.sh` - 500-line warning / 1000-line error for Swift
  files. Allowlist: `Scripts/check-file-sizes-allowlist.txt`.
- `Scripts/check-sendable-annotations.sh` - every `@unchecked Sendable` must be
  allowlisted or carry a "Concurrency Contract" banner near the annotation.
- `Scripts/strict-concurrency-check.sh` - first-party strict concurrency build
  under Swift 6.
- `Scripts/linux-check.sh` - Docker/Podman build of the Linux-portable target
  matrix on `swift:6.3.1-noble`.

If Docker/Podman is not running locally, record `linux-check.sh` as skipped due
to environment. Do not treat that as a source failure.

`Package.swift` applies a `swiftSettings` constant — `.swiftLanguageMode(.v6)`
plus `.enableExperimentalFeature("StrictConcurrency")` — to **every** Swift
target and test target, so the language-mode policy is checkable per target;
the package-level `swiftLanguageModes: [.v6]` is kept alongside it as an
explicit (redundant) declaration. `InferSendableFromCaptures` is intentionally
omitted because it is already default in Swift 6 mode and emits "already
enabled" warnings when re-enabled.

## Linux Portability

**Verified 2026-10-08 (`Scripts/linux-check.sh`, swift:6.3.1-noble): every
target builds on Linux and the full portable test suite passes there**,
including `CorpusRenderTests` (every corpus entry, all 28 families, renders to
SVG and ASCII through `DiagramEngine`). CI runs the same portable suite on
Linux in a native `ubuntu-24.04` job. The public Linux surface is
`DiagramEngine.renderSVG`,
`renderASCII`, and `parseImportResult` (plus `String.renderDiagramSVG` /
`renderDiagramASCII`). CG rendering, native views, and the interactive editor
(`DiagramKitRenderingCG`, `DiagramKitViews`, `DiagramKitInteractive`) are
Apple-only and compile to empty on Linux.

`BMColor`, `BMFont`, `BMImage`, `BMView`, and `BMBezierPath` are intentionally
undefined on Linux. Any callsite using them must be platform-gated.

**How the shared SVG/ASCII code compiles on both platforms.**
`RenderConfig`, `RenderTokens`, and `DiagramTheme` are Apple types carrying
`BMColor`/`BMFont`. On Linux, `PortableRenderSupport.swift` defines
same-named counterparts — `DiagramTheme` (colours as `DiagramThemeColor`, plus
`transparent`), `RenderConfig` (numeric shape metrics) — exposing only the
members shared code reads, so the Apple types and Apple output are untouched.
Rules: numeric defaults live once (`RenderMetricDefaults` /
`original_src_styles`) and both platforms read them; colour math mirrors
`BMColor` (AppKit's `.deviceRGB` round trip can make a Linux hex differ by one
step); grow a Linux counterpart only when shared code needs a member; never
define `BMColor`/`BMFont` on Linux. The SVG font family is the ungated
`DiagramSVGFontFamily`. Test files that need AppKit/CoreGraphics rendering or
the interactive editor are whole-file gated with
`#if canImport(UIKit) || canImport(AppKit)`, like the Apple-only sources.

`DiagramDescriptor.linuxSupport: Bool` is the per-family flag and
`DiagramEngine.linuxSupport(for:)` is the public introspection API —
both return `true` / `(true, nil)` for every family in the default
registry. The `DiagramError.unsupportedOnPlatform` case remains as the
protocol contract for third-party importers that declare unsupported
families in custom registries.

On Linux, text measurement for `ishikawa`, `treeView`, `eventModeling`,
`mindmap`, and the CoreText-measured layouts falls back to
`TextMetrics.shared` char-count estimation (0.55× / 0.6× fontSize per
character). Output is geometrically valid (no NaN, positive widths/heights)
but not pixel-equivalent to Apple's CoreText measurement, so no Linux
snapshot baselines are recorded — `CorpusRenderTests` checks that output
renders and is well-formed rather than comparing it.

Per-family text measurement on the SVG/layout path (M-SVG-8 inventory):

| Tier | Families | Mechanism |
|---|---|---|
| Portable metrics (`original_src_text_metrics` in `DiagramKitCommon`) | flowchart (`FlowNodeSizer`), class, ER, journey, timeline, gantt, block, requirement, and the shared generic SVG renderer (`src_renderer`) | Per-character width classes; byte-identical output on Apple and Linux |
| `TextMetrics.shared` | C4, treemap, architecture, gitgraph, pie, ishikawa, treeview, eventModeling, mindmap | CoreText optical bounds on Apple; 0.55× (proportional) / 0.6× (monospace) char-count estimate on Linux — geometry differs cross-platform |
| Cell/char-count arithmetic (no text measurement) | sequence, zenuml, quadrant, xychart, kanban, sankey, venn, wardley, radar, packet | Fixed monospace cell grids or label-length counts; identical cross-platform |

## Status

Feature-complete. Importers and exporters ship for Mermaid,
D2, Graphviz DOT, Structurizr, and PlantUML (sequence + class +
state/activity + mindmap + gantt + C4). The corpus carries 436
entries across 28 diagram families. The active backlog is empty;
[COVERAGE.md](COVERAGE.md) tracks the remaining deliberate
non-coverage (`—`) cells, and the historical specs/plans live in the
workspace superproject under `docs/archive/package/DiagramKit/`.
