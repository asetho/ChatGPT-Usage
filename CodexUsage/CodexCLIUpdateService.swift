import Darwin
import Foundation

struct CodexCLIRelease: Equatable {
    let version: SemanticVersion

    var url: URL { URL(string: "https://github.com/openai/codex/releases/tag/rust-v\(version)")! }
}

enum CodexCLIUpdateService {
    static let instructions = URL(string: "https://developers.openai.com/codex/cli")!

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    static func latestRelease(session: URLSession = .shared) async throws -> CodexCLIRelease? {
        let url = URL(string: "https://api.github.com/repos/openai/codex/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("ChatGPT-Usage", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try release(from: data)
    }

    static func release(from data: Data) throws -> CodexCLIRelease? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        guard release.tag_name.hasPrefix("rust-v"),
              let version = SemanticVersion(String(release.tag_name.dropFirst(6))),
              release.tag_name == "rust-v\(version)" else {
            throw URLError(.cannotParseResponse)
        }
        return CodexCLIRelease(version: version)
    }

    static func installedVersion(at path: String) async throws -> SemanticVersion? {
        try await installedVersionText(at: path).flatMap(SemanticVersion.init)
    }

    static func installedVersionText(at path: String) async throws -> String? {
        versionText(from: try await CodexCLICommand.run(path, arguments: ["--version"], captureOutput: true))
    }

    static func versionText(from output: String) -> String? {
        let prefix = "codex-cli "
        let line = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix(prefix) else { return nil }
        let version = String(line.dropFirst(prefix.count))
        let format = #"^[vV]?[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"#
        guard version.utf8.count <= 80,
              version.range(of: format, options: .regularExpression) != nil else { return nil }
        return version
    }

    static func isBundled(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return [url, url.resolvingSymlinksInPath()].contains {
            $0.pathComponents.dropLast().contains { $0.lowercased().hasSuffix(".app") }
        }
    }

    static func supportsUpdate(at path: String) async -> Bool {
        guard !isBundled(path),
              let help = try? await CodexCLICommand.run(path, arguments: ["update", "--help"], captureOutput: true) else { return false }
        return help.contains("Usage: codex update")
    }

    static func install(at path: String) async throws {
        guard !isBundled(path) else { throw URLError(.cannotOpenFile) }
        _ = try await CodexCLICommand.run(path, arguments: ["update"], captureOutput: false)
    }
}

enum CodexCLICommand {
    static func run(
        _ path: String,
        arguments: [String],
        captureOutput: Bool,
        timeout: TimeInterval? = nil,
        workingDirectory: URL = URL(fileURLWithPath: "/", isDirectory: true)
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try runCommand(path, arguments: arguments, captureOutput: captureOutput,
                                   timeout: timeout, workingDirectory: workingDirectory)
                })
            }
        }
    }

    private static func runCommand(
        _ path: String, arguments: [String], captureOutput: Bool,
        timeout: TimeInterval?, workingDirectory: URL
    ) throws -> String {
        let executable = URL(fileURLWithPath: path)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = captureOutput ? output : FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        let pathEntries = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        let tools = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        environment["PATH"] = (tools + pathEntries.map(String.init)).joined(separator: ":")
        process.environment = environment

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if let limit = timeout ?? (captureOutput ? 8 : nil) {
            if finished.wait(timeout: .now() + limit) == .timedOut {
                if process.isRunning { process.terminate() }
                throw URLError(.timedOut)
            }
        } else {
            // Let Codex's installer finish its own transaction without interrupting it mid-write.
            finished.wait()
        }
        guard process.terminationStatus == 0 else { throw URLError(.cannotOpenFile) }
        guard captureOutput else { return "" }

        // A launcher can leave stdout open in a child. Read the completed command's
        // bounded version/help output without waiting for the child's EOF.
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw URLError(.cannotDecodeContentData) }
        var bytes = [UInt8](repeating: 0, count: 8_192)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard count > 0 else { throw URLError(.cannotDecodeContentData) }
        return String(decoding: bytes.prefix(count), as: UTF8.self)
    }
}
