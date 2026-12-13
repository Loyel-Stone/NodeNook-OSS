using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using NodeNook.Core.Models;
using NodeNook.Core.Ssh;
using Xunit;
using Xunit.Abstractions;

namespace NodeNook.Tests;

[Trait("Category", "Loopback")]
public sealed class LoopbackSshAndSftpTests(ITestOutputHelper output)
{
    private static (string Root, ushort DirectPort, ushort DelayedPort, string HostPubKey, string KeyPath, string User)? LoadFixture()
    {
        var root = Environment.GetEnvironmentVariable("NODENOOK_LOOPBACK_DIR");
        if (string.IsNullOrWhiteSpace(root) || !Directory.Exists(root)) return null;
        var directPort = ushort.Parse(File.ReadAllText(Path.Combine(root, "port")).Trim());
        var delayedPort = ushort.Parse(File.ReadAllText(Path.Combine(root, "delayed-port")).Trim());
        var hostParts = File.ReadAllText(Path.Combine(root, "server", "host.pub")).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var hostPubKey = $"{hostParts[0]} {hostParts[1]}";
        var keyPath = Path.Combine(root, "client", "plain");
        var user = Environment.UserName;
        return (root, directPort, delayedPort, hostPubKey, keyPath, user);
    }

    [Fact]
    public async Task Loopback_HostKeyObservePinMismatchKeyAndAgentAuth()
    {
        var fx = LoadFixture();
        if (fx is null) return;
        var f = fx.Value;

        var transport = new TmdsSshTransport();

        // 1. Pre-auth host key discovery
        var observed = await transport.ObserveHostKeyAsync("127.0.0.1", f.DirectPort);
        Assert.Equal(f.HostPubKey, observed.PublicKey);

        // 2. Wrong host key pin must fail closed
        var badPinNode = new NodeConfiguration
        {
            Name = "BadPin",
            Host = "127.0.0.1",
            SshPort = f.DirectPort,
            SshUser = f.User,
            SshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            IdentityFile = f.KeyPath
        };
        var hostKeyEx = await Assert.ThrowsAsync<MaintenanceException>(() =>
            transport.ExecuteAsync(badPinNode, "echo should-not-run", null, false));
        Assert.Equal(MaintenanceErrorKind.HostKey, hostKeyEx.Kind);

        // 3. Direct private key authentication
        var keyNode = new NodeConfiguration
        {
            Name = "KeyAuth",
            Host = "127.0.0.1",
            SshPort = f.DirectPort,
            SshUser = f.User,
            SshHostKey = f.HostPubKey,
            IdentityFile = f.KeyPath
        };
        var outBytes = await transport.ExecuteAsync(keyNode, "echo NODENOOK_KEY_OK", null, false);
        Assert.Equal("NODENOOK_KEY_OK", Encoding.UTF8.GetString(outBytes).Trim());

        // 4. SSH Agent authentication (encrypted key unlocked in isolated ssh-agent via SSH_AUTH_SOCK)
        var agentNode = new NodeConfiguration
        {
            Name = "AgentAuth",
            Host = "127.0.0.1",
            SshPort = f.DirectPort,
            SshUser = f.User,
            SshHostKey = f.HostPubKey,
            UseAgent = true
        };
        var agentBytes = await transport.ExecuteAsync(agentNode, "echo NODENOOK_AGENT_OK", null, false);
        Assert.Equal("NODENOOK_AGENT_OK", Encoding.UTF8.GetString(agentBytes).Trim());
    }

    [Fact]
    public async Task Loopback_InteractivePtyRunsAndExitsCleanly()
    {
        var fx = LoadFixture();
        if (fx is null) return;
        var f = fx.Value;

        var node = new NodeConfiguration
        {
            Name = "PtyNode",
            Host = "127.0.0.1",
            SshPort = f.DirectPort,
            SshUser = f.User,
            SshHostKey = f.HostPubKey,
            IdentityFile = f.KeyPath
        };

        var received = new MemoryStream();
        var endedTcs = new TaskCompletionSource<int?>();
        using var session = await WorkspaceTerminalSession.ConnectAsync(
            node, null, "printf '\\033[32mPTY_OK\\033[0m\\n'", 80, 24,
            chunk => { lock (received) received.Write(chunk, 0, chunk.Length); },
            code => endedTcs.TrySetResult(code));

        var exitCode = await endedTcs.Task.WaitAsync(TimeSpan.FromSeconds(10));
        var text = Encoding.UTF8.GetString(received.ToArray());
        Assert.Equal(0, exitCode);
        Assert.Contains("PTY_OK", text);
    }

