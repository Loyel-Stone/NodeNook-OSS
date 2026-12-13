using System.Windows;
using System.Windows.Controls;
using NodeNook.App.Controls;
using NodeNook.App.Dialogs;
using NodeNook.Core.Applications;
using NodeNook.Core.Localization;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;
using NodeNook.Core.Network;
using NodeNook.Core.Store;

namespace NodeNook.App.Views;

public sealed class ApplicationsView : UserControl
{
    private readonly NodeStore _store;
    private readonly NodeConfiguration _server;
    private readonly Action<MaintenanceAction, MaintenanceOptions, IReadOnlyList<string>> _requestAction;

    private WorkspaceApplicationCatalog? _catalog;
    private string? _chosen;
    private PublicServerSnapshot? _details;
    private List<WorkspaceBookmark> _records = [];
    private bool _reading;
    private string? _issue;

    // 3X-UI transient panel status read state (never persists token)
    private Guid? _panelId;
    private WorkspacePanelStatus? _panelStatus;
    private string? _panelIssue;
    private bool _panelBusy;

    public ApplicationsView(
        NodeStore store,
        NodeConfiguration server,
        Action<MaintenanceAction, MaintenanceOptions, IReadOnlyList<string>> requestAction)
    {
        _store = store;
        _server = server;
        _requestAction = requestAction;
        LoadRecords();
        if (_chosen is null) _chosen = CombinedUnits.FirstOrDefault() ?? (Warp is not null ? "warp-client" : null);
        Render();

        if (_store.EvidenceLabel is not null)
        {
            _ = RefreshCatalogAsync();
        }
    }

    public void RefreshView() => Render();

    private IReadOnlyList<WorkspaceBookmark> PanelBookmarks => _records.Where(r => r.Kind == WorkspaceBookmarkKind.Panel).ToList();
    private IReadOnlyList<WorkspaceBookmark> ServiceBookmarks => _records.Where(r => r.Kind == WorkspaceBookmarkKind.Service).ToList();
    private WarpReadOnlyStatus? Warp =>
        _store.NetworkInventories.TryGetValue(_server.Id, out var inv) && inv.Warp.Installation != "unknown" ? inv.Warp : null;

    private List<string> CombinedUnits
    {
        get
        {
            var saved = ServiceBookmarks.Select(b => b.Value).ToList();
            var known = (_catalog?.Units.Select(u => u.Unit) ?? [])
                .Where(u => !saved.Contains(u) && (u != "warp-svc.service" || Warp is null));
            return [.. saved, .. known];
        }
    }

    private void LoadRecords()
    {
        try
        {
            _records = [.. _store.LoadWorkspaceBookmarks(_server)];
        }
        catch (Exception ex)
        {
            _issue = ex.Message;
        }
    }

