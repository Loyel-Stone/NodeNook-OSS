using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using NodeNook.Core.Localization;

namespace NodeNook.Core.Models;

public enum NodeNookErrorKind
{
    Configuration,
    Storage,
    CredentialStore,
    Ssh,
    InvalidResponse,
    ResponseTooLarge,
    RedirectBlocked,
    Offline,
    Timeout,
    Transport,
    RemoteConnectionsDisabled
}

public sealed class NodeNookException : Exception
{
    public NodeNookErrorKind Kind { get; }
    public int? NativeCode { get; }

    public NodeNookException(NodeNookErrorKind kind, string message, int? nativeCode = null, Exception? inner = null)
        : base(message, inner)
    {
        Kind = kind;
        NativeCode = nativeCode;
    }

    public static NodeNookException Configuration(string messageKey) => new(NodeNookErrorKind.Configuration, L10n.Text(messageKey));
    public static NodeNookException Storage(string messageKey) => new(NodeNookErrorKind.Storage, L10n.Text(messageKey));
    public static NodeNookException CredentialStore(int code) =>
        new(NodeNookErrorKind.CredentialStore, L10n.Format("凭据保存失败（%@），请检查钥匙串权限。", code.ToString()), code);
    public static NodeNookException Ssh(string message, Exception? inner = null) => new(NodeNookErrorKind.Ssh, message, inner: inner);
    public static NodeNookException InvalidResponse() => new(NodeNookErrorKind.InvalidResponse, L10n.Text("返回的数据无效，未覆盖已有状态。"));
    public static NodeNookException ResponseTooLarge() => new(NodeNookErrorKind.ResponseTooLarge, L10n.Text("响应超过安全上限。"));
    public static NodeNookException RedirectBlocked() => new(NodeNookErrorKind.RedirectBlocked, L10n.Text("已阻止请求重定向。"));
    public static NodeNookException Offline() => new(NodeNookErrorKind.Offline, L10n.Text("服务器无法连接，请检查地址与网络。"));
    public static NodeNookException Timeout() => new(NodeNookErrorKind.Timeout, L10n.Text("连接超时；写入结果可能未知，请先刷新状态。"));
    public static NodeNookException Transport() => new(NodeNookErrorKind.Transport, L10n.Text("连接中断，请重新读取状态。"));
    public static NodeNookException RemoteConnectionsDisabled() => new(NodeNookErrorKind.RemoteConnectionsDisabled, L10n.Text("该连接不符合当前安全要求。"));
}

public enum MaintenanceErrorKind
{
    InvalidPassword,
    LocalTransport,
    Expired,
    IdentityNotConfirmed,
    Rejected,
    HostKey,
    Authentication,
    Timeout,
    Cancelled,
    OutcomeUnknown
}

public sealed class MaintenanceException : Exception
{
    public MaintenanceErrorKind Kind { get; }

    public MaintenanceException(MaintenanceErrorKind kind, Exception? inner = null)
        : base(MessageFor(kind), inner)
    {
        Kind = kind;
    }

    public static string MessageFor(MaintenanceErrorKind kind) => kind switch
    {
        MaintenanceErrorKind.InvalidPassword => L10n.Text("密码不能为空或包含控制字符。"),
        MaintenanceErrorKind.LocalTransport => L10n.Text("无法建立安全认证通道。"),
        MaintenanceErrorKind.Expired => L10n.Text("授权已过期，请重新确认目标及动作。"),
        MaintenanceErrorKind.IdentityNotConfirmed => L10n.Text("请先通过可信渠道确认服务器公钥。"),
        MaintenanceErrorKind.Rejected => L10n.Text("服务器拒绝了操作，请检查权限及前置条件。"),
        MaintenanceErrorKind.HostKey => L10n.Text("服务器身份不匹配，连接已停止。"),
        MaintenanceErrorKind.Authentication => L10n.Text("SSH 认证失败，请检查账户及认证方式。"),
        MaintenanceErrorKind.Timeout => L10n.Text("连接超时，请重新读取状态。"),
        MaintenanceErrorKind.Cancelled => L10n.Text("操作已取消。"),
        MaintenanceErrorKind.OutcomeUnknown => L10n.Text("写入结果未知。请先刷新状态，勿直接重复写入。"),
        _ => L10n.Text("本次操作未完成")
    };
}

public sealed record SshHostKey
{
    private static readonly byte[] Ed25519WirePrefix =
    [
        0, 0, 0, 11,
        (byte)'s', (byte)'s', (byte)'h', (byte)'-', (byte)'e', (byte)'d', (byte)'2', (byte)'5', (byte)'5', (byte)'1', (byte)'9',
        0, 0, 0, 32
    ];

    public string PublicKey { get; }
    public byte[] WireBytes { get; }

