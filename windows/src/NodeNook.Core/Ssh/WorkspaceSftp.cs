using System.Text;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using Tmds.Ssh;

namespace NodeNook.Core.Ssh;

public enum WorkspaceRemoteFileKind
{
    Directory,
    File,
    Other
}

public sealed record WorkspaceRemoteFile(
    string Name,
    WorkspaceRemoteFileKind Kind,
    ulong? Bytes,
    uint? Permissions);

public sealed record WorkspaceRemoteDirectory(
    string Path,
    IReadOnlyList<WorkspaceRemoteFile> Files)
{
    public static WorkspaceRemoteDirectory Example { get; } = new(
        "/srv/example",
        [
            new("releases", WorkspaceRemoteFileKind.Directory, null, 0b111_101_101),
            new("shared", WorkspaceRemoteFileKind.Directory, null, 0b111_101_000),
            new("README.txt", WorkspaceRemoteFileKind.File, 1_822, 0b110_100_100),
            new("healthcheck.log", WorkspaceRemoteFileKind.File, 9_642, 0b110_100_000)
        ]);
}

public enum WorkspaceFileErrorKind
{
    Missing,
    Denied,
    Unsupported,
    Rejected,
    InvalidName
}

public sealed class WorkspaceFileException : Exception
{
    public WorkspaceFileErrorKind Kind { get; }

    public WorkspaceFileException(WorkspaceFileErrorKind kind, Exception? inner = null)
        : base(MessageFor(kind), inner)
    {
        Kind = kind;
    }

    private static string MessageFor(WorkspaceFileErrorKind kind) => kind switch
    {
        WorkspaceFileErrorKind.Missing => L10n.Text("远端文件或目录不存在。"),
        WorkspaceFileErrorKind.Denied => L10n.Text("当前 SSH 用户没有文件访问权限。"),
        WorkspaceFileErrorKind.Unsupported => L10n.Text("远端 SFTP 服务不支持这个操作。"),
        WorkspaceFileErrorKind.Rejected => L10n.Text("远端拒绝文件操作。请检查目标是否已存在、是否可写或目录是否为空。"),
        WorkspaceFileErrorKind.InvalidName => L10n.Text("请输入一个有效的文件或目录名称。"),
        _ => L10n.Text("远端拒绝文件操作。请检查目标是否已存在、是否可写或目录是否为空。")
    };
}

public static class WorkspaceRemotePath
{
    public static string Child(string name, string parentPath)
    {
        if (string.IsNullOrEmpty(name) || name is "." or ".." ||
            name.Contains('/') || name.Contains('\0') ||
            Encoding.UTF8.GetByteCount(name) > 255)
        {
            throw new WorkspaceFileException(WorkspaceFileErrorKind.InvalidName);
        }
        return (parentPath == "/" ? "" : parentPath.TrimEnd('/')) + "/" + name;
    }

    public static string Parent(string path)
    {
        var segments = path.Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (segments.Length <= 1) return "/";
        return "/" + string.Join('/', segments.Take(segments.Length - 1));
    }
}

public abstract record WorkspaceFileAction(bool WritesRemote);
public sealed record BrowseAction(string Path) : WorkspaceFileAction(false);
public sealed record UploadAction(string LocalSource, string RemoteDestination, bool Overwrite) : WorkspaceFileAction(true);
public sealed record DownloadAction(string RemoteSource, string LocalDestination, bool Overwrite) : WorkspaceFileAction(false);
public sealed record MakeDirectoryAction(string RemotePath) : WorkspaceFileAction(true);
public sealed record RenameAction(string RemoteSource, string RemoteDestination) : WorkspaceFileAction(true);
public sealed record RemoveAction(string RemotePath, bool IsDirectory) : WorkspaceFileAction(true);

public interface IWorkspaceSftpService
{
    Task<WorkspaceRemoteDirectory?> PerformAsync(
        WorkspaceFileAction action,
        NodeConfiguration server,
        string? password,
        string? readBackIn = null,
        CancellationToken cancellationToken = default);
}

public sealed class TmdsWorkspaceSftpService : IWorkspaceSftpService
{
    private const int DefaultTimeoutSeconds = 240;

