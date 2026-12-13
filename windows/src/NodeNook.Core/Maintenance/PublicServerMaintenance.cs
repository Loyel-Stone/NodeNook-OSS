using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using NodeNook.Core.Applications;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;

namespace NodeNook.Core.Maintenance;

public enum MaintenanceAction
{
    EnableBBR,
    SetTimezoneUTC,
    EnableTimeSync,
    StartFail2ban,
    Initialize,
    PersistBBR,
    ConfigureSwap,
    SetTimezone,
    InstallFail2ban,
    AllowSSHFirewall,
    RefreshPackages,
    UpgradePackages,
    ServiceStart,
    ServiceStop,
    ServiceRestart
}

public static class MaintenanceActionExtensions
{
    public static string WireName(this MaintenanceAction action) => action switch
    {
        MaintenanceAction.EnableBBR => "enableBBR",
        MaintenanceAction.SetTimezoneUTC => "setTimezoneUTC",
        MaintenanceAction.EnableTimeSync => "enableTimeSync",
        MaintenanceAction.StartFail2ban => "startFail2ban",
        MaintenanceAction.Initialize => "initialize",
        MaintenanceAction.PersistBBR => "persistBBR",
        MaintenanceAction.ConfigureSwap => "configureSwap",
        MaintenanceAction.SetTimezone => "setTimezone",
        MaintenanceAction.InstallFail2ban => "installFail2ban",
        MaintenanceAction.AllowSSHFirewall => "allowSSHFirewall",
        MaintenanceAction.RefreshPackages => "refreshPackages",
        MaintenanceAction.UpgradePackages => "upgradePackages",
        MaintenanceAction.ServiceStart => "serviceStart",
        MaintenanceAction.ServiceStop => "serviceStop",
        MaintenanceAction.ServiceRestart => "serviceRestart",
        _ => action.ToString()
    };

    public static MaintenanceAction? FromWireName(string? wire) => wire switch
    {
        "enableBBR" => MaintenanceAction.EnableBBR,
        "setTimezoneUTC" => MaintenanceAction.SetTimezoneUTC,
        "enableTimeSync" => MaintenanceAction.EnableTimeSync,
        "startFail2ban" => MaintenanceAction.StartFail2ban,
        "initialize" => MaintenanceAction.Initialize,
        "persistBBR" => MaintenanceAction.PersistBBR,
        "configureSwap" => MaintenanceAction.ConfigureSwap,
        "setTimezone" => MaintenanceAction.SetTimezone,
        "installFail2ban" => MaintenanceAction.InstallFail2ban,
        "allowSSHFirewall" => MaintenanceAction.AllowSSHFirewall,
        "refreshPackages" => MaintenanceAction.RefreshPackages,
        "upgradePackages" => MaintenanceAction.UpgradePackages,
        "serviceStart" => MaintenanceAction.ServiceStart,
        "serviceStop" => MaintenanceAction.ServiceStop,
        "serviceRestart" => MaintenanceAction.ServiceRestart,
        _ => null
    };

    public static string Title(this MaintenanceAction action) => action switch
    {
        MaintenanceAction.EnableBBR => L10n.Text("启用 BBR / fq（本次运行）"),
        MaintenanceAction.SetTimezoneUTC => L10n.Text("设置时区为 UTC"),
        MaintenanceAction.EnableTimeSync => L10n.Text("启用时间同步"),
        MaintenanceAction.StartFail2ban => L10n.Text("启动已安装的 Fail2ban"),
        MaintenanceAction.Initialize => L10n.Text("执行初始化方案"),
        MaintenanceAction.PersistBBR => L10n.Text("启用并持久化 BBR / fq"),
        MaintenanceAction.ConfigureSwap => L10n.Text("创建并持久化 Swap"),
        MaintenanceAction.SetTimezone => L10n.Text("设置系统时区"),
        MaintenanceAction.InstallFail2ban => L10n.Text("安装并配置 SSH 防护"),
        MaintenanceAction.AllowSSHFirewall => L10n.Text("在现有 UFW 中放行当前 SSH"),
        MaintenanceAction.RefreshPackages => L10n.Text("刷新软件更新索引"),
        MaintenanceAction.UpgradePackages => L10n.Text("下载可用更新包（不安装、不重启）"),
        MaintenanceAction.ServiceStart => L10n.Text("启动所选服务"),
        MaintenanceAction.ServiceStop => L10n.Text("停止所选服务"),
        MaintenanceAction.ServiceRestart => L10n.Text("重启所选服务"),
        _ => action.ToString()
    };

    public static bool IsLegacyAction(this MaintenanceAction action) => action is
        MaintenanceAction.EnableBBR or MaintenanceAction.SetTimezoneUTC or
        MaintenanceAction.EnableTimeSync or MaintenanceAction.StartFail2ban;
}

