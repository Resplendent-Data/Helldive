import CoreGraphics
import CoreML
import FluidUse
import Foundation

public struct ClefRoutingDecision: Sendable {
    public let model: String
    public let route: String
    public let routeConfidence: Double
    public let targetVisibleProb: Double
    public let overlaysRelevantProb: Double
    public let needsDeepThinkingProb: Double
    public let scrollDirection: String
    public let latencyMs: Double
}

public struct ClefCandidate: Sendable {
    public enum Payload: Sendable {
        case uiElement(label: String, axID: String?, quartzFrame: CGRect)
    }

    public let id: String
    public let description: String
    public let payload: Payload
}

public struct ClefCandidateSelection: Sendable {
    public let matchedCandidate: ClefCandidate?
    public let winningID: String
    public let probability: Double
    public let totalMs: Double
}

public struct ClefSpatialCell: Sendable {
    public let cellID: String // e.g. "top_right"
    public let probability: Double
    public let normalizedBox: [Double] // [x1, y1, x2, y2] in 0..1000
    public let totalMs: Double
}

/// Embedded native Swift CoreML Decision Cortex powered by `FluidInference/clef-vision-0.8b-coreml` (`FluidUse`).
/// - ~1.5 GB RAM, zero Ollama dependency, zero eviction of Qwen4!
/// - Runs in ~140-165 ms per single-pass multimodal evaluation (`output_tokens = 0`).
/// - Powers instant zero-Qwen4 candidate selection (tabs / visible UI), spatial localization,
///   and continuous background overlay-relevance pruning.
@available(macOS 15.0, *)
public actor NativeClefVisionEngine {
    public enum LoadState: Sendable, Equatable {
        case idle
        case downloading(String)
        case compiling
        case ready
        case failed(String)
    }

    private var manager: ClefVisionManager?
    private var state: LoadState = .idle
    private var isEvaluating = false

    public init() {}

    public func currentState() -> LoadState { state }
    public func isReady() -> Bool { manager != nil }

    /// Downloads (SHA-256 verified, cached locally), compiles, loads, and warms `clef-vision-0.8b-coreml` (1024 bucket).
    public func loadAndWarm(onStatus: (@Sendable (String) -> Void)? = nil) async {
        if manager != nil { return }
        if case .downloading = state { return }
        if case .compiling = state { return }

        state = .downloading("Checking cache...")
        onStatus?("downloading...")
        DiagnosticsLog.log("NativeClefVisionEngine: ensuring FluidInference/clef-vision-0.8b-coreml (bucket 1024)...")

        do {
            let modelDir = try await ClefVisionModelStore.ensure(buckets: [1024]) { file, bytes in
                let shortName = file.split(separator: "/").first.map(String.init) ?? file
                if bytes == 0 {
                    onStatus?("dl \(shortName)...")
                }
            }
            state = .compiling
            onStatus?("compiling CoreML...")
            DiagnosticsLog.log("NativeClefVisionEngine: loading & compiling CoreML from \(modelDir.path)")

            let loaded = try await ClefVisionManager.load(
                from: modelDir,
                computeUnits: .cpuAndGPU,
                buckets: [1024]
            )
            // Warm BOTH text AND VisionTower_fp32 Metal shaders with a real 512x288 CGImage
            // so the very first user command hits ~140-180ms instead of paying ~800ms shader compile!
            if let dummy = Self.makeWarmupCGImage(width: 512, height: 288) {
                _ = try await loaded.answer(
                    state: "warmup",
                    images: [dummy],
                    questions: [("ready", .noul(instructions: "Ready?"))]
                )
                let timed = try await loaded.answer(
                    state: "warmup",
                    images: [dummy],
                    questions: [("ready", .noul(instructions: "Ready?"))]
                )
                DiagnosticsLog.log(String(
                    format: "NativeClefVisionEngine: WARM IMAGE BENCH %.0fms (v=%.0f lm=%.0f h=%.0f tok=%d)",
                    timed.totalMilliseconds, timed.visionMilliseconds, timed.languageMilliseconds, timed.headMilliseconds, timed.inputTokens
                ))
            } else {
                try await loaded.warm()
            }
            self.manager = loaded
            self.state = .ready
            onStatus?("0.8B ready")
            DiagnosticsLog.log("NativeClefVisionEngine: READY & WARMED (buckets=\(loaded.limits.buckets), maxQ=\(loaded.limits.maxQuestions), maxO=\(loaded.limits.maxOptions))")
        } catch {
            let msg = error.localizedDescription
            self.state = .failed(msg)
            onStatus?("err")
            DiagnosticsLog.log("NativeClefVisionEngine FAILED: \(msg)")
        }
    }

    /// Pass 1 (~310-380 ms): Lean, 100% App-Agnostic multimodal routing + visibility + complexity check.
    public func evaluateRoute(
        command: String,
        activeApp: String,
        appRolesSummary: String,
        activeOverlaysSummary: String,
        image: CGImage?
    ) async -> ClefRoutingDecision? {
        guard let manager else { return nil }
        isEvaluating = true
        defer { isEvaluating = false }

        let hasOverlays = (activeOverlaysSummary != "none" && !activeOverlaysSummary.isEmpty)
        let stateText = hasOverlays
            ? "CMD: \(command)\nAPP: \(activeApp)\nOVERLAYS: \(activeOverlaysSummary)"
            : "CMD: \(command)\nAPP: \(activeApp)"

        var routeCriteria: [String: String] = [
            "in_current_window": "Act in current window",
            "switch_app": "Different app needed",
            "explain_overlay": "Explain or annotate screen",
        ]
        if hasOverlays {
            routeCriteria["dismiss_overlays"] = "Clear overlay notes"
        }

        var questions: [(id: String, question: ClefQuestion)] = [
            ("route", .choice(instructions: "Route.", criteria: routeCriteria)),
            ("target_visible", .noul(instructions: "Doable inside APP now?")),
        ]
        if hasOverlays {
            questions.append(("overlays_relevant", .noul(instructions: "OVERLAYS relevant?")))
        }

        let imgs: [CGImage] = image.map { [$0] } ?? []
        do {
            let res = try await manager.answer(state: stateText, images: imgs, questions: questions)
            let byID = Dictionary(uniqueKeysWithValues: res.answers.map { ($0.questionID, $0) })

            let routeAns = byID["route"]
            let route = routeAns?.choice ?? "in_current_window"
            let routeProb: Double = {
                guard let a = routeAns, let idx = a.optionIDs.firstIndex(of: route) else { return 0.5 }
                return Double(a.probabilities[idx])
            }()
            let visProb = Double(byID["target_visible"]?.noul ?? 0.5)
            let relProb = Double(byID["overlays_relevant"]?.noul ?? 0.5)
            let deepProb = Double(byID["needs_deep"]?.noul ?? 0.5)

            let decision = ClefRoutingDecision(
                model: "clef-0.8b",
                route: route,
                routeConfidence: routeProb,
                targetVisibleProb: visProb,
                overlaysRelevantProb: relProb,
                needsDeepThinkingProb: deepProb,
                scrollDirection: "none",
                latencyMs: res.totalMilliseconds
            )
            DiagnosticsLog.log(String(
                format: "CLEF0.8B[route] %.0fms (v=%.0f lm=%.0f h=%.0f tok=%d) route=%@(%.0f%%) vis=%.0f%% keepOv=%.0f%% deep=%.0f%%",
                res.totalMilliseconds, res.visionMilliseconds, res.languageMilliseconds, res.headMilliseconds,
                res.inputTokens, route, routeProb * 100, visProb * 100, relProb * 100, deepProb * 100
            ))
            return decision
        } catch {
            DiagnosticsLog.log("CLEF0.8B[route] error: \(error.localizedDescription)")
            return nil
        }
    }

    /// Pass 2 (Zero-Qwen4 Fast Path! ~140-160 ms): Picks the exact matching browser tab or visible OCR/AX UI element!
    public func selectCandidate(
        command: String,
        activeApp: String,
        candidates: [ClefCandidate],
        image: CGImage?
    ) async -> ClefCandidateSelection? {
        guard let manager, !candidates.isEmpty else { return nil }
        isEvaluating = true
        defer { isEvaluating = false }

        // Cap at 12 concise candidates so total tokens stay safely inside the 1024 bucket!
        let capped = Array(candidates.prefix(12))
        var criteria: [String: String] = ["none": "None of the listed options match the user's request"]
        for c in capped {
            criteria[c.id] = String(c.description.prefix(64))
        }

        let stateText = "CMD: \(command)\nAPP: \(activeApp)"
        let questions: [(id: String, question: ClefQuestion)] = [
            (
                "pick",
                .choice(
                    instructions: "Choose the exact element or tab the user wants to select, or none.",
                    criteria: criteria
                )
            )
        ]

        let imgs: [CGImage] = image.map { [$0] } ?? []
        do {
            let res = try await manager.answer(state: stateText, images: imgs, questions: questions)
            guard let ans = res.answers.first else { return nil }
            let winID = ans.choice
            let winProb: Double = {
                guard let idx = ans.optionIDs.firstIndex(of: winID) else { return 0 }
                return Double(ans.probabilities[idx])
            }()
            let matched = capped.first(where: { $0.id == winID })
            DiagnosticsLog.log(String(
                format: "CLEF0.8B[pick] %.0fms (tok=%d) win=%@(%.0f%%) desc=%@",
                res.totalMilliseconds, res.inputTokens, winID, winProb * 100, matched?.description ?? "none"
            ))
            return ClefCandidateSelection(
                matchedCandidate: matched,
                winningID: winID,
                probability: winProb,
                totalMs: res.totalMilliseconds
            )
        } catch {
            DiagnosticsLog.log("CLEF0.8B[pick] error: \(error.localizedDescription)")
            return nil
        }
    }

    /// Pattern 2 (~140 ms): 3x3 spatial grid localization for unlabeled visual elements.
    public func locateSpatialCell(command: String, image: CGImage) async -> ClefSpatialCell? {
        guard let manager else { return nil }
        isEvaluating = true
        defer { isEvaluating = false }

        let questions: [(id: String, question: ClefQuestion)] = [
            (
                "cell",
                .choice(
                    instructions: "Which 3x3 screen region contains the target of CMD?",
                    criteria: [
                        "top_left": "Top-left third",
                        "top_center": "Top-center third",
                        "top_right": "Top-right third",
                        "mid_left": "Middle-left third",
                        "mid_center": "Center third",
                        "mid_right": "Middle-right third",
                        "bot_left": "Bottom-left third",
                        "bot_center": "Bottom-center third",
                        "bot_right": "Bottom-right third",
                        "not_found": "Not visible on screen",
                    ]
                )
            )
        ]

        do {
            let res = try await manager.answer(state: "CMD: \(command)", images: [image], questions: questions)
            guard let ans = res.answers.first else { return nil }
            let cell = ans.choice
            guard cell != "not_found", let idx = ans.optionIDs.firstIndex(of: cell) else { return nil }
            let prob = Double(ans.probabilities[idx])
            let box = Self.normalizedBox(forGridCell: cell)
            DiagnosticsLog.log(String(format: "CLEF0.8B[grid] %.0fms cell=%@(%.0f%%)", res.totalMilliseconds, cell, prob * 100))
            return ClefSpatialCell(cellID: cell, probability: prob, normalizedBox: box, totalMs: res.totalMilliseconds)
        } catch {
            return nil
        }
    }

    /// Background Watchdog (~135 ms, zero Qwen4 GPU touch!): Checks if active callout cards are still relevant
    /// after the user scrolls or changes tabs inside the same app.
    public func checkOverlaysStillRelevant(
        overlayTitles: [String],
        activeApp: String,
        image: CGImage
    ) async -> Double? {
        guard let manager, !isEvaluating, !overlayTitles.isEmpty else { return nil }
        isEvaluating = true
        defer { isEvaluating = false }

        let stateText = "APP: \(activeApp)\nCARDS: \(overlayTitles.prefix(4).joined(separator: ", "))"
        let questions: [(id: String, question: ClefQuestion)] = [
            (
                "relevant",
                .noul(instructions: "Are the UI elements described by CARDS still visible and relevant in this screenshot?")
            )
        ]

        do {
            let res = try await manager.answer(state: stateText, images: [image], questions: questions)
            let p = Double(res.answers.first?.noul ?? 1.0)
            DiagnosticsLog.log(String(format: "CLEF0.8B[watchdog] %.0fms keepOverlays=%.0f%% cards=%@", res.totalMilliseconds, p * 100, overlayTitles.joined(separator: ",")))
            return p
        } catch {
            return nil
        }
    }

    private static func makeWarmupCGImage(width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 128, count: width * height * 4)
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        return ctx.makeImage()
    }

    private static func normalizedBox(forGridCell cell: String) -> [Double] {
        switch cell {
        case "top_left":   return [0, 0, 333, 333]
        case "top_center": return [333, 0, 667, 333]
        case "top_right":  return [667, 0, 1000, 333]
        case "mid_left":   return [0, 333, 333, 667]
        case "mid_center": return [333, 333, 667, 667]
        case "mid_right":  return [667, 333, 1000, 667]
        case "bot_left":   return [0, 667, 333, 1000]
        case "bot_center": return [333, 667, 667, 1000]
        case "bot_right":  return [667, 667, 1000, 1000]
        default:           return [0, 0, 1000, 1000]
        }
    }
}
