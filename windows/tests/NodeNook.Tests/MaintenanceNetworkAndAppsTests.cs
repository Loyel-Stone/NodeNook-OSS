using System.Net;
using System.Text;
using System.Text.Json;
using NodeNook.Core.Applications;
using NodeNook.Core.Credentials;
using NodeNook.Core.IpLookup;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;
using NodeNook.Core.Network;
using NodeNook.Core.Storage;
using NodeNook.Core.Store;
using Xunit;

namespace NodeNook.Tests;

public sealed class MaintenanceNetworkAndAppsTests
{
    private const string ValidEd25519Key =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";

    [Fact]
    public void EmbeddedLinuxScripts_UseStrictLfNewlines()
    {
        Assert.DoesNotContain("\r", PublicServerMaintenance.Source);
        Assert.DoesNotContain("\r", PublicNetworkDiagnostics.Source);
        Assert.DoesNotContain("\r", WorkspaceApplicationCatalog.Command);
        Assert.Contains("def main_m2(request):", PublicServerMaintenance.Source);
        Assert.Contains("def docker_snapshot():", PublicServerMaintenance.Source);
        Assert.Contains("def certbot_snapshot(", PublicServerMaintenance.Source);
        Assert.Contains("NodeNook network read-only v1", PublicNetworkDiagnostics.Source);
    }

    [Fact]
    public void MaintenanceAuthorization_EnforcesTargetHostKeyExpiryAndOptions()
    {
        var now = DateTimeOffset.UtcNow;
        var opts = new MaintenanceOptions { PersistentBBR = true, SshPort = 22 };
        var grant = new MaintenanceAuthorization("target-1", ValidEd25519Key, MaintenanceAction.Initialize, now.AddSeconds(120), opts);

        var cmd = PublicServerMaintenance.BuildWriteCommand(MaintenanceAction.Initialize, grant, "target-1", ValidEd25519Key, opts, now);
        Assert.Contains("sudo -n python3 -I -c", cmd);

        // Expired grant rejected
        Assert.Throws<PublicMaintenanceException>(() =>
            PublicServerMaintenance.BuildWriteCommand(MaintenanceAction.Initialize, grant, "target-1", ValidEd25519Key, opts, now.AddSeconds(121)));

        // Mismatched options rejected
        Assert.Throws<PublicMaintenanceException>(() =>
            PublicServerMaintenance.BuildWriteCommand(MaintenanceAction.Initialize, grant, "target-1", ValidEd25519Key, opts with { SwapMiB = 1024 }, now));

        // Mismatched target rejected
        Assert.Throws<PublicMaintenanceException>(() =>
            PublicServerMaintenance.BuildWriteCommand(MaintenanceAction.Initialize, grant, "other-target", ValidEd25519Key, opts, now));
    }

    [Fact]
    public void NetworkDiagnosticTarget_RejectsUnsafeUrls()
    {
        var ok = new NetworkDiagnosticTarget("https://example.com/", authorized: true);
        Assert.Equal("https://example.com/", ok.Url);

        Assert.Throws<NodeNookException>(() => new NetworkDiagnosticTarget("https://example.com/", authorized: false));
        Assert.Throws<NodeNookException>(() => new NetworkDiagnosticTarget("https://user:pass@example.com/", authorized: true));
        Assert.Throws<NodeNookException>(() => new NetworkDiagnosticTarget("https://example.com/?token=1", authorized: true));
        Assert.Throws<NodeNookException>(() => new NetworkDiagnosticTarget("https://example.com/#frag", authorized: true));
        Assert.Throws<NodeNookException>(() => new NetworkDiagnosticTarget("ftp://example.com/", authorized: true));
    }

    [Fact]
    public void WorkspaceApplications_RecognizesKnownProductsAndCorrelatesPidListeners()
    {
        Assert.Equal("Docker Engine", new WorkspaceApplication { Unit = "docker.service" }.ProductName);
        Assert.Equal("Nginx", new WorkspaceApplication { Unit = "nginx.service" }.ProductName);
        Assert.Equal("Certbot", new WorkspaceApplication { Unit = "certbot.service" }.ProductName);
        Assert.Equal("BaoTa Panel", new WorkspaceApplication { Unit = "bt.service", BaotaEvidence = true }.ProductName);
        Assert.Null(new WorkspaceApplication { Unit = "bt.service", BaotaEvidence = false }.ProductName);

        var details = new WorkspaceServiceDetails("LoadState=loaded\nActiveState=active\nMainPID=1420\nMemoryCurrent=1048576\nPackageVersion=1.24.0");
        Assert.Equal("loaded", details.Load);
        Assert.Equal(1420, details.ProcessId);
        Assert.Equal(1048576, details.MemoryBytes);
        Assert.Equal("1.24.0", details.Version);

        var inv = new ServerNetworkInventory(
            "2026-12-08T00:00:00Z", [], [],
            [
                new("tcp", "0.0.0.0:443", "users:((\"nginx\",pid=1420,fd=6))"),
                new("tcp", "0.0.0.0:22", "users:((\"sshd\",pid=812,fd=3))")
            ],
            new("unknown", null, "", "unknown", null, ""),
            new("root", 0, [], "", []),
            []);
        var matched = details.ListenersIn(inv);
        Assert.Single(matched);
        Assert.Equal("0.0.0.0:443", matched[0].LocalAddress);
    }

