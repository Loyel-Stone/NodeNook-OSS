using System.Net;
using System.Net.Http.Headers;
using System.Security.Authentication;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using NodeNook.Core.Localization;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;
using NodeNook.Core.Network;

namespace NodeNook.Core.Applications;

[JsonConverter(typeof(JsonStringEnumConverter<WorkspaceReadState>))]
public enum WorkspaceReadState
{
    [JsonStringEnumMemberName("available")] Available,
    [JsonStringEnumMemberName("permissionDenied")] PermissionDenied,
    [JsonStringEnumMemberName("unavailable")] Unavailable,
    [JsonStringEnumMemberName("unknown")] Unknown
}

public sealed class WorkspaceDockerSnapshot
{
    public sealed class Container
    {
        [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
        [JsonPropertyName("name")] public string Name { get; set; } = string.Empty;
        [JsonPropertyName("state")] public string State { get; set; } = string.Empty;
        [JsonPropertyName("portainer")] public bool Portainer { get; set; }
        [JsonPropertyName("cpu")] public string? Cpu { get; set; }
        [JsonPropertyName("memory")] public string? Memory { get; set; }
    }

    [JsonPropertyName("access")] public WorkspaceReadState Access { get; set; }
    [JsonPropertyName("resourceAccess")] public WorkspaceReadState? ResourceAccess { get; set; }
    [JsonPropertyName("containers")] public List<Container> Containers { get; set; } = [];
    [JsonPropertyName("truncated")] public bool Truncated { get; set; }
}

public sealed class WorkspaceCertbotSnapshot
{
    public sealed class Certificate
    {
        [JsonPropertyName("name")] public string Name { get; set; } = string.Empty;
        [JsonPropertyName("expires")] public string Expires { get; set; } = string.Empty;
    }

    public sealed class RenewalTimer
    {
        [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
        [JsonPropertyName("active")] public string? Active { get; set; }
        [JsonPropertyName("installation")] public string? Installation { get; set; }
        [JsonPropertyName("next")] public string? Next { get; set; }
    }

    [JsonPropertyName("access")] public WorkspaceReadState Access { get; set; }
    [JsonPropertyName("certificates")] public List<Certificate> Certificates { get; set; } = [];
    [JsonPropertyName("timerAccess")] public WorkspaceReadState TimerAccess { get; set; }
    [JsonPropertyName("timers")] public List<RenewalTimer> Timers { get; set; } = [];
    [JsonPropertyName("truncated")] public bool Truncated { get; set; }
}

public sealed partial class WorkspaceApplication
{
    [JsonPropertyName("unit")] public string Unit { get; set; } = string.Empty;
    [JsonPropertyName("description")] public string? Description { get; set; }
    [JsonPropertyName("installation")] public string? Installation { get; set; }
    [JsonPropertyName("active")] public string? Active { get; set; }
    [JsonPropertyName("baotaEvidence")] public bool? BaotaEvidence { get; set; }

    [JsonIgnore]
    public string Label => Unit.EndsWith(".service", StringComparison.Ordinal)
        ? Unit[..^".service".Length]
        : Unit;

    [JsonIgnore]
    public string? ProductName => Unit switch
    {
        "docker.service" => "Docker Engine",
        "nginx.service" => "Nginx",
        "apache2.service" or "httpd.service" => "Apache HTTP Server",
        "caddy.service" or "caddy-api.service" => "Caddy",
        "mysql.service" or "mysqld.service" => "MySQL",
        "mariadb.service" => "MariaDB",
        "postgresql.service" => "PostgreSQL",
        var name when name.StartsWith("postgresql@", StringComparison.Ordinal) => $"PostgreSQL ({Label})",
        "redis.service" or "redis-server.service" => "Redis",
        "certbot.service" or "certbot-renew.service" or "snap.certbot.renew.service" => "Certbot",
        "portainer.service" => "Portainer",
        "1panel.service" => "1Panel",
        "1panel-core.service" => "1Panel Core",
        "1panel-agent.service" => "1Panel Agent",
        "bt-panel.service" or "baota.service" => "BaoTa Panel",
        "bt.service" when BaotaEvidence == true => "BaoTa Panel",
        _ => null
    };

    public static bool IsValidUnit(string? value) =>
        !string.IsNullOrEmpty(value) &&
        System.Text.Encoding.UTF8.GetByteCount(value) <= 200 &&
        !value.EndsWith("@.service", StringComparison.Ordinal) &&
        UnitRegex().IsMatch(value);

