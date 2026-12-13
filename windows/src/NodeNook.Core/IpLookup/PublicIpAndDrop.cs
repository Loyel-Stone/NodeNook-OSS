using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using NodeNook.Core.Localization;
using NodeNook.Core.Storage;

namespace NodeNook.Core.IpLookup;

public enum IpCheckErrorKind
{
    InvalidIP,
    InvalidResponse,
    MismatchedTarget,
    Redirect,
    Oversized,
    Network,
    Timeout,
    Authorization,
    Payment,
    RateLimited,
    Unavailable,
    UnapprovedRegistry
}

public sealed class IpCheckException : Exception
{
    public IpCheckErrorKind Kind { get; }
    public int RetrySeconds { get; }

    public IpCheckException(IpCheckErrorKind kind, int retrySeconds = 0)
        : base(MessageFor(kind, retrySeconds))
    {
        Kind = kind;
        RetrySeconds = retrySeconds;
    }

    private static string MessageFor(IpCheckErrorKind kind, int seconds) => kind switch
    {
        IpCheckErrorKind.InvalidIP => L10n.Text("请输入普通公网 IPv4 或 IPv6 地址；不支持域名、URL、内网或特殊用途地址。"),
        IpCheckErrorKind.InvalidResponse => L10n.Text("服务返回的数据格式无法核验，请稍后重试或查看官方来源。"),
        IpCheckErrorKind.MismatchedTarget => L10n.Text("返回的地址或范围与本次查询不一致，未采信结果。"),
        IpCheckErrorKind.Redirect => L10n.Text("服务要求跳转，已安全停止；不会跟随到其他地址。"),
        IpCheckErrorKind.Oversized => L10n.Text("服务响应超过安全大小限制，已停止读取。"),
        IpCheckErrorKind.Network => L10n.Text("网络中断或安全连接失败，请检查本机网络。"),
        IpCheckErrorKind.Timeout => L10n.Text("查询超时，可稍后主动重试。"),
        IpCheckErrorKind.Authorization => L10n.Text("服务要求授权，或当前访问未获允许。"),
        IpCheckErrorKind.Payment => L10n.Text("当前服务或字段需要付费权限。"),
        IpCheckErrorKind.RateLimited => L10n.Format("服务限制了查询频率，请至少等待 %@ 秒后再试。", seconds.ToString()),
        IpCheckErrorKind.Unavailable => L10n.Text("服务暂时不可用，没有据此判断 IP 风险。"),
        IpCheckErrorKind.UnapprovedRegistry => L10n.Text("该注册机构端点尚未通过本版本准入，不会自动跟随或改用其他服务。"),
        _ => L10n.Text("网络中断或安全连接失败，请检查本机网络。")
    };
}

public readonly struct IpBytes : IEquatable<IpBytes>
{
    public byte[] Bytes { get; }
    public string Text { get; }

    private IpBytes(byte[] bytes, string text)
    {
        Bytes = bytes;
        Text = text;
    }

    public static bool TryParse(string? value, out IpBytes result)
    {
        result = default;
        if (string.IsNullOrEmpty(value) || value.Length >= 46) return false;
        foreach (var ch in value)
        {
            if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F') || ch == '.' || ch == ':'))
                return false;
        }
        if (!IPAddress.TryParse(value, out var ip)) return false;
        if (ip.AddressFamily == AddressFamily.InterNetwork && value.Count(c => c == '.') != 3) return false;
        if (ip.AddressFamily != AddressFamily.InterNetwork && ip.AddressFamily != AddressFamily.InterNetworkV6) return false;
        result = new IpBytes(ip.GetAddressBytes(), ip.ToString());
        return true;
    }

    public bool Equals(IpBytes other) => Bytes is not null && other.Bytes is not null && Bytes.AsSpan().SequenceEqual(other.Bytes);
    public override bool Equals(object? obj) => obj is IpBytes o && Equals(o);
    public override int GetHashCode() => Text?.GetHashCode(StringComparison.Ordinal) ?? 0;

    public static int CompareLexicographically(byte[] a, byte[] b)
    {
        var len = Math.Min(a.Length, b.Length);
        for (var i = 0; i < len; i++)
        {
            if (a[i] != b[i]) return a[i].CompareTo(b[i]);
        }
        return a.Length.CompareTo(b.Length);
    }
}

public sealed class IpPrefix : IEquatable<IpPrefix>
{
    public byte[] Bytes { get; }
    public int Length { get; }
    public string Text { get; }

    private IpPrefix(byte[] bytes, int length, string text)
    {
        Bytes = bytes;
        Length = length;
        Text = text;
    }

    public static bool TryParse(string? value, out IpPrefix? result)
    {
        result = null;
        if (string.IsNullOrEmpty(value)) return false;
        var parts = value.Split('/');
        if (parts.Length != 2) return false;
        if (!IpBytes.TryParse(parts[0], out var ip)) return false;
        if (!int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var n) ||
            n.ToString(CultureInfo.InvariantCulture) != parts[1] ||
            n < 0 || n > ip.Bytes.Length * 8)
        {
            return false;
        }

        var masked = (byte[])ip.Bytes.Clone();
        for (var i = 0; i < masked.Length; i++)
        {
            var bits = Math.Min(8, Math.Max(0, n - i * 8));
            byte mask = bits == 0 ? (byte)0 : (byte)((255 << (8 - bits)) & 255);
            masked[i] &= mask;
        }
        if (!masked.AsSpan().SequenceEqual(ip.Bytes)) return false;

        result = new IpPrefix(masked, n, $"{ip.Text}/{n}");
        return true;
    }

    public bool Contains(byte[] ip)
    {
        if (ip.Length != Bytes.Length) return false;
        for (var i = 0; i < Bytes.Length; i++)
        {
            var bits = Math.Min(8, Math.Max(0, Length - i * 8));
            byte mask = bits == 0 ? (byte)0 : (byte)((255 << (8 - bits)) & 255);
            if ((ip[i] & mask) != Bytes[i]) return false;
        }
        return true;
    }

    public bool Equals(IpPrefix? other) => other is not null && Text == other.Text;
    public override bool Equals(object? obj) => Equals(obj as IpPrefix);
    public override int GetHashCode() => StringComparer.Ordinal.GetHashCode(Text);
}

