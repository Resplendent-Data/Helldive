import Foundation

/// Self-managed local Apple Silicon `oMLX` (Apache 2.0) inference sidecar for `Inkling-2-Mini-oQ4e-mtp`.
/// - Zero Ollama dependency!
/// - Launches `omlx serve --headless` on `127.0.0.1:11436` with tiered RAM + SSD KV prefix caching.
/// - Automatically reuses an already-healthy local instance or starts a fresh one, and terminates cleanly on app quit.
public actor EmbeddedOMLXServer {
    public let baseURL: URL
    public let apiKey: String
    public let modelID: String

    private var process: Process?
    private var logHandle: FileHandle?
    private var isReadyState: Bool = false

    public init(
        port: Int = 11436,
        apiKey: String = "helldive-local",
        modelID: String = "Inkling-2-Mini-oQ4e-mtp"
    ) {
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.apiKey = apiKey
        self.modelID = modelID
    }

    public func isReady() -> Bool { isReadyState }

    public func startIfNeeded(onStatus: (@Sendable (String) -> Void)? = nil) async {
        if await checkHealth() {
            isReadyState = true
            onStatus?("oMLX ready")
            DiagnosticsLog.log("EmbeddedOMLXServer: reusing healthy oMLX server @ \(baseURL.absoluteString)")
            return
        }

        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Helldive")
        let modelsDir = appSupport.appendingPathComponent("Models")
        let modelPath = modelsDir.appendingPathComponent(modelID)
        let cacheDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Helldive/omlx-kv")
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        guard FileManager.default.fileExists(atPath: modelPath.path) else {
            let msg = "Model missing: \(modelPath.path)"
            DiagnosticsLog.log("EmbeddedOMLXServer ERROR: \(msg)")
            onStatus?("model missing")
            return
        }

        // Locate omlx binary (bundled app resource -> Application Support venv -> Homebrew fallback)
        let candidateBins: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("omlx-env/bin/omlx"),
            appSupport.appendingPathComponent("omlx-env/bin/omlx"),
            URL(fileURLWithPath: "/opt/homebrew/bin/omlx"),
        ].compactMap { $0 }

        guard let omlxBin = candidateBins.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            DiagnosticsLog.log("EmbeddedOMLXServer ERROR: omlx binary not found")
            onStatus?("omlx missing")
            return
        }

        onStatus?("starting oMLX...")
        DiagnosticsLog.log("EmbeddedOMLXServer: launching \(omlxBin.path) serving \(modelID) on \(baseURL.absoluteString)")

        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Helldive-oMLX.log")
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let fh = try? FileHandle(forWritingTo: logURL)
        self.logHandle = fh

        let proc = Process()
        proc.executableURL = omlxBin
        proc.arguments = [
            "serve",
            "--headless",
            "--host", "127.0.0.1",
            "--port", String(baseURL.port ?? 11436),
            "--api-key", apiKey,
            "--model-dir", modelsDir.path,
            "--hot-cache-max-size", "2GB",
            "--paged-ssd-cache-dir", cacheDir.path,
            "--paged-ssd-cache-max-size", "3GB",
            "--max-concurrent-requests", "1",
        ]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        proc.environment = env
        if let fh {
            proc.standardOutput = fh
            proc.standardError = fh
        }

        do {
            try proc.run()
            self.process = proc
        } catch {
            DiagnosticsLog.log("EmbeddedOMLXServer ERROR spawning omlx: \(error.localizedDescription)")
            onStatus?("oMLX err")
            return
        }

        // Poll /v1/models until ready (typically ~2 seconds!)
        for _ in 0..<60 {
            if !proc.isRunning {
                DiagnosticsLog.log("EmbeddedOMLXServer ERROR: omlx exited early (code \(proc.terminationStatus))")
                onStatus?("oMLX failed")
                return
            }
            if await checkHealth() {
                isReadyState = true
                onStatus?("oMLX ready")
                DiagnosticsLog.log("EmbeddedOMLXServer: READY pid=\(proc.processIdentifier) model=\(modelID)")
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        DiagnosticsLog.log("EmbeddedOMLXServer ERROR: timed out waiting for oMLX health check")
        onStatus?("oMLX timeout")
    }

    public func stop() {
        if let proc = process, proc.isRunning {
            DiagnosticsLog.log("EmbeddedOMLXServer: stopping child omlx pid=\(proc.processIdentifier)")
            proc.terminate()
            proc.waitUntilExit()
        }
        process = nil
        try? logHandle?.close()
        logHandle = nil
        isReadyState = false
    }

    private func checkHealth() async -> Bool {
        var req = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        req.timeoutInterval = 2.0
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}
