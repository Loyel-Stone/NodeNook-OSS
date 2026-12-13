using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;

namespace NodeNook.Core.Storage;

public sealed class ReleaseDataDirectory
{
    public string RootPath { get; }

    private ReleaseDataDirectory(string rootPath)
    {
        RootPath = rootPath;
    }

    public static ReleaseDataDirectory Open(string? customHome = null)
    {
        string target;
        if (!string.IsNullOrWhiteSpace(customHome))
        {
            target = Path.GetFullPath(Path.Combine(customHome, "NodeNookPublic"));
        }
        else
        {
            var envHome = Environment.GetEnvironmentVariable("NODENOOK_PUBLIC_TEST_HOME");
            if (!string.IsNullOrWhiteSpace(envHome))
            {
                target = Path.GetFullPath(Path.Combine(envHome, "NodeNookPublic"));
            }
            else
            {
                var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                if (string.IsNullOrWhiteSpace(localAppData))
                    localAppData = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                target = Path.GetFullPath(Path.Combine(localAppData, "NodeNookPublic"));
            }
        }

        if (Directory.Exists(target))
        {
            var info = new DirectoryInfo(target);
            if (info.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw NodeNookException.Storage("无法打开数据目录");
        }
        else if (File.Exists(target))
        {
            throw NodeNookException.Storage("无法打开数据目录");
        }
        else
        {
            Directory.CreateDirectory(target);
        }

        return new ReleaseDataDirectory(target);
    }

    public string Combine(params string[] segments)
    {
        var all = new string[segments.Length + 1];
        all[0] = RootPath;
        Array.Copy(segments, 0, all, 1, segments.Length);
        return Path.Combine(all);
    }
}

public interface INodeConfigurationStorage
{
    IReadOnlyList<NodeConfiguration>? Load();
    void Save(IReadOnlyList<NodeConfiguration> configurations);
}

public sealed class JsonNodeConfigurationStorage : INodeConfigurationStorage
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true
    };

    private sealed class Document
    {
        [JsonPropertyName("version")]
        public int Version { get; set; } = 1;

        [JsonPropertyName("nodes")]
        public List<NodeConfiguration> Nodes { get; set; } = [];
    }

    public string DirectoryPath { get; }
    public string FilePath => Path.Combine(DirectoryPath, "nodes.json");

    public JsonNodeConfigurationStorage(string directoryPath)
    {
        DirectoryPath = directoryPath;
    }

    public IReadOnlyList<NodeConfiguration>? Load()
    {
        try
        {
            if (!Directory.Exists(DirectoryPath)) return null;
            if (new DirectoryInfo(DirectoryPath).Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw Failure();
            if (!File.Exists(FilePath)) return null;
            var fi = new FileInfo(FilePath);
            if (fi.Attributes.HasFlag(FileAttributes.ReparsePoint) || fi.Length > 1_048_576)
                throw Failure();

            var bytes = File.ReadAllBytes(FilePath);
            var doc = JsonSerializer.Deserialize<Document>(bytes, JsonOptions);
            if (doc is null || doc.Version != 1 || doc.Nodes.Count > 100 ||
                doc.Nodes.Select(n => n.Id).Distinct().Count() != doc.Nodes.Count)
            {
                throw Failure();
            }

            foreach (var node in doc.Nodes) node.Validate();
            return doc.Nodes;
        }
        catch (NodeNookException)
        {
            throw;
        }
        catch
        {
            throw Failure();
        }
    }

    public void Save(IReadOnlyList<NodeConfiguration> configurations)
    {
        if (configurations.Count > 100 || configurations.Select(n => n.Id).Distinct().Count() != configurations.Count)
            throw Failure();
        foreach (var node in configurations) node.Validate();

        var doc = new Document { Version = 1, Nodes = [.. configurations] };
        var data = JsonSerializer.SerializeToUtf8Bytes(doc, JsonOptions);
        if (data.Length > 1_048_576) throw Failure();

        try
        {
            LocalWorkspaceBackup.WriteAtomic(data, FilePath);
        }
        catch
        {
            throw Failure();
        }
    }

    private static NodeNookException Failure() =>
        NodeNookException.Storage("本地服务器配置无法读取或保存。原文件不会被自动重置；请检查 .local/nodes.json 的格式与访问权限。");
}