public sealed class PublicIp : IEquatable<PublicIp>
{
    private static readonly IpPrefix[] DeniedV4 =
    [
        .. new[]
        {
            "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
            "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
            "192.31.196.0/24", "192.52.193.0/24", "192.88.99.0/24", "192.168.0.0/16",
            "192.175.48.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",
            "224.0.0.0/4", "240.0.0.0/4"
        }.Select(s => { IpPrefix.TryParse(s, out var p); return p!; })
    ];

    private static readonly IpPrefix[] DeniedV6 =
    [
        .. new[]
        {
            "2001::/23", "2001:db8::/32", "2002::/16", "2620:4f:8000::/48", "3fff::/20"
        }.Select(s => { IpPrefix.TryParse(s, out var p); return p!; })
    ];

    public string Address { get; }
    internal byte[] Bytes { get; }
    public bool IsIPv6 => Bytes.Length == 16;

    public PublicIp(string input)
    {
        if (string.IsNullOrEmpty(input) || Encoding.UTF8.GetByteCount(input) > 128)
            throw new IpCheckException(IpCheckErrorKind.InvalidIP);
        var trimmed = input.Trim();
        if (!IpBytes.TryParse(trimmed, out var parsed) || !IsQueryable(parsed))
            throw new IpCheckException(IpCheckErrorKind.InvalidIP);
        Address = parsed.Text;
        Bytes = parsed.Bytes;
    }

    public static bool TryParse(string? input, out PublicIp? ip)
    {
        try
        {
            ip = input is null ? null : new PublicIp(input);
            return ip is not null;
        }
        catch
        {
            ip = null;
            return false;
        }
    }

    private static bool IsQueryable(IpBytes ip)
    {
        if (ip.Bytes.Length == 16 && (ip.Bytes[0] & 0xe0) != 0x20) return false;
        var denied = ip.Bytes.Length == 4 ? DeniedV4 : DeniedV6;
        return !denied.Any(p => p.Contains(ip.Bytes));
    }

    public bool Equals(PublicIp? other) => other is not null && Address == other.Address;
    public override bool Equals(object? obj) => Equals(obj as PublicIp);
    public override int GetHashCode() => StringComparer.Ordinal.GetHashCode(Address);
    public override string ToString() => Address;
}

public enum RdapRegistry
{
    Arin,
    Ripe,
    Apnic,
    Lacnic,
    Afrinic
}

public static class RdapRegistryExtensions
{
    public static string DisplayName(this RdapRegistry r) => r switch
    {
        RdapRegistry.Arin => "ARIN",
        RdapRegistry.Ripe => "RIPE NCC",
        RdapRegistry.Apnic => "APNIC",
        RdapRegistry.Lacnic => "LACNIC",
        RdapRegistry.Afrinic => "AFRINIC",
        _ => r.ToString()
    };

    public static bool IsAdmitted(this RdapRegistry r) => r != RdapRegistry.Lacnic;

    public static string BaseUrl(this RdapRegistry r) => r switch
    {
        RdapRegistry.Arin => "https://rdap.arin.net/registry/",
        RdapRegistry.Ripe => "https://rdap.db.ripe.net/",
        RdapRegistry.Apnic => "https://rdap.apnic.net/",
        RdapRegistry.Lacnic => "https://rdap.lacnic.net/rdap/",
        RdapRegistry.Afrinic => "https://rdap.afrinic.net/rdap/",
        _ => throw new ArgumentOutOfRangeException(nameof(r))
    };

    public static string? TermsUrl(this RdapRegistry r) => r switch
    {
        RdapRegistry.Arin => "https://www.arin.net/resources/registry/whois/tou/",
        RdapRegistry.Ripe => "https://docs.db.ripe.net/HTML-Terms-And-Conditions/",
        RdapRegistry.Apnic => "https://www.apnic.net/about-apnic/whois_search/about/rdap/",
        RdapRegistry.Afrinic => "https://www.afrinic.net/whois-terms.html",
        RdapRegistry.Lacnic => null,
        _ => null
    };
}

public enum IpSource
{
    Registration,
    Network,
    Prefix
}

public static class IpSourceExtensions
{
    public static string Title(this IpSource source) => source switch
    {
        IpSource.Registration => L10n.Text("注册信息 · 官方 RIR RDAP"),
        IpSource.Network => L10n.Text("路由信息 · RIPEstat Network Info"),
        IpSource.Prefix => L10n.Text("宣告机构 · RIPEstat Prefix Overview"),
        _ => source.ToString()
    };
}

public enum IpQueryState
{
    Obtained,
    NotQueried,
    Insufficient,
    Failed,
    NeedsConfiguration,
    Unavailable
}

public static class IpQueryStateExtensions
{
    public static string Key(this IpQueryState state) => state switch
    {
        IpQueryState.Obtained => "已取得数据",
        IpQueryState.NotQueried => "尚未查询",
        IpQueryState.Insufficient => "无足够证据",
        IpQueryState.Failed => "查询失败",
        IpQueryState.NeedsConfiguration => "需要授权或配置",
        IpQueryState.Unavailable => "服务暂时不可用",
        _ => "查询失败"
    };
}

public sealed record IpRegistration(
    RdapRegistry Registry,
    string? NetworkName,
    string? Registrant,
    string? Country,
    string Start,
    string End,
    string? ChangedAt);

public sealed record IpNetworkInfo(string? Prefix, IReadOnlyList<uint> Asns);
public sealed record IpOrigin(uint Asn, string? Holder);
public sealed record IpPrefixOverview(string Prefix, bool? Announced, IReadOnlyList<IpOrigin> Origins);

public sealed record IpEvidence(
    IpSource Source,
    PublicIp Ip,
    IpQueryState State,
    string Reason,
    DateTimeOffset RetrievedAt,
    string? SourceTime = null,
    string? Cache = null,
    Uri? Endpoint = null,
    IpRegistration? Registration = null,
    IpNetworkInfo? Network = null,
    IpPrefixOverview? PrefixOverview = null);

public sealed record IpHttpResponse(
    byte[] Data,
    int Status = 200,
    string ContentType = "application/json",
    int? Age = null,
    string? RetryAfter = null,
    string? RedirectLocation = null);

public interface IIpQueryTransport
{
    Task<IpHttpResponse> SendAsync(Uri url, CancellationToken cancellationToken = default);
}

public static class IpRequestPolicy
{
    public const int MaximumBytes = 1_048_576;

