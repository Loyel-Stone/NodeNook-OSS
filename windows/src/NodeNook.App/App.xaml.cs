using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Web.WebView2.Core;
using Microsoft.Win32;
using NodeNook.App.Services;
using NodeNook.Core.Credentials;
using NodeNook.Core.Localization;
using NodeNook.Core.Storage;
using NodeNook.Core.Store;

namespace NodeNook.App;

public partial class App : Application
{
    private NodeStore? _store;
    private AppPreferences? _preferences;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        var isDemo = e.Args.Contains("--demo", StringComparer.OrdinalIgnoreCase)
            || Environment.GetEnvironmentVariable("NODENOOK_PUBLIC_DEMO") == "1";

        string dataRoot;
        if (isDemo)
        {
            dataRoot = Path.Combine(Path.GetTempPath(), "NodeNookPublic-Demo-" + Guid.NewGuid().ToString("N"));
            _store = NodeStore.CreateSyntheticDemo(dataRoot);
        }
        else
        {
            var dir = ReleaseDataDirectory.Open();
            dataRoot = dir.RootPath;
            ICredentialStore creds = OperatingSystem.IsWindows()
                ? new WindowsCredentialStore()
                : new MemoryCredentialStore();
            _store = new NodeStore(new JsonNodeConfigurationStorage(dataRoot), creds, dataDirectory: dataRoot);
        }

        _preferences = new AppPreferences(dataRoot);
        string? initialDemoPage = null;
        string? initialDemoToolsTab = null;
        string? demoScreenshotPath = null;
        string? demoProbeDir = null;
        var compactDemo = false;
        if (isDemo)
        {
            foreach (var arg in e.Args)
            {
                if (arg.StartsWith("--demo-lang=", StringComparison.OrdinalIgnoreCase))
                    _preferences.Language = arg["--demo-lang=".Length..];
                else if (arg.StartsWith("--demo-theme=", StringComparison.OrdinalIgnoreCase))
                    _preferences.Appearance = arg["--demo-theme=".Length..];
                else if (arg.StartsWith("--demo-page=", StringComparison.OrdinalIgnoreCase))
                    initialDemoPage = NormalizeDemoPage(arg["--demo-page=".Length..]);
                else if (arg.StartsWith("--demo-tools-tab=", StringComparison.OrdinalIgnoreCase))
                    initialDemoToolsTab = arg["--demo-tools-tab=".Length..];
                else if (arg.StartsWith("--demo-screenshot=", StringComparison.OrdinalIgnoreCase))
                    demoScreenshotPath = arg["--demo-screenshot=".Length..];
                else if (arg.StartsWith("--demo-probe=", StringComparison.OrdinalIgnoreCase))
                    demoProbeDir = arg["--demo-probe=".Length..];
                else if (string.Equals(arg, "--demo-compact", StringComparison.OrdinalIgnoreCase))
                    compactDemo = true;
            }
        }
        _preferences.ApplyTheme();

        if (!string.IsNullOrWhiteSpace(demoScreenshotPath) || !string.IsNullOrWhiteSpace(demoProbeDir))
        {
            var errTarget = !string.IsNullOrWhiteSpace(demoScreenshotPath)
                ? demoScreenshotPath + ".error.txt"
                : Path.Combine(demoProbeDir!, "probe-error.txt");
            DispatcherUnhandledException += (_, exArgs) =>
            {
                try
                {
                    var dirPath = Path.GetDirectoryName(errTarget);
                    if (!string.IsNullOrEmpty(dirPath)) Directory.CreateDirectory(dirPath);
                    File.WriteAllText(errTarget, exArgs.Exception.ToString());
                }
                catch { }
                exArgs.Handled = true;
                Shutdown(1);
            };
        }

        if (OperatingSystem.IsWindows())
        {
            SystemEvents.SessionSwitch += OnSessionSwitch;
            SystemEvents.PowerModeChanged += OnPowerModeChanged;
            SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
        }

        var main = new MainWindow(_store, _preferences, initialDemoPage, compactDemo);
        if (!string.IsNullOrWhiteSpace(initialDemoToolsTab))
            main.ActiveToolsView?.SelectTabForDemo(initialDemoToolsTab);
        main.SourceInitialized += (_, _) => AppPreferences.ApplyWindowTitleBarTheme(main, _preferences.IsDarkTheme);
        MainWindow = main;

