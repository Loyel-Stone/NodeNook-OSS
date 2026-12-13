using System.Text;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using Tmds.Ssh;

namespace NodeNook.Core.Ssh;

public interface ISshTransport
{
    Task<SshHostKey> ObserveHostKeyAsync(string host, ushort port, CancellationToken cancellationToken = default);
    Task<byte[]> ExecuteAsync(
        NodeConfiguration server,
        string command,
        string? password,
        bool writes,
        int timeoutSeconds = 60,
        CancellationToken cancellationToken = default);
}

public sealed class TmdsSshTransport : ISshTransport
{
    public const int MaxCommandBytes = 131_072;
    public const int MaxOutputBytes = 131_072;

    public static void ValidateCommand(string command)
    {
        if (string.IsNullOrEmpty(command) ||
            Encoding.UTF8.GetByteCount(command) > MaxCommandBytes ||
            command.Contains('\0'))
        {
            throw NodeNookException.Configuration("请检查服务器 IP、SSH 用户和操作内容。");
        }
    }

    private static string? FormatOpenSshPublicKey(Tmds.Ssh.PublicKey? key)
    {
        if (key is null) return null;
        var text = key.ToString();
        if (string.IsNullOrWhiteSpace(text)) return null;
        if (text.StartsWith("ssh-ed25519 ", StringComparison.Ordinal)) return text;
        if (string.Equals(key.Type.ToString(), "ssh-ed25519", StringComparison.Ordinal) && !text.Contains(' '))
            return "ssh-ed25519 " + text;
        return text;
    }

    public static SshClientSettings CreatePinnedSettings(
        NodeConfiguration server,
        string? password,
        out Func<bool> wasHostKeyMismatch)
    {
        server.Validate();
        var expectedKey = new SshHostKey(server.SshHostKey);
        var mismatch = false;
        wasHostKeyMismatch = () => mismatch;

        var credentials = BuildCredentials(server, password);

        var settings = new SshClientSettings
        {
            HostName = server.Host,
            Port = server.SshPort,
            UserName = server.SshUser,
            Credentials = credentials,
            UserKnownHostsFilePaths = [],
            GlobalKnownHostsFilePaths = [],
            UpdateKnownHostsFileAfterAuthentication = false,
            AutoConnect = false,
            AutoReconnect = false,
            ForwardAgent = ForwardMode.Off,
            ForwardX11 = ForwardMode.Off,
            NonInteractive = true,
            ConnectTimeout = TimeSpan.FromSeconds(10),
            KeepAliveInterval = TimeSpan.FromSeconds(10),
            KeepAliveCountMax = 2,
            HostAuthentication = (context, _) =>
            {
                var presented = context.ConnectionInfo.ServerKey?.Key;
                if (FormatOpenSshPublicKey(presented) is { } keyText)
                {
                    try
                    {
                        var normalized = new SshHostKey(keyText);
                        if (normalized.Equals(expectedKey))
                            return ValueTask.FromResult(true);
                    }
                    catch
                    {
                        // Non-Ed25519 or malformed host key fails closed.
                    }
                }
                else if (presented is not null &&
                         string.Equals(presented.Type.ToString(), "ssh-ed25519", StringComparison.Ordinal) &&
                         string.Equals(presented.SHA256FingerPrint, expectedKey.Fingerprint, StringComparison.Ordinal))
                {
                    return ValueTask.FromResult(true);
                }
                mismatch = true;
                return ValueTask.FromResult(false);
            }
        };

        // Restrict server host key algorithms to ssh-ed25519 so pinned Ed25519 identity is negotiated.
        settings.ServerHostKeyAlgorithms = new AlgorithmList { "ssh-ed25519" };

        return settings;
    }

    private static List<Credential> BuildCredentials(NodeConfiguration server, string? password)
    {
        if (!string.IsNullOrEmpty(password))
            return [new PasswordCredential(password)];

        if (!string.IsNullOrEmpty(server.IdentityFile))
        {
            NodeConfiguration.ValidateIdentityFilePath(server.IdentityFile);
            if (!File.Exists(server.IdentityFile))
                throw new MaintenanceException(MaintenanceErrorKind.Rejected);
            return [new PrivateKeyCredential(server.IdentityFile)];
        }

        if (server.UseAgent)
            return [new SshAgentCredentials()];

        throw NodeNookException.Configuration("请选择 SSH 密钥、Agent 或提供 SSH 密码。");
    }