    public static bool IsAllowed(Uri url)
    {
        if (!string.Equals(url.Scheme, "https", StringComparison.OrdinalIgnoreCase)) return false;
        if (!url.IsDefaultPort && url.Port != 443) return false;
        if (!string.IsNullOrEmpty(url.UserInfo) || !string.IsNullOrEmpty(url.Fragment)) return false;

        var absolute = url.AbsoluteUri;
        if (absolute is "https://data.iana.org/rdap/ipv4.json" or "https://data.iana.org/rdap/ipv6.json")
            return true;
        if (absolute is "https://www.spamhaus.org/drop/drop_v4.json" or "https://www.spamhaus.org/drop/drop_v6.json")
            return true;

        foreach (var reg in Enum.GetValues<RdapRegistry>())
        {
            if (!reg.IsAdmitted()) continue;
            var prefix = reg.BaseUrl() + "ip/";
            if (absolute.StartsWith(prefix, StringComparison.Ordinal) && string.IsNullOrEmpty(url.Query))
            {
                var tail = absolute[prefix.Length..];
                if (PublicIp.TryParse(tail, out var ip) && absolute == prefix + ip!.Address)
                    return true;
            }
        }

        if (string.Equals(url.Host, "stat.ripe.net", StringComparison.OrdinalIgnoreCase))
        {
            var query = url.Query.TrimStart('?');
            if (!query.StartsWith("resource=", StringComparison.Ordinal) || query.Contains('&')) return false;
            var rawVal = Uri.UnescapeDataString(query["resource=".Length..]);
            if (url.AbsolutePath == "/data/network-info/data.json")
                return PublicIp.TryParse(rawVal, out var ip) && ip!.Address == rawVal;
            if (url.AbsolutePath == "/data/prefix-overview/data.json" &&
                IpPrefix.TryParse(rawVal, out var p) && p!.Text == rawVal)
            {
                var baseIp = rawVal.Split('/')[0];
                return PublicIp.TryParse(baseIp, out _);
            }
        }

        return false;
    }

    public static int ParseRetrySeconds(string? value, DateTimeOffset? now = null)
    {
        if (int.TryParse(value?.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var seconds) && seconds >= 0)
            return Math.Max(1, seconds);
        if (DateTimeOffset.TryParse(value, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date))
        {
            var current = now ?? DateTimeOffset.UtcNow;
            if (date > current) return Math.Max(1, (int)Math.Ceiling((date - current).TotalSeconds));
        }
        return 60;
    }

    public static void ValidateResponse(IpHttpResponse response, bool allowDrop = false)
    {
        switch (response.Status)
        {
            case 200: break;
            case >= 300 and <= 399: throw new IpCheckException(IpCheckErrorKind.Redirect);
            case 401 or 403: throw new IpCheckException(IpCheckErrorKind.Authorization);
            case 402: throw new IpCheckException(IpCheckErrorKind.Payment);
            case 429: throw new IpCheckException(IpCheckErrorKind.RateLimited, ParseRetrySeconds(response.RetryAfter));
            default: throw new IpCheckException(IpCheckErrorKind.Unavailable);
        }

        if (response.Data.Length > MaximumBytes)
            throw new IpCheckException(IpCheckErrorKind.Oversized);

        var mediaType = response.ContentType.Split(';')[0].Trim().ToLowerInvariant();
        if (mediaType != "application/json" && mediaType != "application/rdap+json" &&
            !(allowDrop && mediaType == "text/json"))
        {
            throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
        }
    }
}

public sealed class IpHttpSession : IIpQueryTransport
{
    private static readonly object BudgetSync = new();
    private static readonly Dictionary<string, DateTimeOffset> PreviousRequest = new(StringComparer.OrdinalIgnoreCase);
    private static readonly Dictionary<string, DateTimeOffset> BlockedUntil = new(StringComparer.OrdinalIgnoreCase);
    private static readonly HashSet<string> InFlight = new(StringComparer.OrdinalIgnoreCase);

    private readonly HttpClient _client;

    public IpHttpSession(HttpMessageHandler? customHandler = null)
    {
        var handler = customHandler ?? new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            SslOptions = new System.Net.Security.SslClientAuthenticationOptions
            {
                EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13
            }
        };
        _client = new HttpClient(handler, disposeHandler: customHandler is null)
        {
            Timeout = TimeSpan.FromSeconds(15)
        };
    }

    public async Task<IpHttpResponse> SendAsync(Uri url, CancellationToken cancellationToken = default)
    {
        if (!IpRequestPolicy.IsAllowed(url))
            throw new IpCheckException(IpCheckErrorKind.InvalidIP);

        var host = url.Host;
        await ReserveAsync(host, cancellationToken).ConfigureAwait(false);
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.TryAddWithoutValidation("Accept", "application/json, application/rdap+json");
            req.Headers.TryAddWithoutValidation("User-Agent", "NodeNook/2.0 (IP lookup)");

            HttpResponseMessage resp;
            try
            {
                resp = await _client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
            }
            catch (TaskCanceledException) when (!cancellationToken.IsCancellationRequested)
            {
                throw new IpCheckException(IpCheckErrorKind.Timeout);
            }
            catch (HttpRequestException)
            {
                throw new IpCheckException(IpCheckErrorKind.Network);
            }

            using (resp)
            {
                var status = (int)resp.StatusCode;
                if (status == 429)
                {
                    var retryAfter = resp.Headers.TryGetValues("Retry-After", out var vals) ? vals.FirstOrDefault() : null;
                    var secs = IpRequestPolicy.ParseRetrySeconds(retryAfter);
                    BlockHost(host, secs);
                    throw new IpCheckException(IpCheckErrorKind.RateLimited, secs);
                }

                if (status is >= 300 and <= 399)
                {
                    var loc = resp.Headers.Location?.ToString();
                    return new IpHttpResponse([], status, RedirectLocation: loc);
                }

                if (resp.Content.Headers.ContentLength is > IpRequestPolicy.MaximumBytes)
                    throw new IpCheckException(IpCheckErrorKind.Oversized);

                if (status != 200)
                    return new IpHttpResponse([], status);

                using var stream = await resp.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
                using var ms = new MemoryStream();
                var buf = new byte[8192];
                int read;
                while ((read = await stream.ReadAsync(buf, cancellationToken).ConfigureAwait(false)) > 0)
                {
                    if (ms.Length + read > IpRequestPolicy.MaximumBytes)
                        throw new IpCheckException(IpCheckErrorKind.Oversized);
                    ms.Write(buf, 0, read);
                }

                var ctHeader = resp.Content.Headers.ContentType?.ToString() ?? string.Empty;
                int? age = resp.Headers.Age is { } a ? (int)a.TotalSeconds : null;
                return new IpHttpResponse(ms.ToArray(), status, ctHeader, age);
            }
        }
        finally
        {
            lock (BudgetSync) InFlight.Remove(host);
        }
    }

    private static async Task ReserveAsync(string host, CancellationToken ct)
    {
        TimeSpan delay;
        lock (BudgetSync)
        {
            if (InFlight.Contains(host))
                throw new IpCheckException(IpCheckErrorKind.RateLimited, 1);

            var now = DateTimeOffset.UtcNow;
            if (BlockedUntil.TryGetValue(host, out var until) && until > now)
                throw new IpCheckException(IpCheckErrorKind.RateLimited, Math.Max(1, (int)Math.Ceiling((until - now).TotalSeconds)));

            var next = PreviousRequest.TryGetValue(host, out var prev) && prev.AddSeconds(1) > now
                ? prev.AddSeconds(1)
                : now;
            PreviousRequest[host] = next;
            InFlight.Add(host);
            delay = next - now;
        }

        if (delay > TimeSpan.Zero)
        {
            try
            {
                await Task.Delay(delay, ct).ConfigureAwait(false);
            }
            catch
            {
                lock (BudgetSync) InFlight.Remove(host);
                throw;
            }
        }
    }

    private static void BlockHost(string host, int seconds)
    {
        lock (BudgetSync)
        {
            var until = seconds > 31_536_000 ? DateTimeOffset.MaxValue : DateTimeOffset.UtcNow.AddSeconds(seconds);
            if (!BlockedUntil.TryGetValue(host, out var prev) || until > prev)
                BlockedUntil[host] = until;
        }
    }
}

