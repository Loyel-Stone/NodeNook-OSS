using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;
using Microsoft.Win32;
using NodeNook.Core.Localization;
using NodeNook.Core.Storage;

namespace NodeNook.App.Services;

public sealed class AppPreferences
{
    private sealed class PrefData
    {
        public string Language { get; set; } = "system";
        public string Appearance { get; set; } = "system";
    }

    private readonly string _filePath;
    private string _language = "system";
    private string _appearance = "system";

    public event Action? Changed;

    public AppPreferences(string dataDirectory)
    {
        _filePath = Path.Combine(dataDirectory, "preferences.json");
        Load();
        L10n.Language = _language;
    }

    public string Language
    {
        get => _language;
        set
        {
            var normalized = value is "en" or "zh-Hans" ? value : "system";
            if (_language == normalized) return;
            _language = normalized;
            L10n.Language = normalized;
            Save();
            Changed?.Invoke();
        }
    }

    public string Appearance
    {
        get => _appearance;
        set
        {
            var normalized = value is "light" or "dark" ? value : "system";
            if (_appearance == normalized) return;
            _appearance = normalized;
            Save();
            ApplyTheme();
            Changed?.Invoke();
        }
    }

    public bool IsDarkTheme
    {
        get
        {
            if (_appearance == "dark") return true;
            if (_appearance == "light") return false;
            return IsSystemDarkTheme();
        }
    }

    public void ApplyTheme()
    {
        var app = Application.Current;
        if (app is null) return;

        var themeUri = new Uri(IsDarkTheme ? "Themes/DarkTheme.xaml" : "Themes/LightTheme.xaml", UriKind.Relative);
        var stylesUri = new Uri("Themes/Styles.xaml", UriKind.Relative);

        var merged = app.Resources.MergedDictionaries;
        merged.Clear();
        merged.Add(new ResourceDictionary { Source = themeUri });
        merged.Add(new ResourceDictionary { Source = stylesUri });

        foreach (Window win in app.Windows)
            ApplyWindowTitleBarTheme(win, IsDarkTheme);
    }

    public static void ApplyWindowTitleBarTheme(Window window, bool dark)
    {
        if (!OperatingSystem.IsWindows()) return;
        try
        {
            var hwnd = new WindowInteropHelper(window).Handle;
            if (hwnd == IntPtr.Zero) return;
            var useDark = dark ? 1 : 0;
            _ = DwmSetWindowAttribute(hwnd, 20, ref useDark, sizeof(int));
        }
        catch
        {
            // Ignore on Windows versions that do not support DWMWA_USE_IMMERSIVE_DARK_MODE
        }
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    private void Load()
    {
        try
        {
            if (!File.Exists(_filePath)) return;
            var bytes = LocalWorkspaceBackup.ReadData(_filePath, 32_768);
            var data = JsonSerializer.Deserialize<PrefData>(bytes);
            if (data is null) return;
            _language = data.Language is "en" or "zh-Hans" ? data.Language : "system";
            _appearance = data.Appearance is "light" or "dark" ? data.Appearance : "system";
        }
        catch
        {
            // Ignore unreadable preferences and fall back to defaults
        }
    }

    private void Save()
    {
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(new PrefData
            {
                Language = _language,
                Appearance = _appearance
            });
            LocalWorkspaceBackup.WriteAtomic(bytes, _filePath);
        }
        catch
        {
            // Best-effort save
        }
    }

    private static bool IsSystemDarkTheme()
    {
        if (!OperatingSystem.IsWindows()) return false;
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            var val = key?.GetValue("AppsUseLightTheme");
            return val is int i && i == 0;
        }
        catch
        {
            return false;
        }
    }
}