    [Fact]
    public void WorkspacePanelStatus_EnforcesHttpsNoRedirectAndValidPayload()
    {
        var panel = new WorkspaceBookmark { Kind = WorkspaceBookmarkKind.Panel, Name = "Panel", Value = "https://panel.example.com" };
        var req = WorkspacePanelStatus.BuildStatusRequest(panel, "valid-monitor-token-12345");
        Assert.Equal("https://panel.example.com/panel/api/server/status", req.RequestUri!.AbsoluteUri);
        Assert.Equal("Bearer", req.Headers.Authorization!.Scheme);

        var httpPanel = new WorkspaceBookmark { Kind = WorkspaceBookmarkKind.Panel, Name = "Plain", Value = "http://panel.example.com" };
        Assert.Throws<NodeNookException>(() => WorkspacePanelStatus.BuildStatusRequest(httpPanel, "valid-monitor-token-12345"));

        var redirect = new HttpResponseMessage(HttpStatusCode.Found);
        var redirEx = Assert.Throws<NodeNookException>(() => WorkspacePanelStatus.ValidateResponse(redirect));
        Assert.Equal(NodeNookErrorKind.RedirectBlocked, redirEx.Kind);

        var payload = Encoding.UTF8.GetBytes("""{"success":true,"obj":{"panelVersion":"2.4.0","xray":{"version":"1.8.24","state":"running"},"netTraffic":{"sent":1000,"recv":2000}}}""");
        var status = WorkspacePanelStatus.Decode(payload);
        Assert.Equal("2.4.0", status.PanelVersion);
        Assert.Equal("running", status.CoreState);
        Assert.Equal(1000, status.ServerBytesSent);
    }

    [Fact]
    public void PublicIpAndRdap_RejectsPrivateIpsAndBlocksLacnic()
    {
        Assert.Equal("1.1.1.1", new PublicIp("1.1.1.1").Address);
        Assert.Equal("2606:4700:4700::1111", new PublicIp("2606:4700:4700::1111").Address);
        Assert.Throws<IpCheckException>(() => new PublicIp("192.168.1.1"));
        Assert.Throws<IpCheckException>(() => new PublicIp("10.0.0.1"));
        Assert.Throws<IpCheckException>(() => new PublicIp("127.0.0.1"));
        Assert.Throws<IpCheckException>(() => new PublicIp("2001:db8::1"));
        Assert.Throws<IpCheckException>(() => new PublicIp("example.com"));

        // Bootstrap resolving to LACNIC must fail closed with UnapprovedRegistry
        using var doc = JsonDocument.Parse("""
        {
          "services": [
            [["1.0.0.0/8"], ["https://rdap.apnic.net/"]],
            [["200.0.0.0/8"], ["https://rdap.lacnic.net/rdap/"]]
          ]
        }
        """);
        Assert.Equal(RdapRegistry.Apnic, IpDataClient.ResolveRegistry(new PublicIp("1.1.1.1"), doc.RootElement));
        var lacnicEx = Assert.Throws<IpCheckException>(() =>
            IpDataClient.ResolveRegistry(new PublicIp("200.1.2.3"), doc.RootElement));
        Assert.Equal(IpCheckErrorKind.UnapprovedRegistry, lacnicEx.Kind);
    }

    [Fact]
    public async Task DropListAndRepository_ParsesMatchesAndEnforces24hThrottle()
    {
        var now = new DateTimeOffset(2026, 12, 8, 10, 0, 0, TimeSpan.Zero);
        var entry1 = """{"cidr":"1.10.16.0/20","sblid":"SBL12345","rir":"apnic"}""" + "\n";
        var bodyBytes = Encoding.UTF8.GetByteCount(entry1);
        var meta = $$$"""{"type":"metadata","timestamp":{{{now.ToUnixTimeSeconds()}}},"size":{{{bodyBytes}}},"records":1,"copyright":"(c) 2026 The Spamhaus Project","terms":"https://www.spamhaus.org/drop/terms/"}""" + "\n";
        var raw = Encoding.UTF8.GetBytes(entry1 + meta);

        var list = DropList.Parse(raw, DropFamily.V4, now);
        Assert.Single(list.Entries);
        Assert.Single(list.Matches(new PublicIp("1.10.16.5")));
        Assert.Empty(list.Matches(new PublicIp("1.1.1.1")));

        var dir = Path.Combine(Path.GetTempPath(), "nodenook-drop-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            var fakeTransport = new FakeIpTransport(raw);
            var repo = new DropRepository(dir, fakeTransport);
            var snap = await repo.UpdateAsync(DropFamily.V4, now);
            Assert.NotNull(snap.List);
            Assert.False(snap.Interrupted);

            // Second update within 24 hours must be blocked with Cooling
            var coolEx = await Assert.ThrowsAsync<DropException>(() =>
                repo.UpdateAsync(DropFamily.V4, now.AddHours(1)));
            Assert.Equal(DropErrorKind.Cooling, coolEx.Kind);
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void NodeStore_SyntheticDemoAndMetadataEditPreserveSnapshots()
    {
        var dir = Path.Combine(Path.GetTempPath(), "nodenook-demo-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            var store = NodeStore.CreateSyntheticDemo(dir);
            Assert.Equal(2, store.Servers.Count);
            var atlas = store.Servers[0];
            Assert.True(store.Snapshots.ContainsKey(atlas.Id));
            Assert.True(store.HasFreshPreflight(atlas));

            // Editing name & notes must preserve snapshot
            store.SaveServerMetadata(atlas.Id, "Atlas Renamed", "Updated note");
            Assert.Equal("Atlas Renamed", store.Servers[0].Name);
            Assert.True(store.Snapshots.ContainsKey(atlas.Id));
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    private sealed class FakeIpTransport(byte[] payload) : IIpQueryTransport
    {
        public Task<IpHttpResponse> SendAsync(Uri url, CancellationToken cancellationToken = default) =>
            Task.FromResult(new IpHttpResponse(payload, 200, "application/json"));
    }
}