public interface IIpLookupClient
{
    Task<IpEvidence> LookupAsync(PublicIp ip, IpSource source, string? prefix = null, CancellationToken cancellationToken = default);
}

public sealed class IpDataClient : IIpLookupClient
{
    private readonly IIpQueryTransport _transport;

    public IpDataClient(IIpQueryTransport? transport = null)
    {
        _transport = transport ?? new IpHttpSession();
    }

    public async Task<IpEvidence> LookupAsync(PublicIp ip, IpSource source, string? prefix = null, CancellationToken cancellationToken = default)
    {
        if (source == IpSource.Registration)
        {
            var bootstrapUrl = new Uri("https://data.iana.org/rdap/" + (ip.IsIPv6 ? "ipv6" : "ipv4") + ".json");
            var (_, bootstrapDoc) = await ReadJsonAsync(bootstrapUrl, cancellationToken).ConfigureAwait(false);
            using (bootstrapDoc)
            {
                var initial = ResolveRegistry(ip, bootstrapDoc.RootElement);
                var (resp, regDoc, actualRegistry, endpoint) = await ReadRegistrationAsync(ip, initial, cancellationToken).ConfigureAwait(false);
                using (regDoc)
                {
                    var reg = ParseRegistration(ip, actualRegistry, regDoc.RootElement);
                    var reason = (actualRegistry != initial ? L10n.Text("经一次受控官方 RIR 转介。") : "") +
                        L10n.Text("登记资料不代表实际地理位置、住宅身份或滥用历史。");
                    var cache = resp.Age is >= 0
                        ? L10n.Format("来源缓存 Age：%@ 秒", resp.Age.Value.ToString())
                        : L10n.Text("来源未说明缓存年龄");
                    return new IpEvidence(source, ip, IpQueryState.Obtained, reason, DateTimeOffset.UtcNow,
                        reg.ChangedAt, cache, endpoint, Registration: reg);
                }
            }
        }

        if (source == IpSource.Prefix)
        {
            if (prefix is null || !IpPrefix.TryParse(prefix, out var p) || !p!.Contains(ip.Bytes))
                throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
        }

        var path = source == IpSource.Network ? "network-info" : "prefix-overview";
        var resource = source == IpSource.Network ? ip.Address : prefix!;
        var statUrl = new Uri($"https://stat.ripe.net/data/{path}/data.json?resource={Uri.EscapeDataString(resource)}");
        var (_, doc) = await ReadJsonAsync(statUrl, cancellationToken).ConfigureAwait(false);
        using (doc)
        {
            var root = doc.RootElement;
            var status = root.TryGetProperty("status", out var stEl) && stEl.ValueKind == JsonValueKind.String ? stEl.GetString() : null;
            if (status == "maintenance") throw new IpCheckException(IpCheckErrorKind.Unavailable);
            if (status != "ok") throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            if (!root.TryGetProperty("status_code", out var scEl) || scEl.ValueKind != JsonValueKind.Number || scEl.GetInt32() != 200)
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            if (!root.TryGetProperty("data", out var dataEl) || dataEl.ValueKind != JsonValueKind.Object)
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);

            var cache = root.TryGetProperty("cached", out var cEl) && cEl.ValueKind is JsonValueKind.True or JsonValueKind.False
                ? L10n.Text(cEl.GetBoolean() ? "使用来源缓存" : "来源标为非缓存")
                : L10n.Text("来源缓存状态未知");
            var time = CleanText(dataEl, "query_time") ?? CleanText(root, "data_last_updated");

            if (source == IpSource.Network)
            {
                if (root.TryGetProperty("query", out var qEl) && qEl.ValueKind == JsonValueKind.Object &&
                    qEl.TryGetProperty("resource", out var rEl) && rEl.ValueKind == JsonValueKind.String)
                {
                    if (!PublicIp.TryParse(rEl.GetString(), out var qip) || !qip!.Equals(ip))
                        throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
                }

                var net = ParseNetwork(ip, dataEl);
                var state = net.Prefix is null || net.Asns.Count == 0 ? IpQueryState.Insufficient : IpQueryState.Obtained;
                return new IpEvidence(source, ip, state, L10n.Text("RIS 采样可滞后；空结果不是安全或无滥用证明。"),
                    DateTimeOffset.UtcNow, time, cache, statUrl, Network: net);
            }

            var overview = ParsePrefixOverview(ip, prefix!, dataEl);
            var pState = overview.Origins.Count == 0 ? IpQueryState.Insufficient : IpQueryState.Obtained;
            return new IpEvidence(source, ip, pState, L10n.Text("这里是 BGP 宣告机构，不等于地址登记持有者。"),
                DateTimeOffset.UtcNow, time, cache, statUrl, PrefixOverview: overview);
        }
    }

    private async Task<(IpHttpResponse, JsonDocument)> ReadJsonAsync(Uri url, CancellationToken ct)
    {
        var resp = await _transport.SendAsync(url, ct).ConfigureAwait(false);
        IpRequestPolicy.ValidateResponse(resp);
        try
        {
            var doc = JsonDocument.Parse(resp.Data);
            if (doc.RootElement.ValueKind != JsonValueKind.Object)
            {
                doc.Dispose();
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            }
            return (resp, doc);
        }
        catch (JsonException)
        {
            throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
        }
    }

    private async Task<(IpHttpResponse, JsonDocument, RdapRegistry, Uri)> ReadRegistrationAsync(PublicIp ip, RdapRegistry initial, CancellationToken ct)
    {
        var registry = initial;
        for (var hop = 0; hop <= 1; hop++)
        {
            var endpoint = new Uri(registry.BaseUrl() + "ip/" + ip.Address);
            var resp = await _transport.SendAsync(endpoint, ct).ConfigureAwait(false);
            if (resp.Status is >= 300 and <= 399)
            {
                if (hop == 0 && resp.Status is 301 or 302 or 303 or 307 or 308 && resp.RedirectLocation is { } loc)
                {
                    var dest = Enum.GetValues<RdapRegistry>()
                        .FirstOrDefault(r => r.IsAdmitted() && r != registry && r.BaseUrl() + "ip/" + ip.Address == loc);
                    if (dest != default || (loc == RdapRegistry.Arin.BaseUrl() + "ip/" + ip.Address && registry != RdapRegistry.Arin))
                    {
                        if (dest.IsAdmitted() && dest != registry && dest.BaseUrl() + "ip/" + ip.Address == loc)
                        {
                            registry = dest;
                            continue;
                        }
                    }
                }
                throw new IpCheckException(IpCheckErrorKind.Redirect);
            }

            IpRequestPolicy.ValidateResponse(resp);
            try
            {
                var doc = JsonDocument.Parse(resp.Data);
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    doc.Dispose();
                    throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
                }
                return (resp, doc, registry, endpoint);
            }
            catch (JsonException)
            {
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            }
        }
        throw new IpCheckException(IpCheckErrorKind.Redirect);
    }

    public static RdapRegistry ResolveRegistry(PublicIp ip, JsonElement bootstrap)
    {
        if (!bootstrap.TryGetProperty("services", out var services) || services.ValueKind != JsonValueKind.Array ||
            services.GetArrayLength() > 2000)
        {
            throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
        }

        var matches = new List<(int Length, List<string> Urls)>();
        foreach (var entry in services.EnumerateArray())
        {
            if (entry.ValueKind != JsonValueKind.Array || entry.GetArrayLength() != 2)
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            var cidrs = entry[0];
            var urls = entry[1];
            if (cidrs.ValueKind != JsonValueKind.Array || urls.ValueKind != JsonValueKind.Array ||
                cidrs.GetArrayLength() > 1000 || urls.GetArrayLength() > 10)
            {
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            }
            var urlList = new List<string>();
            foreach (var u in urls.EnumerateArray())
            {
                if (u.ValueKind != JsonValueKind.String) throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
                urlList.Add(u.GetString()!);
            }
            foreach (var c in cidrs.EnumerateArray())
            {
                if (c.ValueKind != JsonValueKind.String || !IpPrefix.TryParse(c.GetString(), out var prefix))
                    throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
                if (prefix!.Contains(ip.Bytes))
                    matches.Add((prefix.Length, urlList));
            }
        }

        if (matches.Count == 0) throw new IpCheckException(IpCheckErrorKind.UnapprovedRegistry);
        var maxLen = matches.Max(m => m.Length);
        var chosenUrls = matches.Where(m => m.Length == maxLen).SelectMany(m => m.Urls).ToHashSet(StringComparer.Ordinal);
        var registries = Enum.GetValues<RdapRegistry>().Where(r => chosenUrls.Contains(r.BaseUrl())).ToList();
        if (registries.Count != 1 || !registries[0].IsAdmitted())
            throw new IpCheckException(IpCheckErrorKind.UnapprovedRegistry);
        return registries[0];
    }

    public static IpRegistration ParseRegistration(PublicIp ip, RdapRegistry registry, JsonElement data)
    {
        if (data.TryGetProperty("ipVersion", out var verEl))
        {
            if (verEl.ValueKind != JsonValueKind.String || verEl.GetString() != (ip.IsIPv6 ? "v6" : "v4"))
                throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
        }

        if (!data.TryGetProperty("objectClassName", out var cls) || cls.GetString() != "ip network" ||
            !data.TryGetProperty("startAddress", out var startEl) || startEl.ValueKind != JsonValueKind.String ||
            !data.TryGetProperty("endAddress", out var endEl) || endEl.ValueKind != JsonValueKind.String ||
            !IpBytes.TryParse(startEl.GetString(), out var start) ||
            !IpBytes.TryParse(endEl.GetString(), out var end) ||
            start.Bytes.Length != ip.Bytes.Length || end.Bytes.Length != ip.Bytes.Length ||
            IpBytes.CompareLexicographically(ip.Bytes, start.Bytes) < 0 ||
            IpBytes.CompareLexicographically(end.Bytes, ip.Bytes) < 0)
        {
            throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
        }

        string? registrant = null;
        if (data.TryGetProperty("entities", out var entities) && entities.ValueKind == JsonValueKind.Array)
        {
            foreach (var entity in entities.EnumerateArray().Take(64))
            {
                if (entity.ValueKind != JsonValueKind.Object) continue;
                if (!entity.TryGetProperty("roles", out var roles) || roles.ValueKind != JsonValueKind.Array ||
                    !roles.EnumerateArray().Any(r => r.ValueKind == JsonValueKind.String && r.GetString() == "registrant"))
                    continue;
                if (!entity.TryGetProperty("vcardArray", out var card) || card.ValueKind != JsonValueKind.Array ||
                    card.GetArrayLength() != 2 || card[1].ValueKind != JsonValueKind.Array)
                    continue;

                var fields = card[1].EnumerateArray().ToList();
                var isOrg = fields.Any(f => f.ValueKind == JsonValueKind.Array && f.GetArrayLength() == 4 &&
                    f[0].ValueKind == JsonValueKind.String && f[0].GetString() == "kind" &&
                    f[3].ValueKind == JsonValueKind.String && f[3].GetString() == "org");
                if (!isOrg) continue;

                var fn = fields.FirstOrDefault(f => f.ValueKind == JsonValueKind.Array && f.GetArrayLength() == 4 &&
                    f[0].ValueKind == JsonValueKind.String && f[0].GetString() == "fn");
                if (fn.ValueKind == JsonValueKind.Array)
                {
                    registrant = CleanString(fn[3]);
                    if (registrant is not null) break;
                }
            }
        }

        var country = CleanText(data, "country");
        if (country is not null && (country.Length != 2 || !country.All(c => c is >= 'A' and <= 'Z')))
            country = null;

        string? changedAt = null;
        if (data.TryGetProperty("events", out var events) && events.ValueKind == JsonValueKind.Array)
        {
            foreach (var ev in events.EnumerateArray())
            {
                if (ev.ValueKind == JsonValueKind.Object &&
                    ev.TryGetProperty("eventAction", out var act) && act.ValueKind == JsonValueKind.String &&
                    act.GetString() == "last changed")
                {
                    changedAt = CleanText(ev, "eventDate");
                    break;
                }
            }
        }

        return new IpRegistration(registry, CleanText(data, "name"), registrant, country, start.Text, end.Text, changedAt);
    }

    public static IpNetworkInfo ParseNetwork(PublicIp ip, JsonElement data)
    {
        foreach (var field in new[] { "ip", "resource" })
        {
            if (data.TryGetProperty(field, out var el) && el.ValueKind != JsonValueKind.Null)
            {
                if (el.ValueKind != JsonValueKind.String || !PublicIp.TryParse(el.GetString(), out var parsed) || !parsed!.Equals(ip))
                    throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
            }
        }

        string? prefix = null;
        if (data.TryGetProperty("prefix", out var pEl) && pEl.ValueKind != JsonValueKind.Null)
        {
            if (pEl.ValueKind != JsonValueKind.String) throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            var text = pEl.GetString()!;
            if (text.Length > 0)
            {
                if (!IpPrefix.TryParse(text, out var cidr) || !cidr!.Contains(ip.Bytes) ||
                    !PublicIp.TryParse(text.Split('/')[0], out _))
                {
                    throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
                }
                prefix = cidr.Text;
            }
        }

        var asns = ParseAsnList(data, "asns");
        return new IpNetworkInfo(prefix, asns);
    }

    public static IpPrefixOverview ParsePrefixOverview(PublicIp ip, string expected, JsonElement data)
    {
        if (!data.TryGetProperty("resource", out var resEl) || resEl.ValueKind != JsonValueKind.String ||
            !IpPrefix.TryParse(resEl.GetString(), out var prefix) || prefix!.Text != expected || !prefix.Contains(ip.Bytes))
        {
            throw new IpCheckException(IpCheckErrorKind.MismatchedTarget);
        }

        var origins = new List<IpOrigin>();
        if (data.TryGetProperty("asns", out var listEl) && listEl.ValueKind != JsonValueKind.Null)
        {
            if (listEl.ValueKind != JsonValueKind.Array || listEl.GetArrayLength() > 64)
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
            var seen = new HashSet<uint>();
            foreach (var row in listEl.EnumerateArray())
            {
                if (row.ValueKind != JsonValueKind.Object || !row.TryGetProperty("asn", out var asnEl) ||
                    ParseAsn(asnEl) is not { } asnVal || !seen.Add(asnVal))
                {
                    throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
                }
                origins.Add(new IpOrigin(asnVal, CleanText(row, "holder")));
            }
        }

        bool? announced = data.TryGetProperty("announced", out var annEl) && annEl.ValueKind is JsonValueKind.True or JsonValueKind.False
            ? annEl.GetBoolean()
            : null;
        return new IpPrefixOverview(prefix.Text, announced, origins);
    }

    private static List<uint> ParseAsnList(JsonElement data, string prop)
    {
        if (!data.TryGetProperty(prop, out var el) || el.ValueKind == JsonValueKind.Null) return [];
        if (el.ValueKind != JsonValueKind.Array || el.GetArrayLength() > 64)
            throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
        var set = new HashSet<uint>();
        foreach (var item in el.EnumerateArray())
        {
            if (ParseAsn(item) is not { } n || !set.Add(n))
                throw new IpCheckException(IpCheckErrorKind.InvalidResponse);
        }
        return set.Order().ToList();
    }

    private static uint? ParseAsn(JsonElement el)
    {
        if (el.ValueKind == JsonValueKind.String)
        {
            var s = el.GetString();
            if (!string.IsNullOrEmpty(s) && s.All(c => c is >= '0' and <= '9') &&
                uint.TryParse(s, NumberStyles.None, CultureInfo.InvariantCulture, out var v) && v > 0)
                return v;
        }
        else if (el.ValueKind == JsonValueKind.Number && el.TryGetUInt32(out var n) && n > 0)
        {
            return n;
        }
        return null;
    }

    private static string? CleanText(JsonElement obj, string prop) =>
        obj.TryGetProperty(prop, out var el) ? CleanString(el) : null;

    private static string? CleanString(JsonElement el)
    {
        if (el.ValueKind != JsonValueKind.String) return null;
        var raw = el.GetString()!;
        var cleaned = new string(raw.Where(c => !char.IsControl(c)).ToArray()).Trim();
        return cleaned.Length == 0 ? null : (cleaned.Length <= 200 ? cleaned : cleaned[..200]);
    }
}

