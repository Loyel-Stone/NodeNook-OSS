using System.Threading.Channels;
using NodeNook.Core.Models;
using Tmds.Ssh;

namespace NodeNook.Core.Ssh;

/// <summary>
/// Interactive remote PTY session over Tmds.Ssh with asynchronous output streaming,
/// bounded input queue, window resize propagation, and deterministic teardown.
/// </summary>
public sealed class WorkspaceTerminalSession : IDisposable
{
    private const int MaxPendingInputBytes = 1_048_576;

    private readonly SshClient _client;
    private readonly RemoteProcess _process;
    private readonly CancellationTokenSource _cts = new();
    private readonly Channel<byte[]> _inputChannel = Channel.CreateUnbounded<byte[]>(new UnboundedChannelOptions
    {
        SingleReader = true,
        SingleWriter = false
    });
    private readonly Action<byte[]> _onReceive;
    private readonly Action<int?> _onEnded;
    private long _pendingInputBytes;
    private int _ended;

    private WorkspaceTerminalSession(
        SshClient client,
        RemoteProcess process,
        Action<byte[]> onReceive,
        Action<int?> onEnded)
    {
        _client = client;
        _process = process;
        _onReceive = onReceive;
        _onEnded = onEnded;

        _ = Task.Run(ReadLoopAsync);
        _ = Task.Run(WriteLoopAsync);
    }

    public static async Task<WorkspaceTerminalSession> ConnectAsync(
        NodeConfiguration server,
        string? password,
        string? command,
        int columns,
        int rows,
        Action<byte[]> onReceive,
        Action<int?> onEnded,
        CancellationToken cancellationToken = default)
    {
        if (command is not null) TmdsSshTransport.ValidateCommand(command);
        var settings = TmdsSshTransport.CreatePinnedSettings(server, password, out var wasHostKeyMismatch);
        var client = new SshClient(settings);
        try
        {
            await client.ConnectAsync(cancellationToken).ConfigureAwait(false);
            var options = new ExecuteOptions
            {
                AllocateTerminal = true,
                TerminalType = "xterm-256color",
                TerminalSize = new TerminalSize(Math.Max(1, columns), Math.Max(1, rows)),
                ForwardAgent = ForwardMode.Off,
                ForwardX11 = ForwardMode.Off
            };

            var process = string.IsNullOrEmpty(command)
                ? await client.ExecuteShellAsync(options, cancellationToken).ConfigureAwait(false)
                : await client.ExecuteAsync(command.Replace("\r\n", "\n"), options, cancellationToken).ConfigureAwait(false);

            return new WorkspaceTerminalSession(client, process, onReceive, onEnded);
        }
        catch (OperationCanceledException)
        {
            client.Dispose();
            throw new MaintenanceException(MaintenanceErrorKind.Cancelled);
        }
        catch (Exception ex) when (ex is not MaintenanceException && ex is not NodeNookException)
        {
            client.Dispose();
            throw TmdsSshTransport.ClassifyConnectionError(ex, wasHostKeyMismatch());
        }
        catch
        {
            client.Dispose();
            throw;
        }
    }

    public void Send(byte[] data)
    {
        if (data.Length == 0 || Volatile.Read(ref _ended) != 0) return;
        var next = Interlocked.Add(ref _pendingInputBytes, data.Length);
        if (next > MaxPendingInputBytes)
        {
            Interlocked.Add(ref _pendingInputBytes, -data.Length);
            _onReceive([7]); // BEL
            return;
        }
        if (!_inputChannel.Writer.TryWrite(data))
            Interlocked.Add(ref _pendingInputBytes, -data.Length);
    }

    public void Resize(int columns, int rows)
    {
        if (Volatile.Read(ref _ended) != 0) return;
        try
        {
            _process.SetTerminalSize(new TerminalSize(Math.Max(1, columns), Math.Max(1, rows)));
        }
        catch
        {
            // Ignore races during teardown
        }
    }

    public void Disconnect()
    {
        Finish(exitCode: null);
    }

    private async Task ReadLoopAsync()
    {
        int? exitCode = null;
        try
        {
            var buffer = new byte[16_384];
            while (!_cts.IsCancellationRequested)
            {
                var (isError, bytesRead) = await _process.ReadAsync(buffer, buffer, _cts.Token).ConfigureAwait(false);
                if (bytesRead == 0) break;
                var chunk = new byte[bytesRead];
                Buffer.BlockCopy(buffer, 0, chunk, 0, bytesRead);
                _onReceive(chunk);
            }
            if (!_cts.IsCancellationRequested)
            {
                exitCode = await _process.GetExitCodeAsync(_cts.Token).ConfigureAwait(false);
            }
        }
        catch
        {
            // Process closed or cancelled
        }
        finally
        {
            Finish(exitCode);
        }
    }

    private async Task WriteLoopAsync()
    {
        try
        {
            await foreach (var chunk in _inputChannel.Reader.ReadAllAsync(_cts.Token).ConfigureAwait(false))
            {
                Interlocked.Add(ref _pendingInputBytes, -chunk.Length);
                await _process.WriteAsync(chunk, _cts.Token).ConfigureAwait(false);
            }
        }
        catch
        {
            // Closed or cancelled
        }
    }

    private void Finish(int? exitCode)
    {
        if (Interlocked.Exchange(ref _ended, 1) != 0) return;
        _inputChannel.Writer.TryComplete();
        try { _cts.Cancel(); } catch { }
        try { _process.Dispose(); } catch { }
        try { _client.Dispose(); } catch { }
        try { _cts.Dispose(); } catch { }
        _onEnded(exitCode);
    }

    public void Dispose() => Disconnect();
}
