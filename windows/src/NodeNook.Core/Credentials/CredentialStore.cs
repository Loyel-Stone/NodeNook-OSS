using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using NodeNook.Core.Models;

namespace NodeNook.Core.Credentials;

public sealed class ServerCredential : IEquatable<ServerCredential>
{
    private readonly byte[] _bytes;

    public ServerCredential(string value)
    {
        if (string.IsNullOrEmpty(value) ||
            Encoding.UTF8.GetByteCount(value) > 1024 ||
            value.Any(char.IsControl))
        {
            throw new MaintenanceException(MaintenanceErrorKind.InvalidPassword);
        }
        _bytes = Encoding.UTF8.GetBytes(value);
    }

    public ReadOnlySpan<byte> AsSpan() => _bytes;
    public byte[] ToByteArray() => (byte[])_bytes.Clone();
    public string ToPlainString() => Encoding.UTF8.GetString(_bytes);
    public override string ToString() => "ServerCredential(<redacted>)";

    public bool Equals(ServerCredential? other) =>
        other is not null && _bytes.AsSpan().SequenceEqual(other._bytes);

    public override bool Equals(object? obj) => Equals(obj as ServerCredential);
    public override int GetHashCode() => _bytes.Length;
}

public interface ICredentialStore
{
    void Save(ServerCredential credential, Guid account);
    ServerCredential? Load(Guid account);
    Task<ServerCredential?> LoadForSshAsync(Guid account, CancellationToken cancellationToken = default);
    void Delete(Guid account);
    void ClearSshSession();
}

public sealed class MemoryCredentialStore : ICredentialStore
{
    private readonly ConcurrentDictionary<Guid, ServerCredential> _values = new();

    public void Save(ServerCredential credential, Guid account) => _values[account] = credential;
    public ServerCredential? Load(Guid account) => _values.TryGetValue(account, out var v) ? v : null;
    public Task<ServerCredential?> LoadForSshAsync(Guid account, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult(Load(account));
    }
    public void Delete(Guid account) => _values.TryRemove(account, out _);
    public void ClearSshSession() { }
}

/// <summary>
/// 5-minute in-process session cache shared across SSH modules; invalidated on lock, sleep, or credential edits.
/// </summary>
public sealed class SshCredentialSession
{
    private readonly TimeSpan _lifetime;
    private readonly Func<DateTimeOffset> _clock;
    private readonly object _sync = new();
    private (Guid Account, ServerCredential Value, DateTimeOffset Expires)? _recent;
    private readonly Dictionary<Guid, Task<ServerCredential?>> _pending = new();

    public SshCredentialSession(TimeSpan? lifetime = null, Func<DateTimeOffset>? clock = null)
    {
        _lifetime = lifetime ?? TimeSpan.FromMinutes(5);
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
    }

    public async Task<ServerCredential?> ReadAsync(
        Guid account,
        Func<CancellationToken, Task<ServerCredential?>> loader,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        Task<ServerCredential?> existingTask;
        TaskCompletionSource<ServerCredential?>? ownerTcs = null;

        lock (_sync)
        {
            if (_recent is { } r && r.Account == account)
            {
                if (_clock() < r.Expires) return r.Value;
                _recent = null;
            }
            if (_pending.TryGetValue(account, out var inFlight))
            {
                existingTask = inFlight;
            }
            else
            {
                ownerTcs = new TaskCompletionSource<ServerCredential?>(TaskCreationOptions.RunContinuationsAsynchronously);
                existingTask = ownerTcs.Task;
                _pending[account] = existingTask;
            }
        }

        if (ownerTcs is not null)
        {
            _ = ExecuteLoadAsync(account, loader, ownerTcs);
        }

        return await existingTask.WaitAsync(cancellationToken).ConfigureAwait(false);
    }