    public async Task<SshHostKey> ObserveHostKeyAsync(string host, ushort port, CancellationToken cancellationToken = default)
    {
        if (!SshHostKey.IsIpAddress(host) || port == 0)
            throw NodeNookException.Configuration("请填写服务器 IP 地址和有效端口。");

        string? capturedKey = null;
        var settings = new SshClientSettings
        {
            HostName = host,
            Port = port,
            UserName = "nodenook-probe",
            Credentials = [new NoCredential()],
            UserKnownHostsFilePaths = [],
            GlobalKnownHostsFilePaths = [],
            UpdateKnownHostsFileAfterAuthentication = false,
            AutoConnect = false,
            AutoReconnect = false,
            NonInteractive = true,
            ConnectTimeout = TimeSpan.FromSeconds(10),
            HostAuthentication = (context, _) =>
            {
                capturedKey = FormatOpenSshPublicKey(context.ConnectionInfo.ServerKey?.Key);
                // Always reject before authentication so no credentials are ever exchanged.
                return ValueTask.FromResult(false);
            }
        };

        settings.ServerHostKeyAlgorithms = new AlgorithmList { "ssh-ed25519" };

        using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        cts.CancelAfter(TimeSpan.FromSeconds(12));

        using var client = new SshClient(settings);
        try
        {
            await client.ConnectAsync(cts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw new MaintenanceException(MaintenanceErrorKind.Cancelled);
        }
        catch (OperationCanceledException)
        {
            throw new MaintenanceException(MaintenanceErrorKind.Timeout);
        }
        catch (Exception) when (capturedKey is not null)
        {
            // Expected: HostAuthentication returned false intentionally after capturing the host key.
        }
        catch (Exception ex)
        {
            throw ClassifyConnectionError(ex, hostKeyMismatch: false);
        }

        if (string.IsNullOrWhiteSpace(capturedKey))
            throw new MaintenanceException(MaintenanceErrorKind.HostKey);

        return new SshHostKey(capturedKey);
    }

    public async Task<byte[]> ExecuteAsync(
        NodeConfiguration server,
        string command,
        string? password,
        bool writes,
        int timeoutSeconds = 60,
        CancellationToken cancellationToken = default)
    {
        if (timeoutSeconds < 1 || timeoutSeconds > 900)
            throw NodeNookException.Configuration("操作等待时间必须在 1–900 秒之间。");
        ValidateCommand(command);

        // Enforce LF newlines for Linux commands
        var normalizedCommand = command.Replace("\r\n", "\n");
        var settings = CreatePinnedSettings(server, password, out var wasHostKeyMismatch);

        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(TimeSpan.FromSeconds(timeoutSeconds));

        using var client = new SshClient(settings);
        var commandStarted = false;
        try
        {
            await client.ConnectAsync(timeoutCts.Token).ConfigureAwait(false);

            var options = new ExecuteOptions
            {
                AllocateTerminal = false,
                ForwardAgent = ForwardMode.Off,
                ForwardX11 = ForwardMode.Off
            };

            commandStarted = true;
            using var process = await client.ExecuteAsync(normalizedCommand, options, timeoutCts.Token).ConfigureAwait(false);

            using var stdout = new BoundedMemoryStream(MaxOutputBytes);
            using var stderr = new BoundedMemoryStream(8192);
            await process.ReadToEndAsync(stdout, stderr, timeoutCts.Token).ConfigureAwait(false);
            var exitCode = await process.GetExitCodeAsync(timeoutCts.Token).ConfigureAwait(false);

            if (exitCode != 0)
            {
                if (writes) throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
                var errText = Encoding.UTF8.GetString(stderr.ToArray());
                throw NodeNookException.Ssh(ClassifyRemoteFailure(errText, exitCode));
            }

            return stdout.ToArray();
        }
        catch (MaintenanceException)
        {
            throw;
        }
        catch (NodeNookException)
        {
            throw;
        }
        catch (OutputLimitExceededException)
        {
            if (writes && commandStarted) throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
            throw NodeNookException.InvalidResponse();
        }
        catch (OperationCanceledException)
        {
            if (writes && commandStarted) throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
            throw new MaintenanceException(cancellationToken.IsCancellationRequested
                ? MaintenanceErrorKind.Cancelled
                : MaintenanceErrorKind.Timeout);
        }
        catch (Exception ex)
        {
            if (writes && commandStarted) throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
            throw ClassifyConnectionError(ex, wasHostKeyMismatch());
        }
    }

    public static Exception ClassifyConnectionError(Exception ex, bool hostKeyMismatch)
    {
        if (hostKeyMismatch) return new MaintenanceException(MaintenanceErrorKind.HostKey, ex);
        var msg = (ex.Message + " " + ex.InnerException?.Message).ToLowerInvariant();
        if (msg.Contains("host key") || msg.Contains("hostkey") || msg.Contains("host authentication"))
            return new MaintenanceException(MaintenanceErrorKind.HostKey, ex);
        if (msg.Contains("auth") || msg.Contains("permission denied") || msg.Contains("credential") || msg.Contains("passphrase"))
            return new MaintenanceException(MaintenanceErrorKind.Authentication, ex);
        if (msg.Contains("timed out") || msg.Contains("timeout"))
            return new MaintenanceException(MaintenanceErrorKind.Timeout, ex);
        if (msg.Contains("refused") || msg.Contains("unreachable") || msg.Contains("reset") || msg.Contains("socket"))
            return NodeNookException.Offline();
        return NodeNookException.Ssh(L10n.Text("SSH 连接失败，请检查服务器地址、端口、凭据与网络状态。"), ex);
    }

    private static string ClassifyRemoteFailure(string stderr, int exitCode)
    {
        var lower = stderr.ToLowerInvariant();
        if (lower.Contains("permission denied") || lower.Contains("authentication failed"))
            return L10n.Text("SSH 认证失败，请检查账户及认证方式。");
        if (lower.Contains("sudo:") || lower.Contains("password is required"))
            return L10n.Text("当前登录账户没有执行此项更改的管理员权限。");
        if (lower.Contains("python3: not found") || lower.Contains("python3: command not found"))
            return L10n.Text("服务器缺少 Python 3，无法执行系统检查。");
        return L10n.Format("远端命令执行失败（退出码 %@）。", exitCode.ToString());
    }

    private sealed class OutputLimitExceededException : Exception { }

    private sealed class BoundedMemoryStream(int maxBytes) : MemoryStream
    {
        public override void Write(byte[] buffer, int offset, int count)
        {
            if (Length + count > maxBytes) throw new OutputLimitExceededException();
            base.Write(buffer, offset, count);
        }

        public override void Write(ReadOnlySpan<byte> buffer)
        {
            if (Length + buffer.Length > maxBytes) throw new OutputLimitExceededException();
            base.Write(buffer);
        }
    }
}
