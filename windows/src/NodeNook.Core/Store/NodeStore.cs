using System.Diagnostics;
using System.Text;
using System.Text.Json;
using NodeNook.Core.Applications;
using NodeNook.Core.Credentials;
using NodeNook.Core.Localization;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;
using NodeNook.Core.Network;
using NodeNook.Core.Ssh;
using NodeNook.Core.Storage;

namespace NodeNook.Core.Store;

public delegate Task<byte[]> RemoteCommandExecutor(
    NodeConfiguration server,
    string command,
    string? password,
    bool writes,
    int timeoutSeconds,
    CancellationToken cancellationToken);

/// <summary>
/// Central application state coordinator mirroring NodeNook v2.0.0 NodeStore.
/// </summary>
public sealed class NodeStore
{
    private readonly INodeConfigurationStorage _storage;
    private readonly ICredentialStore _credentials;
    private readonly RemoteCommandExecutor _execute;
    private readonly IWorkspaceSftpService _sftp;
    private readonly ISshTransport _sshTransport;

    private readonly HashSet<Guid> _pausedCredentialReads = [];
    private readonly Dictionary<Guid, long> _networkReadStartedTick = new();
    private readonly List<NodeConfiguration> _servers = [];
    private readonly Dictionary<Guid, PublicServerSnapshot> _snapshots = new();
    private readonly Dictionary<Guid, DateTimeOffset> _updatedAt = new();
    private readonly Dictionary<Guid, string> _status = new();
    private readonly Dictionary<Guid, IReadOnlyList<MaintenanceStep>> _results = new();
    private readonly HashSet<Guid> _uncertainWrites = [];
    private readonly Dictionary<Guid, ServerNetworkInventory> _networkInventories = new();
    private readonly Dictionary<Guid, ServiceDiagnosticResult> _serviceDiagnostics = new();
    private readonly Dictionary<Guid, string> _networkStatus = new();

    public event Action? StateChanged;

    public IReadOnlyList<NodeConfiguration> Servers => _servers;
    public IReadOnlyDictionary<Guid, PublicServerSnapshot> Snapshots => _snapshots;
    public IReadOnlyDictionary<Guid, DateTimeOffset> UpdatedAt => _updatedAt;
    public IReadOnlyDictionary<Guid, string> Status => _status;
    public IReadOnlyDictionary<Guid, IReadOnlyList<MaintenanceStep>> Results => _results;
    public IReadOnlySet<Guid> UncertainWrites => _uncertainWrites;
    public IReadOnlyDictionary<Guid, ServerNetworkInventory> NetworkInventories => _networkInventories;
    public IReadOnlyDictionary<Guid, ServiceDiagnosticResult> ServiceDiagnostics => _serviceDiagnostics;
    public IReadOnlyDictionary<Guid, string> NetworkStatus => _networkStatus;

    public bool Busy { get; private set; }
    public Guid? ActiveServerId { get; private set; }
    public bool StorageReady { get; private set; }
    public string? EvidenceLabel { get; }
    public string? DataDirectory { get; }
    public string? MaintenanceNoticeDetail { get; private set; }

    private string? _notice;
    public string? Notice
    {
        get => _notice;
        set
        {
            _notice = value;
            MaintenanceNoticeDetail = null;
            NotifyChanged();
        }
    }

    public NodeStore(
        INodeConfigurationStorage storage,
        ICredentialStore credentials,
        string? evidenceLabel = null,
        string? dataDirectory = null,
        RemoteCommandExecutor? execute = null,
        IWorkspaceSftpService? sftp = null,
        ISshTransport? sshTransport = null)
    {
        _storage = storage;
        _credentials = credentials;
        EvidenceLabel = evidenceLabel;
        DataDirectory = dataDirectory;
        _sshTransport = sshTransport ?? new TmdsSshTransport();
        _sftp = sftp ?? new TmdsWorkspaceSftpService();
        _execute = execute ?? ((server, cmd, pwd, writes, timeout, ct) =>
            _sshTransport.ExecuteAsync(server, cmd, pwd, writes, timeout, ct));

        try
        {
            var loaded = _storage.Load();
            if (loaded is not null) _servers.AddRange(loaded);
            StorageReady = true;
        }
        catch (Exception ex)
        {
            _notice = ex.Message;
            StorageReady = false;
        }
    }

