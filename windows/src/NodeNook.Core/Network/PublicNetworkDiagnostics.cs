using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;

namespace NodeNook.Core.Network;

public sealed record NetworkDiagnosticTarget
{
    public string Url { get; }

    public NetworkDiagnosticTarget(string url, bool authorized)
    {
        if (!authorized || string.IsNullOrEmpty(url) ||
            Encoding.UTF8.GetByteCount(url) > 2048 ||
            url.Any(c => char.IsWhiteSpace(c) || char.IsControl(c)))
        {
            throw NodeNookException.Configuration("请确认管理授权，并填写不含账号、查询参数或片段的单个 HTTP/HTTPS 服务地址。");
        }

        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri))
            throw NodeNookException.Configuration("请确认管理授权，并填写不含账号、查询参数或片段的单个 HTTP/HTTPS 服务地址。");

        var scheme = uri.Scheme.ToLowerInvariant();
        if ((scheme != "http" && scheme != "https") ||
            string.IsNullOrEmpty(uri.Host) ||
            !string.IsNullOrEmpty(uri.UserInfo) ||
            !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment) ||
            url.Contains('?') || url.Contains('#') || url.Contains('@'))
        {
            throw NodeNookException.Configuration("请确认管理授权，并填写不含账号、查询参数或片段的单个 HTTP/HTTPS 服务地址。");
        }

        if (uri.Port is < 1 or > 65535)
            throw NodeNookException.Configuration("请确认管理授权，并填写不含账号、查询参数或片段的单个 HTTP/HTTPS 服务地址。");

        var builder = new UriBuilder(uri) { Scheme = scheme };
        if ((scheme == "http" && builder.Port == 80) || (scheme == "https" && builder.Port == 443))
            builder.Port = -1;
        Url = builder.Uri.AbsoluteUri;
    }
}

public sealed record NetworkInterfaceInfo(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("addresses")] List<string> Addresses);

public sealed record NetworkRouteInfo(
    [property: JsonPropertyName("family")] string Family,
    [property: JsonPropertyName("destination")] string Destination,
    [property: JsonPropertyName("gateway")] string? Gateway,
    [property: JsonPropertyName("device")] string? Device,
    [property: JsonPropertyName("preferredSource")] string? PreferredSource,
    [property: JsonPropertyName("isDefault")] bool IsDefault);

public sealed record NetworkListenerInfo(
    [property: JsonPropertyName("transport")] string Transport,
    [property: JsonPropertyName("localAddress")] string LocalAddress,
    [property: JsonPropertyName("process")] string? Process);

public sealed record WarpReadOnlyStatus(
    [property: JsonPropertyName("installation")] string Installation,
    [property: JsonPropertyName("version")] string? Version,
    [property: JsonPropertyName("serviceState")] string ServiceState,
    [property: JsonPropertyName("clientState")] string ClientState,
    [property: JsonPropertyName("clientOutput")] string? ClientOutput,
    [property: JsonPropertyName("trafficEvidence")] string TrafficEvidence);

public sealed record SshAccessInspection(
    [property: JsonPropertyName("currentUser")] string CurrentUser,
    [property: JsonPropertyName("uid")] int Uid,
    [property: JsonPropertyName("groups")] List<string> Groups,
    [property: JsonPropertyName("authorizedKeysState")] string AuthorizedKeysState,
    [property: JsonPropertyName("keyFingerprints")] List<string> KeyFingerprints);

public sealed record ServerNetworkInventory(
    [property: JsonPropertyName("capturedAt")] string CapturedAt,
    [property: JsonPropertyName("interfaces")] List<NetworkInterfaceInfo> Interfaces,
    [property: JsonPropertyName("routes")] List<NetworkRouteInfo> Routes,
    [property: JsonPropertyName("listeners")] List<NetworkListenerInfo> Listeners,
    [property: JsonPropertyName("warp")] WarpReadOnlyStatus Warp,
    [property: JsonPropertyName("access")] SshAccessInspection Access,
    [property: JsonPropertyName("warnings")] List<string> Warnings);

public sealed record DiagnosticStage(
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("detail")] string Detail,
    [property: JsonPropertyName("milliseconds")] double? Milliseconds);