    public async Task<WorkspaceRemoteDirectory?> PerformAsync(
        WorkspaceFileAction action,
        NodeConfiguration server,
        string? password,
        string? readBackIn = null,
        CancellationToken cancellationToken = default)
    {
        var settings = TmdsSshTransport.CreatePinnedSettings(server, password, out var wasHostKeyMismatch);
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(TimeSpan.FromSeconds(DefaultTimeoutSeconds));

        using var ssh = new SshClient(settings);
        SftpClient? sftp = null;
        var remoteWriteStarted = false;
        try
        {
            await ssh.ConnectAsync(timeoutCts.Token).ConfigureAwait(false);
            sftp = await ssh.OpenSftpClientAsync(timeoutCts.Token).ConfigureAwait(false);

            switch (action)
            {
                case BrowseAction browse:
                    return await BrowseInternalAsync(sftp, browse.Path, timeoutCts.Token).ConfigureAwait(false);

                case UploadAction upload:
                    remoteWriteStarted = true;
                    await UploadWithStagingAsync(sftp, upload, timeoutCts.Token).ConfigureAwait(false);
                    return readBackIn is not null
                        ? await BrowseInternalAsync(sftp, readBackIn, timeoutCts.Token).ConfigureAwait(false)
                        : null;

                case DownloadAction download:
                    await DownloadAtomicallyAsync(sftp, download, timeoutCts.Token).ConfigureAwait(false);
                    return null;

                case MakeDirectoryAction mkdir:
                    remoteWriteStarted = true;
                    await sftp.CreateNewDirectoryAsync(mkdir.RemotePath, cancellationToken: timeoutCts.Token).ConfigureAwait(false);
                    return readBackIn is not null
                        ? await BrowseInternalAsync(sftp, readBackIn, timeoutCts.Token).ConfigureAwait(false)
                        : null;

                case RenameAction rename:
                    remoteWriteStarted = true;
                    // Check destination doesn't already exist so rename cannot silently clobber
                    var existingDest = await sftp.GetAttributesAsync(rename.RemoteDestination, followLinks: false, cancellationToken: timeoutCts.Token).ConfigureAwait(false);
                    if (existingDest is not null)
                        throw new WorkspaceFileException(WorkspaceFileErrorKind.Rejected);
                    await sftp.RenameAsync(rename.RemoteSource, rename.RemoteDestination, timeoutCts.Token).ConfigureAwait(false);
                    return readBackIn is not null
                        ? await BrowseInternalAsync(sftp, readBackIn, timeoutCts.Token).ConfigureAwait(false)
                        : null;

                case RemoveAction remove:
                    remoteWriteStarted = true;
                    if (remove.IsDirectory)
                        await sftp.DeleteDirectoryAsync(remove.RemotePath, recursive: false, cancellationToken: timeoutCts.Token).ConfigureAwait(false);
                    else
                        await sftp.DeleteFileAsync(remove.RemotePath, timeoutCts.Token).ConfigureAwait(false);
                    return readBackIn is not null
                        ? await BrowseInternalAsync(sftp, readBackIn, timeoutCts.Token).ConfigureAwait(false)
                        : null;

                default:
                    throw new WorkspaceFileException(WorkspaceFileErrorKind.Unsupported);
            }
        }
        catch (WorkspaceFileException)
        {
            throw;
        }
        catch (SftpException ex)
        {
            throw MapSftpException(ex);
        }
        catch (OperationCanceledException)
        {
            if (action.WritesRemote && remoteWriteStarted)
                throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
            throw new MaintenanceException(cancellationToken.IsCancellationRequested
                ? MaintenanceErrorKind.Cancelled
                : MaintenanceErrorKind.Timeout);
        }
        catch (Exception ex) when (ex is not MaintenanceException && ex is not NodeNookException)
        {
            if (action.WritesRemote && remoteWriteStarted)
                throw new MaintenanceException(MaintenanceErrorKind.OutcomeUnknown);
            throw TmdsSshTransport.ClassifyConnectionError(ex, wasHostKeyMismatch());
        }
        finally
        {
            sftp?.Dispose();
        }
    }

    private static async Task<WorkspaceRemoteDirectory> BrowseInternalAsync(
        SftpClient sftp,
        string requestedPath,
        CancellationToken ct)
    {
        var normalizedTarget = string.IsNullOrWhiteSpace(requestedPath) ? "." : requestedPath.Trim();
        var realPath = await sftp.GetRealPathAsync(normalizedTarget, ct).ConfigureAwait(false);
        var entries = new List<WorkspaceRemoteFile>();

        await foreach (var item in sftp.GetDirectoryEntriesAsync(
            realPath,
            (ref SftpFileEntry entry) => new WorkspaceRemoteFile(
                entry.FileName.ToString(),
                entry.FileType switch
                {
                    UnixFileType.Directory => WorkspaceRemoteFileKind.Directory,
                    UnixFileType.RegularFile => WorkspaceRemoteFileKind.File,
                    _ => WorkspaceRemoteFileKind.Other
                },
                entry.FileType == UnixFileType.RegularFile ? (ulong)Math.Max(0L, entry.Length) : null,
                (uint)entry.Permissions & 0x0FFF),
            new Tmds.Ssh.EnumerationOptions { RecurseSubdirectories = false }).WithCancellation(ct).ConfigureAwait(false))
        {
            if (item.Name is "." or "..") continue;
            entries.Add(item);
        }

        entries.Sort((a, b) =>
        {
            var dirCompare = (a.Kind == WorkspaceRemoteFileKind.Directory ? 0 : 1)
                .CompareTo(b.Kind == WorkspaceRemoteFileKind.Directory ? 0 : 1);
            return dirCompare != 0 ? dirCompare : StringComparer.OrdinalIgnoreCase.Compare(a.Name, b.Name);
        });

        return new WorkspaceRemoteDirectory(realPath, entries);
    }