public sealed class WorkspaceBackupArchive
{
    public const string ExpectedMarker = "NodeNookPublic-Workspace-v2";
    public const int MaximumArchiveBytes = 2_097_152;

    [JsonPropertyName("appMarker")]
    public string AppMarker { get; set; } = ExpectedMarker;

    [JsonPropertyName("nodes")]
    public List<NodeConfiguration> Nodes { get; set; } = [];

    public void Validate()
    {
        if (!string.Equals(AppMarker, ExpectedMarker, StringComparison.Ordinal) ||
            Nodes.Count > 100 ||
            Nodes.Select(n => n.Id).Distinct().Count() != Nodes.Count)
        {
            throw NodeNookException.Storage("不支持的备份或重复服务器。");
        }
        foreach (var node in Nodes) node.Validate();
    }
}

public static class LocalWorkspaceBackup
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    public static byte[] EncodeArchive(IReadOnlyList<NodeConfiguration> nodes)
    {
        var archive = new WorkspaceBackupArchive { Nodes = [.. nodes] };
        archive.Validate();
        var data = JsonSerializer.SerializeToUtf8Bytes(archive, JsonOptions);
        if (data.Length > WorkspaceBackupArchive.MaximumArchiveBytes)
            throw NodeNookException.ResponseTooLarge();
        return data;
    }

    public static WorkspaceBackupArchive DecodeArchive(byte[] data)
    {
        if (data.Length > WorkspaceBackupArchive.MaximumArchiveBytes)
            throw NodeNookException.ResponseTooLarge();
        var archive = JsonSerializer.Deserialize<WorkspaceBackupArchive>(data, JsonOptions)
            ?? throw NodeNookException.Storage("不支持的备份或重复服务器。");
        archive.Validate();
        return archive;
    }

    public static void WriteAtomic(byte[] data, string destinationPath)
    {
        if (string.IsNullOrWhiteSpace(destinationPath))
            throw NodeNookException.Storage("目标路径无效。");

        var fullPath = Path.GetFullPath(destinationPath);
        var parent = Path.GetDirectoryName(fullPath)
            ?? throw NodeNookException.Storage("无法打开目标导出目录。");

        Directory.CreateDirectory(parent);
        if (new DirectoryInfo(parent).Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw NodeNookException.Storage("无法打开目标导出目录。");

        if (File.Exists(fullPath))
        {
            var existing = new FileInfo(fullPath);
            if (existing.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw NodeNookException.Storage("拒绝覆盖符号链接或非常规文件。");
        }

        var tempPath = Path.Combine(parent, ".nodenook-tmp-" + Guid.NewGuid().ToString("N"));
        try
        {
            using (var fs = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                fs.Write(data, 0, data.Length);
                fs.Flush(flushToDisk: true);
            }
            if (!OperatingSystem.IsWindows())
            {
                try { File.SetUnixFileMode(tempPath, UnixFileMode.UserRead | UnixFileMode.UserWrite); }
                catch { /* best effort on non-Windows dev host */ }
            }
            File.Move(tempPath, fullPath, overwrite: true);
        }
        finally
        {
            if (File.Exists(tempPath))
            {
                try { File.Delete(tempPath); } catch { }
            }
        }
    }

    public static byte[] ReadData(string sourcePath, int limit)
    {
        if (limit < 1 || limit > 4_194_304) throw NodeNookException.ResponseTooLarge();
        if (string.IsNullOrWhiteSpace(sourcePath)) throw NodeNookException.Storage("源文件路径无效。");

        var fullPath = Path.GetFullPath(sourcePath);
        if (!File.Exists(fullPath))
            throw NodeNookException.Storage("无法打开所选备份文件（不支持符号链接）。");

        var info = new FileInfo(fullPath);
        if (info.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw NodeNookException.Storage("无法打开所选备份文件（不支持符号链接）。");
        if (info.Length > limit)
            throw NodeNookException.Storage("所选文件不是合法的常规备份文件或体积超过 2 MiB。");

        var data = File.ReadAllBytes(fullPath);
        if (data.Length > limit) throw NodeNookException.ResponseTooLarge();
        return data;
    }
}

public enum WorkspaceEncryptionErrorKind
{
    WeakPassphrase,
    InvalidEnvelope,
    AuthenticationFailed,
    FileTooLarge,
    CryptoFailure
}

public sealed class WorkspaceEncryptionException : Exception
{
    public WorkspaceEncryptionErrorKind Kind { get; }

    public WorkspaceEncryptionException(WorkspaceEncryptionErrorKind kind) : base(MessageFor(kind))
    {
        Kind = kind;
    }

    private static string MessageFor(WorkspaceEncryptionErrorKind kind) => kind switch
    {
        WorkspaceEncryptionErrorKind.WeakPassphrase => L10n.Text("备份口令至少需要 12 个字符，最多 256 字节，不能包含空字符。"),
        WorkspaceEncryptionErrorKind.InvalidEnvelope => L10n.Text("加密备份格式或加密参数无效。请选择公开版工作区备份。"),
        WorkspaceEncryptionErrorKind.AuthenticationFailed => L10n.Text("口令错误，或备份文件已被修改，未导入任何数据。"),
        WorkspaceEncryptionErrorKind.FileTooLarge => L10n.Text("备份文件超过安全上限。"),
        WorkspaceEncryptionErrorKind.CryptoFailure => L10n.Text("无法生成随机数或派生加密密钥，未保存备份。"),
        _ => L10n.Text("加密备份格式或加密参数无效。请选择公开版工作区备份。")
    };
}

public static class LocalWorkspaceEncryption
{
    public const string Marker = "NodeNookPublic-Encrypted-Workspace-v2";
    public const int MaximumEnvelopeBytes = 4 * ((WorkspaceBackupArchive.MaximumArchiveBytes + 28 + 2) / 3) + 8192;
    private const int DefaultIterations = 200_000;
    private const int NonceSize = 12;
    private const int TagSize = 16;

    private sealed class Header
    {
        // Property order kept alphabetical to match canonical sorted-keys AAD serialization
        [JsonPropertyName("cipher")] public string Cipher { get; set; } = string.Empty;
        [JsonPropertyName("iterations")] public int Iterations { get; set; }
        [JsonPropertyName("kdf")] public string Kdf { get; set; } = string.Empty;
        [JsonPropertyName("marker")] public string Marker { get; set; } = string.Empty;
        [JsonPropertyName("plaintextByteCount")] public int PlaintextByteCount { get; set; }
        [JsonPropertyName("plaintextSHA256")] public string PlaintextSha256 { get; set; } = string.Empty;
        [JsonPropertyName("saltBase64")] public string SaltBase64 { get; set; } = string.Empty;
        [JsonPropertyName("schema")] public int Schema { get; set; }
    }

    private sealed class Envelope
    {
        [JsonPropertyName("combinedCiphertextBase64")] public string CombinedCiphertextBase64 { get; set; } = string.Empty;
        [JsonPropertyName("header")] public Header? Header { get; set; }
    }

    private static readonly JsonSerializerOptions PrettyOptions = new() { WriteIndented = true };
    private static readonly JsonSerializerOptions CompactOptions = new() { WriteIndented = false };

    public static byte[] Encrypt(byte[] plaintext, string passphrase)
    {
        ValidatePassphrase(passphrase);
        if (plaintext.Length > WorkspaceBackupArchive.MaximumArchiveBytes)
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.FileTooLarge);

        _ = LocalWorkspaceBackup.DecodeArchive(plaintext);

        var salt = RandomNumberGenerator.GetBytes(16);
        var nonce = RandomNumberGenerator.GetBytes(NonceSize);
        var header = new Header
        {
            Cipher = "AES-256-GCM",
            Iterations = DefaultIterations,
            Kdf = "PBKDF2-HMAC-SHA256",
            Marker = Marker,
            PlaintextByteCount = plaintext.Length,
            PlaintextSha256 = Convert.ToHexStringLower(SHA256.HashData(plaintext)),
            SaltBase64 = Convert.ToBase64String(salt),
            Schema = 1
        };

        var aad = JsonSerializer.SerializeToUtf8Bytes(header, CompactOptions);
        var key = DeriveKey(passphrase, salt, DefaultIterations);
        try
        {
            var ciphertext = new byte[plaintext.Length];
            var tag = new byte[TagSize];
            using var aes = new AesGcm(key, TagSize);
            aes.Encrypt(nonce, plaintext, ciphertext, tag, aad);

            var combined = new byte[NonceSize + ciphertext.Length + TagSize];
            Buffer.BlockCopy(nonce, 0, combined, 0, NonceSize);
            Buffer.BlockCopy(ciphertext, 0, combined, NonceSize, ciphertext.Length);
            Buffer.BlockCopy(tag, 0, combined, NonceSize + ciphertext.Length, TagSize);

            var envelope = new Envelope
            {
                Header = header,
                CombinedCiphertextBase64 = Convert.ToBase64String(combined)
            };
            return JsonSerializer.SerializeToUtf8Bytes(envelope, PrettyOptions);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
        }
    }

    public static byte[] Decrypt(byte[] envelopeBytes, string passphrase)
    {
        ValidatePassphrase(passphrase);
        if (envelopeBytes.Length > MaximumEnvelopeBytes)
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.FileTooLarge);

        Envelope? envelope;
        try
        {
            envelope = JsonSerializer.Deserialize<Envelope>(envelopeBytes);
        }
        catch
        {
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.InvalidEnvelope);
        }

        if (envelope?.Header is not { } header)
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.InvalidEnvelope);

        if (header.Marker != Marker ||
            header.Schema != 1 ||
            header.Kdf != "PBKDF2-HMAC-SHA256" ||
            header.Cipher != "AES-256-GCM" ||
            header.Iterations is < 10_000 or > 1_000_000 ||
            header.PlaintextByteCount is < 1 or > WorkspaceBackupArchive.MaximumArchiveBytes ||
            header.PlaintextSha256.Length != 64 ||
            !header.PlaintextSha256.All(c => (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')))
        {
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.InvalidEnvelope);
        }

        byte[] salt, combined;
        try
        {
            salt = Convert.FromBase64String(header.SaltBase64);
            combined = Convert.FromBase64String(envelope.CombinedCiphertextBase64);
        }
        catch (FormatException)
        {
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.InvalidEnvelope);
        }

        if (salt.Length != 16 || combined.Length != header.PlaintextByteCount + NonceSize + TagSize)
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.InvalidEnvelope);

        var aad = JsonSerializer.SerializeToUtf8Bytes(header, CompactOptions);
        var key = DeriveKey(passphrase, salt, header.Iterations);
        try
        {
            var nonce = combined.AsSpan(0, NonceSize);
            var ciphertext = combined.AsSpan(NonceSize, header.PlaintextByteCount);
            var tag = combined.AsSpan(NonceSize + header.PlaintextByteCount, TagSize);
            var plaintext = new byte[header.PlaintextByteCount];

            using var aes = new AesGcm(key, TagSize);
            try
            {
                aes.Decrypt(nonce, ciphertext, tag, plaintext, aad);
            }
            catch (CryptographicException)
            {
                throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.AuthenticationFailed);
            }

            if (plaintext.Length != header.PlaintextByteCount ||
                !string.Equals(Convert.ToHexStringLower(SHA256.HashData(plaintext)), header.PlaintextSha256, StringComparison.Ordinal))
            {
                throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.AuthenticationFailed);
            }

            _ = LocalWorkspaceBackup.DecodeArchive(plaintext);
            return plaintext;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
        }
    }

    private static void ValidatePassphrase(string value)
    {
        if (string.IsNullOrEmpty(value) || value.Length < 12 ||
            Encoding.UTF8.GetByteCount(value) > 256 || value.Contains('\0'))
        {
            throw new WorkspaceEncryptionException(WorkspaceEncryptionErrorKind.WeakPassphrase);
        }
    }

    private static byte[] DeriveKey(string passphrase, byte[] salt, int iterations)
    {
        var passwordBytes = Encoding.UTF8.GetBytes(passphrase);
        try
        {
            return Rfc2898DeriveBytes.Pbkdf2(passwordBytes, salt, iterations, HashAlgorithmName.SHA256, 32);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(passwordBytes);
        }
    }
}