    [Fact]
    public async Task Loopback_SftpLifecycleAnd20msDelayedBenchmark()
    {
        var fx = LoadFixture();
        if (fx is null) return;
        var f = fx.Value;

        var directNode = new NodeConfiguration
        {
            Name = "SftpDirect",
            Host = "127.0.0.1",
            SshPort = f.DirectPort,
            SshUser = f.User,
            SshHostKey = f.HostPubKey,
            IdentityFile = f.KeyPath
        };

        var delayedNode = new NodeConfiguration
        {
            Name = "SftpDelayed",
            Host = "127.0.0.1",
            SshPort = f.DelayedPort,
            SshUser = f.User,
            SshHostKey = f.HostPubKey,
            IdentityFile = f.KeyPath
        };

        var sftp = new TmdsWorkspaceSftpService();
        var remoteWork = Path.Combine(f.Root, "workspace-sftp-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(remoteWork);

        // 1. Browse, Mkdir, Upload, Overwrite Protection, Download, Rename, Remove
        var dir = await sftp.PerformAsync(new BrowseAction(remoteWork), directNode, null);
        Assert.NotNull(dir);
        Assert.Empty(dir!.Files);

        var subDir = WorkspaceRemotePath.Child("sub", dir.Path);
        var afterMkdir = await sftp.PerformAsync(new MakeDirectoryAction(subDir), directNode, null, readBackIn: dir.Path);
        Assert.Contains(afterMkdir!.Files, x => x.Name == "sub" && x.Kind == WorkspaceRemoteFileKind.Directory);

        var localSrc = Path.Combine(f.Root, "sample.bin");
        var sampleData = RandomNumberGenerator.GetBytes(64 * 1024);
        await File.WriteAllBytesAsync(localSrc, sampleData);

        var remoteFile = WorkspaceRemotePath.Child("sample.bin", dir.Path);
        var afterUpload = await sftp.PerformAsync(new UploadAction(localSrc, remoteFile, Overwrite: false), directNode, null, readBackIn: dir.Path);
        Assert.Contains(afterUpload!.Files, x => x.Name == "sample.bin" && x.Bytes == (ulong)sampleData.Length);

        // Overwrite=false must reject existing file
        var rejectEx = await Assert.ThrowsAsync<WorkspaceFileException>(() =>
            sftp.PerformAsync(new UploadAction(localSrc, remoteFile, Overwrite: false), directNode, null));
        Assert.Equal(WorkspaceFileErrorKind.Rejected, rejectEx.Kind);

        // Overwrite=true replaces safely via staging
        var updatedData = RandomNumberGenerator.GetBytes(32 * 1024);
        await File.WriteAllBytesAsync(localSrc, updatedData);
        var afterOverwrite = await sftp.PerformAsync(new UploadAction(localSrc, remoteFile, Overwrite: true), directNode, null, readBackIn: dir.Path);
        Assert.Contains(afterOverwrite!.Files, x => x.Name == "sample.bin" && x.Bytes == (ulong)updatedData.Length);

        // Download & verify SHA-256
        var localDl = Path.Combine(f.Root, "downloaded.bin");
        await sftp.PerformAsync(new DownloadAction(remoteFile, localDl, Overwrite: false), directNode, null);
        Assert.Equal(SHA256.HashData(updatedData), SHA256.HashData(await File.ReadAllBytesAsync(localDl)));

        // Rename + same-session readback
        var renamedFile = WorkspaceRemotePath.Child("renamed.bin", dir.Path);
        var afterRename = await sftp.PerformAsync(new RenameAction(remoteFile, renamedFile), directNode, null, readBackIn: dir.Path);
        Assert.Contains(afterRename!.Files, x => x.Name == "renamed.bin");
        Assert.DoesNotContain(afterRename.Files, x => x.Name == "sample.bin");

        // Remove file & empty dir + same-session readback
        _ = await sftp.PerformAsync(new RemoveAction(renamedFile, IsDirectory: false), directNode, null, readBackIn: dir.Path);
        var afterClean = await sftp.PerformAsync(new RemoveAction(subDir, IsDirectory: true), directNode, null, readBackIn: dir.Path);
        Assert.Empty(afterClean!.Files);

        // 2. Representative 10 MiB SFTP benchmark (direct loopback + 20 ms delayed subsystem)
        var tenMiB = RandomNumberGenerator.GetBytes(10 * 1024 * 1024);
        var tenSrc = Path.Combine(f.Root, "10m.bin");
        await File.WriteAllBytesAsync(tenSrc, tenMiB);
        var expectedHash = SHA256.HashData(tenMiB);

        async Task<(double UpMs, double DownMs)> MeasureAsync(NodeConfiguration target, string tag)
        {
            var rPath = WorkspaceRemotePath.Child($"bench-{tag}.bin", dir.Path);
            var lDst = Path.Combine(f.Root, $"bench-{tag}-dl.bin");

            var sw = Stopwatch.StartNew();
            await sftp.PerformAsync(new UploadAction(tenSrc, rPath, Overwrite: true), target, null);
            sw.Stop();
            var upMs = sw.Elapsed.TotalMilliseconds;

            sw.Restart();
            await sftp.PerformAsync(new DownloadAction(rPath, lDst, Overwrite: true), target, null);
            sw.Stop();
            var downMs = sw.Elapsed.TotalMilliseconds;

            Assert.Equal(expectedHash, SHA256.HashData(await File.ReadAllBytesAsync(lDst)));
            await sftp.PerformAsync(new RemoveAction(rPath, IsDirectory: false), target, null);
            return (upMs, downMs);
        }

        var direct = await MeasureAsync(directNode, "direct");
        var delayed = await MeasureAsync(delayedNode, "delayed");

        output.WriteLine($"[Tmds.Ssh 10 MiB Direct Loopback] Upload: {direct.UpMs:F1} ms | Download: {direct.DownMs:F1} ms");
        output.WriteLine($"[Tmds.Ssh 10 MiB 20ms Delayed]    Upload: {delayed.UpMs:F1} ms | Download: {delayed.DownMs:F1} ms");
    }

    [Fact]
    public async Task Loopback_SftpOverwriteInterruptionPreservesOriginalAndCleansStaging()
    {
        var fx = LoadFixture();
        if (fx is null) return;
        var f = fx.Value;

        var delayedNode = new NodeConfiguration
        {
            Name = "SftpInterrupt",
            Host = "127.0.0.1",
            SshPort = f.DelayedPort,
            SshUser = f.User,
            SshHostKey = f.HostPubKey,
            IdentityFile = f.KeyPath
        };
        var directNode = delayedNode.Clone();
        directNode.SshPort = f.DirectPort;

        var sftp = new TmdsWorkspaceSftpService();
        var remoteWork = Path.Combine(f.Root, "workspace-interrupt-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(remoteWork);

        // 1. Seed an existing important remote file
        var originalBytes = RandomNumberGenerator.GetBytes(128 * 1024);
        var originalHash = SHA256.HashData(originalBytes);
        var targetFile = Path.Combine(remoteWork, "important.bin");
        await File.WriteAllBytesAsync(targetFile, originalBytes);

        // 2. Start a 10 MiB overwrite upload over the 20ms-delayed subsystem and cancel mid-transfer
        //    (deterministically once the remote staging file has been created and started receiving bytes)
        var replacementBytes = RandomNumberGenerator.GetBytes(10 * 1024 * 1024);
        var localReplacement = Path.Combine(f.Root, "replacement-10m.bin");
        await File.WriteAllBytesAsync(localReplacement, replacementBytes);

        using var cts = new CancellationTokenSource();
        var remoteDest = WorkspaceRemotePath.Child("important.bin", remoteWork);
        var uploadTask = sftp.PerformAsync(
            new UploadAction(localReplacement, remoteDest, Overwrite: true),
            delayedNode, null, cancellationToken: cts.Token);

        var stagingObserved = false;
        var deadline = DateTime.UtcNow.AddSeconds(10);
        while (DateTime.UtcNow < deadline && !uploadTask.IsCompleted)
        {
            var staging = Directory.GetFiles(remoteWork, ".nodenook-upload-*").FirstOrDefault();
            if (staging is not null && new FileInfo(staging).Length > 0)
            {
                stagingObserved = true;
                cts.Cancel();
                break;
            }
            await Task.Delay(15);
        }
        Assert.True(stagingObserved, "Expected staging file to be created and actively receiving bytes before cancel");

        var ex = await Assert.ThrowsAsync<MaintenanceException>(() => uploadTask);
        Assert.Equal(MaintenanceErrorKind.OutcomeUnknown, ex.Kind);

        // 3. Original file MUST remain 100% intact (exact SHA-256)
        Assert.True(File.Exists(targetFile));
        Assert.Equal(originalHash, SHA256.HashData(await File.ReadAllBytesAsync(targetFile)));

        // 4. Verify no orphan staging/backup files remain after cleanup
        var remaining = Directory.GetFileSystemEntries(remoteWork).Select(Path.GetFileName).ToList();
        Assert.Single(remaining);
        Assert.Equal("important.bin", remaining[0]);

        // 5. Attempting Overwrite=true onto an existing directory must reject cleanly without corrupting the directory
        var subDir = Path.Combine(remoteWork, "protected-dir");
        Directory.CreateDirectory(subDir);
        var dirReject = await Assert.ThrowsAsync<WorkspaceFileException>(() =>
            sftp.PerformAsync(new UploadAction(localReplacement, WorkspaceRemotePath.Child("protected-dir", remoteWork), Overwrite: true), directNode, null));
        Assert.Equal(WorkspaceFileErrorKind.Rejected, dirReject.Kind);
        Assert.True(Directory.Exists(subDir));
    }

    [Fact]
    public async Task Loopback_PasswordAuthenticationAcceptsValidAndRejectsInvalid()
    {
        var portText = Environment.GetEnvironmentVariable("NODENOOK_PASSWORD_PORT");
        var hostKey = Environment.GetEnvironmentVariable("NODENOOK_PASSWORD_HOSTKEY");
        var user = Environment.GetEnvironmentVariable("NODENOOK_PASSWORD_USER");
        var pass = Environment.GetEnvironmentVariable("NODENOOK_PASSWORD_SECRET");
        if (string.IsNullOrWhiteSpace(portText) || string.IsNullOrWhiteSpace(hostKey) ||
            string.IsNullOrWhiteSpace(user) || string.IsNullOrWhiteSpace(pass))
        {
            return;
        }

        var port = ushort.Parse(portText);
        var transport = new TmdsSshTransport();

        // Pre-auth host key discovery matches
        var observed = await transport.ObserveHostKeyAsync("127.0.0.1", port);
        Assert.Equal(hostKey, observed.PublicKey);

        var node = new NodeConfiguration
        {
            Name = "PasswordNode",
            Host = "127.0.0.1",
            SshPort = port,
            SshUser = user,
            SshHostKey = hostKey
        };

        // Valid password succeeds
        var ok = await transport.ExecuteAsync(node, "echo PASS_AUTH_OK", pass, writes: false);
        Assert.Equal("PASS_AUTH_OK", Encoding.UTF8.GetString(ok).Trim());

        // Wrong password fails closed with Authentication error
        var authEx = await Assert.ThrowsAsync<MaintenanceException>(() =>
            transport.ExecuteAsync(node, "echo SHOULD_FAIL", "wrong-password-999", writes: false));
        Assert.Equal(MaintenanceErrorKind.Authentication, authEx.Kind);
    }

    [Fact]
    public async Task WindowsLoopback_PasswordKeyAgentPtyAndSftp()
    {
        var root = Environment.GetEnvironmentVariable("NODENOOK_WIN_LOOPBACK_DIR");
        var directPortText = Environment.GetEnvironmentVariable("NODENOOK_WIN_DIRECT_PORT");
        var delayedPortText = Environment.GetEnvironmentVariable("NODENOOK_WIN_DELAYED_PORT");
        var hostKey = Environment.GetEnvironmentVariable("NODENOOK_WIN_HOSTKEY");
        var user = Environment.GetEnvironmentVariable("NODENOOK_WIN_USER");
        var pass = Environment.GetEnvironmentVariable("NODENOOK_WIN_PASS");
        var plainKey = Environment.GetEnvironmentVariable("NODENOOK_WIN_PLAIN_KEY");
        var sftpLocalRoot = Environment.GetEnvironmentVariable("NODENOOK_WIN_SFTP_ROOT");
        if (string.IsNullOrWhiteSpace(root) || string.IsNullOrWhiteSpace(directPortText) ||
            string.IsNullOrWhiteSpace(delayedPortText) || string.IsNullOrWhiteSpace(hostKey) ||
            string.IsNullOrWhiteSpace(user) || string.IsNullOrWhiteSpace(pass) ||
            string.IsNullOrWhiteSpace(plainKey) || string.IsNullOrWhiteSpace(sftpLocalRoot))
        {
            return;
        }

        var directPort = ushort.Parse(directPortText);
        var delayedPort = ushort.Parse(delayedPortText);
        var transport = new TmdsSshTransport();

        // 1. Pre-auth Ed25519 host key observe + bad pin fail-closed
        var observed = await transport.ObserveHostKeyAsync("127.0.0.1", directPort);
        Assert.Equal(hostKey, observed.PublicKey);

        var badPinNode = new NodeConfiguration
        {
            Name = "WinBadPin",
            Host = "127.0.0.1",
            SshPort = directPort,
            SshUser = user,
            SshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            IdentityFile = plainKey
        };
        var hostKeyEx = await Assert.ThrowsAsync<MaintenanceException>(() =>
            transport.ExecuteAsync(badPinNode, "echo NOPE", null, false));
        Assert.Equal(MaintenanceErrorKind.HostKey, hostKeyEx.Kind);

        // 2. Password authentication (valid PASS + invalid rejected)
        var passNode = new NodeConfiguration
        {
            Name = "WinPass",
            Host = "127.0.0.1",
            SshPort = directPort,
            SshUser = user,
            SshHostKey = hostKey
        };
        var passOut = await transport.ExecuteAsync(passNode, "echo WIN_PASS_OK", pass, false);
        Assert.Equal("WIN_PASS_OK", Encoding.UTF8.GetString(passOut).Trim());
        var passBadEx = await Assert.ThrowsAsync<MaintenanceException>(() =>
            transport.ExecuteAsync(passNode, "echo NOPE", "wrong-pass", false));
        Assert.Equal(MaintenanceErrorKind.Authentication, passBadEx.Kind);

        // 3. Direct private key authentication
        var keyNode = new NodeConfiguration
        {
            Name = "WinKey",
            Host = "127.0.0.1",
            SshPort = directPort,
            SshUser = user,
            SshHostKey = hostKey,
            IdentityFile = plainKey
        };
        var keyOut = await transport.ExecuteAsync(keyNode, "echo WIN_KEY_OK", null, false);
        Assert.Equal("WIN_KEY_OK", Encoding.UTF8.GetString(keyOut).Trim());

        // 4. SSH Agent authentication (on Windows: native \\.\pipe\openssh-ssh-agent with SSH_AUTH_SOCK unset!)
        var agentNode = new NodeConfiguration
        {
            Name = "WinAgent",
            Host = "127.0.0.1",
            SshPort = directPort,
            SshUser = user,
            SshHostKey = hostKey,
            UseAgent = true
        };
        var agentOut = await transport.ExecuteAsync(agentNode, "echo WIN_AGENT_OK", null, false);
        Assert.Equal("WIN_AGENT_OK", Encoding.UTF8.GetString(agentOut).Trim());
        output.WriteLine($"[SSH Auth] HostKey observe + bad-pin + Password + Key + Agent ({(OperatingSystem.IsWindows() ? @"\\.\pipe\openssh-ssh-agent" : "SSH_AUTH_SOCK")}): PASS");

        // 5. Interactive PTY shell: connect, resize, send input, verify echoed output & resize dims, exit 0
        var ptyBuf = new MemoryStream();
        var ptyEnded = new TaskCompletionSource<int?>();
        using (var pty = await WorkspaceTerminalSession.ConnectAsync(
            agentNode, null, null, 80, 24,
            chunk => { lock (ptyBuf) ptyBuf.Write(chunk, 0, chunk.Length); },
            code => ptyEnded.TrySetResult(code)))
        {
            await Task.Delay(150);
            pty.Resize(104, 30);
            await Task.Delay(100);
            pty.Send(Encoding.UTF8.GetBytes("echo PTY_INPUT_OK\r\nexit\r\n"));
            var exitCode = await ptyEnded.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var ptyText = Encoding.UTF8.GetString(ptyBuf.ToArray());
            Assert.Equal(0, exitCode);
            Assert.Contains("WIN_PTY_READY", ptyText);
            Assert.Contains("PTY_INPUT_OK", ptyText);
            Assert.Contains("PTY_RESIZED=104x30", ptyText);
            output.WriteLine("[Interactive PTY] Connect + Resize(104x30) + Input/Output + Exit 0: PASS");
        }

        // 6. Full SFTP lifecycle (Browse, Mkdir, Upload, Overwrite=false reject, Overwrite=true replace, Download SHA-256, Rename, Remove)
        var sftp = new TmdsWorkspaceSftpService();
        var dir = await sftp.PerformAsync(new BrowseAction("/"), agentNode, null);
        Assert.NotNull(dir);
        Assert.Equal("/", dir!.Path);

        var subDir = WorkspaceRemotePath.Child("win-sub", "/");
        var afterMkdir = await sftp.PerformAsync(new MakeDirectoryAction(subDir), agentNode, null, readBackIn: "/");
        Assert.Contains(afterMkdir!.Files, x => x.Name == "win-sub" && x.Kind == WorkspaceRemoteFileKind.Directory);

        var localSrc = Path.Combine(root, "win-sample.bin");
        var sampleData = RandomNumberGenerator.GetBytes(64 * 1024);
        await File.WriteAllBytesAsync(localSrc, sampleData);

        var remoteFile = WorkspaceRemotePath.Child("win-sample.bin", "/");
        var afterUpload = await sftp.PerformAsync(new UploadAction(localSrc, remoteFile, Overwrite: false), agentNode, null, readBackIn: "/");
        Assert.Contains(afterUpload!.Files, x => x.Name == "win-sample.bin" && x.Bytes == (ulong)sampleData.Length);

        var rejectEx = await Assert.ThrowsAsync<WorkspaceFileException>(() =>
            sftp.PerformAsync(new UploadAction(localSrc, remoteFile, Overwrite: false), agentNode, null));
        Assert.Equal(WorkspaceFileErrorKind.Rejected, rejectEx.Kind);

        var updatedData = RandomNumberGenerator.GetBytes(32 * 1024);
        await File.WriteAllBytesAsync(localSrc, updatedData);
        _ = await sftp.PerformAsync(new UploadAction(localSrc, remoteFile, Overwrite: true), agentNode, null, readBackIn: "/");

        var localDl = Path.Combine(root, "win-downloaded.bin");
        await sftp.PerformAsync(new DownloadAction(remoteFile, localDl, Overwrite: false), agentNode, null);
        Assert.Equal(SHA256.HashData(updatedData), SHA256.HashData(await File.ReadAllBytesAsync(localDl)));

        var renamedFile = WorkspaceRemotePath.Child("win-renamed.bin", "/");
        var afterRename = await sftp.PerformAsync(new RenameAction(remoteFile, renamedFile), agentNode, null, readBackIn: "/");
        Assert.Contains(afterRename!.Files, x => x.Name == "win-renamed.bin");

        _ = await sftp.PerformAsync(new RemoveAction(renamedFile, IsDirectory: false), agentNode, null);
        _ = await sftp.PerformAsync(new RemoveAction(subDir, IsDirectory: true), agentNode, null);
        output.WriteLine("[SFTP Lifecycle] Browse + Mkdir + Upload + Reject + Overwrite + Download SHA-256 + Rename + Remove: PASS");

        // 7. SFTP mid-transfer overwrite interruption preserves original file and cleans staging
        var delayedNode = agentNode.Clone();
        delayedNode.SshPort = delayedPort;
        var origBytes = RandomNumberGenerator.GetBytes(64 * 1024);
        var origHash = SHA256.HashData(origBytes);
        var origDiskPath = Path.Combine(sftpLocalRoot, "protected.bin");
        await File.WriteAllBytesAsync(origDiskPath, origBytes);

        var bigBytes = RandomNumberGenerator.GetBytes(2 * 1024 * 1024);
        var bigSrc = Path.Combine(root, "big-2m.bin");
        await File.WriteAllBytesAsync(bigSrc, bigBytes);

        using var cts = new CancellationTokenSource();
        var uploadTask = sftp.PerformAsync(
            new UploadAction(bigSrc, WorkspaceRemotePath.Child("protected.bin", "/"), Overwrite: true),
            delayedNode, null, cancellationToken: cts.Token);

        var stagingSeen = false;
        var deadline = DateTime.UtcNow.AddSeconds(10);
        while (DateTime.UtcNow < deadline && !uploadTask.IsCompleted)
        {
            var staging = Directory.GetFiles(sftpLocalRoot, ".nodenook-upload-*").FirstOrDefault();
            if (staging is not null && new FileInfo(staging).Length > 0)
            {
                stagingSeen = true;
                cts.Cancel();
                break;
            }
            await Task.Delay(15);
        }
        Assert.True(stagingSeen, "Expected staging upload file before cancellation");

        var cancelEx = await Assert.ThrowsAsync<MaintenanceException>(() => uploadTask);
        Assert.Equal(MaintenanceErrorKind.OutcomeUnknown, cancelEx.Kind);
        Assert.Equal(origHash, SHA256.HashData(await File.ReadAllBytesAsync(origDiskPath)));
        Assert.Empty(Directory.GetFiles(sftpLocalRoot, ".nodenook-upload-*"));
        output.WriteLine("[SFTP Overwrite Interruption] Original SHA-256 preserved + zero orphan staging files: PASS");
    }
}
