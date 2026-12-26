using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;

namespace VibeEnvStudio.Core
{
    public sealed class DownloadEngine
    {
        public static DownloadEngine Shared { get; } = new DownloadEngine();

        public string CacheDirectory { get; }
        private readonly HttpClient _http;

        private DownloadEngine()
        {
            // .NET Framework 4.8 使用系统默认 + TLS 1.2（不硬编码 12288，避免部分 Win10/11 与 Cloudflare Schannel 握手异常）
            ServicePointManager.SecurityProtocol = SecurityProtocolType.SystemDefault | SecurityProtocolType.Tls12;
            ServicePointManager.DefaultConnectionLimit = 16;

            CacheDirectory = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "VibeEnvStudio",
                "Cache");
            Directory.CreateDirectory(CacheDirectory);

            var handler = new HttpClientHandler
            {
                AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate,
                AllowAutoRedirect = true,
                UseProxy = true
            };
            _http = new HttpClient(handler)
            {
                Timeout = TimeSpan.FromMinutes(30)
            };
            _http.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36");
        }

        public HttpClient Http => _http;

        public long GetCacheSizeBytes()
        {
            if (!Directory.Exists(CacheDirectory)) return 0;
            long total = 0;
            foreach (var file in Directory.EnumerateFiles(CacheDirectory, "*", SearchOption.AllDirectories))
            {
                try { total += new FileInfo(file).Length; } catch { }
            }
            return total;
        }

        public void ClearCache()
        {
            if (!Directory.Exists(CacheDirectory)) return;
            foreach (var file in Directory.EnumerateFiles(CacheDirectory))
            {
                try { File.Delete(file); } catch { }
            }
        }

        public async Task<string> DownloadAsync(
            IReadOnlyList<string> urls,
            string fileName,
            string? expectedSha256 = null,
            Action<long, long, double>? onProgress = null,
            CancellationToken ct = default)
        {
            var finalPath = Path.Combine(CacheDirectory, fileName);

            if (File.Exists(finalPath))
            {
                var existingLen = new FileInfo(finalPath).Length;
                if (!string.IsNullOrWhiteSpace(expectedSha256))
                {
                    var actual = await ComputeSha256Async(finalPath);
                    if (string.Equals(actual, expectedSha256, StringComparison.OrdinalIgnoreCase))
                    {
                        onProgress?.Invoke(existingLen, Math.Max(existingLen, 1), 0);
                        return finalPath;
                    }
                    File.Delete(finalPath);
                }
                else if (existingLen > 1024)
                {
                    onProgress?.Invoke(existingLen, existingLen, 0);
                    return finalPath;
                }
            }

            var errors = new List<string>();
            foreach (var url in urls)
            {
                if (string.IsNullOrWhiteSpace(url)) continue;
                try
                {
                    var downloaded = await DownloadSingleAsync(url, finalPath, onProgress, ct);
                    if (!string.IsNullOrWhiteSpace(expectedSha256))
                    {
                        var actual = await ComputeSha256Async(downloaded);
                        if (!string.Equals(actual, expectedSha256, StringComparison.OrdinalIgnoreCase))
                        {
                            File.Delete(downloaded);
                            throw new InvalidOperationException($"SHA-256 校验未通过（预期 {expectedSha256!.Substring(0, Math.Min(12, expectedSha256.Length))}...）");
                        }
                    }
                    return downloaded;
                }
                catch (Exception ex) when (!(ex is OperationCanceledException))
                {
                    var host = Uri.TryCreate(url, UriKind.Absolute, out var u) ? u.Host : url;
                    errors.Add($"{host}: {ex.Message}");
                }
            }

            throw new InvalidOperationException("所有镜像下载失败：" + string.Join(" | ", errors));
        }

        private async Task<string> DownloadSingleAsync(
            string url,
            string destinationPath,
            Action<long, long, double>? onProgress,
            CancellationToken ct)
        {
            var partPath = destinationPath + ".part";
            long existingBytes = File.Exists(partPath) ? new FileInfo(partPath).Length : 0;

            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            if (existingBytes > 0)
                req.Headers.Range = new RangeHeaderValue(existingBytes, null);

            using var resp = await _http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);

            if (resp.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable)
            {
                if (File.Exists(partPath)) File.Delete(partPath);
                return await DownloadSingleAsync(url, destinationPath, onProgress, ct);
            }

            if (!resp.IsSuccessStatusCode)
                throw new HttpRequestException($"HTTP {(int)resp.StatusCode}");

            bool isResumed = resp.StatusCode == HttpStatusCode.PartialContent && existingBytes > 0;
            if (!isResumed)
            {
                existingBytes = 0;
                if (File.Exists(partPath)) File.Delete(partPath);
            }

            long contentLength = resp.Content.Headers.ContentLength ?? -1;
            long totalExpected = contentLength > 0 ? existingBytes + contentLength : -1;

            using (var remoteStream = await resp.Content.ReadAsStreamAsync())
            using (var localStream = new FileStream(partPath, isResumed ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.None, 65536, true))
            {
                var buffer = new byte[65536];
                long received = existingBytes;
                var lastTime = DateTime.UtcNow;
                long lastBytes = received;

                int read;
                while ((read = await remoteStream.ReadAsync(buffer, 0, buffer.Length, ct)) > 0)
                {
                    await localStream.WriteAsync(buffer, 0, read, ct);
                    received += read;

                    var now = DateTime.UtcNow;
                    var elapsed = (now - lastTime).TotalSeconds;
                    if (elapsed >= 0.25)
                    {
                        var speed = (received - lastBytes) / elapsed;
                        onProgress?.Invoke(received, totalExpected, speed);
                        lastTime = now;
                        lastBytes = received;
                    }
                }
                onProgress?.Invoke(received, Math.Max(totalExpected, received), 0);
            }

            if (File.Exists(destinationPath)) File.Delete(destinationPath);
            File.Move(partPath, destinationPath);
            return destinationPath;
        }

        public static Task<string> ComputeSha256Async(string filePath)
        {
            return Task.Run(() =>
            {
                using var stream = File.OpenRead(filePath);
                using var sha = SHA256.Create();
                var hash = sha.ComputeHash(stream);
                return BitConverter.ToString(hash).Replace("-", "").ToLowerInvariant();
            });
        }

        public static string FormatBytes(long bytes)
        {
            string[] units = { "B", "KB", "MB", "GB" };
            double val = bytes;
            int idx = 0;
            while (val >= 1024 && idx < units.Length - 1)
            {
                val /= 1024;
                idx++;
            }
            return idx == 0 ? $"{bytes} B" : $"{val:0.0} {units[idx]}";
        }
    }
}
