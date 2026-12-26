using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;

namespace VibeEnvStudio.Core
{
    public sealed class CourseDeployer
    {
        public static CourseDeployer Shared { get; } = new CourseDeployer();
        private CourseDeployer() { }

        public static string DefaultCourseDirectory => Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
            "VibeCoding-团团笔记");

        public async Task<string> DeployStudentPackAsync(
            string targetDir,
            bool preinstallLiquidGlassSkill,
            bool installDependenciesGlobally,
            string? activePythonPath,
            Action<string> onStatus)
        {
            Directory.CreateDirectory(targetDir);
            onStatus("正在释放内置「团团笔记」2 天课程初始包...");

            await Task.Run(() =>
            {
                var hotZip = UpdateManager.Shared.GetHotResourcePath("tuantuan-starter.zip");
                if (hotZip != null)
                {
                    using var fs = File.OpenRead(hotZip);
                    using var archive = new ZipArchive(fs, ZipArchiveMode.Read);
                    ExtractArchiveOverwrite(archive, targetDir);
                }
                else
                {
                    var asm = Assembly.GetExecutingAssembly();
                    using var stream = asm.GetManifestResourceStream("VibeEnvStudio.Resources.tuantuan-starter.zip")
                        ?? throw new InvalidOperationException("未找到内置课程包资源");
                    using var archive = new ZipArchive(stream, ZipArchiveMode.Read);
                    ExtractArchiveOverwrite(archive, targetDir);
                }
            });

            var studentDir = Path.Combine(targetDir, "01-starter");

            if (preinstallLiquidGlassSkill)
            {
                var srcSkill = Path.Combine(targetDir, "skill", "liquid-glass");
                var destSkill = Path.Combine(studentDir, ".agents", "skills", "liquid-glass");
                if (Directory.Exists(srcSkill))
                {
                    if (Directory.Exists(destSkill)) Directory.Delete(destSkill, true);
                    CopyDirectory(srcSkill, destSkill);
                }
            }

            if (installDependenciesGlobally)
            {
                if (string.IsNullOrEmpty(activePythonPath) || !File.Exists(activePythonPath))
                    throw new InvalidOperationException("未检测到可用的全机 Python，请先安装 Python 3.12");

                var mirror = MirrorManager.Shared.ActivePipMirror;
                onStatus($"正在使用全机 Python（{mirror.name}）安装 Flask 基础依赖...");
                var reqFile = Path.Combine(studentDir, "backend", "requirements.txt");
                var pkgSpec = File.Exists(reqFile) ? $"-r \"{reqFile}\"" : "flask requests";
                var args = $"-m pip install {pkgSpec} -i \"{mirror.indexUrl}\" --trusted-host \"{mirror.trustedHost}\"";
                var res = await ProcessRunner.RunAsync(activePythonPath!, args, studentDir, timeoutMs: 180_000);
                if (!res.IsSuccess)
                    throw new InvalidOperationException($"安装依赖失败：{res.CombinedOutput}");
            }

            return studentDir;
        }

        /// <summary>
        /// 使用 .NET Framework 4.8 内置 AES-256-CBC + PBKDF2-SHA256 解密 OpenSSL Salted__ 格式参考包
        /// </summary>
        public Task<string> UnlockCompleteReferenceAsync(string targetDir, string passcode)
        {
            return Task.Run(() =>
            {
                Directory.CreateDirectory(targetDir);
                byte[] allBytes;
                var hotEnc = UpdateManager.Shared.GetHotResourcePath("tuantuan-complete.enc");
                if (hotEnc != null)
                {
                    allBytes = File.ReadAllBytes(hotEnc);
                }
                else
                {
                    var asm = Assembly.GetExecutingAssembly();
                    using var encStream = asm.GetManifestResourceStream("VibeEnvStudio.Resources.tuantuan-complete.enc")
                        ?? throw new InvalidOperationException("未找到内置参考包资源");

                    using var ms = new MemoryStream();
                    encStream.CopyTo(ms);
                    allBytes = ms.ToArray();
                }

                if (allBytes.Length < 32 || Encoding.ASCII.GetString(allBytes, 0, 8) != "Salted__")
                    throw new InvalidOperationException("内置加密包格式异常");

                var salt = new byte[8];
                Array.Copy(allBytes, 8, salt, 0, 8);
                var cipherText = new byte[allBytes.Length - 16];
                Array.Copy(allBytes, 16, cipherText, 0, cipherText.Length);

                byte[] key = new byte[32];
                byte[] iv = new byte[16];
                using (var kdf = new Rfc2898DeriveBytes(Encoding.UTF8.GetBytes(passcode), salt, 100_000, HashAlgorithmName.SHA256))
                {
                    var keyIv = kdf.GetBytes(48);
                    Array.Copy(keyIv, 0, key, 0, 32);
                    Array.Copy(keyIv, 32, iv, 0, 16);
                }

                byte[] plainZip;
                try
                {
                    using var aes = Aes.Create();
                    aes.KeySize = 256;
                    aes.Mode = CipherMode.CBC;
                    aes.Padding = PaddingMode.PKCS7;
                    aes.Key = key;
                    aes.IV = iv;

                    using var decryptor = aes.CreateDecryptor();
                    plainZip = decryptor.TransformFinalBlock(cipherText, 0, cipherText.Length);
                }
                catch (CryptographicException)
                {
                    throw new InvalidOperationException("口令不正确，无法解锁参考版");
                }

                using var zipStream = new MemoryStream(plainZip);
                using var archive = new ZipArchive(zipStream, ZipArchiveMode.Read);
                ExtractArchiveOverwrite(archive, targetDir);

                return Path.Combine(targetDir, "02-complete");
            });
        }

