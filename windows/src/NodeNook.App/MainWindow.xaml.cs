using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using NodeNook.App.Controls;
using NodeNook.App.Dialogs;
using NodeNook.App.Services;
using NodeNook.App.Views;
using NodeNook.Core.Localization;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;
using NodeNook.Core.Store;

namespace NodeNook.App;

public partial class MainWindow : Window
{
    private static readonly string[] BusinessSections = ["概况", "网络", "初始化", "维护", "应用", "工具"];

    private readonly NodeStore _store;
    private readonly AppPreferences _preferences;
    private readonly DispatcherTimer _autoRefreshTimer;

    private Guid? _selectedServerId;
    private string _section = "概况";
    private bool _autoRefresh;

    // Active stateful view instances (keyed to server/section so state is preserved during busy updates,
    // and torn down cleanly on server or section switch)
    private string? _activeViewKey;
    private UIElement? _activeView;

    public MainWindow(NodeStore store, AppPreferences preferences, string? initialSection = null, bool compactWindow = false)
    {
        InitializeComponent();
        _store = store;
        _preferences = preferences;

        if (compactWindow)
        {
            Width = 900;
            Height = 640;
        }
        if (!string.IsNullOrEmpty(initialSection) && (BusinessSections.Contains(initialSection) || initialSection == "设置"))
        {
            _section = initialSection;
        }

        _selectedServerId = _store.Servers.FirstOrDefault()?.Id;

        _store.StateChanged += () => Dispatcher.BeginInvoke(RenderAll);
        _preferences.Changed += () => Dispatcher.BeginInvoke(() =>
        {
            TearDownActiveView(preserveTools: true);
            RenderAll();
        });
        L10n.LanguageChanged += () => Dispatcher.BeginInvoke(RenderAll);

        _autoRefreshTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(60) };
        _autoRefreshTimer.Tick += async (_, _) =>
        {
            if (_autoRefresh && SelectedServer is { } srv && !_store.Busy)
                await _store.RefreshAsync(srv, automatic: true);
        };