    [GeneratedRegex("^[A-Za-z0-9][A-Za-z0-9_.@-]*\\.service$")]
    private static partial Regex UnitRegex();
}

public sealed class WorkspaceApplicationCatalog
{
    [JsonPropertyName("units")] public List<WorkspaceApplication> Units { get; set; } = [];
    [JsonPropertyName("loadedInventoryAvailable")] public bool LoadedInventoryAvailable { get; set; }
    [JsonPropertyName("installedInventoryAvailable")] public bool InstalledInventoryAvailable { get; set; }
    [JsonPropertyName("truncated")] public bool Truncated { get; set; }

    public static string Command { get; } = PublicServerMaintenance.BuildCommand(
        PublicServerMaintenance.LoadEmbeddedScript("application_inventory.py"),
        privileged: false);

    public static WorkspaceApplicationCatalog Decode(byte[] response)
    {
        if (response.Length > 131_072) throw NodeNookException.ResponseTooLarge();
        WorkspaceApplicationCatalog? catalog;
        try
        {
            catalog = JsonSerializer.Deserialize<WorkspaceApplicationCatalog>(response);
        }
        catch
        {
            throw NodeNookException.InvalidResponse();
        }

        if (catalog is null || catalog.Units.Count > 320 ||
            !catalog.Units.All(u => WorkspaceApplication.IsValidUnit(u.Unit)) ||
            catalog.Units.Select(u => u.Unit).Distinct(StringComparer.Ordinal).Count() != catalog.Units.Count)
        {
            throw NodeNookException.InvalidResponse();
        }
        return catalog;
    }
}

public sealed class WorkspaceServiceDetails
{
    private readonly Dictionary<string, string> _values = new(StringComparer.Ordinal);

    public WorkspaceServiceDetails(string? status)
    {
        if (string.IsNullOrEmpty(status)) return;
        foreach (var line in status.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var idx = line.IndexOf('=');
            if (idx > 0)
            {
                var key = line[..idx];
                if (!_values.ContainsKey(key)) _values[key] = line[(idx + 1)..];
            }
        }
    }

    public string? Load => _values.GetValueOrDefault("LoadState");
    public string? Active => _values.GetValueOrDefault("ActiveState");
    public string? Substate => _values.GetValueOrDefault("SubState");
    public string? Boot => _values.GetValueOrDefault("UnitFileState");
    public string? Version => _values.GetValueOrDefault("PackageVersion");
    public int? ProcessId => int.TryParse(_values.GetValueOrDefault("MainPID"), out var pid) && pid > 0 ? pid : null;
    public long? MemoryBytes => long.TryParse(_values.GetValueOrDefault("MemoryCurrent"), out var mem) && mem >= 0 ? mem : null;
    public ulong? CpuNanoseconds => ulong.TryParse(_values.GetValueOrDefault("CPUUsageNSec"), out var ns) && ns != ulong.MaxValue ? ns : null;