    public string Fingerprint
    {
        get
        {
            var hash = SHA256.HashData(WireBytes);
            return "SHA256:" + Convert.ToBase64String(hash).TrimEnd('=');
        }
    }

    public SshHostKey(string input)
    {
        if (string.IsNullOrWhiteSpace(input) || input.Length > 1024)
            throw NodeNookException.Configuration("请粘贴经可信渠道核对的 ssh-ed25519 服务器公钥，不是私钥或指纹字符串。");

        var parts = input.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length < 2 || !string.Equals(parts[0], "ssh-ed25519", StringComparison.Ordinal))
            throw NodeNookException.Configuration("请粘贴经可信渠道核对的 ssh-ed25519 服务器公钥，不是私钥或指纹字符串。");

        byte[] wire;
        try
        {
            wire = Convert.FromBase64String(parts[1]);
        }
        catch (FormatException)
        {
            throw NodeNookException.Configuration("请粘贴经可信渠道核对的 ssh-ed25519 服务器公钥，不是私钥或指纹字符串。");
        }

        if (wire.Length != 51 || !wire.AsSpan(0, Ed25519WirePrefix.Length).SequenceEqual(Ed25519WirePrefix))
            throw NodeNookException.Configuration("请粘贴经可信渠道核对的 ssh-ed25519 服务器公钥，不是私钥或指纹字符串。");

        WireBytes = wire;
        PublicKey = "ssh-ed25519 " + Convert.ToBase64String(wire);
    }

    public bool MatchesConsoleFingerprint(string input) =>
        string.Equals(Fingerprint, input.Trim(), StringComparison.Ordinal);

    public bool Equals(SshHostKey? other) =>
        other is not null && string.Equals(PublicKey, other.PublicKey, StringComparison.Ordinal);

    public override int GetHashCode() => StringComparer.Ordinal.GetHashCode(PublicKey);

    public static bool IsIpAddress(string value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Contains('\0') || value.Contains('%'))
            return false;
        if (!IPAddress.TryParse(value, out var ip))
            return false;
        if (ip.AddressFamily != AddressFamily.InterNetwork && ip.AddressFamily != AddressFamily.InterNetworkV6)
            return false;
        // Reject integer-only IPv4 shorthands like "12345" that IPAddress.TryParse accepts on .NET
        if (ip.AddressFamily == AddressFamily.InterNetwork && value.Count(c => c == '.') != 3)
            return false;
        return true;
    }

    public static string? NormalizeIpAddress(string value)
    {
        if (!IsIpAddress(value)) return null;
        return IPAddress.Parse(value).ToString();
    }
}

public sealed record MaintenanceTarget
{
    public string Address { get; }
    public ushort Port { get; }
    public string User { get; }
    public SshHostKey HostKey { get; }
    public string Identity { get; }

    public MaintenanceTarget(string address, ushort port, string user, SshHostKey hostKey, bool independentlyConfirmed)
    {
        if (!independentlyConfirmed) throw new MaintenanceException(MaintenanceErrorKind.IdentityNotConfirmed);
        NodeConfiguration.ValidateAddress(address, user);
        if (port == 0) throw NodeNookException.Configuration("SSH 端口无效。");
        Address = address;
        Port = port;
        User = user;
        HostKey = hostKey;
        Identity = ComputeSha256Hex($"{address}\n{port}\n{user}\n{hostKey.PublicKey}");
    }

    public static string ComputeSha256Hex(string value)
    {
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(value));
        return Convert.ToHexStringLower(hash);
    }
}