    public void ClearCredentialSession() => _credentials.ClearSshSession();

    public Task<SshHostKey> ObserveHostKeyAsync(string host, ushort port, CancellationToken ct = default) =>
        _sshTransport.ObserveHostKeyAsync(host, port, ct);

    public void Save(NodeConfiguration server, string? password)
    {
        if (!StorageReady || Busy)
            throw NodeNookException.Storage("请先解决存储错误或等待当前操作完成。");

        var candidate = server.Clone();
        candidate.Validate();

        var next = _servers.Select(s => s.Clone()).ToList();
        var existingIndex = next.FindIndex(s => s.Id == candidate.Id);
        var old = existingIndex >= 0 ? _servers[existingIndex] : null;
        if (existingIndex >= 0) next[existingIndex] = candidate;
        else next.Add(candidate);

        var oldPassword = _credentials.Load(candidate.Id);
        var sameTarget = old is not null && old.ToTarget().Identity == candidate.ToTarget().Identity;
        var passwordMode = string.IsNullOrEmpty(candidate.IdentityFile) && !candidate.UseAgent;
        ServerCredential? newPassword = string.IsNullOrEmpty(password) ? null : new ServerCredential(password);

        if (passwordMode && newPassword is null && (!sameTarget || oldPassword is null))
            throw NodeNookException.Configuration("请为当前服务器目标重新输入 SSH 密码。");

        try
        {
            if (newPassword is not null) _credentials.Save(newPassword, candidate.Id);
            else if (!sameTarget || !passwordMode) _credentials.Delete(candidate.Id);
            _storage.Save(next);
        }
        catch
        {
            try
            {
                if (oldPassword is not null) _credentials.Save(oldPassword, candidate.Id);
                else _credentials.Delete(candidate.Id);
            }
            catch
            {
                throw NodeNookException.Storage("保存失败，凭据回滚也未完成。请重新核对当前服务器凭据。");
            }
            throw;
        }

        _servers.Clear();
        _servers.AddRange(next);
        _networkReadStartedTick.Remove(candidate.Id);
        if (newPassword is not null || !sameTarget || !passwordMode)
            _pausedCredentialReads.Remove(candidate.Id);
        _snapshots.Remove(candidate.Id);
        _updatedAt.Remove(candidate.Id);
        _status.Remove(candidate.Id);
        _results.Remove(candidate.Id);
        _networkInventories.Remove(candidate.Id);
        _serviceDiagnostics.Remove(candidate.Id);
        _networkStatus.Remove(candidate.Id);
        if (!sameTarget) _uncertainWrites.Remove(candidate.Id);
        NotifyChanged();
    }

    public void SaveServerMetadata(Guid id, string name, string notes)
    {
        if (!StorageReady) throw NodeNookException.Storage("找不到要编辑的服务器。");
        var index = _servers.FindIndex(s => s.Id == id);
        if (index < 0) throw NodeNookException.Storage("找不到要编辑的服务器。");

        var next = _servers.Select(s => s.Clone()).ToList();
        var label = (name ?? string.Empty).Trim();
        var details = (notes ?? string.Empty).Trim();
        next[index].Name = string.IsNullOrEmpty(label) ? next[index].Host : label;
        next[index].Notes = string.IsNullOrEmpty(details) ? null : details;
        next[index].Validate();

        if (next[index].Equals(_servers[index])) return;
        _storage.Save(next);
        _servers.Clear();
        _servers.AddRange(next);
        NotifyChanged();
    }

    public void Remove(Guid id)
    {
        if (!StorageReady || Busy) throw NodeNookException.Storage("请等待当前操作完成。");
        var next = _servers.Where(s => s.Id != id).Select(s => s.Clone()).ToList();
        var previous = _credentials.Load(id);
        _credentials.Delete(id);
        try
        {
            _storage.Save(next);
        }
        catch
        {
            if (previous is not null) _credentials.Save(previous, id);
            throw;
        }

        _pausedCredentialReads.Remove(id);
        _networkReadStartedTick.Remove(id);
        _servers.Clear();
        _servers.AddRange(next);
        _snapshots.Remove(id);
        _updatedAt.Remove(id);
        _status.Remove(id);
        _results.Remove(id);
        _networkInventories.Remove(id);
        _serviceDiagnostics.Remove(id);
        _networkStatus.Remove(id);
        _uncertainWrites.Remove(id);
        NotifyChanged();
    }