public enum DropFamily { V4, V6 }

public static class DropFamilyExtensions
{
    public static DropFamily ForIp(PublicIp ip) => ip.IsIPv6 ? DropFamily.V6 : DropFamily.V4;
    public static string Title(this DropFamily f) => f == DropFamily.V4 ? "IPv4" : "IPv6";
    public static string Wire(this DropFamily f) => f == DropFamily.V4 ? "v4" : "v6";
    public static Uri SourceUri(this DropFamily f) => new($"https://www.spamhaus.org/drop/drop_{f.Wire()}.json");
}

public enum DropErrorKind { Format, Cache, Outdated, Cooling, Interrupted }

public sealed class DropException : Exception
{
    public DropErrorKind Kind { get; }
    public DateTimeOffset? NextUpdate { get; }

    public DropException(DropErrorKind kind, DateTimeOffset? nextUpdate = null)
        : base(MessageFor(kind, nextUpdate))
    {
        Kind = kind;
        NextUpdate = nextUpdate;
    }

    private static string MessageFor(DropErrorKind kind, DateTimeOffset? next) => kind switch
    {
        DropErrorKind.Format => L10n.Text("名单格式或元数据无法核验，没有据此作出判断。"),
        DropErrorKind.Cache => L10n.Text("本地名单缓存无法安全读取或保存。请检查缓存文件；不会自动重置或继续使用损坏数据。"),
        DropErrorKind.Outdated => L10n.Text("名单已过期，不能提供有效的当前判断。"),
        DropErrorKind.Cooling => L10n.Text("该名单下次可更新：") + (next?.LocalDateTime.ToString("g", L10n.ResolvedCulture) ?? ""),
        DropErrorKind.Interrupted => L10n.Text("最近一次更新失败或未完成，不能据此提供有效的当前判断。"),
        _ => L10n.Text("名单格式或元数据无法核验，没有据此作出判断。")
    };
}

