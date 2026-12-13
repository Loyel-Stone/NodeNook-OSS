using System.Windows;
using System.Windows.Controls;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;
using NodeNook.Core.Maintenance;
using NodeNook.Core.Models;
using NodeNook.Core.Store;

namespace NodeNook.App.Views;

public sealed class SystemManagementView : UserControl
{
    private readonly NodeStore _store;
    private readonly NodeConfiguration _server;
    private readonly bool _isSetup;
    private readonly Action<MaintenanceAction, MaintenanceOptions, IReadOnlyList<string>> _confirm;

    private bool _bbr;
    private bool _swap;
    private int _swapMiB = 1024;
    private string _timezone = string.Empty;
    private bool _ntp;
    private bool _protection;
    private bool _firewallSsh;
    private string _unit = string.Empty;
    private DateTimeOffset? _initializedFromSnapshot;

    public SystemManagementView(
        NodeStore store,
        NodeConfiguration server,
        bool isSetup,
        Action<MaintenanceAction, MaintenanceOptions, IReadOnlyList<string>> confirm)
    {
        _store = store;
        _server = server;
        _isSetup = isSetup;
        _confirm = confirm;
        SyncRecommendations();
        Render();
    }

    public void RefreshView()
    {
        SyncRecommendations();
        Render();
    }

    private PublicServerSnapshot? Snapshot =>
        _store.Snapshots.TryGetValue(_server.Id, out var s) ? s : null;

    private MaintenanceOptions CurrentOptions => new()
    {
        PersistentBBR = _bbr,
        SwapMiB = _swap ? _swapMiB : 0,
        Timezone = _timezone,
        EnableNTP = _ntp,
        InstallFail2ban = _protection,
        AllowSSHFirewall = _firewallSsh,
        SshPort = _server.SshPort,
        ServiceUnit = _unit
    };

    private void SyncRecommendations()
    {
        if (Snapshot is not { } s) return;
        _store.UpdatedAt.TryGetValue(_server.Id, out var updated);
        if (_initializedFromSnapshot == updated) return;
        _initializedFromSnapshot = updated;

        var running = s.Congestion == "bbr" && s.DefaultQueue == "fq" && (s.BbrQueueReady ?? s.InterfaceQueue == "fq");
        var persistent = s.BbrPersistence?.Contains("unit enabled=enabled", StringComparison.Ordinal) == true;
        _bbr = !(running && persistent) && s.BbrPreflightError is null;
        _swap = s.SwapBytes == 0 && s.MemoryTotalBytes <= 4_294_967_296L && s.DiskAvailableBytes > 3_221_225_472L;
        _timezone = string.Empty;
        _ntp = s.NtpSynchronized == false;
        _protection = (s.Os.Contains("ubuntu", StringComparison.OrdinalIgnoreCase) || s.Os.Contains("debian", StringComparison.OrdinalIgnoreCase))
            && !s.Fail2ban.Contains("SSH jail: Status for the jail: sshd", StringComparison.Ordinal);
        _firewallSsh = false;
    }

    private void Render()
    {
        var root = new StackPanel { Orientation = Orientation.Vertical };

        if (Snapshot is not { } state)
        {
            root.Children.Add(new TextBlock
            {
                Text = L10n.Text("先点击“读取系统状态”完成环境预检。"),
                Margin = new Thickness(0, 12, 0, 12)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            Content = root;
            return;
        }

        if (!string.IsNullOrEmpty(state.ConfigurationWarnings))
        {
            root.Children.Add(WarningLine(L10n.Text("无法读取服务器的服务列表。")));
        }
        if (!string.IsNullOrEmpty(state.BbrPreflightError))
        {
            root.Children.Add(WarningLine(PublicMaintenanceException.MessageFor(state.BbrPreflightError)));
        }

        if (_isSetup)
        {
            root.Children.Add(NookUi.ResponsiveColumns(BuildInitialization(state), BuildPreflightSummary(state), 320));
        }
        else
        {
            root.Children.Add(BuildDailyMaintenance(state));
        }

        root.Children.Add(NookUi.Divider(14));

        if (_store.Results.TryGetValue(_server.Id, out var steps) && steps.Count > 0)
        {
            root.Children.Add(BuildResults(steps));
            root.Children.Add(NookUi.Divider(12));
        }

        root.Children.Add(BuildEnvironmentDetails(state));
        Content = root;
    }

    private UIElement BuildInitialization(PublicServerSnapshot s)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("初始化范围")));