    public bool HasCurrentConnection(NodeConfiguration server)
    {
        var current = _servers.FirstOrDefault(s => s.Id == server.Id);
        if (current is null) return false;
        var clone = current.Clone();
        clone.Name = server.Name;
        clone.Notes = server.Notes;
        return clone.Equals(server);
    }

    public bool HasFreshPreflight(NodeConfiguration server, DateTimeOffset? now = null)
    {
        if (!HasCurrentConnection(server) || !_snapshots.ContainsKey(server.Id) || !_updatedAt.TryGetValue(server.Id, out var checkedAt))
            return false;
        var current = now ?? DateTimeOffset.UtcNow;
        var elapsed = (current - checkedAt).TotalSeconds;
        return elapsed >= 0 && elapsed < 300 && !_uncertainWrites.Contains(server.Id);
    }

    public async Task RefreshAsync(NodeConfiguration server, MaintenanceOptions? options = null, bool automatic = false, CancellationToken ct = default)
    {
        if (automatic && _pausedCredentialReads.Contains(server.Id)) return;
        await PerformMaintenanceAsync(server, null, options ?? new MaintenanceOptions(), ct).ConfigureAwait(false);
    }

    public async Task MaintainAsync(
        NodeConfiguration server,
        MaintenanceAction action,
        MaintenanceAuthorization authorization,
        MaintenanceOptions? options = null,
        CancellationToken ct = default)
    {
        if (!HasFreshPreflight(server))
        {
            Notice = L10n.Text("请先读取当前状态。预检超过五分钟或上次写入结果未知时，需要重新读取。");
            return;
        }
        await PerformMaintenanceAsync(server, (action, authorization), options ?? new MaintenanceOptions(), ct).ConfigureAwait(false);
    }

    private async Task PerformMaintenanceAsync(
        NodeConfiguration server,
        (MaintenanceAction Action, MaintenanceAuthorization Auth)? writeOp,
        MaintenanceOptions options,
        CancellationToken ct)
    {
        if (Busy || !StorageReady || !HasCurrentConnection(server)) return;
        Busy = true;
        ActiveServerId = server.Id;
        _notice = null;
        MaintenanceNoticeDetail = null;
        _status[server.Id] = writeOp is null ? "正在读取…" : "正在自动执行并读回，请等待…";
        NotifyChanged();

        var requestAttempted = false;
        try
        {
            string command;
            if (writeOp is { } op)
            {
                if (options.SshPort != server.SshPort) throw PublicMaintenanceException.Authorization();
                command = PublicServerMaintenance.BuildWriteCommand(
                    op.Action, op.Auth, server.ToTarget().Identity, server.SshHostKey, options);
            }
            else
            {
                var bound = options with { SshPort = server.SshPort };
                command = PublicServerMaintenance.BuildReadCommand(bound);
            }

            var password = EvidenceLabel is null ? await LoadSshPasswordAsync(server, ct).ConfigureAwait(false) : null;
            requestAttempted = true;
            var data = await _execute(server, command, password, writeOp is not null, writeOp is null ? 60 : 900, ct).ConfigureAwait(false);
            var reply = PublicMaintenanceReply.Decode(data);

            if (reply.Snapshot is not null)
            {
                _snapshots[server.Id] = reply.Snapshot;
                _updatedAt[server.Id] = DateTimeOffset.UtcNow;
            }
            if (writeOp is not null && reply.Steps is not null)
            {
                _results[server.Id] = reply.Steps;
            }

            if (reply.Success)
            {
                _uncertainWrites.Remove(server.Id);
                _status[server.Id] = writeOp is null ? "SSH 已连接 · 状态已更新" : "操作完成 · 已逐项读回";
            }
            else
            {
                if (reply.Outcome == "unknown") _uncertainWrites.Add(server.Id);
                _status[server.Id] = reply.Outcome == "unknown" ? "结果未知 · 请先重新读取" : "操作未开始或已被拒绝";
                _notice = PublicMaintenanceException.MessageFor(reply.Error) +
                    (reply.Outcome == "unknown" ? L10n.Text("\n请先刷新状态，不要直接重复写入。") : "");
                MaintenanceNoticeDetail = reply.Error;
            }
        }
        catch (Exception ex)
        {
            _status[server.Id] = "本次操作未完成";
            if (writeOp is not null && requestAttempted) _uncertainWrites.Add(server.Id);
            _notice = writeOp is null || !requestAttempted
                ? ex.Message
                : L10n.Text("写入未能确认。请先刷新状态再决定下一步。\n") + ex.Message;
            MaintenanceNoticeDetail = null;
        }
        finally
        {
            Busy = false;
            ActiveServerId = null;
            NotifyChanged();
        }
    }