    private static async Task UploadWithStagingAsync(SftpClient sftp, UploadAction upload, CancellationToken ct)
    {
        var localInfo = new FileInfo(upload.LocalSource);
        if (!localInfo.Exists || localInfo.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new WorkspaceFileException(WorkspaceFileErrorKind.Missing);

        var existing = await sftp.GetAttributesAsync(upload.RemoteDestination, followLinks: false, ct).ConfigureAwait(false);
        if (existing is not null)
        {
            if (!upload.Overwrite || existing.FileType != UnixFileType.RegularFile)
                throw new WorkspaceFileException(WorkspaceFileErrorKind.Rejected);
        }

        var parentDir = WorkspaceRemotePath.Parent(upload.RemoteDestination);
        var stagingPath = WorkspaceRemotePath.Child(".nodenook-upload-" + Guid.NewGuid().ToString("N"), parentDir);

        var promoted = false;
        try
        {
            await sftp.UploadFileAsync(upload.LocalSource, stagingPath, overwrite: false, cancellationToken: ct).ConfigureAwait(false);
            try
            {
                await sftp.RenameAsync(stagingPath, upload.RemoteDestination, ct).ConfigureAwait(false);
                promoted = true;
            }
            catch (SftpException) when (upload.Overwrite && existing is not null)
            {
                // Standard SFTP v3 SSH_FXP_RENAME rejects an existing destination.
                // Move the existing file aside only AFTER staging upload has fully completed,
                // then promote staging and clean up the backup (restoring on failure).
                var backupPath = WorkspaceRemotePath.Child(".nodenook-prev-" + Guid.NewGuid().ToString("N"), parentDir);
                await sftp.RenameAsync(upload.RemoteDestination, backupPath, ct).ConfigureAwait(false);
                try
                {
                    await sftp.RenameAsync(stagingPath, upload.RemoteDestination, ct).ConfigureAwait(false);
                    promoted = true;
                }
                catch
                {
                    try { await sftp.RenameAsync(backupPath, upload.RemoteDestination, CancellationToken.None).ConfigureAwait(false); }
                    catch { /* best-effort rollback */ }
                    throw;
                }
                try { await sftp.DeleteFileAsync(backupPath, CancellationToken.None).ConfigureAwait(false); }
                catch { /* best-effort backup cleanup */ }
            }
        }
        finally
        {
            if (!promoted)
            {
                try { await sftp.DeleteFileAsync(stagingPath, CancellationToken.None).ConfigureAwait(false); }
                catch { /* best-effort staging cleanup */ }
            }
        }
    }

    private static async Task DownloadAtomicallyAsync(SftpClient sftp, DownloadAction download, CancellationToken ct)
    {
        var fullDest = Path.GetFullPath(download.LocalDestination);
        if (File.Exists(fullDest))
        {
            var info = new FileInfo(fullDest);
            if (!download.Overwrite || info.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new WorkspaceFileException(WorkspaceFileErrorKind.Rejected);
        }

        var parent = Path.GetDirectoryName(fullDest)
            ?? throw new WorkspaceFileException(WorkspaceFileErrorKind.Rejected);
        Directory.CreateDirectory(parent);

        var tempLocal = Path.Combine(parent, ".nodenook-dl-" + Guid.NewGuid().ToString("N"));
        try
        {
            await sftp.DownloadFileAsync(download.RemoteSource, tempLocal, overwrite: false, cancellationToken: ct).ConfigureAwait(false);
            File.Move(tempLocal, fullDest, overwrite: download.Overwrite);
        }
        finally
        {
            if (File.Exists(tempLocal))
            {
                try { File.Delete(tempLocal); } catch { }
            }
        }
    }

    private static WorkspaceFileException MapSftpException(SftpException ex) => ex.Error switch
    {
        SftpError.NoSuchFile => new WorkspaceFileException(WorkspaceFileErrorKind.Missing, ex),
        SftpError.PermissionDenied => new WorkspaceFileException(WorkspaceFileErrorKind.Denied, ex),
        SftpError.Unsupported => new WorkspaceFileException(WorkspaceFileErrorKind.Unsupported, ex),
        _ => new WorkspaceFileException(WorkspaceFileErrorKind.Rejected, ex)
    };
}
