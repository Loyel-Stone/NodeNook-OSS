using NodeNook.Core.Credentials;
using Xunit;

namespace NodeNook.Tests;

public sealed class WindowsCredentialStoreTests
{
    [Fact]
    public async Task WindowsCredentialManager_SaveLoadSessionDeleteRoundTrip()
    {
        if (!OperatingSystem.IsWindows())
            return; // Only executes on real Windows (advapi32.dll)

        var store = new WindowsCredentialStore();
        var accountId = Guid.NewGuid();
        try
        {
            Assert.Null(store.Load(accountId));

            var secret = new ServerCredential("WinCred-Test!2026");
            store.Save(secret, accountId);

            var loaded = store.Load(accountId);
            Assert.NotNull(loaded);
            Assert.Equal("WinCred-Test!2026", loaded!.ToPlainString());

            // Background-thread SSH read + session cache
            var sshRead1 = await store.LoadForSshAsync(accountId);
            var sshRead2 = await store.LoadForSshAsync(accountId);
            Assert.Equal("WinCred-Test!2026", sshRead1!.ToPlainString());
            Assert.Equal(sshRead1, sshRead2);

            // ClearSshSession invalidates cache without removing persisted entry
            store.ClearSshSession();
            var sshRead3 = await store.LoadForSshAsync(accountId);
            Assert.Equal("WinCred-Test!2026", sshRead3!.ToPlainString());

            // Delete removes from Windows Credential Manager
            store.Delete(accountId);
            Assert.Null(store.Load(accountId));
        }
        finally
        {
            try { store.Delete(accountId); } catch { }
        }
    }
}