public sealed record ServiceCertificate(
    [property: JsonPropertyName("subject")] string Subject,
    [property: JsonPropertyName("issuer")] string Issuer,
    [property: JsonPropertyName("notBefore")] string? NotBefore,
    [property: JsonPropertyName("notAfter")] string? NotAfter,
    [property: JsonPropertyName("expiresAt")] double? ExpiresAt,
    [property: JsonPropertyName("daysRemaining")] int? DaysRemaining,
    [property: JsonPropertyName("hostnameVerified")] bool? HostnameVerified);

public sealed record ServiceDiagnosticResult(
    [property: JsonPropertyName("targetURL")] string TargetUrl,
    [property: JsonPropertyName("measuredFrom")] string MeasuredFrom,
    [property: JsonPropertyName("resolvedAddresses")] List<string> ResolvedAddresses,
    [property: JsonPropertyName("connectedAddress")] string? ConnectedAddress,
    [property: JsonPropertyName("dns")] DiagnosticStage Dns,
    [property: JsonPropertyName("tcp")] DiagnosticStage Tcp,
    [property: JsonPropertyName("tls")] DiagnosticStage Tls,
    [property: JsonPropertyName("http")] DiagnosticStage Http,
    [property: JsonPropertyName("httpStatus")] int? HttpStatus,
    [property: JsonPropertyName("certificate")] ServiceCertificate? Certificate,
    [property: JsonPropertyName("totalMilliseconds")] double TotalMilliseconds);

public sealed class PublicNetworkReply
{
    [JsonPropertyName("schema")] public int Schema { get; set; }
    [JsonPropertyName("success")] public bool Success { get; set; }
    [JsonPropertyName("error")] public string? Error { get; set; }
    [JsonPropertyName("inventory")] public ServerNetworkInventory? Inventory { get; set; }
    [JsonPropertyName("diagnostic")] public ServiceDiagnosticResult? Diagnostic { get; set; }

    private static readonly HashSet<string> ValidStageStates = ["passed", "failed", "notRun", "notApplicable", "unknown"];

    public static PublicNetworkReply Decode(byte[] data)
    {
        if (data.Length > 131_072) throw NodeNookException.ResponseTooLarge();
        PublicNetworkReply? reply;
        try
        {
            reply = JsonSerializer.Deserialize<PublicNetworkReply>(data);
        }
        catch
        {
            throw NodeNookException.InvalidResponse();
        }

        if (reply is null || reply.Schema != 1 || (reply.Success && reply.Inventory is null && reply.Diagnostic is null))
            throw NodeNookException.InvalidResponse();

        if (reply.Diagnostic is { } report)
        {
            if (report.MeasuredFrom != "server" ||
                report.ResolvedAddresses.Count > 16 ||
                !double.IsFinite(report.TotalMilliseconds) || report.TotalMilliseconds < 0 ||
                (report.HttpStatus is { } status && status is < 100 or > 599))
            {
                throw NodeNookException.InvalidResponse();
            }

            foreach (var stage in new[] { report.Dns, report.Tcp, report.Tls, report.Http })
            {
                if (!ValidStageStates.Contains(stage.State) ||
                    (stage.Milliseconds is { } ms && (!double.IsFinite(ms) || ms < 0)))
                {
                    throw NodeNookException.InvalidResponse();
                }
            }
        }

        return reply;
    }
}

public static class PublicNetworkDiagnostics
{
    public static string Source { get; } = PublicServerMaintenance.LoadEmbeddedScript("network_diagnostics.py");

    public static string InventoryCommand => BuildCommand(new Dictionary<string, string> { ["operation"] = "inventory" });

    public static string BuildDiagnosticCommand(NetworkDiagnosticTarget target)
    {
        var validated = new NetworkDiagnosticTarget(target.Url, authorized: true);
        return BuildCommand(new Dictionary<string, string>
        {
            ["operation"] = "diagnostic",
            ["url"] = validated.Url
        });
    }

    private static string BuildCommand(Dictionary<string, string> request)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(request);
        var program = Source + $"\nmain(json.loads(base64.b64decode('{Convert.ToBase64String(json)}')))\n";
        return "python3 -I -c '" + program.Replace("'", "'\\''") + "'";
    }
}