    public Task InspectNetworkAsync(NodeConfiguration server, CancellationToken ct = default) =>
        ReadNetworkAsync(server, null, ct);

    public Task DiagnoseServiceAsync(NodeConfiguration server, NetworkDiagnosticTarget target, CancellationToken ct = default) =>
        ReadNetworkAsync(server, target, ct);

    private async Task ReadNetworkAsync(NodeConfiguration server, NetworkDiagnosticTarget? target, CancellationToken ct)
    {
        if (Busy || !StorageReady || !HasCurrentConnection(server)) return;
        Busy = true;
        ActiveServerId = server.Id;
        _notice = null;
        MaintenanceNoticeDetail = null;
        _networkStatus[server.Id] = "正在通过 SSH 读取服务器网络…";
        NotifyChanged();

        try
        {
            var command = target is not null
                ? PublicNetworkDiagnostics.BuildDiagnosticCommand(target)
                : PublicNetworkDiagnostics.InventoryCommand;
            var password = EvidenceLabel is null ? await LoadSshPasswordAsync(server, ct).ConfigureAwait(false) : null;
            var startedTick = Stopwatch.GetTimestamp();
            var data = await _execute(server, command, password, false, 90, ct).ConfigureAwait(false);
            if (!HasCurrentConnection(server)) return;

            var reply = PublicNetworkReply.Decode(data);
            if (!reply.Success)
                throw NodeNookException.Configuration("网络报告未能生成，请检查服务器的工具与读取权限。");

            if (target is not null)
            {
                if (reply.Diagnostic is null || reply.Diagnostic.TargetUrl != target.Url)
                    throw NodeNookException.InvalidResponse();
                _serviceDiagnostics[server.Id] = reply.Diagnostic;
                _networkStatus[server.Id] = "诊断已完成，请查看各阶段结果。";
            }
            else
            {
                if (reply.Inventory is null) throw NodeNookException.InvalidResponse();
                RecordNetworkInventory(reply.Inventory, server.Id, startedTick);
                _networkStatus[server.Id] = "服务器网络清单已更新。";
            }
        }
        catch (Exception ex)
        {
            _networkStatus[server.Id] = "本次网络读取未完成；此前结果未更新。";
            _notice = ex.Message;
        }
        finally
        {
            Busy = false;
            ActiveServerId = null;
            NotifyChanged();
        }
    }

    public async Task<WorkspaceApplicationCatalog> ReadWorkspaceApplicationsAsync(NodeConfiguration server, CancellationToken ct = default)
    {
        if (!HasCurrentConnection(server) || !StorageReady)
            throw NodeNookException.RemoteConnectionsDisabled();

        var password = EvidenceLabel is null ? await WorkspacePasswordAsync(server, ct).ConfigureAwait(false) : null;
        var data = await _execute(server, WorkspaceApplicationCatalog.Command, password, false, 45, ct).ConfigureAwait(false);
        var catalog = WorkspaceApplicationCatalog.Decode(data);
        ct.ThrowIfCancellationRequested();
        if (!HasCurrentConnection(server)) throw new MaintenanceException(MaintenanceErrorKind.Cancelled);

        var startedTick = Stopwatch.GetTimestamp();
        var hasRecent = _networkReadStartedTick.TryGetValue(server.Id, out var prev) &&
            Stopwatch.GetElapsedTime(prev, startedTick) < TimeSpan.FromSeconds(30);

        if (EvidenceLabel is null && !hasRecent)
        {
            try
            {
                var netData = await _execute(server, PublicNetworkDiagnostics.InventoryCommand, password, false, 45, ct).ConfigureAwait(false);
                if (!ct.IsCancellationRequested && HasCurrentConnection(server))
                {
                    var reply = PublicNetworkReply.Decode(netData);
                    if (reply.Success && reply.Inventory is not null)
                    {
                        RecordNetworkInventory(reply.Inventory, server.Id, startedTick);
                        NotifyChanged();
                    }
                }
            }
            catch
            {
                // Best-effort network inventory reuse for listener mapping
            }
        }

        return catalog;
    }