    private void Render()
    {
        var root = new StackPanel { Orientation = Orientation.Vertical };

        // Header bar
        var bar = new Grid { Margin = new Thickness(0, 0, 0, 12) };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        bar.Children.Add(NookUi.SectionHeading(L10n.Text("已有应用")));

        var actions = new StackPanel { Orientation = Orientation.Horizontal };
        if (_reading)
        {
            actions.Children.Add(new TextBlock
            {
                Text = L10n.Text("正在读取…"),
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 8, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        var refreshBtn = new Button
        {
            Content = "↻  " + L10n.Text("刷新应用列表"),
            IsEnabled = !_reading && !_store.Busy,
            Margin = new Thickness(0, 0, 6, 0)
        };
        refreshBtn.Click += async (_, _) => await RefreshCatalogAsync();

        var addBtn = new Button { Content = "+  " + L10n.Text("添加已有应用…") };
        addBtn.Click += (_, _) => OpenBookmarkEditor(existing: null, initialService: null);

        actions.Children.Add(refreshBtn);
        actions.Children.Add(addBtn);
        Grid.SetColumn(actions, 1);
        bar.Children.Add(actions);
        root.Children.Add(bar);

        if (!string.IsNullOrEmpty(_issue))
        {
            var err = NookUi.SelectableText(_issue, 12, foregroundKey: "SecondaryTextBrush");
            err.Margin = new Thickness(0, 0, 0, 8);
            root.Children.Add(err);
        }

        if (_catalog is not null && (!_catalog.LoadedInventoryAvailable || !_catalog.InstalledInventoryAvailable || _catalog.Truncated))
        {
            root.Children.Add(new TextBlock
            {
                Text = L10n.Text("系统只返回了部分服务。你也可以按单元名称添加已有应用。"),
                FontSize = 11,
                Margin = new Thickness(0, 0, 0, 8)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        var units = CombinedUnits;
        if (units.Count == 0 && Warp is null)
        {
            root.Children.Add(new TextBlock
            {
                Text = L10n.Text(_catalog is null ? "读取当前服务器的 systemd 服务，或按名称添加已部署的应用。" : "目前没有读取到可列出的服务。"),
                Margin = new Thickness(0, 14, 0, 14)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            Content = root;
            return;
        }

        // Split master-detail
        var split = new Grid();
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(200) });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var listBox = new ListBox
        {
            Height = 360,
            BorderThickness = new Thickness(0),
            Background = System.Windows.Media.Brushes.Transparent
        };
        if (Warp is { } w)
        {
            var wItem = BuildUnitListItem("WARP", new WorkspaceServiceDetails(w.ServiceState).Active, "warp-client");
            listBox.Items.Add(wItem);
            if (_chosen == "warp-client") listBox.SelectedItem = wItem;
        }
        foreach (var u in units)
        {
            var activeState = _catalog?.Units.FirstOrDefault(x => x.Unit == u)?.Active;
            var item = BuildUnitListItem(DisplayNameFor(u), activeState, u);
            listBox.Items.Add(item);
            if (_chosen == u) listBox.SelectedItem = item;
        }
        listBox.SelectionChanged += async (_, _) =>
        {
            if ((listBox.SelectedItem as ListBoxItem)?.Tag is string picked && picked != _chosen)
            {
                _chosen = picked;
                _details = null;
                _panelStatus = null;
                _panelIssue = null;
                Render();
                if (_chosen != "warp-client") await RefreshDetailsAsync(_chosen, automatic: true);
            }
        };
        Grid.SetColumn(listBox, 0);
        split.Children.Add(listBox);

        var sep = new Border { Width = 1, Height = 360 }.WithDynamicBrush(Border.BackgroundProperty, "TrackBrush");
        Grid.SetColumn(sep, 1);
        split.Children.Add(sep);

        UIElement detailPane;
        if (_chosen == "warp-client" && Warp is { } warp) detailPane = BuildWarpDetail(warp);
        else if (_chosen is not null) detailPane = BuildServiceDetail(_chosen);
        else detailPane = new TextBlock { Text = L10n.Text("选择应用以查看状态和日志。") }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
        Grid.SetColumn(detailPane, 3);
        split.Children.Add(detailPane);

        root.Children.Add(split);
        Content = root;
    }

    private ListBoxItem BuildUnitListItem(string title, string? state, string tag)
    {
        var sp = new StackPanel { Margin = new Thickness(4, 3, 4, 3) };
        sp.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.Medium, TextTrimming = TextTrimming.CharacterEllipsis });
        sp.Children.Add(new TextBlock { Text = StateTitle(state), FontSize = 11 }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        return new ListBoxItem { Content = sp, Tag = tag };
    }

    private UIElement BuildWarpDetail(WarpReadOnlyStatus warp)
    {
        var panel = new StackPanel();
        panel.Children.Add(new TextBlock { Text = L10n.Text("官方 WARP 客户端 · 只读"), FontSize = 16, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 8) });
        panel.Children.Add(NookUi.Divider(6));
        if (!string.IsNullOrEmpty(warp.Version)) panel.Children.Add(NookUi.FactRow(L10n.Text("版本"), warp.Version));
        panel.Children.Add(NookUi.FactRow(L10n.Text("服务状态"), StateTitle(new WorkspaceServiceDetails(warp.ServiceState).Active)));
        panel.Children.Add(NookUi.FactRow(L10n.Text("客户端报告"), StateTitle(warp.ClientState)));
        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("连接状态无法证明实际流量出口。客户端类型未验证。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 8, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        return panel;
    }

    private UIElement BuildServiceDetail(string unit)
    {
        var facts = new WorkspaceServiceDetails(_details?.ServiceStatus);
        _store.NetworkInventories.TryGetValue(_server.Id, out var inv);
        var listeners = facts.ListenersIn(inv);
        var record = ServiceBookmarks.FirstOrDefault(b => b.Value == unit);
        var catalogUnit = _catalog?.Units.FirstOrDefault(u => u.Unit == unit);

        var panel = new StackPanel();
        var top = new Grid { Margin = new Thickness(0, 0, 0, 6) };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(NookUi.SelectableText(DisplayNameFor(unit), 16));
        var refreshBtn = new Button
        {
            Content = "↻",
            ToolTip = L10n.Text("刷新服务详情"),
            IsEnabled = !_store.Busy && !_reading,
            Padding = new Thickness(8, 4, 8, 4)
        };
        refreshBtn.Click += async (_, _) => await RefreshDetailsAsync(unit);
        Grid.SetColumn(refreshBtn, 1);
        top.Children.Add(refreshBtn);
        panel.Children.Add(top);

        if (record is not null && !string.IsNullOrEmpty(record.Notes))
            panel.Children.Add(new TextBlock { Text = record.Notes, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 4) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        if (!string.IsNullOrEmpty(catalogUnit?.Description))
            panel.Children.Add(new TextBlock { Text = catalogUnit.Description, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        panel.Children.Add(NookUi.Divider(6));
        panel.Children.Add(NookUi.FactRow(L10n.Text("服务名称"), unit, mono: true));
        panel.Children.Add(NookUi.FactRow(L10n.Text("运行状态"),
            facts.Load == "not-found" ? L10n.Text("未找到服务") : StateTitle(facts.Active ?? catalogUnit?.Active)));
        panel.Children.Add(NookUi.FactRow(L10n.Text("开机启动"), BootTitle(facts.Boot ?? catalogUnit?.Installation)));
        if (!string.IsNullOrEmpty(facts.Version)) panel.Children.Add(NookUi.FactRow(L10n.Text("软件包版本"), facts.Version));
        if (facts.ProcessId is { } pid) panel.Children.Add(NookUi.FactRow(L10n.Text("主进程"), pid.ToString()));
        if (facts.MemoryBytes is { } mem) panel.Children.Add(NookUi.FactRow(L10n.Text("服务内存"), L10n.FormatBytesBinary(mem)));
        if (facts.CpuNanoseconds is { } cpuNs) panel.Children.Add(NookUi.FactRow(L10n.Text("累计 CPU 时间"), $"{cpuNs / 1_000_000_000.0:F1} s"));

        if (!string.IsNullOrEmpty(_details?.ServiceStatus))
            panel.Children.Add(NookUi.Disclosure(L10n.Text("技术详情"), NookUi.SelectableText(_details.ServiceStatus, 11, mono: true)));

        if (listeners.Count > 0)
        {
            panel.Children.Add(NookUi.FactRow(L10n.Text("主进程监听"),
                string.Join("\n", listeners.Select(l => $"{l.Transport} {l.LocalAddress}")), mono: true));
        }
        else if (_details is not null)
        {
            panel.Children.Add(new TextBlock
            {
                Text = L10n.Text("未确认主进程的监听端口。详情可在「网络」查看。"),
                FontSize = 11,
                Margin = new Thickness(0, 4, 0, 4)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        if (_details?.Docker is { } docker) panel.Children.Add(BuildDockerSection(docker));
        if (_details?.Certbot is { } certbot) panel.Children.Add(BuildCertbotSection(certbot));

        if (unit != "x-ui.service" && !string.IsNullOrEmpty(_details?.ServiceLogs))
            panel.Children.Add(NookUi.Disclosure(L10n.Text("最近日志"), NookUi.SelectableText(_details.ServiceLogs, 11, mono: true)));

        if (facts.Load == "loaded")
        {
            var actionRow = new Grid { Margin = new Thickness(0, 10, 0, 6), IsEnabled = !_store.Busy };
            actionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            actionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            if (unit is not ("x-ui.service" or "warp-svc.service" or "fail2ban.service"))
            {
                var svcBtns = new StackPanel { Orientation = Orientation.Horizontal };
                var startBtn = new Button { Content = L10n.Text("启动…"), Margin = new Thickness(0, 0, 6, 0) };
                startBtn.Click += (_, _) => AskService(MaintenanceAction.ServiceStart, unit);
                var stopBtn = new Button { Content = L10n.Text("停止…"), Margin = new Thickness(0, 0, 6, 0) };
                stopBtn.Click += (_, _) => AskService(MaintenanceAction.ServiceStop, unit);
                var restartBtn = new Button { Content = L10n.Text("重启…") };
                restartBtn.Click += (_, _) => AskService(MaintenanceAction.ServiceRestart, unit);
                svcBtns.Children.Add(startBtn);
                svcBtns.Children.Add(stopBtn);
                svcBtns.Children.Add(restartBtn);
                actionRow.Children.Add(svcBtns);
            }

            var bmBtns = new StackPanel { Orientation = Orientation.Horizontal };
            if (record is not null)
            {
                var editBtn = new Button { Content = L10n.Text("编辑"), Margin = new Thickness(0, 0, 6, 0) };
                editBtn.Click += (_, _) => OpenBookmarkEditor(record, null);
                var delBtn = new Button { Content = L10n.Text("取消收藏") };
                delBtn.Click += (_, _) => RemoveBookmark(record);
                bmBtns.Children.Add(editBtn);
                bmBtns.Children.Add(delBtn);
            }
            else
            {
                var favBtn = new Button { Content = L10n.Text("收藏…") };
                favBtn.Click += (_, _) => OpenBookmarkEditor(null, unit);
                bmBtns.Children.Add(favBtn);
            }
            Grid.SetColumn(bmBtns, 1);
            actionRow.Children.Add(bmBtns);
            panel.Children.Add(actionRow);
        }

        if (unit == "x-ui.service" && facts.Load == "loaded")
        {
            panel.Children.Add(Build3XuiSection());
        }
        else if (record?.PanelId is { } linkedPanelId && PanelBookmarks.FirstOrDefault(p => p.Id == linkedPanelId) is { } linkedPanel)
        {
            var openBtn = new Button
            {
                Content = "↗  " + L10n.Text("打开管理面板"),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 6, 0, 0)
            };
            openBtn.Click += (_, _) =>
            {
                try { NookUi.OpenExternalUrl(linkedPanel.GetPanelUri().AbsoluteUri); }
                catch (Exception ex) { _issue = ex.Message; Render(); }
            };
            panel.Children.Add(openBtn);
        }

        return panel;
    }

    private static UIElement BuildDockerSection(WorkspaceDockerSnapshot docker)
    {
        var body = new StackPanel();
        body.Children.Add(NookUi.FactRow(L10n.Text("容器清单"), ReadStateTitle(docker.Access)));
        if (docker.Access == WorkspaceReadState.Available && docker.Containers.Count == 0)
            body.Children.Add(new TextBlock { Text = L10n.Text("此守护进程未返回容器。"), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        if (docker.ResourceAccess is { } ra && ra != WorkspaceReadState.Available)
            body.Children.Add(NookUi.FactRow(L10n.Text("资源统计"), ReadStateTitle(ra)));

        foreach (var c in docker.Containers)
        {
            var title = c.Portainer ? $"Portainer · {c.Name}" : c.Name;
            body.Children.Add(NookUi.FactRow(title, ContainerStateTitle(c.State)));
            if (c.Cpu is not null || c.Memory is not null)
                body.Children.Add(NookUi.FactRow(L10n.Text("CPU / 内存"), $"{c.Cpu ?? "—"} · {c.Memory ?? "—"}"));
        }
        if (docker.Truncated)
            body.Children.Add(new TextBlock { Text = L10n.Text("仅显示返回的前 40 项。"), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        return NookUi.Disclosure(L10n.Text("Docker 容器 · 只读"), body);
    }

    private static UIElement BuildCertbotSection(WorkspaceCertbotSnapshot certbot)
    {
        var body = new StackPanel();
        body.Children.Add(NookUi.FactRow(L10n.Text("证书元数据"), ReadStateTitle(certbot.Access)));
        foreach (var cert in certbot.Certificates)
            body.Children.Add(NookUi.FactRow(cert.Name, L10n.Format("%@ 到期", cert.Expires)));
        foreach (var t in certbot.Timers)
        {
            body.Children.Add(NookUi.FactRow(t.Id, $"{StateTitle(t.Active)} · {BootTitle(t.Installation)}"));
            if (!string.IsNullOrEmpty(t.Next) && t.Next != "n/a")
                body.Children.Add(NookUi.FactRow(L10n.Text("下次计划触发"), t.Next));
        }
        if (certbot.TimerAccess != WorkspaceReadState.Available)
            body.Children.Add(NookUi.FactRow(L10n.Text("续期定时器"), ReadStateTitle(certbot.TimerAccess)));
        else if (certbot.Timers.Count == 0)
            body.Children.Add(new TextBlock { Text = L10n.Text("未观察到支持的续期定时器，其他调度方式未知。"), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        if (certbot.Truncated)
            body.Children.Add(new TextBlock { Text = L10n.Text("仅显示返回的前 40 项。"), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        return NookUi.Disclosure(L10n.Text("Certbot 证书与续期 · 只读"), body);
    }

    private UIElement Build3XuiSection()
    {
        var body = new StackPanel();
        body.Children.Add(new TextBlock
        {
            Text = L10n.Text("如该服务是已部署的 3X-UI，可用已有 HTTPS 面板和 Monitor 令牌读取版本与状态。令牌仅用于本次请求。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 8)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var panels = PanelBookmarks;
        if (panels.Count == 0)
        {
            body.Children.Add(new TextBlock { Text = L10n.Text("请先在「工具」保存已有面板地址。"), FontSize = 12 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        else
        {
            var combo = new ComboBox { Width = 300, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 8) };
            combo.Items.Add(new ComboBoxItem { Content = L10n.Text("选择面板"), Tag = null });
            foreach (var p in panels) combo.Items.Add(new ComboBoxItem { Content = p.Name, Tag = p.Id });
            combo.SelectedIndex = 0;
            if (_panelId is { } sel)
            {
                foreach (ComboBoxItem item in combo.Items)
                    if (item.Tag is Guid g && g == sel) { combo.SelectedItem = item; break; }
            }
            combo.SelectionChanged += (_, _) =>
            {
                _panelId = (combo.SelectedItem as ComboBoxItem)?.Tag as Guid?;
                _panelStatus = null;
                _panelIssue = null;
                Render();
            };
            body.Children.Add(combo);

            if (panels.FirstOrDefault(p => p.Id == _panelId) is { } selectedPanel)
            {
                var tokenBox = new PasswordBox { Width = 300, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 8) };
                body.Children.Add(tokenBox);

                var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8) };
                var readBtn = new Button
                {
                    Content = L10n.Text("读取面板状态"),
                    IsEnabled = _store.EvidenceLabel is null && !_panelBusy,
                    Margin = new Thickness(0, 0, 8, 0)
                };
                readBtn.Click += async (_, _) =>
                {
                    var tempToken = tokenBox.Password;
                    tokenBox.Password = string.Empty;
                    _panelBusy = true;
                    _panelStatus = null;
                    _panelIssue = null;
                    Render();
                    try
                    {
                        _panelStatus = await WorkspacePanelStatus.ReadAsync(selectedPanel, tempToken);
                    }
                    catch (Exception ex)
                    {
                        _panelIssue = ex.Message;
                    }
                    finally
                    {
                        _panelBusy = false;
                        Render();
                    }
                };
                var openBtn = new Button
                {
                    Content = "↗  " + L10n.Text("在浏览器打开"),
                    IsEnabled = _store.EvidenceLabel is null
                };
                openBtn.Click += (_, _) =>
                {
                    try { NookUi.OpenExternalUrl(selectedPanel.GetPanelUri().AbsoluteUri); } catch { }
                };
                row.Children.Add(readBtn);
                row.Children.Add(openBtn);
                body.Children.Add(row);
            }
        }

        if (_panelStatus is { } st)
        {
            if (st.PanelVersion is not null) body.Children.Add(NookUi.FactRow(L10n.Text("面板版本"), st.PanelVersion));
            if (st.CoreVersion is not null) body.Children.Add(NookUi.FactRow(L10n.Text("核心版本"), st.CoreVersion));
            var cls = st.CoreReportedError ? "核心报告故障"
                : st.CoreState == "running" ? "运行中"
                : st.CoreState is "stop" or "stopped" ? "未运行" : "未知";
            body.Children.Add(NookUi.FactRow(L10n.Text("核心状态"), L10n.Text(cls)));
            if (st.ServerBytesSent is { } sent && st.ServerBytesReceived is { } recv)
            {
                body.Children.Add(NookUi.FactRow(L10n.Text("服务器累计发送"), L10n.FormatBytesDecimal(sent)));
                body.Children.Add(NookUi.FactRow(L10n.Text("服务器累计接收"), L10n.FormatBytesDecimal(recv)));
            }
            body.Children.Add(new TextBlock
            {
                Text = L10n.Text("此监控接口不提供连接配置、身份数量或每连接流量。"),
                FontSize = 11,
                Margin = new Thickness(0, 4, 0, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        if (!string.IsNullOrEmpty(_panelIssue))
            body.Children.Add(NookUi.SelectableText(_panelIssue, 12, foregroundKey: "SecondaryTextBrush"));

        return NookUi.Disclosure(L10n.Text("3X-UI 状态"), body);
    }

    private void OpenBookmarkEditor(WorkspaceBookmark? existing, string? initialService)
    {
        var dlg = new BookmarkEditorWindow(WorkspaceBookmarkKind.Service, _server, existing, initialService, PanelBookmarks)
        {
            Owner = Window.GetWindow(this)
        };
        if (dlg.ShowDialog() == true && dlg.SavedBookmark is { } saved)
        {
            try
            {
                var next = _store.LoadWorkspaceBookmarks(_server).ToList();
                var idx = next.FindIndex(x => x.Id == saved.Id);
                if (idx >= 0) next[idx] = saved;
                else if (!next.Any(x => x.Kind == WorkspaceBookmarkKind.Service && x.Value == saved.Value)) next.Add(saved);
                _store.SaveWorkspaceBookmarks(next, _server);
                _records = next;
                _chosen = saved.Value;
                Render();
                _ = RefreshDetailsAsync(saved.Value, automatic: true);
            }
            catch (Exception ex)
            {
                _issue = ex.Message;
                Render();
            }
        }
    }

    private void RemoveBookmark(WorkspaceBookmark record)
    {
        try
        {
            var next = _store.LoadWorkspaceBookmarks(_server).Where(x => x.Id != record.Id).ToList();
            _store.SaveWorkspaceBookmarks(next, _server);
            _records = next;
            Render();
        }
        catch (Exception ex)
        {
            _issue = ex.Message;
            Render();
        }
    }

    private void AskService(MaintenanceAction action, string unit) =>
        _requestAction(action, new MaintenanceOptions { SshPort = _server.SshPort, ServiceUnit = unit }, [action.Title(), unit]);

    private async Task RefreshCatalogAsync()
    {
        _reading = true;
        _issue = null;
        Render();
        try
        {
            _catalog = await _store.ReadWorkspaceApplicationsAsync(_server);
            var units = CombinedUnits;
            if (_chosen is null || (_chosen != "warp-client" && !units.Contains(_chosen)))
                _chosen = units.FirstOrDefault() ?? (Warp is not null ? "warp-client" : null);
        }
        catch (Exception ex)
        {
            _issue = ex.Message;
        }
        finally
        {
            _reading = false;
            Render();
        }
        if (_chosen is not null && _chosen != "warp-client")
            await RefreshDetailsAsync(_chosen, automatic: true);
    }

    private async Task RefreshDetailsAsync(string unit, bool automatic = false)
    {
        _store.UpdatedAt.TryGetValue(_server.Id, out var prev);
        await _store.RefreshAsync(_server, new MaintenanceOptions { SshPort = _server.SshPort, ServiceUnit = unit }, automatic);
        if (_chosen == unit && _store.Snapshots.TryGetValue(_server.Id, out var snap))
        {
            _store.UpdatedAt.TryGetValue(_server.Id, out var next);
            if (next != prev || _details is null)
            {
                _details = snap;
                Render();
            }
        }
    }

    private string DisplayNameFor(string unit) =>
        ServiceBookmarks.FirstOrDefault(b => b.Value == unit)?.Name
        ?? _catalog?.Units.FirstOrDefault(u => u.Unit == unit)?.ProductName
        ?? (unit.EndsWith(".service", StringComparison.Ordinal) ? unit[..^".service".Length] : unit);

    private static string StateTitle(string? raw) => raw switch
    {
        "active" => L10n.Text("运行中"),
        "inactive" => L10n.Text("未运行"),
        "failed" => L10n.Text("运行失败"),
        "connected" => L10n.Text("已连接"),
        "disconnected" => L10n.Text("已断开"),
        "activating" => L10n.Text("正在启动"),
        "deactivating" => L10n.Text("正在停止"),
        "connecting" => L10n.Text("正在连接…"),
        "disconnecting" => L10n.Text("正在断开"),
        _ => L10n.Text("未知")
    };

    private static string BootTitle(string? raw) => raw switch
    {
        "enabled" => L10n.Text("已启用"),
        "disabled" => L10n.Text("已停用"),
        "enabled-runtime" => L10n.Text("本次启动期间启用"),
        "static" or "indirect" => L10n.Text("由其他单元触发"),
        "masked" or "masked-runtime" => L10n.Text("禁止启动"),
        _ => L10n.Text("未知")
    };

    private static string ReadStateTitle(WorkspaceReadState state) => state switch
    {
        WorkspaceReadState.Available => L10n.Text("可读取"),
        WorkspaceReadState.PermissionDenied => L10n.Text("权限不足"),
        WorkspaceReadState.Unavailable => L10n.Text("不可用"),
        _ => L10n.Text("未知")
    };

    private static string ContainerStateTitle(string state) => state switch
    {
        "running" => L10n.Text("运行中"),
        "exited" or "dead" => L10n.Text("未运行"),
        "created" => L10n.Text("已创建"),
        "paused" => L10n.Text("已暂停"),
        "restarting" => L10n.Text("正在重启"),
        "removing" => L10n.Text("正在移除"),
        _ => L10n.Text("未知")
    };
}