    private async Task ExecuteLoadAsync(
        Guid account,
        Func<CancellationToken, Task<ServerCredential?>> loader,
        TaskCompletionSource<ServerCredential?> tcs)
    {
        try
        {
            var value = await loader(CancellationToken.None).ConfigureAwait(false);
            lock (_sync)
            {
                if (value is not null)
                    _recent = (account, value, _clock() + _lifetime);
                if (_pending.TryGetValue(account, out var current) && ReferenceEquals(current, tcs.Task))
                    _pending.Remove(account);
            }
            tcs.TrySetResult(value);
        }
        catch (Exception ex)
        {
            lock (_sync)
            {
                if (_pending.TryGetValue(account, out var current) && ReferenceEquals(current, tcs.Task))
                    _pending.Remove(account);
            }
            tcs.TrySetException(ex);
        }
    }

    public void Clear()
    {
        lock (_sync)
        {
            _recent = null;
            _pending.Clear();
        }
    }
}

/// <summary>
/// Native Windows Credential Manager store (advapi32.dll) with background-thread SSH reads and 5-minute session cache.
/// </summary>
public sealed class WindowsCredentialStore : ICredentialStore
{
    public const string ServiceNamespace = "org.nodenook.public.ssh-password";
    private const uint CredTypeGeneric = 1;
    private const uint CredPersistLocalMachine = 2;
    private const int ErrorNotFound = 1168;

    private readonly SshCredentialSession _session = new();

    public static string TargetName(Guid account) => $"{ServiceNamespace}:server-{account:D}";

    public void Save(ServerCredential credential, Guid account)
    {
        ClearSshSession();
        if (!OperatingSystem.IsWindows())
            throw NodeNookException.CredentialStore(-1);

        var bytes = credential.ToByteArray();
        var blobPtr = Marshal.AllocCoTaskMem(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blobPtr, bytes.Length);
            var native = new NativeCredential
            {
                Type = CredTypeGeneric,
                TargetName = TargetName(account),
                UserName = $"server-{account:D}",
                CredentialBlobSize = (uint)bytes.Length,
                CredentialBlob = blobPtr,
                Persist = CredPersistLocalMachine
            };
            if (!CredWriteW(ref native, 0))
            {
                var err = Marshal.GetLastWin32Error();
                throw NodeNookException.CredentialStore(err);
            }
        }
        finally
        {
            Array.Clear(bytes);
            Marshal.FreeCoTaskMem(blobPtr);
        }
    }

    public ServerCredential? Load(Guid account)
    {
        if (!OperatingSystem.IsWindows()) return null;
        if (!CredReadW(TargetName(account), CredTypeGeneric, 0, out var credPtr))
        {
            var err = Marshal.GetLastWin32Error();
            if (err == ErrorNotFound) return null;
            throw NodeNookException.CredentialStore(err);
        }

        try
        {
            var native = Marshal.PtrToStructure<NativeCredential>(credPtr);
            if (native.CredentialBlob == IntPtr.Zero || native.CredentialBlobSize == 0)
                return null;
            var buffer = new byte[native.CredentialBlobSize];
            Marshal.Copy(native.CredentialBlob, buffer, 0, buffer.Length);
            try
            {
                return new ServerCredential(Encoding.UTF8.GetString(buffer));
            }
            finally
            {
                Array.Clear(buffer);
            }
        }
        finally
        {
            CredFree(credPtr);
        }
    }

    public Task<ServerCredential?> LoadForSshAsync(Guid account, CancellationToken cancellationToken = default) =>
        _session.ReadAsync(account, ct => Task.Run(() => Load(account), ct), cancellationToken);

    public void Delete(Guid account)
    {
        ClearSshSession();
        if (!OperatingSystem.IsWindows()) return;
        if (!CredDeleteW(TargetName(account), CredTypeGeneric, 0))
        {
            var err = Marshal.GetLastWin32Error();
            if (err != ErrorNotFound) throw NodeNookException.CredentialStore(err);
        }
    }

    public void ClearSshSession() => _session.Clear();

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NativeCredential
    {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string? Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string? UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredWriteW(ref NativeCredential userCredential, uint flags);

    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredReadW(string target, uint type, uint reservedFlag, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredDeleteW(string target, uint type, uint flags);

    [DllImport("advapi32.dll", EntryPoint = "CredFree", SetLastError = true)]
    private static extern void CredFree(IntPtr cred);
}