public sealed record DropEntry(string Cidr, string SblId, string Registry, IpPrefix Range);

public sealed class DropList
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromHours(26);
    private static readonly HashSet<string> ValidRirs = ["arin", "ripencc", "apnic", "lacnic", "afrinic"];
    private static readonly HashSet<string> MetaKeys = ["type", "timestamp", "size", "records", "copyright", "terms"];
    private static readonly HashSet<string> EntryKeys = ["cidr", "sblid", "rir"];

    public DropFamily Family { get; }
    public DateTimeOffset GeneratedAt { get; }
    public string Copyright { get; }
    public string Terms { get; }
    public int ByteCount { get; }
    public IReadOnlyList<DropEntry> Entries { get; }
    public DateTimeOffset ExpiresAt => GeneratedAt + Lifetime;

    private DropList(DropFamily family, DateTimeOffset generatedAt, string copyright, string terms, int byteCount, List<DropEntry> entries)
    {
        Family = family;
        GeneratedAt = generatedAt;
        Copyright = copyright;
        Terms = terms;
        ByteCount = byteCount;
        Entries = entries;
    }

    public bool IsFresh(DateTimeOffset at) => at >= GeneratedAt.AddSeconds(-300) && at < ExpiresAt;

    public IReadOnlyList<DropEntry> Matches(PublicIp ip)
    {
        if (DropFamilyExtensions.ForIp(ip) != Family) return [];
        return Entries
            .Where(e => e.Range.Contains(ip.Bytes))
            .OrderByDescending(e => e.Range.Length)
            .ThenBy(e => e.Cidr, StringComparer.Ordinal)
            .ToList();
    }

    public static DropList Parse(byte[] raw, DropFamily family, DateTimeOffset? now = null)
    {
        var current = now ?? DateTimeOffset.UtcNow;
        if (raw.Length == 0 || raw.Length > IpRequestPolicy.MaximumBytes)
            throw new DropException(DropErrorKind.Format);

        var lines = SplitLfBytes(raw);
        if (lines.Count > 0 && lines[^1].Length == 0) lines.RemoveAt(lines.Count - 1);
        if (lines.Count < 2 || lines.Count > 50_001 || lines.Any(l => l.Length == 0 || l.Length > 4096))
            throw new DropException(DropErrorKind.Format);

        long expectedBodyBytes = 0;
        for (var i = 0; i < lines.Count - 1; i++) expectedBodyBytes += lines[i].Length + 1;

        JsonDocument metaDoc;
        try { metaDoc = JsonDocument.Parse(lines[^1]); }
        catch { throw new DropException(DropErrorKind.Format); }

        long epoch;
        string copyright;
        using (metaDoc)
        {
            var root = metaDoc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) throw new DropException(DropErrorKind.Format);
            var keys = root.EnumerateObject().Select(p => p.Name).ToHashSet(StringComparer.Ordinal);
            if (!keys.SetEquals(MetaKeys)) throw new DropException(DropErrorKind.Format);
            if (root.GetProperty("type").GetString() != "metadata") throw new DropException(DropErrorKind.Format);
            if (!root.GetProperty("timestamp").TryGetInt64(out epoch) || epoch < 1_577_836_800 || epoch > current.ToUnixTimeSeconds() + 300)
                throw new DropException(DropErrorKind.Format);
            if (!root.GetProperty("records").TryGetInt64(out var records) || records != lines.Count - 1)
                throw new DropException(DropErrorKind.Format);
            if (!root.GetProperty("size").TryGetInt64(out var size) || size != expectedBodyBytes)
                throw new DropException(DropErrorKind.Format);
            copyright = root.GetProperty("copyright").GetString() ?? "";
            if (copyright.Length > 512 || !copyright.Contains("The Spamhaus Project", StringComparison.Ordinal) ||
                copyright.Any(char.IsControl))
                throw new DropException(DropErrorKind.Format);
            if (root.GetProperty("terms").GetString() != "https://www.spamhaus.org/drop/terms/")
                throw new DropException(DropErrorKind.Format);
        }

        var entries = new List<DropEntry>(lines.Count - 1);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var expectedByteLen = family == DropFamily.V4 ? 4 : 16;

        for (var i = 0; i < lines.Count - 1; i++)
        {
            JsonDocument rowDoc;
            try { rowDoc = JsonDocument.Parse(lines[i]); }
            catch { throw new DropException(DropErrorKind.Format); }
            using (rowDoc)
            {
                var r = rowDoc.RootElement;
                if (r.ValueKind != JsonValueKind.Object) throw new DropException(DropErrorKind.Format);
                var keys = r.EnumerateObject().Select(p => p.Name).ToHashSet(StringComparer.Ordinal);
                if (!keys.SetEquals(EntryKeys)) throw new DropException(DropErrorKind.Format);

                var cidr = r.GetProperty("cidr").GetString();
                var sbl = r.GetProperty("sblid").GetString();
                var rir = r.GetProperty("rir").GetString();
                if (cidr is null || sbl is null || rir is null ||
                    !IpPrefix.TryParse(cidr, out var prefix) || prefix!.Text != cidr || prefix.Length <= 0 ||
                    prefix.Bytes.Length != expectedByteLen ||
                    !PublicIp.TryParse(cidr.Split('/')[0], out _) ||
                    !sbl.StartsWith("SBL", StringComparison.Ordinal) || sbl.Length is < 4 or > 20 ||
                    !sbl[3..].All(c => c is >= '0' and <= '9') ||
                    !ValidRirs.Contains(rir) ||
                    !seen.Add($"{cidr}|{sbl}|{rir}"))
                {
                    throw new DropException(DropErrorKind.Format);
                }
                entries.Add(new DropEntry(cidr, sbl, rir, prefix));
            }
        }

        return new DropList(family, DateTimeOffset.FromUnixTimeSeconds(epoch), copyright,
            "https://www.spamhaus.org/drop/terms/", raw.Length, entries);
    }

    private static List<byte[]> SplitLfBytes(byte[] raw)
    {
        var result = new List<byte[]>();
        var start = 0;
        for (var i = 0; i < raw.Length; i++)
        {
            if (raw[i] == (byte)'\n')
            {
                var len = i - start;
                var line = new byte[len];
                Buffer.BlockCopy(raw, start, line, 0, len);
                result.Add(line);
                start = i + 1;
            }
        }
        var tailLen = raw.Length - start;
        var tail = new byte[tailLen];
        Buffer.BlockCopy(raw, start, tail, 0, tailLen);
        result.Add(tail);
        return result;
    }
}

