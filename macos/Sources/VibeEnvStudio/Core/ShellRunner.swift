import Foundation

struct ShellResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var isSuccess: Bool { exitCode == 0 }
    var combinedOutput: String {
        [stdout, stderr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
    }
}

enum ShellError: LocalizedError {
    case commandFailed(String, Int32, String)
    case adminCancelled

    var errorDescription: String? {
        switch self {
        case .commandFailed(let cmd, let code, let output):
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return "命令执行失败 (退出码 \(code)): \(cmd)\(trimmed.isEmpty ? "" : "\n\(trimmed)")"
        case .adminCancelled:
            return "用户取消了管理员授权"
        }
    }
}

enum ShellRunner {
    /// 保证在双击 .app 运行时也能检索到全机常用 PATH
    static func standardEnvironment(extraPathPrefix: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let basePaths = [
            "/usr/local/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/Library/Frameworks/Python.framework/Versions/Current/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        if let extra = extraPathPrefix, !extra.isEmpty {
            merged.append(extra)
        }
        for p in basePaths + existing where !p.isEmpty && !merged.contains(p) {
            merged.append(p)
        }
        env["PATH"] = merged.joined(separator: ":")
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        return env
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    static func run(
        _ executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        extraPathPrefix: String? = nil
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = standardEnvironment(extraPathPrefix: extraPathPrefix)
                if let workingDirectory {
                    process.currentDirectoryURL = workingDirectory
                }

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: ShellResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                    return
                }

                // 并发读取 stdout/stderr，避免大输出导致管道死锁
                let group = DispatchGroup()
                var outData = Data()
                var errData = Data()

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                process.waitUntilExit()
                group.wait()

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: ShellResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr))
            }
        }
    }

    static func runZsh(_ script: String, workingDirectory: URL? = nil, extraPathPrefix: String? = nil) async -> ShellResult {
        await run("/bin/zsh", arguments: ["-c", script], workingDirectory: workingDirectory, extraPathPrefix: extraPathPrefix)
    }

    /// 调起 macOS 原生系统管理员密码弹窗执行命令（把多条命令合并为一次提权）
    static func runWithAdminPrivileges(_ shellScript: String, prompt: String? = nil) async throws -> ShellResult {
        let escapedForAppleScript = shellScript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")

        var appleScript = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
        if let prompt, !prompt.isEmpty {
            let escapedPrompt = prompt.replacingOccurrences(of: "\"", with: "\\\"")
            appleScript = "do shell script \"\(escapedForAppleScript)\" with prompt \"\(escapedPrompt)\" with administrator privileges"
        }

        let result = await run("/usr/bin/osascript", arguments: ["-e", appleScript])
        if !result.isSuccess {
            if result.stderr.contains("-128") || result.stderr.lowercased().contains("canceled") || result.stderr.contains("取消") {
                throw ShellError.adminCancelled
            }
            throw ShellError.commandFailed("管理员操作", result.exitCode, result.combinedOutput)
        }
        return result
    }
}