public sealed partial record MaintenanceOptions
{
    [JsonPropertyName("persistentBBR")] public bool PersistentBBR { get; init; }
    [JsonPropertyName("swapMiB")] public int SwapMiB { get; init; }
    [JsonPropertyName("timezone")] public string Timezone { get; init; } = string.Empty;
    [JsonPropertyName("enableNTP")] public bool EnableNTP { get; init; } = true;
    [JsonPropertyName("installFail2ban")] public bool InstallFail2ban { get; init; }
    [JsonPropertyName("allowSSHFirewall")] public bool AllowSSHFirewall { get; init; }
    [JsonPropertyName("sshPort")] public ushort SshPort { get; init; } = 22;
    [JsonPropertyName("serviceUnit")] public string ServiceUnit { get; init; } = string.Empty;

    private static readonly int[] AllowedSwapSizes = [0, 512, 1024, 2048, 4096];

    public void Validate()
    {
        if (!AllowedSwapSizes.Contains(SwapMiB) || SshPort == 0 ||
            (!string.IsNullOrEmpty(Timezone) && (Timezone.Length > 80 || !TimezoneRegex().IsMatch(Timezone))) ||
            (!string.IsNullOrEmpty(ServiceUnit) && (ServiceUnit.Length > 100 || !ServiceUnitRegex().IsMatch(ServiceUnit))))
        {
            throw NodeNookException.Configuration("请核对 Swap 大小、时区、SSH 端口或服务名。");
        }
    }

    [GeneratedRegex("^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$")]
    private static partial Regex TimezoneRegex();

    [GeneratedRegex("^[A-Za-z0-9][A-Za-z0-9_.@-]*\\.service$")]
    private static partial Regex ServiceUnitRegex();
}

public sealed record MaintenanceStep(
    [property: JsonPropertyName("title")] string Title,
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("detail")] string Detail);

public sealed record MaintenanceAuthorization(
    string TargetId,
    string HostKey,
    MaintenanceAction Action,
    DateTimeOffset ExpiresAt,
    MaintenanceOptions? Options = null);

public sealed class PublicServerSnapshot
{
    [JsonPropertyName("os")] public string Os { get; set; } = string.Empty;
    [JsonPropertyName("cpu")] public string Cpu { get; set; } = string.Empty;
    [JsonPropertyName("cpuCount")] public int CpuCount { get; set; }
    [JsonPropertyName("memoryTotalBytes")] public long MemoryTotalBytes { get; set; }
    [JsonPropertyName("memoryAvailableBytes")] public long MemoryAvailableBytes { get; set; }
    [JsonPropertyName("diskTotalBytes")] public long DiskTotalBytes { get; set; }
    [JsonPropertyName("diskAvailableBytes")] public long DiskAvailableBytes { get; set; }
    [JsonPropertyName("uptimeSeconds")] public double UptimeSeconds { get; set; }
    [JsonPropertyName("load")] public string Load { get; set; } = string.Empty;
    [JsonPropertyName("congestion")] public string Congestion { get; set; } = string.Empty;
    [JsonPropertyName("defaultQueue")] public string DefaultQueue { get; set; } = string.Empty;
    [JsonPropertyName("interfaceQueue")] public string InterfaceQueue { get; set; } = string.Empty;
    [JsonPropertyName("swapBytes")] public long SwapBytes { get; set; }
    [JsonPropertyName("timezone")] public string Timezone { get; set; } = string.Empty;
    [JsonPropertyName("ntpSynchronized")] public bool? NtpSynchronized { get; set; }
    [JsonPropertyName("fail2ban")] public string Fail2ban { get; set; } = string.Empty;
    [JsonPropertyName("firewall")] public string Firewall { get; set; } = string.Empty;
    [JsonPropertyName("environment")] public string Environment { get; set; } = string.Empty;
    [JsonPropertyName("bbrPersistence")] public string? BbrPersistence { get; set; }
    [JsonPropertyName("bbrQueueReady")] public bool? BbrQueueReady { get; set; }
    [JsonPropertyName("bbrQueueDetails")] public string? BbrQueueDetails { get; set; }
    [JsonPropertyName("bbrPreflightError")] public string? BbrPreflightError { get; set; }
    [JsonPropertyName("swapPersistence")] public string? SwapPersistence { get; set; }
    [JsonPropertyName("sshSecurity")] public string? SshSecurity { get; set; }
    [JsonPropertyName("updateStatus")] public string? UpdateStatus { get; set; }
    [JsonPropertyName("serviceStatus")] public string? ServiceStatus { get; set; }
    [JsonPropertyName("serviceLogs")] public string? ServiceLogs { get; set; }
    [JsonPropertyName("docker")] public WorkspaceDockerSnapshot? Docker { get; set; }
    [JsonPropertyName("certbot")] public WorkspaceCertbotSnapshot? Certbot { get; set; }
    [JsonPropertyName("health")] public string? Health { get; set; }
    [JsonPropertyName("configurationWarnings")] public string? ConfigurationWarnings { get; set; }
    [JsonPropertyName("services")] public List<string>? Services { get; set; }
    [JsonPropertyName("ntpStatus")] public string? NtpStatus { get; set; }
    [JsonPropertyName("sshSessionPort")] public int? SshSessionPort { get; set; }
}