public sealed partial class NodeConfiguration : IEquatable<NodeConfiguration>
{
    [JsonPropertyName("id")]
    public Guid Id { get; set; } = Guid.NewGuid();

    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("notes")]
    public string? Notes { get; set; }

    [JsonPropertyName("host")]
    public string Host { get; set; } = string.Empty;

    [JsonPropertyName("sshPort")]
    public ushort SshPort { get; set; } = 22;

    [JsonPropertyName("sshUser")]
    public string SshUser { get; set; } = "root";

    [JsonPropertyName("sshHostKey")]
    public string SshHostKey { get; set; } = string.Empty;

    [JsonPropertyName("identityFile")]
    public string? IdentityFile { get; set; }

    [JsonPropertyName("useAgent")]
    public bool UseAgent { get; set; }

    [JsonIgnore]
    public string SshEndpoint
    {
        get
        {
            var address = Host.Contains(':') ? $"[{Host}]" : Host;
            return $"{SshUser}@{address}:{SshPort}";
        }
    }

    [JsonIgnore]
    public SshHostKey? ParsedHostKey
    {
        get
        {
            try { return new SshHostKey(SshHostKey); }
            catch { return null; }
        }
    }

    public MaintenanceTarget ToTarget() =>
        new(Host, SshPort, SshUser, new SshHostKey(SshHostKey), independentlyConfirmed: true);

    public NodeConfiguration Clone() => new()
    {
        Id = Id,
        Name = Name,
        Notes = Notes,
        Host = Host,
        SshPort = SshPort,
        SshUser = SshUser,
        SshHostKey = SshHostKey,
        IdentityFile = IdentityFile,
        UseAgent = UseAgent
    };

    public static void ValidateAddress(string host, string user)
    {
        if (!Models.SshHostKey.IsIpAddress(host) || !LinuxUserRegex().IsMatch(user ?? string.Empty))
            throw NodeNookException.Configuration("请填写服务器 IP 地址及有效的 Linux 用户名。");
    }

    public static void ValidateIdentityFilePath(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || path.Length > 1024 ||
            path.Any(c => c == '\0' || char.IsControl(c)))
        {
            throw NodeNookException.Configuration("身份文件需要绝对路径。");
        }
        if (!Path.IsPathFullyQualified(path))
            throw NodeNookException.Configuration("身份文件需要绝对路径。");
    }

    public void Validate()
    {
        ValidateAddress(Host, SshUser);
        if (string.IsNullOrWhiteSpace(Name) || Name.Length > 100 || SshPort == 0)
            throw NodeNookException.Configuration("请填写名称和有效 SSH 端口。");
        if (Notes is not null && (Notes.Length > 2000 || Notes.Contains('\0')))
            throw NodeNookException.Configuration("备注不能超过 2000 个字符或包含空字符。");
        var key = new SshHostKey(SshHostKey);
        SshHostKey = key.PublicKey;
        if (!string.IsNullOrEmpty(IdentityFile))
            ValidateIdentityFilePath(IdentityFile);
        if (UseAgent && !string.IsNullOrEmpty(IdentityFile))
            throw NodeNookException.Configuration("请选择密钥文件或 SSH Agent 其中一种。");
    }

    public bool Equals(NodeConfiguration? other)
    {
        if (other is null) return false;
        return Id == other.Id
            && Name == other.Name
            && Notes == other.Notes
            && Host == other.Host
            && SshPort == other.SshPort
            && SshUser == other.SshUser
            && SshHostKey == other.SshHostKey
            && IdentityFile == other.IdentityFile
            && UseAgent == other.UseAgent;
    }

    public override bool Equals(object? obj) => Equals(obj as NodeConfiguration);
    public override int GetHashCode() => HashCode.Combine(Id, Host, SshPort, SshUser, SshHostKey);

    [GeneratedRegex("^[a-z_][a-z0-9_-]{0,31}$")]
    private static partial Regex LinuxUserRegex();
}

public enum WorkspaceBookmarkKind
{
    Command,
    Panel,
    Service
}

public sealed class WorkspaceBookmark
{
    [JsonPropertyName("id")]
    public Guid Id { get; set; } = Guid.NewGuid();

    [JsonPropertyName("kind")]
    [JsonConverter(typeof(JsonStringEnumConverter<WorkspaceBookmarkKind>))]
    public WorkspaceBookmarkKind Kind { get; set; }

    [JsonPropertyName("name")]
    public string Name { get; set; } = string.Empty;

    [JsonPropertyName("value")]
    public string Value { get; set; } = string.Empty;

    [JsonPropertyName("notes")]
    public string Notes { get; set; } = string.Empty;

    [JsonPropertyName("panelID")]
    public Guid? PanelId { get; set; }

    public void Normalize()
    {
        Name = (Name ?? string.Empty).Trim();
        Value = (Value ?? string.Empty).Trim();
        Notes = (Notes ?? string.Empty).Trim();
    }

    public void Validate()
    {
        Normalize();
        if (string.IsNullOrEmpty(Name) || Encoding.UTF8.GetByteCount(Name) > 128 ||
            Encoding.UTF8.GetByteCount(Notes) > 1024 || Name.Contains('\0') || Notes.Contains('\0'))
        {
            throw NodeNookException.Configuration("请输入名称，并缩短过长的备注。");
        }

        switch (Kind)
        {
            case WorkspaceBookmarkKind.Command:
                var cmdBytes = Encoding.UTF8.GetByteCount(Value);
                if (cmdBytes > 8192) throw NodeNookException.ResponseTooLarge();
                if (string.IsNullOrEmpty(Value) || Value.Contains('\0'))
                    throw NodeNookException.Configuration("请检查服务器 IP、SSH 用户和操作内容。");
                break;
            case WorkspaceBookmarkKind.Panel:
                _ = GetPanelUri();
                break;
            case WorkspaceBookmarkKind.Service:
                if (!Applications.WorkspaceApplication.IsValidUnit(Value))
                    throw NodeNookException.Configuration("请输入有效的 systemd 服务单元。");
                break;
        }
    }

    public Uri GetPanelUri()
    {
        var target = new Network.NetworkDiagnosticTarget(Value, authorized: true);
        return new Uri(target.Url);
    }
}