        var bbrCheck = new CheckBox
        {
            Content = L10n.Text("启用 BBR / fq，并配置重启后生效"),
            IsChecked = _bbr,
            IsEnabled = s.BbrPreflightError is null,
            Margin = new Thickness(0, 12, 0, 8)
        };
        bbrCheck.Checked += (_, _) => { _bbr = true; Render(); };
        bbrCheck.Unchecked += (_, _) => { _bbr = false; Render(); };
        panel.Children.Add(bbrCheck);

        var swapCheck = new CheckBox
        {
            Content = L10n.Text("无 Swap 时创建并持久启用"),
            IsChecked = _swap,
            Margin = new Thickness(0, 0, 0, 8)
        };
        swapCheck.Checked += (_, _) => { _swap = true; Render(); };
        swapCheck.Unchecked += (_, _) => { _swap = false; Render(); };
        panel.Children.Add(swapCheck);

        if (_swap)
        {
            panel.Children.Add(BuildSwapPicker(margin: new Thickness(20, 0, 0, 10)));
        }

        panel.Children.Add(NookUi.Divider(8));

        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("系统时区（留空保留）"),
            FontSize = 12,
            Margin = new Thickness(0, 4, 0, 4)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var tzBox = new TextBox
        {
            Text = _timezone,
            Width = 220,
            HorizontalAlignment = HorizontalAlignment.Left,
            Tag = L10n.Text("例如 Asia/Shanghai"),
            ToolTip = L10n.Text("例如 Asia/Shanghai"),
            Margin = new Thickness(0, 0, 0, 10)
        };
        tzBox.TextChanged += (_, _) => _timezone = tzBox.Text.Trim();
        panel.Children.Add(tzBox);

        var ntpCheck = new CheckBox
        {
            Content = L10n.Text("启用时间同步（保留已运行的时间服务）"),
            IsChecked = _ntp,
            Margin = new Thickness(0, 0, 0, 8)
        };
        ntpCheck.Checked += (_, _) => { _ntp = true; Render(); };
        ntpCheck.Unchecked += (_, _) => { _ntp = false; Render(); };
        panel.Children.Add(ntpCheck);

        var f2bCheck = new CheckBox
        {
            Content = L10n.Text("安装或检查 Fail2ban SSH 防护"),
            IsChecked = _protection,
            Margin = new Thickness(0, 0, 0, 8)
        };
        f2bCheck.Checked += (_, _) => { _protection = true; Render(); };
        f2bCheck.Unchecked += (_, _) => { _protection = false; Render(); };
        panel.Children.Add(f2bCheck);

        var fwCheck = new CheckBox
        {
            Content = L10n.Text("在已启用的 UFW 中保留当前 SSH 端口"),
            IsChecked = _firewallSsh,
            Margin = new Thickness(0, 0, 0, 10)
        };
        fwCheck.Checked += (_, _) => { _firewallSsh = true; Render(); };
        fwCheck.Unchecked += (_, _) => { _firewallSsh = false; Render(); };
        panel.Children.Add(fwCheck);

        panel.Children.Add(NookUi.Divider(6));
        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("不更改 SSH 登录策略，不启用或重置防火墙，不自动升级系统或重启。"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 12)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var hasAny = _bbr || _swap || !string.IsNullOrEmpty(_timezone) || _ntp || _protection || _firewallSsh;
        var runBtn = new Button
        {
            Content = L10n.Text("核对范围并初始化…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = !_store.Busy && _store.HasFreshPreflight(_server) && hasAny,
            Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style
        };
        runBtn.Click += (_, _) => _confirm(MaintenanceAction.Initialize, CurrentOptions, BuildSetupSummary());
        panel.Children.Add(runBtn);

        return panel;
    }