        if (!string.IsNullOrWhiteSpace(demoScreenshotPath))
        {
            var captured = false;
            void CaptureAndClose()
            {
                if (captured) return;
                captured = true;
                try
                {
                    if (main.Content is FrameworkElement root && root.ActualWidth > 0 && root.ActualHeight > 0)
                    {
                        root.UpdateLayout();
                        var dpi = VisualTreeHelper.GetDpi(main);
                        var pxW = Math.Max(1, (int)Math.Round(root.ActualWidth * dpi.DpiScaleX));
                        var pxH = Math.Max(1, (int)Math.Round(root.ActualHeight * dpi.DpiScaleY));
                        var rtb = new RenderTargetBitmap(pxW, pxH, dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
                        rtb.Render(root);
                        var dirPath = Path.GetDirectoryName(demoScreenshotPath);
                        if (!string.IsNullOrEmpty(dirPath)) Directory.CreateDirectory(dirPath);
                        var encoder = new PngBitmapEncoder();
                        encoder.Frames.Add(BitmapFrame.Create(rtb));
                        using var fs = File.Create(demoScreenshotPath);
                        encoder.Save(fs);
                    }
                    else
                    {
                        File.WriteAllText(demoScreenshotPath + ".error.txt", "MainWindow content did not achieve non-zero layout bounds.");
                        Shutdown(1);
                        return;
                    }
                }
                catch (Exception ex)
                {
                    try { File.WriteAllText(demoScreenshotPath + ".error.txt", ex.ToString()); } catch { }
                    Shutdown(1);
                    return;
                }
                main.Close();
            }

            main.ContentRendered += (_, _) =>
            {
                Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, CaptureAndClose);
            };
            var fallback = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
            fallback.Tick += (_, _) => { fallback.Stop(); CaptureAndClose(); };
            fallback.Start();
        }
        else if (!string.IsNullOrWhiteSpace(demoProbeDir))
        {
            var started = false;
            main.ContentRendered += (_, _) =>
            {
                if (started) return;
                started = true;
                _ = RunDemoProbeAsync(main, _preferences, demoProbeDir);
            };
            var hardLimit = new DispatcherTimer { Interval = TimeSpan.FromSeconds(45) };
            hardLimit.Tick += (_, _) =>
            {
                hardLimit.Stop();
                try
                {
                    Directory.CreateDirectory(demoProbeDir);
                    File.WriteAllText(Path.Combine(demoProbeDir, "probe-error.txt"), "Demo probe exceeded 45s timeout.");
                }
                catch { }
                Shutdown(1);
            };
            hardLimit.Start();
        }