    public async Task<WorkspaceTerminalSession> OpenWorkspaceTerminalAsync(
        NodeConfiguration server,
        string? command,
        int columns,
        int rows,
        Action<byte[]> onReceive,
        Action<int?> onEnded,
        CancellationToken ct = default)
    {
        var password = await WorkspacePasswordAsync(server, ct).ConfigureAwait(false);
        return await WorkspaceTerminalSession.ConnectAsync(server, password, command, columns, rows, onReceive, onEnded, ct).ConfigureAwait(false);
    }

    public async Task<WorkspaceRemoteDirectory?> ManageWorkspaceFilesAsync(
        NodeConfiguration server,
        WorkspaceFileAction action,
        string? readBackIn = null,
        CancellationToken ct = default)
    {
        var password = await WorkspacePasswordAsync(server, ct).ConfigureAwait(false);
        try
        {
            return await _sftp.PerformAsync(action, server, password, readBackIn, ct).ConfigureAwait(false);
        }
        catch (WorkspaceFileException) { throw; }
        catch
        {
            if (action.WritesRemote) throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
            throw;
        }
    }

    public IReadOnlyList<WorkspaceBookmark> LoadWorkspaceBookmarks(NodeConfiguration server)
    {
        var file = BookmarkFile(server);
        if (!File.Exists(file)) return [];
        var data = LocalWorkspaceBackup.ReadData(file, 1_048_576);
        var values = JsonSerializer.Deserialize<List<WorkspaceBookmark>>(data) ?? [];
        ValidateBookmarks(values);
        return values;
    }

    public void SaveWorkspaceBookmarks(IReadOnlyList<WorkspaceBookmark> values, NodeConfiguration server)
    {
        ValidateBookmarks(values);
        var data = JsonSerializer.SerializeToUtf8Bytes(values);
        if (data.Length > 1_048_576) throw NodeNookException.ResponseTooLarge();
        LocalWorkspaceBackup.WriteAtomic(data, BookmarkFile(server));
    }

    public void ImportMetadata(WorkspaceBackupArchive archive)
    {
        archive.Validate();
        if (!StorageReady || Busy)
            throw NodeNookException.Storage("请等待当前操作完成或解决存储错误。");

        var existingIds = _servers.Select(s => s.Id).ToHashSet();
        var next = _servers.Select(s => s.Clone()).ToList();
        var added = 0;
        foreach (var node in archive.Nodes)
        {
            if (existingIds.Add(node.Id))
            {
                next.Add(node.Clone());
                added++;
            }
        }
        _storage.Save(next);
        _servers.Clear();
        _servers.AddRange(next);
        _notice = L10n.Format("已导入 %@ 台新服务器；已有记录保持原样。凭据需在本机重新配置。", added.ToString());
        MaintenanceNoticeDetail = null;
        NotifyChanged();
    }

    private void RecordNetworkInventory(ServerNetworkInventory inventory, Guid id, long startedTick)
    {
        if (_networkReadStartedTick.TryGetValue(id, out var prev) && prev > startedTick) return;
        _networkInventories[id] = inventory;
        _networkReadStartedTick[id] = startedTick;
    }

    private async Task<string?> WorkspacePasswordAsync(NodeConfiguration server, CancellationToken ct)
    {
        if (!StorageReady || !HasCurrentConnection(server) || EvidenceLabel is not null)
            throw NodeNookException.RemoteConnectionsDisabled();
        var password = await LoadSshPasswordAsync(server, ct).ConfigureAwait(false);
        if (string.IsNullOrEmpty(server.IdentityFile) && !server.UseAgent && string.IsNullOrEmpty(password))
            throw NodeNookException.Configuration("此服务器未保存 SSH 密码，请在登录设置中补充。");
        return password;
    }

