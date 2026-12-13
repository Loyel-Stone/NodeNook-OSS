using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using Microsoft.Win32;
using NodeNook.App.Controls;
using NodeNook.App.Dialogs;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using NodeNook.Core.Ssh;
using NodeNook.Core.Store;

namespace NodeNook.App.Views;

public sealed class ToolsView : UserControl, IDisposable
{
    private readonly NodeStore _store;
    private readonly NodeConfiguration _server;
    private readonly Grid _root;
    private readonly StackPanel _tabBar;
    private readonly ContentControl _paneHost;

    private string _activeTab = "终端";
    private List<WorkspaceBookmark> _records = [];
    private string? _error;

    // Terminal state (WebView2 + offline xterm.js)
    private WebView2? _webView;
    private bool _webViewReady;
    private bool _webViewFailed;
    private WorkspaceTerminalSession? _terminalSession;
    private CancellationTokenSource? _terminalConnectCts;
    private bool _terminalConnecting;
    private bool _terminalRunning;
    private bool _terminalHadSession;
    private string? _terminalResult;
    private int _termCols = 80;
    private int _termRows = 24;
    private bool _demoShown;

    // SFTP state
    private WorkspaceRemoteDirectory? _sftpDir;
    private string _sftpPath = string.Empty;
    private string? _sftpSelectedName;
    private bool _sftpBusy;
    private string? _sftpFeedback;
    private string? _sftpIssue;
    private CancellationTokenSource? _sftpCts;

