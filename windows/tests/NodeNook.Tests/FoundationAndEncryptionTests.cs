using System.Text;
using NodeNook.Core.Credentials;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using NodeNook.Core.Storage;
using Xunit;

namespace NodeNook.Tests;

public sealed class FoundationAndEncryptionTests
{
    private const string ValidEd25519Key =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";

    [Fact]
    public void Localization_HasAlignedBilingualKeysAndWindowsTerminology()
    {
        Assert.True(L10n.EnglishKeys.Count >= 680);
        Assert.Equal(L10n.EnglishKeys.Count, L10n.ChineseKeys.Count);
        foreach (var key in L10n.EnglishKeys.Keys)
        {
            Assert.True(L10n.ChineseKeys.ContainsKey(key), $"Missing zh-Hans key: {key}");
            Assert.False(string.IsNullOrEmpty(L10n.EnglishKeys[key]));
            Assert.False(string.IsNullOrEmpty(L10n.ChineseKeys[key]));
        }

        var prev = L10n.Language;
        try
        {
            L10n.Language = "en";
            Assert.Equal("Overview", L10n.Text("概况"));
            Assert.Contains("Windows Credential Manager", L10n.Text("数据目录：~/Library/Application Support/NodeNookPublic\nSSH 密码保存在此版本独立的钥匙串命名空间。备份只包含服务器配置，不包含密码或私钥。"));
            Assert.Equal("Servers: 3", L10n.Format("%d 台服务器", 3));

            L10n.Language = "zh-Hans";
            Assert.Equal("概况", L10n.Text("概况"));
            Assert.Contains("Windows 凭据管理器", L10n.Text("数据目录：~/Library/Application Support/NodeNookPublic\nSSH 密码保存在此版本独立的钥匙串命名空间。备份只包含服务器配置，不包含密码或私钥。"));
        }
        finally
        {
            L10n.Language = prev;
        }
    }

    [Fact]
    public void SshHostKey_ValidatesStrictEd25519WireFormatAndFingerprint()
    {
        var key = new SshHostKey(ValidEd25519Key + " optional-comment");
        Assert.Equal(ValidEd25519Key, key.PublicKey);
        Assert.StartsWith("SHA256:", key.Fingerprint);
        Assert.DoesNotContain("=", key.Fingerprint);
        Assert.True(key.MatchesConsoleFingerprint("  " + key.Fingerprint + "\n"));

        Assert.Throws<NodeNookException>(() => new SshHostKey("ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ=="));
        Assert.Throws<NodeNookException>(() => new SshHostKey("SHA256:abcdef"));
        Assert.Throws<NodeNookException>(() => new SshHostKey("ssh-ed25519 not-valid-base64!!!"));
    }

    [Fact]
    public void IpValidation_AcceptsV4AndV6RejectsShorthands()
    {
        Assert.True(SshHostKey.IsIpAddress("192.0.2.10"));
        Assert.True(SshHostKey.IsIpAddress("2001:db8::10"));
        Assert.False(SshHostKey.IsIpAddress("12345"));
        Assert.False(SshHostKey.IsIpAddress("example.com"));
        Assert.False(SshHostKey.IsIpAddress("192.0.2.10\0"));
    }

    [Fact]
    public void NodeStorage_PersistsAndValidatesAtomically()
    {
        var dir = Path.Combine(Path.GetTempPath(), "nodenook-test-storage-" + Guid.NewGuid().ToString("N"));
        try
        {
            var storage = new JsonNodeConfigurationStorage(dir);
            Assert.Null(storage.Load());

            var node = new NodeConfiguration
            {
                Name = "Test Server",
                Host = "2001:db8::1",
                SshPort = 2222,
                SshUser = "ubuntu",
                SshHostKey = ValidEd25519Key,
                Notes = "Production-free test note"
            };
            Assert.Equal("ubuntu@[2001:db8::1]:2222", node.SshEndpoint);

            storage.Save([node]);
            var loaded = storage.Load();
            Assert.NotNull(loaded);
            Assert.Single(loaded!);
            Assert.Equal(node, loaded[0]);
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void NodeConfiguration_RejectsConflictingAuthModes()
    {
        var node = new NodeConfiguration
        {
            Name = "Conflict",
            Host = "192.0.2.1",
            SshPort = 22,
            SshUser = "root",
            SshHostKey = ValidEd25519Key,
            IdentityFile = OperatingSystem.IsWindows() ? @"C:\Users\test\.ssh\id_ed25519" : "/tmp/id_ed25519",
            UseAgent = true
        };
        Assert.Throws<NodeNookException>(() => node.Validate());
    }

    [Fact]
    public void WorkspaceEncryption_RoundTripAndTamperRejection()
    {
        var node = new NodeConfiguration
        {
            Name = "Atlas",
            Host = "192.0.2.10",
            SshPort = 22,
            SshUser = "root",
            SshHostKey = ValidEd25519Key
        };
        var archive = LocalWorkspaceBackup.EncodeArchive([node]);
        var passphrase = "correct-horse-battery-staple";

        var encrypted = LocalWorkspaceEncryption.Encrypt(archive, passphrase);
        var decrypted = LocalWorkspaceEncryption.Decrypt(encrypted, passphrase);
        var decoded = LocalWorkspaceBackup.DecodeArchive(decrypted);
        Assert.Single(decoded.Nodes);
        Assert.Equal(node.Id, decoded.Nodes[0].Id);

        // Wrong passphrase fails authentication
        var wrongEx = Assert.Throws<WorkspaceEncryptionException>(() =>
            LocalWorkspaceEncryption.Decrypt(encrypted, "wrong-passphrase-123456"));
        Assert.Equal(WorkspaceEncryptionErrorKind.AuthenticationFailed, wrongEx.Kind);

        // Weak passphrase rejected
        var weakEx = Assert.Throws<WorkspaceEncryptionException>(() =>
            LocalWorkspaceEncryption.Encrypt(archive, "short"));
        Assert.Equal(WorkspaceEncryptionErrorKind.WeakPassphrase, weakEx.Kind);

        // Tampered AAD header rejected
        var tamperedText = Encoding.UTF8.GetString(encrypted).Replace("200000", "199999");
        var tamperEx = Assert.Throws<WorkspaceEncryptionException>(() =>
            LocalWorkspaceEncryption.Decrypt(Encoding.UTF8.GetBytes(tamperedText), passphrase));
        Assert.Equal(WorkspaceEncryptionErrorKind.AuthenticationFailed, tamperEx.Kind);
    }

    [Fact]
    public async Task CredentialSession_CachesWithinLifetimeAndClearsImmediately()
    {
        var now = DateTimeOffset.UtcNow;
        var session = new SshCredentialSession(TimeSpan.FromMinutes(5), () => now);
        var id = Guid.NewGuid();
        var loads = 0;

        Task<ServerCredential?> Loader(CancellationToken _)
        {
            Interlocked.Increment(ref loads);
            return Task.FromResult<ServerCredential?>(new ServerCredential("s3cr3t-password"));
        }

        var c1 = await session.ReadAsync(id, Loader);
        var c2 = await session.ReadAsync(id, Loader);
        Assert.Equal("s3cr3t-password", c1!.ToPlainString());
        Assert.Equal(c1, c2);
        Assert.Equal(1, loads);

        // Clear invalidates immediately (e.g., lock/sleep/edit)
        session.Clear();
        _ = await session.ReadAsync(id, Loader);
        Assert.Equal(2, loads);

        // Advance past 5-minute TTL
        now = now.AddMinutes(6);
        _ = await session.ReadAsync(id, Loader);
        Assert.Equal(3, loads);
    }
}