    public IReadOnlyList<NetworkListenerInfo> ListenersIn(ServerNetworkInventory? inventory)
    {
        if (ProcessId is not { } pid || inventory is null) return [];
        var pattern = $@"\bpid={pid}(?=[,\)])";
        return inventory.Listeners
            .Where(l => l.Process is not null && Regex.IsMatch(l.Process, pattern))
            .ToList();
    }
}

public sealed partial record WorkspacePanelStatus(
    string? PanelVersion,
    string? CoreVersion,
    string? CoreState,
    bool CoreReportedError,
    long? ServerBytesSent,
    long? ServerBytesReceived)
{
    private sealed class Envelope
    {
        [JsonPropertyName("success")] public bool Success { get; set; }
        [JsonPropertyName("obj")] public Payload? Obj { get; set; }
    }

    private sealed class Payload
    {
        public sealed class Core
        {
            [JsonPropertyName("version")] public string? Version { get; set; }
            [JsonPropertyName("state")] public string? State { get; set; }
            [JsonPropertyName("errorMsg")] public string? ErrorMsg { get; set; }
        }
        public sealed class Traffic
        {
            [JsonPropertyName("sent")] public long? Sent { get; set; }
            [JsonPropertyName("recv")] public long? Recv { get; set; }
        }

        [JsonPropertyName("panelVersion")] public string? PanelVersion { get; set; }
        [JsonPropertyName("xray")] public Core? Xray { get; set; }
        [JsonPropertyName("netTraffic")] public Traffic? NetTraffic { get; set; }
    }

    public static WorkspacePanelStatus Decode(byte[] data)
    {
        if (data.Length > 98_304) throw NodeNookException.ResponseTooLarge();
        Envelope? env;
        try
        {
            env = JsonSerializer.Deserialize<Envelope>(data);
        }
        catch
        {
            throw NodeNookException.InvalidResponse();
        }

        if (env is null || !env.Success || env.Obj is not { } val)
            throw NodeNookException.InvalidResponse();

        var panel = CleanVersion(val.PanelVersion);
        var core = CleanVersion(val.Xray?.Version);
        var state = val.Xray?.State is "running" or "stop" or "stopped" or "error" ? val.Xray.State : null;
        if (panel is null && core is null && state is null)
            throw NodeNookException.InvalidResponse();

        return new WorkspacePanelStatus(
            panel,
            core,
            state,
            !string.IsNullOrEmpty(val.Xray?.ErrorMsg),
            val.NetTraffic?.Sent is >= 0 ? val.NetTraffic.Sent : null,
            val.NetTraffic?.Recv is >= 0 ? val.NetTraffic.Recv : null);
    }

    private static string? CleanVersion(string? version) =>
        version is not null && VersionRegex().IsMatch(version) ? version : null;

    public static HttpRequestMessage BuildStatusRequest(WorkspaceBookmark panel, string token)
    {
        if (panel.Kind != WorkspaceBookmarkKind.Panel)
            throw NodeNookException.Configuration("请选择 HTTPS 面板并输入其 Monitor 令牌。");

        Uri url;
        try { url = panel.GetPanelUri(); }
        catch { throw NodeNookException.Configuration("请选择 HTTPS 面板并输入其 Monitor 令牌。"); }

        if (!string.Equals(url.Scheme, "https", StringComparison.OrdinalIgnoreCase) ||
            !TokenRegex().IsMatch(token ?? string.Empty))
        {
            throw NodeNookException.Configuration("请选择 HTTPS 面板并输入其 Monitor 令牌。");
        }

        var baseText = url.AbsoluteUri.EndsWith('/') ? url.AbsoluteUri : url.AbsoluteUri + "/";
        var endpoint = new Uri(new Uri(baseText), "panel/api/server/status");
        var req = new HttpRequestMessage(HttpMethod.Get, endpoint);
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        return req;
    }

    public static async Task<WorkspacePanelStatus> ReadAsync(
        WorkspaceBookmark panel,
        string token,
        HttpMessageHandler? customHandler = null,
        CancellationToken cancellationToken = default)
    {
        using var request = BuildStatusRequest(panel, token);
        var ownHandler = customHandler is null;
        var handler = customHandler ?? new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            SslOptions = new System.Net.Security.SslClientAuthenticationOptions
            {
                EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13
            }
        };

        using var client = new HttpClient(handler, disposeHandler: ownHandler)
        {
            Timeout = TimeSpan.FromSeconds(15)
        };

        HttpResponseMessage response;
        try
        {
            response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
        }
        catch (TaskCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw NodeNookException.Configuration("读取面板状态超时，请检查面板是否可访问。");
        }
        catch (HttpRequestException ex) when (ex.InnerException is AuthenticationException)
        {
            throw NodeNookException.Configuration("无法验证面板的 HTTPS 连接，请检查域名和证书。");
        }

        using (response)
        {
            ValidateResponse(response);
            using var stream = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
            using var ms = new MemoryStream();
            var buf = new byte[4096];
            int read;
            while ((read = await stream.ReadAsync(buf, cancellationToken).ConfigureAwait(false)) > 0)
            {
                if (ms.Length + read > 98_304) throw NodeNookException.ResponseTooLarge();
                ms.Write(buf, 0, read);
            }
            return Decode(ms.ToArray());
        }
    }

    public static void ValidateResponse(HttpResponseMessage response)
    {
        var code = (int)response.StatusCode;
        switch (code)
        {
            case 200:
                break;
            case >= 300 and < 400:
                throw NodeNookException.RedirectBlocked();
            case 401 or 403:
                throw NodeNookException.Configuration("面板拒绝读取。请核对 Monitor 令牌和访问范围。");
            case 404 or 405:
                throw NodeNookException.Configuration("此面板地址或版本未提供受支持的状态接口。");
            case 429:
                throw NodeNookException.Configuration("面板暂时限制请求，请稍后手动重试。");
            default:
                throw new NodeNookException(NodeNookErrorKind.Configuration, L10n.Format("面板返回 HTTP %@。", code.ToString()));
        }

        var mediaType = response.Content.Headers.ContentType?.MediaType;
        if (!string.Equals(mediaType, "application/json", StringComparison.OrdinalIgnoreCase))
            throw NodeNookException.InvalidResponse();
    }

    [GeneratedRegex("^[A-Za-z0-9][A-Za-z0-9.+~_-]{0,63}$")]
    private static partial Regex VersionRegex();

    [GeneratedRegex("^[A-Za-z0-9._~-]{12,512}$")]
    private static partial Regex TokenRegex();
}