public sealed class PublicMaintenanceReply
{
    [JsonPropertyName("schema")] public int Schema { get; set; }
    [JsonPropertyName("success")] public bool Success { get; set; }
    [JsonPropertyName("outcome")] public string Outcome { get; set; } = string.Empty;
    [JsonPropertyName("error")] public string? Error { get; set; }
    [JsonPropertyName("snapshot")] public PublicServerSnapshot? Snapshot { get; set; }
    [JsonPropertyName("steps")] public List<MaintenanceStep>? Steps { get; set; }

    public static PublicMaintenanceReply Decode(byte[] data)
    {
        if (data.Length > 131_072) throw PublicMaintenanceException.InvalidReply();
        PublicMaintenanceReply? value;
        try
        {
            value = JsonSerializer.Deserialize<PublicMaintenanceReply>(data);
        }
        catch
        {
            throw PublicMaintenanceException.InvalidReply();
        }

        if (value is null || value.Schema != 1)
            throw PublicMaintenanceException.InvalidReply();

        var validOutcome = value.Success
            ? value.Outcome is "read" or "confirmed"
            : value.Outcome is "rejected" or "unknown";
        if (!validOutcome || (value.Success && value.Snapshot is null))
            throw PublicMaintenanceException.InvalidReply();

        if (value.Snapshot is { } s)
        {
            if (s.CpuCount <= 0 ||
                s.MemoryTotalBytes < 0 || s.MemoryAvailableBytes < 0 || s.MemoryAvailableBytes > s.MemoryTotalBytes ||
                s.DiskTotalBytes < 0 || s.DiskAvailableBytes < 0 || s.DiskAvailableBytes > s.DiskTotalBytes ||
                s.SwapBytes < 0 || !double.IsFinite(s.UptimeSeconds) || s.UptimeSeconds < 0)
            {
                throw PublicMaintenanceException.InvalidReply();
            }
        }

        return value;
    }
}

public sealed class PublicMaintenanceException : Exception
{
    public bool IsAuthorization { get; }

    private PublicMaintenanceException(bool isAuth, string message) : base(message) => IsAuthorization = isAuth;

    public static PublicMaintenanceException Authorization() =>
        new(true, L10n.Text("维护授权已过期，或服务器、主机身份、操作不匹配。"));

    public static PublicMaintenanceException InvalidReply() =>
        new(false, L10n.Text("服务器返回的状态无效。写入结果未知时请先重新读取，勿直接重试。"));