        // Ctrl+, opens Settings & Backup
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.OemComma && Keyboard.Modifiers == ModifierKeys.Control)
            {
                SwitchSection("设置");
                e.Handled = true;
            }
        };

        Closed += (_, _) =>
        {
            _autoRefreshTimer.Stop();
            TearDownActiveView(preserveTools: false);
        };

        RenderAll();
    }

    internal ToolsView? ActiveToolsView => _activeView as ToolsView;
    internal void SwitchSectionForDemo(string section) => SwitchSection(section);

    private NodeConfiguration? SelectedServer =>
        _store.Servers.FirstOrDefault(s => s.Id == _selectedServerId);

    private void SwitchServer(Guid id)
    {
        if (_selectedServerId == id && _section != "设置") return;
        _selectedServerId = id;
        if (_section == "设置") _section = "概况";
        TearDownActiveView(preserveTools: false);
        ContentScroller.ScrollToTop();
        RenderAll();
    }

    private void SwitchSection(string nextSection)
    {
        if (_section == nextSection) return;
        _section = nextSection;
        TearDownActiveView(preserveTools: false);
        ContentScroller.ScrollToTop();
        RenderAll();
    }

    private void TearDownActiveView(bool preserveTools)
    {
        if (_activeView is ToolsView tv)
        {
            if (preserveTools) { tv.RefreshView(); return; }
            tv.Dispose();
        }
        _activeView = null;
        _activeViewKey = null;
    }

    private void RenderAll()
    {
        // Reconcile selection if server list changed
        if (_selectedServerId is null || _store.Servers.All(s => s.Id != _selectedServerId))
        {
            _selectedServerId = _store.Servers.FirstOrDefault()?.Id;
            TearDownActiveView(preserveTools: false);
        }

        RenderSidebar();
        RenderHeader();
        RenderDemoBanner();
        RenderContent();
    }

    private void RenderSidebar()
    {
        ServerCountLabel.Text = L10n.Format("%d 台服务器", _store.Servers.Count);
        AddServerButton.ToolTip = L10n.Text("添加服务器");
        AddServerButton.IsEnabled = _store.StorageReady && !_store.Busy;

        ServerListPanel.Children.Clear();
        foreach (var node in _store.Servers)
        {
            var isSelected = _selectedServerId == node.Id && _section != "设置";
            var textCol = new StackPanel { Orientation = Orientation.Vertical, VerticalAlignment = VerticalAlignment.Center };
            textCol.Children.Add(new TextBlock
            {
                Text = node.Name,
                FontSize = 13.5,
                FontWeight = isSelected ? FontWeights.SemiBold : FontWeights.Medium,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            if (node.Name != node.Host)
            {
                textCol.Children.Add(new TextBlock
                {
                    Text = node.Host,
                    FontSize = 11.5,
                    FontFamily = NookUi.MonoFont,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Margin = new Thickness(0, 2, 0, 0)
                }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            }

            var rowGrid = new Grid();
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var rackIcon = NookUi.MakeServerRackIcon(isSelected ? "PrimaryTextBrush" : "SecondaryTextBrush");
            Grid.SetColumn(rackIcon, 0);
            Grid.SetColumn(textCol, 1);
            rowGrid.Children.Add(rackIcon);
            rowGrid.Children.Add(textCol);

            var btn = new Button
            {
                Content = rowGrid,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 0, 0, 4),
                Style = TryFindResource("NookFlatButton") as Style
            };
            if (isSelected) btn.WithDynamicBrush(Button.BackgroundProperty, "SelectionBrush");
            btn.WithDynamicBrush(Button.ForegroundProperty, isSelected ? "PrimaryTextBrush" : "SecondaryTextBrush");

            var captured = node;
            btn.Click += (_, _) => SwitchServer(captured.Id);

            // Context menu for quick edit
            var cm = new ContextMenu();
            var editMeta = new MenuItem { Header = L10n.Text("编辑名称和备注…") };
            editMeta.Click += (_, _) => OpenMetadataEditor(captured);
            var editLogin = new MenuItem { Header = L10n.Text("编辑登录设置…"), IsEnabled = !_store.Busy };
            editLogin.Click += (_, _) => OpenServerEditor(captured);
            cm.Items.Add(editMeta);
            cm.Items.Add(editLogin);
            btn.ContextMenu = cm;

            ServerListPanel.Children.Add(btn);
        }

        SettingsNavButton.Content = "⚙  " + L10n.Text("设置与备份");
        SettingsNavButton.FontSize = 12;
        SettingsNavButton.FontWeight = FontWeights.Medium;
        if (_section == "设置")
        {
            SettingsNavButton.WithDynamicBrush(Button.BackgroundProperty, "SelectionBrush");
            SettingsNavButton.WithDynamicBrush(Button.ForegroundProperty, "PrimaryTextBrush");
        }
        else
        {
            SettingsNavButton.Background = System.Windows.Media.Brushes.Transparent;
            SettingsNavButton.WithDynamicBrush(Button.ForegroundProperty, "SecondaryTextBrush");
        }
    }

    private void RenderHeader()
    {
        DetailHeaderPanel.Children.Clear();

        if (_section == "设置")
        {
            DetailHeaderPanel.Children.Add(new TextBlock
            {
                Text = L10n.Text("设置与备份"),
                FontSize = 22,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(22, 20, 22, 20)
            });
            return;
        }

        if (SelectedServer is not { } server) return;

        var headerBox = new StackPanel { Margin = new Thickness(22, 18, 22, 10) };

        var topRow = new Grid();
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var titleCol = new StackPanel();
        titleCol.Children.Add(new TextBlock
        {
            Text = server.Name,
            FontSize = 22,
            FontWeight = FontWeights.SemiBold,
            TextTrimming = TextTrimming.CharacterEllipsis
        });
        var ep = NookUi.SelectableText(server.SshEndpoint, 12, mono: true, foregroundKey: "SecondaryTextBrush");
        ep.Margin = new Thickness(0, 3, 0, 0);
        titleCol.Children.Add(ep);
        topRow.Children.Add(titleCol);

        var rightControls = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        if (_store.Busy)
        {
            rightControls.Children.Add(new TextBlock
            {
                Text = L10n.Text("正在读取…"),
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 10, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        if (_section is "概况" or "初始化" or "维护")
        {
            var readBtn = new Button
            {
                Content = "↻  " + L10n.Text("读取系统状态"),
                IsEnabled = !_store.Busy,
                Margin = new Thickness(0, 0, 8, 0)
            };
            readBtn.Click += async (_, _) => await _store.RefreshAsync(server);
            rightControls.Children.Add(readBtn);
        }

        var moreBtn = new Button
        {
            Content = "⋯",
            ToolTip = L10n.Text("更多服务器操作"),
            Padding = new Thickness(10, 4, 10, 4)
        };
        moreBtn.Click += (_, _) =>
        {
            var menu = new ContextMenu();
            var mMeta = new MenuItem { Header = L10n.Text("编辑名称和备注…") };
            mMeta.Click += (_, _) => OpenMetadataEditor(server);
            var mEdit = new MenuItem { Header = L10n.Text("编辑登录设置…"), IsEnabled = !_store.Busy };
            mEdit.Click += (_, _) => OpenServerEditor(server);
            var mDel = new MenuItem { Header = L10n.Text("移除本地记录…"), IsEnabled = !_store.Busy };
            mDel.Click += (_, _) => ConfirmRemoveServer(server);
            menu.Items.Add(mMeta);
            menu.Items.Add(mEdit);
            menu.Items.Add(new Separator());
            menu.Items.Add(mDel);
            menu.PlacementTarget = moreBtn;
            menu.IsOpen = true;
        };
        rightControls.Children.Add(moreBtn);
        Grid.SetColumn(rightControls, 1);
        topRow.Children.Add(rightControls);
        headerBox.Children.Add(topRow);

        // Status subtitle line
        var statusText = _store.Status.GetValueOrDefault(server.Id)
            ?? _store.NetworkStatus.GetValueOrDefault(server.Id)
            ?? "尚未读取 · 通过 SSH 获取当前状态";
        var statusLine = L10n.Text(statusText);
        if (_store.UpdatedAt.TryGetValue(server.Id, out var updated))
            statusLine += "  ·  " + updated.LocalDateTime.ToString("t", L10n.ResolvedCulture);
        headerBox.Children.Add(new TextBlock
        {
            Text = statusLine,
            FontSize = 12,
            Margin = new Thickness(0, 8, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        DetailHeaderPanel.Children.Add(headerBox);

        // 6 Business Section Tabs
        var tabRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(18, 0, 18, 10) };
        foreach (var sec in BusinessSections)
        {
            var captured = sec;
            tabRow.Children.Add(NookUi.MakeTabButton(L10n.Text(captured), _section == captured, () => SwitchSection(captured)));
        }
        DetailHeaderPanel.Children.Add(tabRow);
    }

    private void RenderDemoBanner()
    {
        if (_store.EvidenceLabel is not null)
        {
            DemoBanner.Visibility = Visibility.Visible;
            DemoBannerText.Text = L10n.Text("演示工作区 · 合成数据 · 未连接服务器或钥匙串");
        }
        else
        {
            DemoBanner.Visibility = Visibility.Collapsed;
        }
    }

    private void RenderContent()
    {
        ContentHostPanel.Children.Clear();

        if (_store.Busy && _store.ActiveServerId is { } activeId && activeId != _selectedServerId &&
            _store.Servers.FirstOrDefault(s => s.Id == activeId) is { } activeServer)
        {
            ContentHostPanel.Children.Add(new TextBlock
            {
                Text = "⏳  " + L10n.Format("正在处理 %@，可切换查看；请等待当前操作完成。", activeServer.Name),
                FontSize = 12,
                Margin = new Thickness(0, 0, 0, 12)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        if (!string.IsNullOrEmpty(_store.Notice))
        {
            var noticeBox = new StackPanel { Margin = new Thickness(0, 0, 0, 14) };
            noticeBox.Children.Add(NookUi.SelectableText("⚠  " + L10n.Text(_store.Notice), 12, foregroundKey: "WarningBrush"));
            if (!string.IsNullOrEmpty(_store.MaintenanceNoticeDetail))
            {
                noticeBox.Children.Add(NookUi.Disclosure(L10n.Text("技术详情"),
                    NookUi.SelectableText(_store.MaintenanceNoticeDetail, 11, mono: true)));
            }
            ContentHostPanel.Children.Add(noticeBox);
        }

        if (_section == "设置")
        {
            ContentHostPanel.Children.Add(SettingsViewBuilder.Build(this, _store, _preferences, _autoRefresh, enabled =>
            {
                _autoRefresh = enabled;
                if (enabled) _autoRefreshTimer.Start();
                else _autoRefreshTimer.Stop();
            }));
            return;
        }

        if (SelectedServer is not { } server)
        {
            var empty = new StackPanel
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 72, 0, 72),
                MaxWidth = 440
            };
            empty.Children.Add(new TextBlock
            {
                Text = L10n.Text("你的基础设施，从这里开始"),
                FontSize = 18,
                FontWeight = FontWeights.SemiBold,
                HorizontalAlignment = HorizontalAlignment.Center
            });
            empty.Children.Add(new TextBlock
            {
                Text = L10n.Text("添加你拥有或获准管理的 Linux 服务器。通过 SSH 查看状态、诊断网络并进行维护。"),
                FontSize = 13,
                TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center,
                Margin = new Thickness(0, 10, 0, 20)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            var addFirst = new Button
            {
                Content = L10n.Text("添加第一台服务器"),
                HorizontalAlignment = HorizontalAlignment.Center,
                IsEnabled = _store.StorageReady && !_store.Busy,
                Style = TryFindResource("NookPrimaryButton") as Style
            };
            addFirst.Click += (_, _) => OpenServerEditor(null);
            empty.Children.Add(addFirst);
            ContentHostPanel.Children.Add(empty);
            return;
        }

        var key = $"{_section}|{server.Id}|{server.SshEndpoint}|{server.SshHostKey}";
        if (_section == "概况")
        {
            ContentHostPanel.Children.Add(OverviewViewBuilder.Build(_store, server));
            return;
        }

        if (_activeViewKey != key || _activeView is null)
        {
            TearDownActiveView(preserveTools: false);
            _activeViewKey = key;
            _activeView = _section switch
            {
                "网络" => new NetworkView(_store, server),
                "初始化" => new SystemManagementView(_store, server, isSetup: true, (a, o, s) => RequestMaintenance(server, a, o, s)),
                "维护" => new SystemManagementView(_store, server, isSetup: false, (a, o, s) => RequestMaintenance(server, a, o, s)),
                "应用" => new ApplicationsView(_store, server, (a, o, s) => RequestMaintenance(server, a, o, s)),
                "工具" => new ToolsView(_store, server),
                _ => OverviewViewBuilder.Build(_store, server)
            };
        }
        else
        {
            switch (_activeView)
            {
                case NetworkView nv: nv.RefreshView(); break;
                case SystemManagementView smv: smv.RefreshView(); break;
                case ApplicationsView av: av.RefreshView(); break;
                case ToolsView tv: tv.RefreshView(); break;
            }
        }

        if (_activeView is FrameworkElement fe && fe.Parent is Panel oldParent)
            oldParent.Children.Remove(fe);
        if (_activeView is not null)
            ContentHostPanel.Children.Add(_activeView);
    }

    private void RequestMaintenance(NodeConfiguration server, MaintenanceAction action, MaintenanceOptions options, IReadOnlyList<string> summary)
    {
        if (!_store.HasFreshPreflight(server))
        {
            _store.Notice = L10n.Text("请先读取服务器状态，核对当前环境后再授权。");
            return;
        }

        var dlg = new MaintenanceConfirmWindow(server, summary) { Owner = this };
        if (dlg.ShowDialog() != true) return;

        try
        {
            var grant = new MaintenanceAuthorization(
                server.ToTarget().Identity,
                server.SshHostKey,
                action,
                DateTimeOffset.UtcNow.AddSeconds(120),
                options);
            _ = _store.MaintainAsync(server, action, grant, options);
        }
        catch (Exception ex)
        {
            _store.Notice = ex.Message;
        }
    }

    private void OnAddServerClick(object sender, RoutedEventArgs e) => OpenServerEditor(null);
    private void OnSettingsClick(object sender, RoutedEventArgs e) => SwitchSection("设置");

    private void OpenServerEditor(NodeConfiguration? existing)
    {
        var dlg = new ServerEditorWindow(_store, existing) { Owner = this };
        if (dlg.ShowDialog() == true && dlg.SavedServer is { } saved)
        {
            if (existing is null)
            {
                _selectedServerId = saved.Id;
                _section = "初始化";
                TearDownActiveView(preserveTools: false);
            }
            RenderAll();
            if (dlg.ShouldPreflight) _ = _store.RefreshAsync(saved);
        }
    }

    private void OpenMetadataEditor(NodeConfiguration server)
    {
        var dlg = new ServerMetadataWindow(_store, server) { Owner = this };
        dlg.ShowDialog();
    }

    private void ConfirmRemoveServer(NodeConfiguration server)
    {
        var res = MessageBox.Show(
            this,
            L10n.Text("仅移除本机记录和保存的 SSH 密码，不删除远端资源。"),
            L10n.Format("移除 %@", server.Name),
            MessageBoxButton.OKCancel,
            MessageBoxImage.Warning);
        if (res != MessageBoxResult.OK) return;

        try
        {
            _store.Remove(server.Id);
            _selectedServerId = _store.Servers.FirstOrDefault()?.Id;
            TearDownActiveView(preserveTools: false);
            RenderAll();
        }
        catch (Exception ex)
        {
            _store.Notice = ex.Message;
        }
    }
}