public sealed record DropSnapshot(
    DropFamily Family,
    DropList? List,
    DateTimeOffset? DownloadedAt,
    DateTimeOffset? NextUpdate,
    bool Interrupted);

public interface IDropProvider
{
    Task<DropSnapshot> ReadAsync(DropFamily family, DateTimeOffset now, CancellationToken ct = default);
    Task<DropSnapshot> UpdateAsync(DropFamily family, DateTimeOffset now, CancellationToken ct = default);
}

public sealed class DropRepository : IDropProvider
{
    private sealed class DropReceipt
    {
        public int Version { get; set; } = 1;
        public DropFamily Family { get; set; }
        public Guid AttemptId { get; set; }
        public DateTimeOffset AttemptedAt { get; set; }
        public DateTimeOffset? DownloadedAt { get; set; }
        public byte[]? Raw { get; set; }
        public bool Pending { get; set; }
        public bool Failed { get; set; }
        public DateTimeOffset? RetryNotBefore { get; set; }
        public DateTimeOffset NextUpdate =>
            RetryNotBefore is { } r && r > AttemptedAt.AddHours(24) ? r : AttemptedAt.AddHours(24);
    }

    private readonly string _directory;
    private readonly IIpQueryTransport _transport;
    private readonly SemaphoreSlim _lock = new(1, 1);