    public static string MessageFor(string? detail)
    {
        var code = detail?.Split(':', 2)[0];
        return code switch
        {
            "existing-interface-queue-not-supported" or "existing-interface-queue-not-default" or "existing-interface-filter" =>
                L10n.Text("服务器已有自定义流量控制规则。NodeNook 保留原设置，未自动更改队列。"),
            "ambiguous-default-interface" =>
                L10n.Text("无法确定唯一的默认网络接口，已暂停自动配置。"),
            "administrator-sysctl-conflict" or "unknown-network-configuration" or "unsafe-existing-file" or "unsafe-parent-directory" or "unknown-owned-configuration" =>
                L10n.Text("服务器上的持久网络设置与预期冲突，已保留原配置。"),
            "bbr-unavailable" or "fq-unavailable" =>
                L10n.Text("当前 Linux 内核没有提供可用的 BBR 或 fq，无法启用。"),
            "root-or-passwordless-sudo-required" =>
                L10n.Text("当前登录账户没有执行此项更改的管理员权限。"),
            "existing-inactive-swap-configuration" or "unknown-swap-configuration" =>
                L10n.Text("已有 Swap 配置需要核对，NodeNook 保留了它。"),
            "insufficient-swap-disk" =>
                L10n.Text("系统没有足够的空间创建所选大小的 Swap。"),
            "unsupported-swap-filesystem" =>
                L10n.Text("当前文件系统不支持此方式创建 Swap。"),
            "timezone-unavailable" or "timezone-required" =>
                L10n.Text("指定的时区不可用，请检查后再试。"),
            "existing-time-daemon-preserved" or "other-time-daemon" =>
                L10n.Text("服务器已有时间同步服务，NodeNook 保留了它。"),
            "timesyncd-not-installed" =>
                L10n.Text("服务器缺少所需的时间同步服务。"),
            "existing-ssh-jail-configuration" or "administrator-ssh-jail-present" =>
                L10n.Text("服务器已有 SSH 防护设置，NodeNook 保留了它。"),
            "supported-apt-system-required" or "package-operation-would-change-critical-access-components" =>
                L10n.Text("此操作需要支持的软件包管理器，或会改变关键访问组件，已停止。"),
            "ufw-not-installed" or "ufw-not-active-preserved" =>
                L10n.Text("当前防火墙未启用或不可用，原设置已保留。"),
            "ssh-session-port-unverified" or "ssh-session-client-unverified" =>
                L10n.Text("无法确认当前 SSH 会话的端口或来源，已停止相关操作。"),
            "protected-or-invalid-service" or "service-not-loaded" or "protected-service-alias" or "protected-service-executable" =>
                L10n.Text("所选服务受保护或不可用，无法执行该操作。"),
            "maintenance-already-running-read-before-retry" =>
                L10n.Text("服务器正在执行另一项维护操作，请先读取当前状态。"),
            "write-readback-failed" or "fq-default-not-active" or "queue-readback-failed" =>
                L10n.Text("操作完成后无法确认预期状态，请先读取当前状态。"),
            "authorization-expired" =>
                L10n.Text("维护授权已过期，或服务器、主机身份、操作不匹配。"),
            _ => L10n.Text("服务器未通过检查，详情请展开查看。")
        };
    }
}

public static class PublicServerMaintenance
{
    public static string Source { get; } = LoadEmbeddedScript("maintenance.py");

    public static string ReadCommand => BuildCommand(Source + "\nmain_m2(dict(action='inspect',options={}))\n", privileged: false);

    public static string BuildReadCommand(MaintenanceOptions options)
    {
        options.Validate();
        var request = new { action = "inspect", options };
        return BuildRequestCommand(request, privileged: false);
    }

    public static string BuildWriteCommand(
        MaintenanceAction action,
        MaintenanceAuthorization authorization,
        string targetId,
        string hostKey,
        MaintenanceOptions? options = null,
        DateTimeOffset? now = null)
    {
        var current = now ?? DateTimeOffset.UtcNow;
        var effectiveOptions = options ?? new MaintenanceOptions();

        if (authorization.TargetId != targetId || string.IsNullOrEmpty(targetId) ||
            authorization.HostKey != hostKey || string.IsNullOrEmpty(hostKey) ||
            authorization.Action != action ||
            authorization.ExpiresAt <= current ||
            (authorization.ExpiresAt - current).TotalSeconds > 300)
        {
            throw PublicMaintenanceException.Authorization();
        }

        effectiveOptions.Validate();

        if (authorization.Options is not null)
        {
            if (authorization.Options != effectiveOptions)
                throw PublicMaintenanceException.Authorization();
        }
        else if (!action.IsLegacyAction())
        {
            throw PublicMaintenanceException.Authorization();
        }

        var request = new
        {
            action = action.WireName(),
            expiresAt = authorization.ExpiresAt.ToUnixTimeMilliseconds() / 1000.0,
            options = effectiveOptions
        };
        return BuildRequestCommand(request, privileged: true);
    }

    private static string BuildRequestCommand(object request, bool privileged)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(request);
        var encoded = Convert.ToBase64String(json);
        return BuildCommand(Source + $"\nrequest=json.loads(base64.b64decode('{encoded}'))\nmain_m2(request)\n", privileged);
    }

    public static string BuildCommand(string pythonSource, bool privileged)
    {
        var normalized = pythonSource.Replace("\r\n", "\n");
        var quoted = "'" + normalized.Replace("'", "'\\''") + "'";
        var python = $"python3 -I -c {quoted} \"$SSH_CONNECTION\"";
        return privileged ? $"if [ \"$(id -u)\" = 0 ]; then {python}; else sudo -n {python}; fi" : python;
    }

    internal static string LoadEmbeddedScript(string fileName)
    {
        var assembly = typeof(PublicServerMaintenance).Assembly;
        var name = assembly.GetManifestResourceNames()
            .FirstOrDefault(n => n.EndsWith("." + fileName, StringComparison.OrdinalIgnoreCase))
            ?? throw new InvalidOperationException($"Missing embedded script: {fileName}");
        using var stream = assembly.GetManifestResourceStream(name)!;
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return reader.ReadToEnd().Replace("\r\n", "\n");
    }
}
