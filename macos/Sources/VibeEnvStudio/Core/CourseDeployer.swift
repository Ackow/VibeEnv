import AppKit
import Foundation

enum CourseDeployError: LocalizedError {
    case bundleResourceMissing(String)
    case unzipFailed(String)
    case wrongPasscode
    case pythonNotInstalled

    var errorDescription: String? {
        switch self {
        case .bundleResourceMissing(let name): return "未找到内置课程资源：\(name)"
        case .unzipFailed(let msg): return "解压课程包失败：\(msg)"
        case .wrongPasscode: return "口令不正确，无法解锁参考工程"
        case .pythonNotInstalled: return "未检测到可用的全机 Python，请先安装 Python 3.12"
        }
    }
}

final class CourseDeployer {
    static let shared = CourseDeployer()
    private init() {}

    static var defaultCourseDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/VibeCoding-团团笔记", isDirectory: true)
    }

    /// 释放内置的 2 天学员初始包（01-starter + 提示词练习单 + 1.5 天改造指南 + liquid-glass skill）
    func deployStudentPack(
        to targetDir: URL,
        preinstallLiquidGlassSkill: Bool,
        installDependenciesGlobally: Bool,
        activePythonPath: String?,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        guard let zipURL = UpdateManager.shared.resolveResourceURL(name: "tuantuan-starter", ext: "zip") else {
            throw CourseDeployError.bundleResourceMissing("tuantuan-starter.zip")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        onStatus("正在释放内置「团团笔记」2 天课程初始包...")
        let unzip = await ShellRunner.run("/usr/bin/unzip", arguments: ["-oq", zipURL.path, "-d", targetDir.path])
        guard unzip.isSuccess else {
            throw CourseDeployError.unzipFailed(unzip.combinedOutput)
        }

        let studentDir = targetDir.appendingPathComponent("01-starter", isDirectory: true)

        // 可选预置 liquid-glass 技能到 01-starter/.agents/skills/liquid-glass/
        if preinstallLiquidGlassSkill {
            let srcSkill = targetDir.appendingPathComponent("skill/liquid-glass", isDirectory: true)
            let destSkillsRoot = studentDir.appendingPathComponent(".agents/skills", isDirectory: true)
            let destSkill = destSkillsRoot.appendingPathComponent("liquid-glass", isDirectory: true)
            if fm.fileExists(atPath: srcSkill.path) {
                try fm.createDirectory(at: destSkillsRoot, withIntermediateDirectories: true)
                if fm.fileExists(atPath: destSkill.path) {
                    try fm.removeItem(at: destSkill)
                }
                try fm.copyItem(at: srcSkill, to: destSkill)
            }
        }

        // 用全机当前 Python 直接安装基础课程依赖（走清华/所选国内镜像）
        if installDependenciesGlobally {
            guard let pyPath = activePythonPath, !pyPath.isEmpty else {
                throw CourseDeployError.pythonNotInstalled
            }
            let pipMirror = MirrorManager.shared.activePipMirror
            onStatus("正在用全机 Python（\(pipMirror.name)）安装 Flask 基础依赖...")
            let reqFile = studentDir.appendingPathComponent("backend/requirements.txt")
            var pipArgs: [String] = ["-m", "pip", "install"]
            if fm.fileExists(atPath: reqFile.path) {
                pipArgs += ["-r", reqFile.path]
            } else {
                pipArgs += ["flask", "requests"]
            }
            pipArgs += ["-i", pipMirror.indexUrl, "--trusted-host", pipMirror.trustedHost]

            let pipRes = await ShellRunner.run(pyPath, arguments: pipArgs)
            if !pipRes.isSuccess {
                if pipRes.combinedOutput.contains("externally-managed-environment") {
                    var retryArgs = ["-m", "pip", "install", "--break-system-packages"]
                    retryArgs += Array(pipArgs.dropFirst(3))
                    let retry = await ShellRunner.run(pyPath, arguments: retryArgs)
                    if !retry.isSuccess {
                        throw ShellError.commandFailed("安装课程 Python 依赖", retry.exitCode, retry.combinedOutput)
                    }
                } else {
                    throw ShellError.commandFailed("安装课程 Python 依赖", pipRes.exitCode, pipRes.combinedOutput)
                }
            }
        }

        return studentDir
    }

    /// 用课堂口令解锁释放内置 02-complete 完整参考版
    func unlockCompleteReference(to targetDir: URL, passcode: String) async throws -> URL {
        guard let zipURL = UpdateManager.shared.resolveResourceURL(name: "tuantuan-complete", ext: "zip") else {
            throw CourseDeployError.bundleResourceMissing("tuantuan-complete.zip")
        }
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let res = await ShellRunner.run("/usr/bin/unzip", arguments: [
            "-oq",
            "-P", passcode,
            zipURL.path,
            "-d", targetDir.path
        ])
        if !res.isSuccess {
            if res.combinedOutput.lowercased().contains("incorrect password") || res.exitCode == 82 {
                throw CourseDeployError.wrongPasscode
            }
            throw CourseDeployError.unzipFailed(res.combinedOutput)
        }
        return targetDir.appendingPathComponent("02-complete", isDirectory: true)
    }

    func openInTraeCN(folder: URL) async -> Bool {
        let (appPath, cliPath, _) = await SystemProbe.locateTraeCN()
        if let cli = cliPath {
            let res = await ShellRunner.run(cli, arguments: [folder.path])
            if res.isSuccess { return true }
        }
        if let app = appPath {
            let res = await ShellRunner.run("/usr/bin/open", arguments: ["-a", app, folder.path])
            return res.isSuccess
        }
        return false
    }

    @MainActor
    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
    }

    @MainActor
    func openPromptSheetInBrowser(courseDir: URL) -> Bool {
        let deployedHtml = courseDir.appendingPathComponent("团团笔记_提示词练习单.html")
        if FileManager.default.fileExists(atPath: deployedHtml.path) {
            return NSWorkspace.shared.open(deployedHtml)
        }
        if let bundled = UpdateManager.shared.resolveResourceURL(name: "tuantuan-prompt-sheet", ext: "html") {
            let previewURL = DownloadEngine.shared.cacheDirectory.appendingPathComponent("团团笔记_提示词练习单.html")
            try? FileManager.default.removeItem(at: previewURL)
            if (try? FileManager.default.copyItem(at: bundled, to: previewURL)) != nil {
                return NSWorkspace.shared.open(previewURL)
            }
            return NSWorkspace.shared.open(bundled)
        }
        return false
    }
}