    private UIElement BuildPreflightSummary(PublicServerSnapshot s)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("当前环境")));
        panel.Children.Add(new TextBlock { Text = s.Os, FontWeight = FontWeights.Medium, Margin = new Thickness(0, 10, 0, 6), TextWrapping = TextWrapping.Wrap });
        panel.Children.Add(NookUi.Divider(6));
        panel.Children.Add(NookUi.FactRow(L10n.Text("BBR / 默认队列 / 当前队列"), $"{s.Congestion} / {s.DefaultQueue} / {s.InterfaceQueue}"));
        panel.Children.Add(NookUi.FactRow(L10n.Text("Swap 容量"), L10n.FormatBytesBinary(s.SwapBytes)));
        panel.Children.Add(NookUi.FactRow(L10n.Text("当前时区"), s.Timezone));
        panel.Children.Add(NookUi.FactRow(L10n.Text("NTP 实际同步"),
            s.NtpSynchronized.HasValue ? L10n.Text(s.NtpSynchronized.Value ? "已同步" : "尚未同步") : L10n.Text("未知")));
        panel.Children.Add(NookUi.Divider(6));
        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("按当前环境建议选项。已有合理配置保持原样；冲突或未知配置会停止对应操作。"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        return panel;
    }

    private UIElement BuildDailyMaintenance(PublicServerSnapshot s)
    {
        var left = new StackPanel { IsEnabled = !_store.Busy };
        left.Children.Add(BuildSystemConfiguration(s));
        left.Children.Add(NookUi.Divider(14));
        left.Children.Add(BuildUpdates(s));

        var right = new StackPanel { IsEnabled = !_store.Busy };
        right.Children.Add(BuildSshProtection(s));
        right.Children.Add(NookUi.Divider(14));
        right.Children.Add(BuildServices(s));

        return NookUi.ResponsiveColumns(left, right);
    }

    private UIElement BuildSystemConfiguration(PublicServerSnapshot s)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("系统配置")));

        var bbrBtn = new Button
        {
            Content = L10n.Text("持久启用 BBR / fq…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = s.BbrPreflightError is null,
            Margin = new Thickness(0, 10, 0, 8)
        };
        bbrBtn.Click += (_, _) => Ask(MaintenanceAction.PersistBBR);
        panel.Children.Add(bbrBtn);

        var swapRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 8) };
        swapRow.Children.Add(new TextBlock
        {
            Text = "Swap",
            FontSize = 13,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 8, 0)
        });
        swapRow.Children.Add(BuildSwapPicker(new Thickness(0, 0, 8, 0)));
        var swapBtn = new Button { Content = L10n.Text("无 Swap 时创建…") };
        swapBtn.Click += (_, _) => Ask(MaintenanceAction.ConfigureSwap, CurrentOptions with { SwapMiB = _swapMiB });
        swapRow.Children.Add(swapBtn);
        panel.Children.Add(swapRow);

        var tzRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8) };
        var tzBox = new TextBox
        {
            Text = _timezone,
            Width = 195,
            Margin = new Thickness(0, 0, 8, 0),
            Tag = L10n.Text("时区，例如 Asia/Shanghai"),
            ToolTip = L10n.Text("时区，例如 Asia/Shanghai")
        };
        var tzBtn = new Button { Content = L10n.Text("设置时区…"), IsEnabled = !string.IsNullOrEmpty(_timezone) };
        tzBox.TextChanged += (_, _) => { _timezone = tzBox.Text.Trim(); tzBtn.IsEnabled = !string.IsNullOrEmpty(_timezone); };
        tzBtn.Click += (_, _) => Ask(MaintenanceAction.SetTimezone, CurrentOptions with { Timezone = _timezone });
        tzRow.Children.Add(tzBox);
        tzRow.Children.Add(tzBtn);
        panel.Children.Add(tzRow);

        var ntpBtn = new Button { Content = L10n.Text("检查并启用时间同步…"), HorizontalAlignment = HorizontalAlignment.Left };
        ntpBtn.Click += (_, _) => Ask(MaintenanceAction.EnableTimeSync);
        panel.Children.Add(ntpBtn);

        return panel;
    }

    private UIElement BuildSshProtection(PublicServerSnapshot s)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("SSH 防护与防火墙")));

        var f2bRow = NookUi.FactRow("Fail2ban", Fail2banState(s.Fail2ban));
        if (f2bRow is FrameworkElement fe) fe.Margin = new Thickness(0, 8, 0, 4);
        panel.Children.Add(f2bRow);

        panel.Children.Add(NookUi.Disclosure(L10n.Text("技术详情（服务器原文）"), NookUi.SelectableText(s.Fail2ban, 11, mono: true)));

        var f2bBtn = new Button
        {
            Content = L10n.Text("检查／安装 Fail2ban SSH 防护…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 6, 0, 8)
        };
        f2bBtn.Click += (_, _) => Ask(MaintenanceAction.InstallFail2ban);
        panel.Children.Add(f2bBtn);

        panel.Children.Add(NookUi.Disclosure(L10n.Text("防火墙与已有规则"), NookUi.SelectableText(s.Firewall, 11, mono: true)));

        var ufwBtn = new Button
        {
            Content = L10n.Text("允许当前 SSH 端口（仅已启用 UFW）…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 6, 0, 8)
        };
        ufwBtn.Click += (_, _) => Ask(MaintenanceAction.AllowSSHFirewall);
        panel.Children.Add(ufwBtn);

        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("不更改 SSH 登录策略，不启用或重置防火墙，不自动升级系统或重启。"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        return panel;
    }

    private UIElement BuildUpdates(PublicServerSnapshot s)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("系统更新")));
        var statusText = NookUi.SelectableText(s.UpdateStatus ?? L10n.Text("更新状态未知"), 12, foregroundKey: "SecondaryTextBrush");
        statusText.Margin = new Thickness(0, 8, 0, 8);
        panel.Children.Add(statusText);

        var refreshBtn = new Button
        {
            Content = L10n.Text("刷新软件索引…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 0, 0, 8)
        };
        refreshBtn.Click += (_, _) => Ask(MaintenanceAction.RefreshPackages);
        panel.Children.Add(refreshBtn);

        var dlBtn = new Button
        {
            Content = L10n.Text("下载可用更新包（不安装）…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 0, 0, 8)
        };
        dlBtn.Click += (_, _) => Ask(MaintenanceAction.UpgradePackages);
        panel.Children.Add(dlBtn);

        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("下载后不会自动安装、替换系统服务或重启；安装升级需在维护窗口另行安排。"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        return panel;
    }

    private UIElement BuildServices(PublicServerSnapshot s)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("系统服务")));

        var inputRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 8) };
        var unitBox = new TextBox
        {
            Text = _unit,
            Width = 220,
            Margin = new Thickness(0, 0, 6, 0),
            Tag = L10n.Text("服务名称，例如 nginx.service"),
            ToolTip = L10n.Text("服务名称，例如 nginx.service")
        };
        inputRow.Children.Add(unitBox);

        if (s.Services is { Count: > 0 })
        {
            var picker = new ComboBox { Width = 140 };
            picker.Items.Add(L10n.Text("选择已发现服务"));
            foreach (var u in s.Services) picker.Items.Add(u);
            picker.SelectedIndex = 0;
            picker.SelectionChanged += (_, _) =>
            {
                if (picker.SelectedIndex > 0 && picker.SelectedItem is string picked)
                    unitBox.Text = picked;
            };
            inputRow.Children.Add(picker);
        }
        panel.Children.Add(inputRow);

        var readBtn = new Button
        {
            Content = L10n.Text("读取状态与最近日志"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = !string.IsNullOrEmpty(_unit),
            Margin = new Thickness(0, 0, 0, 8)
        };
        readBtn.Click += async (_, _) => await _store.RefreshAsync(_server, CurrentOptions with { ServiceUnit = _unit });

        var actionsRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8), IsEnabled = !string.IsNullOrEmpty(_unit) };
        var startBtn = new Button { Content = L10n.Text("启动…"), Margin = new Thickness(0, 0, 6, 0) };
        startBtn.Click += (_, _) => Ask(MaintenanceAction.ServiceStart, CurrentOptions with { ServiceUnit = _unit });
        var stopBtn = new Button { Content = L10n.Text("停止…"), Margin = new Thickness(0, 0, 6, 0) };
        stopBtn.Click += (_, _) => Ask(MaintenanceAction.ServiceStop, CurrentOptions with { ServiceUnit = _unit });
        var restartBtn = new Button { Content = L10n.Text("重启…") };
        restartBtn.Click += (_, _) => Ask(MaintenanceAction.ServiceRestart, CurrentOptions with { ServiceUnit = _unit });
        actionsRow.Children.Add(startBtn);
        actionsRow.Children.Add(stopBtn);
        actionsRow.Children.Add(restartBtn);

        unitBox.TextChanged += (_, _) =>
        {
            _unit = unitBox.Text.Trim();
            var hasUnit = !string.IsNullOrEmpty(_unit);
            readBtn.IsEnabled = hasUnit;
            actionsRow.IsEnabled = hasUnit;
        };

        panel.Children.Add(readBtn);
        panel.Children.Add(actionsRow);

        if (!string.IsNullOrEmpty(s.ServiceStatus))
        {
            panel.Children.Add(NookUi.SelectableText(s.ServiceStatus, 11, mono: true));
        }
        if (!string.IsNullOrEmpty(s.ServiceLogs))
        {
            panel.Children.Add(NookUi.Disclosure(L10n.Text("最近日志"), NookUi.SelectableText(s.ServiceLogs, 11, mono: true)));
        }

        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("SSH、网络、防火墙等关键访问服务不提供停止或重启。"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        return panel;
    }

    private UIElement BuildResults(IReadOnlyList<MaintenanceStep> steps)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("最近执行结果")));
        foreach (var step in steps)
        {
            var row = new StackPanel { Margin = new Thickness(0, 8, 0, 4) };
            var top = new Grid();
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var actionTitle = MaintenanceActionExtensions.FromWireName(step.Title)?.Title() ?? step.Title;
            top.Children.Add(new TextBlock { Text = actionTitle, FontWeight = FontWeights.Medium });
            var stateTb = new TextBlock { Text = StepState(step.State), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            Grid.SetColumn(stateTb, 1);
            top.Children.Add(stateTb);
            row.Children.Add(top);

            if (step.State is "unknown" or "rejected")
            {
                row.Children.Add(new TextBlock
                {
                    Text = PublicMaintenanceException.MessageFor(step.Detail),
                    FontSize = 12,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 2, 0, 0)
                }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
                row.Children.Add(NookUi.Disclosure(L10n.Text("技术详情"), NookUi.SelectableText(step.Detail, 11, mono: true)));
            }
            else
            {
                row.Children.Add(NookUi.SelectableText(StepDetail(step.Detail), 12, foregroundKey: "SecondaryTextBrush"));
            }
            panel.Children.Add(row);
        }
        return panel;
    }

    private UIElement BuildEnvironmentDetails(PublicServerSnapshot s)
    {
        var body = new StackPanel();
        body.Children.Add(NookUi.FactRow(L10n.Text("工具与权限"), s.Environment));
        body.Children.Add(NookUi.FactRow(L10n.Text("BBR / 默认队列 / 当前队列"), $"{s.Congestion} / {s.DefaultQueue} / {s.InterfaceQueue}"));
        body.Children.Add(NookUi.FactRow(L10n.Text("BBR 持久化"), s.BbrPersistence ?? L10n.Text("未知")));
        body.Children.Add(NookUi.FactRow(L10n.Text("服务器开机时长（秒）"), Math.Round(s.UptimeSeconds).ToString("0")));

        if (s.BbrPreflightError is not null || s.BbrQueueDetails is not null)
        {
            var qPanel = new StackPanel();
            qPanel.Children.Add(NookUi.SelectableText(s.BbrPreflightError ?? s.BbrQueueDetails!, 11, mono: true));
            if (s.BbrPreflightError is not null && s.BbrQueueDetails is not null)
                qPanel.Children.Add(NookUi.SelectableText(s.BbrQueueDetails, 11, mono: true));
            body.Children.Add(NookUi.Disclosure(L10n.Text("队列检测详情"), qPanel));
        }

        body.Children.Add(NookUi.FactRow(L10n.Text("Swap 容量"), L10n.FormatBytesBinary(s.SwapBytes)));
        body.Children.Add(NookUi.FactRow(L10n.Text("Swap 持久化"), s.SwapPersistence ?? L10n.Text("未知")));
        body.Children.Add(NookUi.FactRow(L10n.Text("当前时区"), s.Timezone));
        body.Children.Add(NookUi.FactRow(L10n.Text("NTP 实际同步"),
            s.NtpSynchronized.HasValue ? L10n.Text(s.NtpSynchronized.Value ? "已同步" : "尚未同步") : L10n.Text("未知")));
        if (!string.IsNullOrEmpty(s.NtpStatus))
            body.Children.Add(NookUi.FactRow(L10n.Text("NTP 配置与服务"), s.NtpStatus));

        body.Children.Add(NookUi.Disclosure(L10n.Text("SSH 与基础安全检查"),
            NookUi.SelectableText(s.SshSecurity ?? L10n.Text("未知"), 11, mono: true)));

        return NookUi.Disclosure(L10n.Text("环境与预检详情"), body);
    }

    private ComboBox BuildSwapPicker(Thickness margin)
    {
        var combo = new ComboBox { Width = 110, Margin = margin };
        combo.Items.Add(new ComboBoxItem { Content = "1 GiB", Tag = 1024 });
        combo.Items.Add(new ComboBoxItem { Content = "2 GiB", Tag = 2048 });
        combo.Items.Add(new ComboBoxItem { Content = "4 GiB", Tag = 4096 });
        foreach (ComboBoxItem item in combo.Items)
        {
            if (item.Tag is int m && m == _swapMiB) { combo.SelectedItem = item; break; }
        }
        combo.SelectionChanged += (_, _) =>
        {
            if ((combo.SelectedItem as ComboBoxItem)?.Tag is int m) _swapMiB = m;
        };
        return combo;
    }

    private string ObservedSshPort => Snapshot?.SshSessionPort is { } p
        ? L10n.Text("服务器 SSH 端口 ") + p
        : L10n.Text("执行前检测到的服务器 SSH 端口");

    private List<string> BuildSetupSummary()
    {
        var lines = new List<string>();
        if (_bbr) lines.Add(L10n.Text("BBR / fq：当前应用并保存持久化配置"));
        if (_swap) lines.Add(L10n.Format("无现有 Swap 时创建 %d MiB 并持久启用", _swapMiB));
        if (!string.IsNullOrEmpty(_timezone)) lines.Add(L10n.Format("系统时区：%@", _timezone));
        if (_ntp) lines.Add(L10n.Text("启用时间同步并检查实际同步状态"));
        if (_protection) lines.Add(L10n.Format("检查／安装 Fail2ban，保护 %@", ObservedSshPort));
        if (_firewallSsh) lines.Add(L10n.Format("已启用 UFW 中放行 %@（TCP）", ObservedSshPort));
        return lines;
    }

    private void Ask(MaintenanceAction action, MaintenanceOptions? custom = null)
    {
        var eff = custom ?? CurrentOptions;
        var summary = new List<string> { action.Title() };
        if (action is MaintenanceAction.InstallFail2ban or MaintenanceAction.AllowSSHFirewall)
            summary.Add(ObservedSshPort);
        if (action is MaintenanceAction.ServiceStart or MaintenanceAction.ServiceStop or MaintenanceAction.ServiceRestart)
            summary.Add(L10n.Format("服务：%@", eff.ServiceUnit));
        if (action == MaintenanceAction.SetTimezone)
            summary.Add(L10n.Format("时区：%@", eff.Timezone));
        if (action == MaintenanceAction.ConfigureSwap)
            summary.Add(L10n.Format("无现有 Swap 时创建 %d MiB", eff.SwapMiB));
        _confirm(action, eff, summary);
    }

    private static UIElement WarningLine(string message) => new TextBlock
    {
        Text = "⚠  " + message,
        FontSize = 12,
        TextWrapping = TextWrapping.Wrap,
        Margin = new Thickness(0, 0, 0, 8)
    }.WithDynamicBrush(TextBlock.ForegroundProperty, "WarningBrush");

    private static string Fail2banState(string output)
    {
        var lines = output.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);
        if (lines.Contains("LoadState=not-found")) return L10n.Text("未找到服务");
        if (!lines.Contains("LoadState=loaded")) return L10n.Text("未知");
        if (lines.Contains("ActiveState=active")) return L10n.Text("服务运行中");
        if (lines.Contains("ActiveState=inactive")) return L10n.Text("服务未运行");
        if (lines.Contains("ActiveState=failed")) return L10n.Text("服务运行失败");
        return L10n.Text("未知");
    }

    private static string StepDetail(string value) => value switch
    {
        "existing SSH jail retained; current-port coverage not changed or certified" => L10n.Text("已保留现有 SSH jail；未更改或确认其对当前端口的覆盖。"),
        "actual state read back" => L10n.Text("执行后已读取当前状态；实际值见上方环境信息。"),
        "index refreshed" => L10n.Text("软件索引已刷新。"),
        "packages downloaded; not installed" => L10n.Text("更新包已下载，尚未安装。"),
        "existing configuration retained; no changes required" => L10n.Text("已有配置已保留，无需修改。"),
        _ => value
    };

    private static string StepState(string value) => value switch
    {
        "confirmed" => L10n.Text("已读回确认"),
        "preserved" or "skipped" => L10n.Text("保留原配置"),
        "unknown" => L10n.Text("结果未知"),
        "rejected" => L10n.Text("未执行"),
        _ => L10n.Text("未识别的结果状态") + " · " + value
    };
}