        main.Show();
    }

    private static void SaveWindowPng(MainWindow main, string pngPath)
    {
        if (main.Content is not FrameworkElement root || root.ActualWidth <= 0 || root.ActualHeight <= 0)
            throw new InvalidOperationException("MainWindow content has zero bounds.");
        root.UpdateLayout();
        var dpi = VisualTreeHelper.GetDpi(main);
        var pxW = Math.Max(1, (int)Math.Round(root.ActualWidth * dpi.DpiScaleX));
        var pxH = Math.Max(1, (int)Math.Round(root.ActualHeight * dpi.DpiScaleY));
        var rtb = new RenderTargetBitmap(pxW, pxH, dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        rtb.Render(root);
        var dirPath = Path.GetDirectoryName(pngPath);
        if (!string.IsNullOrEmpty(dirPath)) Directory.CreateDirectory(dirPath);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(rtb));
        using var fs = File.Create(pngPath);
        encoder.Save(fs);
    }

    private static async Task SaveWindowWithWebViewPngAsync(
        MainWindow main,
        FrameworkElement? webViewElement,
        CoreWebView2 webView,
        string pngPath)
    {
        if (main.Content is not FrameworkElement root || root.ActualWidth <= 0 || root.ActualHeight <= 0)
            throw new InvalidOperationException("MainWindow content has zero bounds.");
        root.UpdateLayout();
        var dpi = VisualTreeHelper.GetDpi(main);
        var pxW = Math.Max(1, (int)Math.Round(root.ActualWidth * dpi.DpiScaleX));
        var pxH = Math.Max(1, (int)Math.Round(root.ActualHeight * dpi.DpiScaleY));

        var baseRtb = new RenderTargetBitmap(pxW, pxH, dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        baseRtb.Render(root);

        using var ms = new MemoryStream();
        await webView.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, ms);
        ms.Position = 0;
        var wvFrame = BitmapFrame.Create(ms, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);

        var dv = new DrawingVisual();
        using (var dc = dv.RenderOpen())
        {
            dc.DrawImage(baseRtb, new Rect(0, 0, root.ActualWidth, root.ActualHeight));
            if (webViewElement is not null && webViewElement.ActualWidth > 0 && webViewElement.ActualHeight > 0)
            {
                var pt = webViewElement.TransformToAncestor(root).Transform(new Point(0, 0));
                var rect = new Rect(pt.X, pt.Y, webViewElement.ActualWidth, webViewElement.ActualHeight);
                dc.PushClip(new RectangleGeometry(rect, 7, 7));
                dc.DrawImage(wvFrame, rect);
                dc.Pop();
            }
        }

        var composed = new RenderTargetBitmap(pxW, pxH, dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        composed.Render(dv);
        var dirPath = Path.GetDirectoryName(pngPath);
        if (!string.IsNullOrEmpty(dirPath)) Directory.CreateDirectory(dirPath);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(composed));
        using var fs = File.Create(pngPath);
        encoder.Save(fs);
    }

    private async Task RunDemoProbeAsync(MainWindow main, AppPreferences prefs, string outDir)
    {
        Directory.CreateDirectory(outDir);
        var report = new Dictionary<string, object?>();
        var allPassed = false;
        try
        {
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);

            // 1. Live runtime Language & Appearance switching in the same running MainWindow
            prefs.Language = "zh-Hans";
            prefs.Appearance = "light";
            await Task.Delay(250);
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            SaveWindowPng(main, Path.Combine(outDir, "live-switch-1-zh-light.png"));

            prefs.Language = "en";
            prefs.Appearance = "dark";
            await Task.Delay(250);
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            SaveWindowPng(main, Path.Combine(outDir, "live-switch-2-en-dark.png"));

            var langSwitchOk = L10n.Language == "en" && L10n.Text("概况") == "Overview";
            var themeSwitchOk = prefs.IsDarkTheme;
            report["runtimeLanguageSwitchPassed"] = langSwitchOk;
            report["runtimeThemeSwitchPassed"] = themeSwitchOk;

            // 2. Live WebView2 + offline xterm.js terminal probe (Light EN & Dark ZH full-window captures)
            prefs.Language = "en";
            prefs.Appearance = "light";
            main.SwitchSectionForDemo("工具");
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);

            var tv = main.ActiveToolsView;
            var deadline = DateTime.UtcNow.AddSeconds(25);
            while (tv is not null && !tv.IsWebViewReady && !tv.IsWebViewFailed && DateTime.UtcNow < deadline)
            {
                await Task.Delay(150);
            }

            report["webViewReady"] = tv?.IsWebViewReady ?? false;
            report["webViewFailed"] = tv?.IsWebViewFailed ?? true;
            report["webViewInitError"] = tv?.WebViewInitError;
            report["webViewRuntimeVersion"] = tv?.CoreWebView?.Environment?.BrowserVersionString;

            var demoTextOk = false;
            var resizeOk = false;
            var inputOk = false;
            var previewSaved = false;

            if (tv is not null && tv.IsWebViewReady && tv.CoreWebView is { } wv)
            {
                await Task.Delay(500);
                var (initCols, initRows) = tv.TerminalDimensions;
                report["initialCols"] = initCols;
                report["initialRows"] = initRows;

                // Verify WriteTerminalDemo() actually rendered into xterm.js DOM/buffer
                var rawTextJson = await wv.ExecuteScriptAsync("document.querySelector('.xterm-rows')?.innerText ?? ''");
                var renderedText = JsonSerializer.Deserialize<string>(rawTextJson) ?? string.Empty;
                demoTextOk = renderedText.Contains("root@atlas", StringComparison.Ordinal)
                    && renderedText.Contains("uptime", StringComparison.Ordinal);
                report["demoTerminalTextRendered"] = demoTextOk;
                report["demoTerminalExcerpt"] = renderedText.Length > 240 ? renderedText[..240] : renderedText;

                // Capture standalone WebView2 preview PNG + full-window Light EN & Dark ZH terminal screenshots
                var previewPath = Path.Combine(outDir, "webview2-terminal-preview.png");
                using (var fs = File.Create(previewPath))
                {
                    await wv.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, fs);
                }
                previewSaved = new FileInfo(previewPath).Length > 1024;
                report["webViewPreviewCaptured"] = previewSaved;

                await SaveWindowWithWebViewPngAsync(main, tv.WebViewElement, wv, Path.Combine(outDir, "tools-terminal-full-window-light-en.png"));

                prefs.Language = "zh-Hans";
                prefs.Appearance = "dark";
                await Task.Delay(300);
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                await SaveWindowWithWebViewPngAsync(main, tv.WebViewElement, wv, Path.Combine(outDir, "tools-terminal-full-window-dark-zh.png"));

                // Capture the 3 Tools sub-pages (Remote Files EN Light + ZH Dark, Saved Commands, Web Panels)
                prefs.Language = "en";
                prefs.Appearance = "light";
                tv.SelectTabForDemo("files");
                await Task.Delay(200);
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                SaveWindowPng(main, Path.Combine(outDir, "tools-files-light-en.png"));

                prefs.Language = "zh-Hans";
                prefs.Appearance = "dark";
                await Task.Delay(200);
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                SaveWindowPng(main, Path.Combine(outDir, "tools-files-dark-zh.png"));

                prefs.Appearance = "light";
                tv.SelectTabForDemo("commands");
                await Task.Delay(200);
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                SaveWindowPng(main, Path.Combine(outDir, "tools-commands-light-zh.png"));

                tv.SelectTabForDemo("panels");
                await Task.Delay(200);
                await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                SaveWindowPng(main, Path.Combine(outDir, "tools-panels-light-zh.png"));

                // Switch back to Terminal for resize & input round-trip verification
                tv.SelectTabForDemo("terminal");
                await Task.Delay(350);

                // Verify resize triggers @xterm/addon-fit and posts new cols/rows back to C#
                main.Width = 900;
                main.Height = 640;
                await Task.Delay(700);
                var (afterCols, afterRows) = tv.TerminalDimensions;
                report["afterResizeCols"] = afterCols;
                report["afterResizeRows"] = afterRows;
                resizeOk = afterCols > 0 && afterRows > 0 && (afterCols != initCols || afterRows != initRows);
                report["terminalResizePassed"] = resizeOk;

                // Verify xterm.js input round-trip via term.paste -> term.onData -> WebMessageReceived -> C#
                const string expectedInput = "echo NODENOOK_WV2_OK\r";
                await wv.ExecuteScriptAsync("window.nodenookTerm.paste('echo NODENOOK_WV2_OK\\r');");
                await Task.Delay(350);
                report["receivedTerminalInput"] = tv.LastTerminalInput;
                inputOk = string.Equals(tv.LastTerminalInput, expectedInput, StringComparison.Ordinal);
                report["terminalInputRoundTripPassed"] = inputOk;
            }

            allPassed = langSwitchOk && themeSwitchOk && (tv?.IsWebViewReady ?? false)
                && demoTextOk && previewSaved && resizeOk && inputOk;
            report["allPassed"] = allPassed;
        }
        catch (Exception ex)
        {
            report["exception"] = ex.ToString();
            report["allPassed"] = false;
        }
        finally
        {
            try
            {
                var json = JsonSerializer.Serialize(report, new JsonSerializerOptions { WriteIndented = true });
                File.WriteAllText(Path.Combine(outDir, "probe-report.json"), json);
            }
            catch { }
            Shutdown(allPassed ? 0 : 1);
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        if (OperatingSystem.IsWindows())
        {
            SystemEvents.SessionSwitch -= OnSessionSwitch;
            SystemEvents.PowerModeChanged -= OnPowerModeChanged;
            SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
        }
        _store?.ClearCredentialSession();
        base.OnExit(e);
    }

    private void OnSessionSwitch(object sender, SessionSwitchEventArgs e)
    {
        if (e.Reason is SessionSwitchReason.SessionLock or SessionSwitchReason.SessionLogoff or SessionSwitchReason.ConsoleDisconnect)
            _store?.ClearCredentialSession();
    }

    private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Suspend)
            _store?.ClearCredentialSession();
    }

    private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        if (e.Category == UserPreferenceCategory.General && _preferences?.Appearance == "system")
            Dispatcher.BeginInvoke(() => _preferences?.ApplyTheme());
    }

    private static string NormalizeDemoPage(string raw) => raw.Trim().ToLowerInvariant() switch
    {
        "overview" => "概况",
        "network" => "网络",
        "initialize" => "初始化",
        "maintenance" => "维护",
        "applications" => "应用",
        "tools" => "工具",
        "settings" => "设置",
        _ => raw.Trim()
    };
}