    public ToolsView(NodeStore store, NodeConfiguration server)
    {
        _store = store;
        _server = server;

        if (_store.EvidenceLabel is not null)
        {
            _sftpDir = WorkspaceRemoteDirectory.Example;
            _sftpPath = WorkspaceRemoteDirectory.Example.Path;
        }

        LoadRecords();

        _root = new Grid();
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        _tabBar = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 12) };
        Grid.SetRow(_tabBar, 0);
        _root.Children.Add(_tabBar);

        _paneHost = new ContentControl();
        Grid.SetRow(_paneHost, 2);
        _root.Children.Add(_paneHost);

        Content = _root;
        Unloaded += (_, _) => DisconnectAll();
        Render();
    }

    public void RefreshView() => Render();

    internal bool IsWebViewReady => _webViewReady;
    internal bool IsWebViewFailed => _webViewFailed;
    internal string? WebViewInitError { get; private set; }
    internal string? LastTerminalInput { get; private set; }
    internal (int Cols, int Rows) TerminalDimensions => (_termCols, _termRows);
    internal CoreWebView2? CoreWebView => _webView?.CoreWebView2;
    internal FrameworkElement? WebViewElement => _webView;

    internal void SelectTabForDemo(string tab)
    {
        var normalized = tab.Trim().ToLowerInvariant() switch
        {
            "terminal" or "终端" => "终端",
            "files" or "sftp" or "远程文件" => "远程文件",
            "commands" or "命令收藏" => "命令收藏",
            "panels" or "管理面板" => "管理面板",
            _ => "终端"
        };
        if (_activeTab != normalized)
        {
            _activeTab = normalized;
            Render();
        }
    }

    public void DisconnectAll()
    {
        _terminalConnectCts?.Cancel();
        _terminalConnectCts = null;
        _terminalSession?.Disconnect();
        _terminalSession = null;
        _terminalConnecting = false;
        _terminalRunning = false;
        _sftpCts?.Cancel();
        _sftpCts = null;
        _sftpBusy = false;
    }

    public void Dispose()
    {
        DisconnectAll();
        try { _webView?.Dispose(); } catch { }
        _webView = null;
    }

    private void LoadRecords()
    {
        try
        {
            _records = [.. _store.LoadWorkspaceBookmarks(_server)];
            _error = null;
        }
        catch (Exception ex)
        {
            _error = ex.Message;
        }
    }

    private void Render()
    {
        _tabBar.Children.Clear();
        string[] tabs = ["终端", "远程文件", "命令收藏", "管理面板"];
        foreach (var tab in tabs)
        {
            var captured = tab;
            _tabBar.Children.Add(NookUi.MakeTabButton(L10n.Text(captured), _activeTab == captured, () =>
            {
                _activeTab = captured;
                Render();
            }));
        }

        _paneHost.Content = _activeTab switch
        {
            "终端" => BuildTerminalPane(),
            "远程文件" => BuildFilesPane(),
            "命令收藏" => BuildBookmarksPane(WorkspaceBookmarkKind.Command),
            _ => BuildBookmarksPane(WorkspaceBookmarkKind.Panel)
        };
    }

    // =========================================================================
    // 1. INTERACTIVE SSH TERMINAL (WebView2 + Offline xterm.js)
    // =========================================================================
    private UIElement BuildTerminalPane()
    {
        var panel = new StackPanel();

        var topBar = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        topBar.Children.Add(NookUi.SelectableText(_server.SshEndpoint, 12, mono: true));

        var right = new StackPanel { Orientation = Orientation.Horizontal };
        if (_store.EvidenceLabel is not null)
        {
            right.Children.Add(new TextBlock { Text = L10n.Text("合成终端预览"), FontSize = 11, VerticalAlignment = VerticalAlignment.Center }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        else if (_terminalConnecting)
        {
            right.Children.Add(new TextBlock { Text = L10n.Text("正在连接…"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            var cancelBtn = new Button { Content = L10n.Text("取消") };
            cancelBtn.Click += (_, _) => { DisconnectTerminal(); Render(); };
            right.Children.Add(cancelBtn);
        }
        else if (_terminalRunning)
        {
            var discBtn = new Button { Content = L10n.Text("断开") };
            discBtn.Click += (_, _) => { DisconnectTerminal(); Render(); };
            right.Children.Add(discBtn);
        }
        else
        {
            var connBtn = new Button
            {
                Content = L10n.Text(_terminalHadSession ? "重新连接" : "连接 SSH"),
                Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style
            };
            connBtn.Click += async (_, _) => await ConnectTerminalAsync(command: null);
            right.Children.Add(connBtn);
        }
        Grid.SetColumn(right, 1);
        topBar.Children.Add(right);
        panel.Children.Add(topBar);

        var surface = new Border
        {
            Height = 420,
            CornerRadius = new CornerRadius(7),
            Background = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(26, 26, 26)),
            ClipToBounds = true
        };

        if (_webViewFailed)
        {
            surface.Child = new TextBlock
            {
                Text = "WebView2 Runtime is unavailable. Please install Microsoft Edge WebView2 Runtime to use the interactive terminal.",
                Foreground = System.Windows.Media.Brushes.LightGray,
                TextWrapping = TextWrapping.Wrap,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(24)
            };
        }
        else
        {
            EnsureWebView();
            if (_webView is not null)
            {
                if (_webView.Parent is Decorator oldParent) oldParent.Child = null;
                surface.Child = _webView;
            }
        }
        panel.Children.Add(surface);

        if (!string.IsNullOrEmpty(_terminalResult))
        {
            var res = NookUi.SelectableText(_terminalResult, 12, foregroundKey: "SecondaryTextBrush");
            res.Margin = new Thickness(0, 8, 0, 0);
            panel.Children.Add(res);
        }
        if (_terminalRunning)
        {
            panel.Children.Add(new TextBlock
            {
                Text = L10n.Text("离开工具页或切换服务器会断开会话。"),
                FontSize = 11,
                Margin = new Thickness(0, 6, 0, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        return panel;
    }

    private void EnsureWebView()
    {
        if (_webView is not null || _webViewFailed) return;
        _webView = new WebView2();
        _ = InitializeWebViewAsync(_webView);
    }

    private async Task InitializeWebViewAsync(WebView2 webView)
    {
        try
        {
            var userDataFolder = Path.Combine(
                _store.DataDirectory ?? Path.GetTempPath(),
                "webview2-terminal");
            var env = await CoreWebView2Environment.CreateAsync(userDataFolder: userDataFolder);
            await webView.EnsureCoreWebView2Async(env);

            var terminalDir = Path.Combine(AppContext.BaseDirectory, "Assets", "Terminal");
            webView.CoreWebView2.SetVirtualHostNameToFolderMapping(
                "nodenook.local",
                terminalDir,
                CoreWebView2HostResourceAccessKind.Allow);

            webView.CoreWebView2.Settings.AreDevToolsEnabled = false;
            webView.CoreWebView2.Settings.AreDefaultContextMenusEnabled = true;
            webView.CoreWebView2.Settings.IsStatusBarEnabled = false;
            webView.CoreWebView2.WebMessageReceived += OnWebViewMessage;
            webView.CoreWebView2.Navigate("https://nodenook.local/terminal.html");
        }
        catch (Exception ex)
        {
            WebViewInitError = ex.ToString();
            _webViewFailed = true;
            Dispatcher.Invoke(Render);
        }
    }

    private void OnWebViewMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            using var doc = JsonDocument.Parse(e.WebMessageAsJson);
            var root = doc.RootElement;
            var type = root.GetProperty("type").GetString();
            if (type == "ready")
            {
                _webViewReady = true;
                _termCols = root.GetProperty("cols").GetInt32();
                _termRows = root.GetProperty("rows").GetInt32();
                if (_store.EvidenceLabel is not null && !_demoShown)
                {
                    _demoShown = true;
                    WriteTerminalDemo();
                }
            }
            else if (type == "resize")
            {
                _termCols = root.GetProperty("cols").GetInt32();
                _termRows = root.GetProperty("rows").GetInt32();
                _terminalSession?.Resize(_termCols, _termRows);
            }
            else if (type == "input")
            {
                var data = root.GetProperty("data").GetString();
                if (!string.IsNullOrEmpty(data))
                {
                    if (_store.EvidenceLabel is not null)
                        LastTerminalInput = data;
                    _terminalSession?.Send(Encoding.UTF8.GetBytes(data));
                }
            }
        }
        catch { }
    }

    private void WriteTerminalDemo()
    {
        var demo =
            "\x1b[1;32mroot@atlas\x1b[0m:~# uptime\r\n" +
            " 14:26:08 up 4 days, 2 users, load average: 0.08, 0.04, 0.01\r\n\r\n" +
            "\x1b[1;32mroot@atlas\x1b[0m:~# ls -lh /srv/example\r\n" +
            "drwxr-xr-x  3 admin  admin  4.0K  releases\r\n" +
            "drwxr-x---  2 admin  admin  4.0K  shared\r\n" +
            "-rw-r--r--  1 admin  admin  1.8K  README.txt\r\n" +
            "-rw-r-----  1 admin  admin  9.4K  healthcheck.log\r\n\r\n" +
            "\x1b[1;32mroot@atlas\x1b[0m:~# ";
        WriteBytesToWebView(Encoding.UTF8.GetBytes(demo));
    }

    private void WriteBytesToWebView(byte[] bytes)
    {
        if (!_webViewReady || _webView?.CoreWebView2 is null) return;
        var b64 = Convert.ToBase64String(bytes);
        Dispatcher.BeginInvoke(() =>
        {
            try
            {
                _ = _webView?.CoreWebView2?.ExecuteScriptAsync($"window.nodenookTerm && window.nodenookTerm.writeBase64('{b64}');");
            }
            catch { }
        });
    }

    private async Task ConnectTerminalAsync(string? command)
    {
        if (_terminalSession is not null || _terminalConnecting || _store.EvidenceLabel is not null) return;
        _terminalResult = null;
        _terminalConnecting = true;
        _terminalConnectCts = new CancellationTokenSource();
        if (_terminalHadSession) WriteBytesToWebView("\r\n"u8.ToArray());
        Render();

        try
        {
            _terminalSession = await _store.OpenWorkspaceTerminalAsync(
                _server,
                command,
                _termCols,
                _termRows,
                onReceive: bytes => WriteBytesToWebView(bytes),
                onEnded: code => Dispatcher.BeginInvoke(() =>
                {
                    _terminalRunning = false;
                    _terminalSession = null;
                    _terminalResult = code.HasValue
                        ? L10n.Format("SSH 会话已结束（退出状态 %@）。", code.Value.ToString())
                        : L10n.Text("SSH 会话已断开。");
                    Render();
                }),
                ct: _terminalConnectCts.Token);

            _terminalRunning = true;
            _terminalHadSession = true;
            _ = _webView?.CoreWebView2?.ExecuteScriptAsync("window.nodenookTerm && window.nodenookTerm.focus();");
        }
        catch (OperationCanceledException)
        {
            // Cancelled
        }
        catch (Exception ex)
        {
            _terminalResult = ex.Message;
        }
        finally
        {
            _terminalConnecting = false;
            _terminalConnectCts?.Dispose();
            _terminalConnectCts = null;
            Render();
        }
    }

    private void DisconnectTerminal()
    {
        _terminalConnectCts?.Cancel();
        _terminalSession?.Disconnect();
        _terminalSession = null;
        _terminalRunning = false;
        _terminalConnecting = false;
    }

    // =========================================================================
    // 2. REMOTE FILES (SFTP)
    // =========================================================================
    private UIElement BuildFilesPane()
    {
        var panel = new StackPanel();
        var isDemo = _store.EvidenceLabel is not null;

        // Path bar
        var pathRow = new Grid { Margin = new Thickness(0, 0, 0, 10), IsEnabled = !_sftpBusy && !isDemo };
        pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var upBtn = new Button
        {
            Content = "↑",
            ToolTip = L10n.Text("上一级"),
            IsEnabled = _sftpDir is not null && _sftpDir.Path != "/"
        };
        upBtn.Click += (_, _) =>
        {
            if (_sftpDir is not null) _ = RunSftpAsync(new BrowseAction(WorkspaceRemotePath.Parent(_sftpDir.Path)));
        };
        Grid.SetColumn(upBtn, 0);

        var pathBox = new TextBox
        {
            Text = _sftpPath,
            FontFamily = NookUi.MonoFont,
            Tag = L10n.Text("远端目录（留空为主目录）"),
            ToolTip = L10n.Text("远端目录（留空为主目录）")
        };
        pathBox.TextChanged += (_, _) => _sftpPath = pathBox.Text;
        pathBox.KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Enter) _ = RunSftpAsync(new BrowseAction(_sftpPath));
        };
        Grid.SetColumn(pathBox, 2);

        var browseBtn = new Button { Content = L10n.Text("浏览") };
        browseBtn.Click += (_, _) => _ = RunSftpAsync(new BrowseAction(_sftpPath));
        Grid.SetColumn(browseBtn, 4);

        pathRow.Children.Add(upBtn);
        pathRow.Children.Add(pathBox);
        pathRow.Children.Add(browseBtn);
        panel.Children.Add(pathRow);

        // Action bar
        var actRow = new Grid { Margin = new Thickness(0, 0, 0, 10), IsEnabled = !_sftpBusy && _sftpDir is not null && !isDemo };
        actRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        actRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var leftBtns = new StackPanel { Orientation = Orientation.Horizontal };
        var mkdirBtn = new Button { Content = L10n.Text("新建目录…"), Margin = new Thickness(0, 0, 6, 0) };
        mkdirBtn.Click += (_, _) => PromptFileName(original: null);
        var uploadBtn = new Button { Content = L10n.Text("上传…") };
        uploadBtn.Click += (_, _) => PickUpload();
        leftBtns.Children.Add(mkdirBtn);
        leftBtns.Children.Add(uploadBtn);
        actRow.Children.Add(leftBtns);

        var selectedFile = _sftpDir?.Files.FirstOrDefault(f => f.Name == _sftpSelectedName);
        if (selectedFile is not null)
        {
            var rightBtns = new StackPanel { Orientation = Orientation.Horizontal };
            if (selectedFile.Kind == WorkspaceRemoteFileKind.Directory)
            {
                var openBtn = new Button { Content = L10n.Text("打开"), Margin = new Thickness(0, 0, 6, 0) };
                openBtn.Click += (_, _) =>
                {
                    if (_sftpDir is not null) _ = RunSftpAsync(new BrowseAction(WorkspaceRemotePath.Child(selectedFile.Name, _sftpDir.Path)));
                };
                rightBtns.Children.Add(openBtn);
            }
            else if (selectedFile.Kind == WorkspaceRemoteFileKind.File)
            {
                var dlBtn = new Button { Content = L10n.Text("下载…"), Margin = new Thickness(0, 0, 6, 0) };
                dlBtn.Click += (_, _) => PickDownload(selectedFile);
                rightBtns.Children.Add(dlBtn);
            }

            var renameBtn = new Button { Content = L10n.Text("重命名…"), Margin = new Thickness(0, 0, 6, 0) };
            renameBtn.Click += (_, _) => PromptFileName(selectedFile);
            var delBtn = new Button { Content = L10n.Text("删除…") };
            delBtn.Click += (_, _) => ConfirmDelete(selectedFile);
            rightBtns.Children.Add(renameBtn);
            rightBtns.Children.Add(delBtn);

            Grid.SetColumn(rightBtns, 1);
            actRow.Children.Add(rightBtns);
        }
        panel.Children.Add(actRow);

        // File list table
        if (_sftpDir is null)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("浏览远端目录后即可传输和整理文件。"), Margin = new Thickness(0, 16, 0, 16) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        else if (_sftpDir.Files.Count == 0)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("此目录为空。"), Margin = new Thickness(0, 16, 0, 16) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        else
        {
            var tableContainer = new StackPanel();

            var headerGrid = new Grid { Margin = new Thickness(12, 4, 12, 6) };
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });

            var hName = new TextBlock { Text = L10n.Text("名称"), FontSize = 12, FontWeight = FontWeights.Medium }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            var hSize = new TextBlock { Text = L10n.Text("大小"), FontSize = 12, FontWeight = FontWeights.Medium }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            var hPerm = new TextBlock { Text = L10n.Text("权限"), FontSize = 12, FontWeight = FontWeights.Medium }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            Grid.SetColumn(hName, 0);
            Grid.SetColumn(hSize, 1);
            Grid.SetColumn(hPerm, 2);
            headerGrid.Children.Add(hName);
            headerGrid.Children.Add(hSize);
            headerGrid.Children.Add(hPerm);

            tableContainer.Children.Add(headerGrid);
            tableContainer.Children.Add(NookUi.Divider(2));

            var lb = new ListBox
            {
                Height = 300,
                IsEnabled = !_sftpBusy,
                BorderThickness = new Thickness(0),
                Background = System.Windows.Media.Brushes.Transparent,
                Margin = new Thickness(0, 4, 0, 0)
            };

            for (var i = 0; i < _sftpDir.Files.Count; i++)
            {
                var f = _sftpDir.Files[i];
                var rowGrid = new Grid { Margin = new Thickness(4, 2, 4, 2) };
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
                rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });

                var nameCell = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                var kindTag = f.Kind == WorkspaceRemoteFileKind.Directory ? "dir" : f.Kind == WorkspaceRemoteFileKind.File ? "file" : "link";
                nameCell.Children.Add(NookUi.MakeFileKindIcon(kindTag));
                nameCell.Children.Add(new TextBlock
                {
                    Text = f.Name,
                    FontSize = 13,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center
                });

                var sizeText = f.Kind == WorkspaceRemoteFileKind.File && f.Bytes is { } b
                    ? L10n.FormatBytesDecimal((long)Math.Min(b, (ulong)long.MaxValue))
                    : "—";
                var permText = f.Permissions is { } perm ? Convert.ToString(perm, 8) : "—";

                var sizeCell = new TextBlock { Text = sizeText, FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center }
                    .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
                var permCell = new TextBlock { Text = permText, FontSize = 12.5, FontFamily = NookUi.MonoFont, VerticalAlignment = VerticalAlignment.Center }
                    .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");

                Grid.SetColumn(nameCell, 0);
                Grid.SetColumn(sizeCell, 1);
                Grid.SetColumn(permCell, 2);
                rowGrid.Children.Add(nameCell);
                rowGrid.Children.Add(sizeCell);
                rowGrid.Children.Add(permCell);

                var item = new ListBoxItem
                {
                    Content = rowGrid,
                    Tag = f.Name,
                    Margin = new Thickness(0, 1, 0, 1)
                };
                if (i % 2 == 1)
                    item.WithDynamicBrush(Control.BackgroundProperty, "SurfaceBrush");
                lb.Items.Add(item);
                if (f.Name == _sftpSelectedName) lb.SelectedItem = item;
            }

            lb.SelectionChanged += (_, _) =>
            {
                var next = (lb.SelectedItem as ListBoxItem)?.Tag as string;
                if (next != _sftpSelectedName) { _sftpSelectedName = next; Render(); }
            };
            lb.MouseDoubleClick += (_, _) =>
            {
                if (!isDemo && selectedFile?.Kind == WorkspaceRemoteFileKind.Directory && _sftpDir is not null)
                    _ = RunSftpAsync(new BrowseAction(WorkspaceRemotePath.Child(selectedFile.Name, _sftpDir.Path)));
            };

            tableContainer.Children.Add(lb);
            panel.Children.Add(tableContainer);
        }

        if (_sftpBusy)
            panel.Children.Add(new TextBlock { Text = L10n.Text("正在处理远端文件…"), FontSize = 11, Margin = new Thickness(0, 8, 0, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        if (!string.IsNullOrEmpty(_sftpFeedback))
            panel.Children.Add(new TextBlock { Text = _sftpFeedback, FontSize = 12, Margin = new Thickness(0, 8, 0, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        if (!string.IsNullOrEmpty(_sftpIssue))
        {
            var err = NookUi.SelectableText(_sftpIssue, 12, foregroundKey: "SecondaryTextBrush");
            err.Margin = new Thickness(0, 8, 0, 0);
            panel.Children.Add(err);
        }

        return panel;
    }

    private void PromptFileName(WorkspaceRemoteFile? original)
    {
        if (_sftpDir is null) return;
        var win = new Window
        {
            Title = L10n.Text(original is null ? "新建目录" : "重命名文件或目录"),
            Width = 390,
            SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = Window.GetWindow(this),
            ShowInTaskbar = false
        };
        var sp = new StackPanel { Margin = new Thickness(20) };
        sp.Children.Add(new TextBlock { Text = win.Title, FontSize = 15, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
        var tb = new TextBox { Text = original?.Name ?? string.Empty, Margin = new Thickness(0, 0, 0, 10) };
        var err = new TextBlock { Visibility = Visibility.Collapsed, FontSize = 12, Margin = new Thickness(0, 0, 0, 8) }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "DangerBrush");
        var footer = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var cancel = new Button { Content = L10n.Text("取消"), IsCancel = true, Margin = new Thickness(0, 0, 8, 0) };
        cancel.Click += (_, _) => win.Close();
        var ok = new Button { Content = L10n.Text("确认"), IsDefault = true, Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style };
        ok.Click += (_, _) =>
        {
            try
            {
                var dest = WorkspaceRemotePath.Child(tb.Text.Trim(), _sftpDir.Path);
                win.Close();
                if (original is not null)
                {
                    if (original.Name != tb.Text.Trim())
                        _ = RunSftpAsync(new RenameAction(WorkspaceRemotePath.Child(original.Name, _sftpDir.Path), dest));
                }
                else
                {
                    _ = RunSftpAsync(new MakeDirectoryAction(dest));
                }
            }
            catch (Exception ex) { err.Text = ex.Message; err.Visibility = Visibility.Visible; }
        };
        footer.Children.Add(cancel);
        footer.Children.Add(ok);
        sp.Children.Add(tb);
        sp.Children.Add(err);
        sp.Children.Add(footer);
        win.Content = sp;
        win.ShowDialog();
    }

    private void PickUpload()
    {
        if (_sftpDir is null) return;
        var dlg = new OpenFileDialog { Multiselect = false, DereferenceLinks = false };
        if (dlg.ShowDialog(Window.GetWindow(this)) != true) return;
        try
        {
            var fileName = Path.GetFileName(dlg.FileName);
            var target = WorkspaceRemotePath.Child(fileName, _sftpDir.Path);
            var existing = _sftpDir.Files.FirstOrDefault(f => f.Name == fileName);
            if (existing is not null)
            {
                if (existing.Kind != WorkspaceRemoteFileKind.File)
                    throw new WorkspaceFileException(WorkspaceFileErrorKind.Rejected);
                var res = MessageBox.Show(
                    Window.GetWindow(this),
                    $"{_server.Name}\n{target}",
                    L10n.Text("覆盖远端文件？"),
                    MessageBoxButton.OKCancel,
                    MessageBoxImage.Warning);
                if (res == MessageBoxResult.OK)
                    _ = RunSftpAsync(new UploadAction(dlg.FileName, target, Overwrite: true));
            }
            else
            {
                _ = RunSftpAsync(new UploadAction(dlg.FileName, target, Overwrite: false));
            }
        }
        catch (Exception ex) { _sftpIssue = ex.Message; Render(); }
    }

    private void PickDownload(WorkspaceRemoteFile file)
    {
        if (_sftpDir is null) return;
        var dlg = new SaveFileDialog { FileName = file.Name, OverwritePrompt = true };
        if (dlg.ShowDialog(Window.GetWindow(this)) != true) return;
        try
        {
            var target = WorkspaceRemotePath.Child(file.Name, _sftpDir.Path);
            _ = RunSftpAsync(new DownloadAction(target, dlg.FileName, Overwrite: File.Exists(dlg.FileName)));
        }
        catch (Exception ex) { _sftpIssue = ex.Message; Render(); }
    }

    private void ConfirmDelete(WorkspaceRemoteFile entry)
    {
        if (_sftpDir is null) return;
        try
        {
            var target = WorkspaceRemotePath.Child(entry.Name, _sftpDir.Path);
            var title = L10n.Text(entry.Kind == WorkspaceRemoteFileKind.Directory ? "删除远端空目录？" : "删除远端文件？");
            var res = MessageBox.Show(Window.GetWindow(this), $"{_server.Name}\n{target}", title, MessageBoxButton.OKCancel, MessageBoxImage.Warning);
            if (res == MessageBoxResult.OK)
                _ = RunSftpAsync(new RemoveAction(target, entry.Kind == WorkspaceRemoteFileKind.Directory));
        }
        catch (Exception ex) { _sftpIssue = ex.Message; Render(); }
    }

    private async Task RunSftpAsync(WorkspaceFileAction action)
    {
        if (_sftpBusy || _store.EvidenceLabel is not null) return;
        _sftpBusy = true;
        _sftpIssue = null;
        _sftpFeedback = null;
        _sftpCts = new CancellationTokenSource();
        Render();

        try
        {
            var result = await _store.ManageWorkspaceFilesAsync(_server, action, _sftpDir?.Path, _sftpCts.Token);
            if (result is not null)
            {
                _sftpDir = result;
                _sftpPath = result.Path;
                _sftpSelectedName = null;
                if (action is not BrowseAction)
                    _sftpFeedback = L10n.Text("文件操作完成，目录已刷新。");
            }
            else if (action is DownloadAction)
            {
                _sftpFeedback = L10n.Text("已下载文件。");
            }
            else
            {
                _sftpIssue = L10n.Text("操作已完成，但目录未能刷新。");
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { _sftpIssue = ex.Message; }
        finally
        {
            _sftpBusy = false;
            _sftpCts?.Dispose();
            _sftpCts = null;
            Render();
        }
    }

    // =========================================================================
    // 3. SAVED COMMANDS & MANAGEMENT PANELS
    // =========================================================================
    private UIElement BuildBookmarksPane(WorkspaceBookmarkKind kind)
    {
        var panel = new StackPanel();
        var items = _records.Where(r => r.Kind == kind).ToList();

        var top = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(NookUi.SectionHeading(L10n.Text(kind == WorkspaceBookmarkKind.Command ? "命令收藏" : "管理面板")));

        var addBtn = new Button { Content = "+  " + L10n.Text(kind == WorkspaceBookmarkKind.Command ? "添加命令…" : "添加面板…") };
        addBtn.Click += (_, _) => OpenBookmarkEditor(kind, null);
        Grid.SetColumn(addBtn, 1);
        top.Children.Add(addBtn);
        panel.Children.Add(top);

        if (!string.IsNullOrEmpty(_error))
            panel.Children.Add(NookUi.SelectableText(_error, 12, foregroundKey: "SecondaryTextBrush"));

        if (items.Count == 0)
        {
            panel.Children.Add(new TextBlock
            {
                Text = L10n.Text(kind == WorkspaceBookmarkKind.Command
                    ? "收藏你自己提供的命令。每次运行前都会显示命令和目标服务器。"
                    : "保存已有应用的管理地址。地址会在默认浏览器打开。"),
                Margin = new Thickness(0, 10, 0, 10)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        foreach (var rec in items)
        {
            panel.Children.Add(NookUi.Divider(6));
            var row = new Grid { Margin = new Thickness(0, 4, 0, 4) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var info = new StackPanel();
            info.Children.Add(new TextBlock { Text = rec.Name, FontWeight = FontWeights.Medium });
            var sub = kind == WorkspaceBookmarkKind.Command ? (string.IsNullOrEmpty(rec.Notes) ? rec.Value : rec.Notes) : rec.Value;
            info.Children.Add(new TextBlock { Text = sub, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            if (kind == WorkspaceBookmarkKind.Panel && !string.IsNullOrEmpty(rec.Notes))
                info.Children.Add(new TextBlock { Text = rec.Notes, FontSize = 11 }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            row.Children.Add(info);

            var btns = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (kind == WorkspaceBookmarkKind.Command)
            {
                var runBtn = new Button
                {
                    Content = L10n.Text("运行…"),
                    IsEnabled = !_terminalRunning && !_terminalConnecting,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                runBtn.Click += (_, _) => ConfirmRunCommand(rec);
                btns.Children.Add(runBtn);
            }
            else
            {
                var openBtn = new Button { Content = "↗  " + L10n.Text("在浏览器打开"), Margin = new Thickness(0, 0, 6, 0) };
                openBtn.Click += (_, _) =>
                {
                    try { NookUi.OpenExternalUrl(rec.GetPanelUri().AbsoluteUri); }
                    catch (Exception ex) { _error = ex.Message; Render(); }
                };
                btns.Children.Add(openBtn);
            }
            var editBtn = new Button { Content = L10n.Text("编辑"), Margin = new Thickness(0, 0, 6, 0) };
            editBtn.Click += (_, _) => OpenBookmarkEditor(kind, rec);
            var delBtn = new Button { Content = L10n.Text("删除") };
            delBtn.Click += (_, _) => RemoveBookmark(rec);
            btns.Children.Add(editBtn);
            btns.Children.Add(delBtn);

            Grid.SetColumn(btns, 1);
            row.Children.Add(btns);
            panel.Children.Add(row);
        }

        if (kind == WorkspaceBookmarkKind.Command && _terminalRunning)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("断开当前终端后即可运行收藏命令。"), FontSize = 11, Margin = new Thickness(0, 8, 0, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        return panel;
    }

    private void ConfirmRunCommand(WorkspaceBookmark command)
    {
        var win = new Window
        {
            Title = L10n.Text("运行收藏命令？"),
            Width = 500,
            SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Owner = Window.GetWindow(this),
            ShowInTaskbar = false
        };
        var sp = new StackPanel { Margin = new Thickness(22) };
        sp.Children.Add(new TextBlock { Text = L10n.Text("运行收藏命令？"), FontSize = 16, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 6) });
        sp.Children.Add(new TextBlock { Text = $"{_server.Name} · {_server.SshEndpoint}", FontSize = 12, Margin = new Thickness(0, 0, 0, 10) }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        var cmdBox = NookUi.SelectableText(command.Value, 12, mono: true);
        cmdBox.MaxHeight = 180;
        cmdBox.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        sp.Children.Add(new Border { Padding = new Thickness(10), CornerRadius = new CornerRadius(5), Margin = new Thickness(0, 0, 0, 14), Child = cmdBox }
            .WithDynamicBrush(Border.BackgroundProperty, "SurfaceBrush"));

        var footer = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var cancel = new Button { Content = L10n.Text("取消"), IsCancel = true, Margin = new Thickness(0, 0, 8, 0) };
        cancel.Click += (_, _) => win.Close();
        var run = new Button { Content = L10n.Text("在终端运行"), IsDefault = true, Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style };
        run.Click += (_, _) =>
        {
            win.Close();
            _activeTab = "终端";
            Render();
            _ = ConnectTerminalAsync(command.Value);
        };
        footer.Children.Add(cancel);
        footer.Children.Add(run);
        sp.Children.Add(footer);
        win.Content = sp;
        win.ShowDialog();
    }

    private void OpenBookmarkEditor(WorkspaceBookmarkKind kind, WorkspaceBookmark? existing)
    {
        var dlg = new BookmarkEditorWindow(kind, _server, existing) { Owner = Window.GetWindow(this) };
        if (dlg.ShowDialog() == true && dlg.SavedBookmark is { } saved)
        {
            try
            {
                var next = _store.LoadWorkspaceBookmarks(_server).ToList();
                var idx = next.FindIndex(x => x.Id == saved.Id);
                if (idx >= 0) next[idx] = saved;
                else next.Add(saved);
                _store.SaveWorkspaceBookmarks(next, _server);
                _records = next;
                _error = null;
                Render();
            }
            catch (Exception ex) { _error = ex.Message; Render(); }
        }
    }

    private void RemoveBookmark(WorkspaceBookmark rec)
    {
        try
        {
            var next = _store.LoadWorkspaceBookmarks(_server).Where(x => x.Id != rec.Id).ToList();
            _store.SaveWorkspaceBookmarks(next, _server);
            _records = next;
            Render();
        }
        catch (Exception ex) { _error = ex.Message; Render(); }
    }
}