    private async Task<string?> LoadSshPasswordAsync(NodeConfiguration server, CancellationToken ct)
    {
        if (!string.IsNullOrEmpty(server.IdentityFile) || server.UseAgent) return null;
        var cred = await _credentials.LoadForSshAsync(server.Id, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        if (!HasCurrentConnection(server)) throw new MaintenanceException(MaintenanceErrorKind.Cancelled);
        _pausedCredentialReads.Remove(server.Id);
        return cred?.ToPlainString();
    }

    private static void ValidateBookmarks(IReadOnlyList<WorkspaceBookmark> values)
    {
        if (values.Count > 100 || values.Select(v => v.Id).Distinct().Count() != values.Count)
            throw NodeNookException.InvalidResponse();
        foreach (var item in values) item.Validate();
    }

    private string BookmarkFile(NodeConfiguration server)
    {
        if (!StorageReady || !HasCurrentConnection(server) || string.IsNullOrEmpty(DataDirectory))
            throw NodeNookException.RemoteConnectionsDisabled();
        return Path.Combine(DataDirectory, $"workspace-{server.Id:D}-{server.ToTarget().Identity}.json");
    }

    private void NotifyChanged() => StateChanged?.Invoke();

    /// <summary>
    /// Creates an isolated synthetic demo store (Atlas & Cedar) for visual inspection and offline verification.
    /// Never connects to real servers or Windows Credential Manager.
    /// </summary>
    public static NodeStore CreateSyntheticDemo(string tempDirectory)
    {
        const string demoKeyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
        const string demoKeyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB";

        var atlas = new NodeConfiguration
        {
            Id = Guid.Parse("11111111-1111-4111-8111-111111111111"),
            Name = "Atlas · Demo",
            Notes = "Synthetic demo · No real server connection",
            Host = "192.0.2.10",
            SshPort = 2222,
            SshUser = "root",
            SshHostKey = demoKeyA
        };
        var cedar = new NodeConfiguration
        {
            Id = Guid.Parse("22222222-2222-4222-8222-222222222222"),
            Name = "Cedar · IPv6 Demo",
            Notes = "IPv6 synthetic server",
            Host = "2001:db8::10",
            SshPort = 22,
            SshUser = "admin",
            SshHostKey = demoKeyB
        };

        Directory.CreateDirectory(tempDirectory);
        var storage = new JsonNodeConfigurationStorage(tempDirectory);
        storage.Save([atlas, cedar]);

        var snapshot = new PublicServerSnapshot
        {
            Os = "Ubuntu 24.04 LTS (synthetic)",
            Cpu = "Synthetic CPU",
            CpuCount = 2,
            MemoryTotalBytes = 2L * 1024 * 1024 * 1024,
            MemoryAvailableBytes = 1L * 1024 * 1024 * 1024,
            DiskTotalBytes = 80_000_000_000,
            DiskAvailableBytes = 60_000_000_000,
            UptimeSeconds = 3600,
            Load = "0.10 0.20 0.15",
            Congestion = "bbr",
            DefaultQueue = "fq",
            InterfaceQueue = "fq",
            BbrQueueReady = true,
            BbrPersistence = "sysctl + guarded boot queue configured; unit enabled=enabled; active=active",
            SwapBytes = 1024L * 1024 * 1024,
            SwapPersistence = "configured via systemd; enabled=enabled",
            Timezone = "UTC",
            NtpSynchronized = false,
            NtpStatus = "configured NTP=yes; timesyncd=active; chrony=inactive; synchronized=False",
            Fail2ban = "LoadState=loaded\nActiveState=active\nSSH jail: Status for the jail: sshd",
            Firewall = "Status: inactive",
            Environment = "Linux inspection tools available",
            Health = "time synchronization not confirmed",
            Services = ["docker.service", "nginx.service", "certbot.service", "fail2ban.service"],
            ServiceStatus = "LoadState=loaded\nActiveState=active\nSubState=running\nUnitFileState=enabled\nMainPID=1420\nMemoryCurrent=52428800\nPackageVersion=1.24.0-2ubuntu7",
            ServiceLogs = "2026-12-08T10:00:00Z atlas nginx[1420]: Synthetic service log line",
            Docker = new WorkspaceDockerSnapshot
            {
                Access = WorkspaceReadState.Available,
                ResourceAccess = WorkspaceReadState.Available,
                Containers =
                [
                    new() { Id = "a1b2c3d4e5f6", Name = "web-proxy", State = "running", Cpu = "0.42%", Memory = "28MiB / 2GiB" },
                    new() { Id = "f6e5d4c3b2a1", Name = "portainer", State = "running", Portainer = true, Cpu = "0.18%", Memory = "44MiB / 2GiB" }
                ]
            },
            SshSessionPort = 2222
        };

        var inventory = new ServerNetworkInventory(
            DateTimeOffset.UtcNow.ToString("O"),
            [new("eth0", "UP", ["192.0.2.10/24", "2001:db8::10/64"])],
            [new("IPv4", "default", "192.0.2.1", "eth0", "192.0.2.10", true)],
            [new("tcp", "0.0.0.0:2222", "users:((\"sshd\",pid=812,fd=3))"), new("tcp", "0.0.0.0:443", "users:((\"nginx\",pid=1420,fd=6))")],
            new("cliAvailable", "warp-cli 2026.1.0", "LoadState=loaded\nActiveState=active", "disconnected", "Status update: Disconnected", "unknown"),
            new("root", 0, ["root"], "observed fingerprints from current user default authorized_keys only; other authorization sources unknown", ["SHA256:SyntheticDemoFingerprint"]),
            []);

        var catalog = new WorkspaceApplicationCatalog
        {
            LoadedInventoryAvailable = true,
            InstalledInventoryAvailable = true,
            Units =
            [
                new() { Unit = "docker.service", Description = "Docker Application Container Engine", Active = "active", Installation = "enabled" },
                new() { Unit = "nginx.service", Description = "A high performance web server", Active = "active", Installation = "enabled" },
                new() { Unit = "certbot.service", Description = "Certbot", Active = "inactive", Installation = "static" }
            ]
        };

        RemoteCommandExecutor demoExec = (_, cmd, _, writes, _, _) =>
        {
            if (cmd.Contains("NodeNook workspace application inventory"))
                return Task.FromResult(JsonSerializer.SerializeToUtf8Bytes(catalog));
            if (cmd.Contains("NodeNook network read-only v1"))
            {
                var reply = new PublicNetworkReply { Schema = 1, Success = true, Inventory = inventory };
                return Task.FromResult(JsonSerializer.SerializeToUtf8Bytes(reply));
            }
            var mReply = new PublicMaintenanceReply
            {
                Schema = 1,
                Success = true,
                Outcome = writes ? "confirmed" : "read",
                Snapshot = snapshot,
                Steps = writes ? [new MaintenanceStep("initialize", "confirmed", "actual state read back")] : []
            };
            return Task.FromResult(JsonSerializer.SerializeToUtf8Bytes(mReply));
        };

        var store = new NodeStore(storage, new MemoryCredentialStore(),
            evidenceLabel: "演示工作区 · 合成数据 · 未连接服务器或钥匙串",
            dataDirectory: tempDirectory,
            execute: demoExec);
        store._snapshots[atlas.Id] = snapshot;
        store._updatedAt[atlas.Id] = DateTimeOffset.UtcNow;
        store._status[atlas.Id] = "SSH 已连接 · 状态已更新";
        store._networkInventories[atlas.Id] = inventory;
        try
        {
            store.SaveWorkspaceBookmarks(
            [
                new WorkspaceBookmark
                {
                    Id = Guid.Parse("33333333-3333-4333-8333-333333333331"),
                    Kind = WorkspaceBookmarkKind.Command,
                    Name = "Check Nginx configuration",
                    Value = "nginx -t",
                    Notes = "Read-only syntax check before reloading"
                },
                new WorkspaceBookmark
                {
                    Id = Guid.Parse("33333333-3333-4333-8333-333333333332"),
                    Kind = WorkspaceBookmarkKind.Command,
                    Name = "Recent systemd errors",
                    Value = "journalctl -p err -n 40 --no-pager",
                    Notes = "Inspect recent error-level journal entries"
                },
                new WorkspaceBookmark
                {
                    Id = Guid.Parse("44444444-4444-4444-8444-444444444441"),
                    Kind = WorkspaceBookmarkKind.Panel,
                    Name = "Portainer · Demo",
                    Value = "https://panel.example.invalid/portainer",
                    Notes = "Container dashboard (synthetic demo link)"
                },
                new WorkspaceBookmark
                {
                    Id = Guid.Parse("44444444-4444-4444-8444-444444444442"),
                    Kind = WorkspaceBookmarkKind.Panel,
                    Name = "Status Monitor · Demo",
                    Value = "https://status.example.invalid",
                    Notes = "External status page (opens in default browser)"
                }
            ], atlas);
        }
        catch { }
        return store;
    }
}