        public static void ExtractArchiveOverwrite(ZipArchive archive, string destinationDir)
        {
            var destFull = Path.GetFullPath(destinationDir);
            if (!destFull.EndsWith(Path.DirectorySeparatorChar.ToString(), StringComparison.Ordinal))
                destFull += Path.DirectorySeparatorChar;

            foreach (var entry in archive.Entries)
            {
                var relPath = entry.FullName.Replace('/', Path.DirectorySeparatorChar);
                var fullPath = Path.GetFullPath(Path.Combine(destFull, relPath));
                if (!fullPath.StartsWith(destFull, StringComparison.OrdinalIgnoreCase)) continue;

                if (string.IsNullOrEmpty(entry.Name))
                {
                    Directory.CreateDirectory(fullPath);
                }
                else
                {
                    var parent = Path.GetDirectoryName(fullPath);
                    if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);
                    entry.ExtractToFile(fullPath, overwrite: true);
                }
            }
        }

        public async Task<bool> OpenInTraeCNAsync(string folder)
        {
            var trae = await SystemProbe.DetectTraeCNAsync();
            if (!string.IsNullOrEmpty(trae.CliPath))
            {
                var res = await ProcessRunner.RunCmdAsync($"\"{trae.CliPath}\" \"{folder}\"", timeoutMs: 15000);
                if (res.IsSuccess) return true;
            }
            if (!string.IsNullOrEmpty(trae.Path))
            {
                Process.Start(new ProcessStartInfo(trae.Path, $"\"{folder}\"") { UseShellExecute = true });
                return true;
            }
            return false;
        }

        public static void RevealInExplorer(string folder)
        {
            if (Directory.Exists(folder))
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
        }

        public static bool OpenPromptSheetInBrowser(string courseDir)
        {
            var deployedHtml = Path.Combine(courseDir, "团团笔记_提示词练习单.html");
            if (File.Exists(deployedHtml))
            {
                Process.Start(new ProcessStartInfo(deployedHtml) { UseShellExecute = true });
                return true;
            }

            var hotSheet = UpdateManager.Shared.GetHotResourcePath("tuantuan-prompt-sheet.html");
            if (hotSheet != null)
            {
                Process.Start(new ProcessStartInfo(hotSheet) { UseShellExecute = true });
                return true;
            }

            var asm = Assembly.GetExecutingAssembly();
            using var stream = asm.GetManifestResourceStream("VibeEnvStudio.Resources.tuantuan-prompt-sheet.html");
            if (stream == null) return false;

            var previewPath = Path.Combine(DownloadEngine.Shared.CacheDirectory, "团团笔记_提示词练习单.html");
            using (var fs = File.Create(previewPath))
                stream.CopyTo(fs);

            Process.Start(new ProcessStartInfo(previewPath) { UseShellExecute = true });
            return true;
        }

        private static void CopyDirectory(string sourceDir, string destDir)
        {
            Directory.CreateDirectory(destDir);
            foreach (var file in Directory.EnumerateFiles(sourceDir))
                File.Copy(file, Path.Combine(destDir, Path.GetFileName(file)), true);
            foreach (var dir in Directory.EnumerateDirectories(sourceDir))
                CopyDirectory(dir, Path.Combine(destDir, Path.GetFileName(dir)));
        }
    }
}