    public DropRepository(string directory, IIpQueryTransport? transport = null)
    {
        _directory = directory;
        _transport = transport ?? new IpHttpSession();
    }

    public async Task<DropSnapshot> ReadAsync(DropFamily family, DateTimeOffset now, CancellationToken ct = default)
    {
        await _lock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var receipt = LoadReceipt(family, now);
            return ToSnapshot(receipt, family, now);
        }
        finally
        {
            _lock.Release();
        }
    }

    public async Task<DropSnapshot> UpdateAsync(DropFamily family, DateTimeOffset now, CancellationToken ct = default)
    {
        DropReceipt attempt;
        await _lock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var existing = LoadReceipt(family, now);
            if (existing is not null && now < existing.NextUpdate)
                throw new DropException(DropErrorKind.Cooling, existing.NextUpdate);

            attempt = new DropReceipt
            {
                Family = family,
                AttemptId = Guid.NewGuid(),
                AttemptedAt = now,
                DownloadedAt = existing?.DownloadedAt,
                Raw = existing?.Raw,
                Pending = true,
                Failed = false
            };
            SaveReceipt(attempt);
        }
        finally
        {
            _lock.Release();
        }

        try
        {
            var resp = await _transport.SendAsync(family.SourceUri(), ct).ConfigureAwait(false);
            IpRequestPolicy.ValidateResponse(resp, allowDrop: true);
            var list = DropList.Parse(resp.Data, family, now);
            if (!list.IsFresh(now)) throw new DropException(DropErrorKind.Outdated);

            await _lock.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            try
            {
                attempt.Pending = false;
                attempt.Failed = false;
                attempt.Raw = resp.Data;
                attempt.DownloadedAt = now;
                attempt.RetryNotBefore = null;
                SaveReceipt(attempt);
                return ToSnapshot(attempt, family, now);
            }
            finally { _lock.Release(); }
        }
        catch (Exception ex)
        {
            DateTimeOffset? retry = ex is IpCheckException { Kind: IpCheckErrorKind.RateLimited } rle
                ? now.AddSeconds(Math.Min(rle.RetrySeconds, 31_536_000))
                : null;

            await _lock.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            try
            {
                attempt.Pending = false;
                attempt.Failed = true;
                attempt.RetryNotBefore = retry;
                SaveReceipt(attempt);
            }
            finally { _lock.Release(); }
            throw;
        }
    }

    private string FilePath(DropFamily family) => Path.Combine(_directory, $"drop-{family.Wire()}.json");

    private DropReceipt? LoadReceipt(DropFamily family, DateTimeOffset now)
    {
        var path = FilePath(family);
        if (!File.Exists(path)) return null;
        try
        {
            var data = LocalWorkspaceBackup.ReadData(path, 1_500_000);
            var receipt = JsonSerializer.Deserialize<DropReceipt>(data);
            if (receipt is null || receipt.Version != 1 || receipt.Family != family ||
                receipt.AttemptedAt > now.AddSeconds(300) ||
                (receipt.Raw is null) != (receipt.DownloadedAt is null))
            {
                throw new DropException(DropErrorKind.Cache);
            }
            return receipt;
        }
        catch (DropException) { throw; }
        catch { throw new DropException(DropErrorKind.Cache); }
    }

    private void SaveReceipt(DropReceipt receipt)
    {
        try
        {
            var data = JsonSerializer.SerializeToUtf8Bytes(receipt);
            if (data.Length > 1_500_000) throw new DropException(DropErrorKind.Cache);
            LocalWorkspaceBackup.WriteAtomic(data, FilePath(receipt.Family));
        }
        catch (DropException) { throw; }
        catch { throw new DropException(DropErrorKind.Cache); }
    }

    private static DropSnapshot ToSnapshot(DropReceipt? receipt, DropFamily family, DateTimeOffset now)
    {
        if (receipt is null)
            return new DropSnapshot(family, null, null, null, false);
        var list = receipt.Raw is not null ? DropList.Parse(receipt.Raw, family, now) : null;
        return new DropSnapshot(family, list, receipt.DownloadedAt, receipt.NextUpdate, receipt.Pending || receipt.Failed);
    }
}
