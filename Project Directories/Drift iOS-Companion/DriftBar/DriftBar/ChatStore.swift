import Foundation

/// Small conversational layer over `claude -p` so the user can ask questions
/// about the current audit state without leaving DriftBar.
@MainActor
final class ChatStore: ObservableObject {
    struct Message: Identifiable, Hashable {
        enum Role: String { case user, assistant, system }
        let id = UUID()
        let role: Role
        var body: String
        let at: Date
    }

    @Published var messages: [Message] = []
    @Published var isAsking = false
    @Published var inputText: String = ""
    @Published var lastError: String?

    private var currentTask: Task<Void, Never>?
    private var currentProcess: Process?
    private static var cachedClaudePath: String?

    func ask(question rawQ: String, projectDir: URL?, contextProvider: () -> String) {
        let q = rawQ.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAsking else { return }

        messages.append(Message(role: .user, body: q, at: Date()))
        inputText = ""
        isAsking = true

        let context = contextProvider()
        let fullPrompt = """
        You are the Drift design-audit assistant. Answer the user's question using the audit state below.
        Keep answers short and concrete. If information is missing (no report, no screenshots, no fix run yet), say so explicitly and tell the user exactly which button to click in DriftBar to produce it.

        === AUDIT CONTEXT ===
        \(context)
        === END CONTEXT ===

        User question: \(q)
        """

        currentTask = Task { [weak self] in
            await self?.run(prompt: fullPrompt, projectDir: projectDir)
        }
    }

    func cancel() {
        // Kill the subprocess, not just the Swift task — otherwise claude
        // keeps streaming into the transcript after "Stop".
        if let proc = currentProcess, proc.isRunning {
            proc.terminate()
        }
        currentProcess = nil
        currentTask?.cancel()
        currentTask = nil
        isAsking = false
    }

    func clear() {
        messages.removeAll()
        lastError = nil
    }

    /// Appends a chunk to the message with the given id. Index-based addressing
    /// broke whenever Clear ran mid-stream (crash in the error path, stale
    /// process streaming into the wrong bubble after re-ask).
    private func append(_ chunk: String, to messageID: UUID, replace: Bool = false) {
        guard let i = messages.firstIndex(where: { $0.id == messageID }) else { return }
        if replace { messages[i].body = chunk } else { messages[i].body += chunk }
    }

    private func run(prompt: String, projectDir: URL?) async {
        defer { Task { @MainActor in self.isAsking = false } }

        // Login-shell discovery can take seconds — keep it off the main actor
        // and cache the result for the rest of the app's lifetime.
        let claudePath: String?
        if let cached = Self.cachedClaudePath {
            claudePath = cached
        } else {
            claudePath = await Task.detached { Self.findClaude() }.value
            Self.cachedClaudePath = claudePath
        }
        guard let claude = claudePath else {
            lastError = "claude CLI not on PATH"
            messages.append(Message(role: .system, body: "⚠️ claude CLI not found. Install from https://claude.com/code", at: Date()))
            return
        }

        // Pre-insert an empty assistant bubble so the UI can stream into it.
        let assistantMessage = Message(role: .assistant, body: "", at: Date())
        messages.append(assistantMessage)
        let messageID = assistantMessage.id

        let task = Process()
        task.executableURL = URL(fileURLWithPath: claude)
        task.arguments = [
            "-p", prompt,
            "--model", DriftClaude.model,
            // Q&A surface: read-only tools instead of unattended full access.
            "--allowedTools", "Read,Glob,Grep",
            "--output-format", "text"
        ]
        if let projectDir { task.currentDirectoryURL = projectDir }
        let env = ClaudeCLI.environment(projectDirectory: projectDir)
        task.environment = env

        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError  = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                self?.append(chunk, to: messageID)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { _ in /* silent */ }

        do {
            try task.run()
            currentProcess = task
        } catch {
            await MainActor.run {
                self.append("⚠️ Couldn't launch claude: \(error.localizedDescription)", to: messageID, replace: true)
            }
            return
        }

        await withCheckedContinuation { cont in
            task.terminationHandler = { _ in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                // Drain whatever was still buffered when the process exited —
                // without this the tail of the answer is dropped.
                let remainder = stdout.fileHandleForReading.readDataToEndOfFile()
                DispatchQueue.main.async {
                    if !remainder.isEmpty, let chunk = String(data: remainder, encoding: .utf8) {
                        Task { @MainActor in self.append(chunk, to: messageID) }
                    }
                    self.currentProcess = nil
                    cont.resume()
                }
            }
        }
    }

    // MARK: - Helpers

    nonisolated private static func findClaude() -> String? {
        ClaudeCLI.find()
    }
}
