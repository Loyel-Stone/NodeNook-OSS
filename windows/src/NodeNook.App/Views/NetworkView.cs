using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using NodeNook.App.Controls;
using NodeNook.Core.IpLookup;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using NodeNook.Core.Network;
using NodeNook.Core.Store;

namespace NodeNook.App.Views;

public sealed class NetworkView : UserControl
{
    private readonly NodeStore _store;
    private readonly NodeConfiguration _server;
    private readonly IpDataClient _ipClient = new();
    private readonly DropRepository? _dropRepo;
    private readonly DispatcherTimer _tickTimer;

    private string _area = "服务器网络";
    private string _serviceUrl = string.Empty;
    private bool _serviceAuthorized;

    // IP lookup session state (memory-only, 5-minute TTL, 30s rate limit)
    private string _ipInput;
    private bool _regSelected = true;
    private bool _routingSelected = true;
    private bool _ipBusy;
    private DateTimeOffset? _ipStartedAt;
    private DateTimeOffset? _ipLastAttempt;
    private string? _ipNotice;
    private readonly Dictionary<IpSource, IpEvidence> _ipEvidence = new();
    private CancellationTokenSource? _ipCts;

    // DROP state
    private bool _dropBusy;
    private bool _dropDownloading;
    private DropSnapshot? _dropSnapshot;
    private (PublicIp Ip, DateTimeOffset CheckedAt, IReadOnlyList<DropEntry> Matches)? _dropResult;
    private string? _dropError;
    private CancellationTokenSource? _dropCts;

    public NetworkView(NodeStore store, NodeConfiguration server)
    {
        _store = store;
        _server = server;
        _ipInput = PublicIp.TryParse(server.Host, out var parsed) ? parsed!.Address : string.Empty;
        _ipNotice = L10n.Text("预填值来自服务器的管理地址，实际出口可能不同。只查询普通公网 IP，域名与内网地址不会自动发送。");

        if (!string.IsNullOrEmpty(store.DataDirectory))
        {
            _dropRepo = new DropRepository(Path.Combine(store.DataDirectory, "network", "drop-cache"));
        }

        _tickTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _tickTimer.Tick += (_, _) =>
        {
            if (_area == "IP 资料" && (RemainingWaitSeconds > 0 || (_ipStartedAt is not null && IsIpExpired)))
                Render();
        };
        _tickTimer.Start();
        Unloaded += (_, _) =>
        {
            _tickTimer.Stop();
            _ipCts?.Cancel();
            _dropCts?.Cancel();
        };

        Render();
    }

    public void RefreshView() => Render();

    private PublicIp? NormalizedIp => PublicIp.TryParse(_ipInput, out var ip) ? ip : null;
    private int RemainingWaitSeconds => _ipLastAttempt is { } t
        ? Math.Max(0, (int)Math.Ceiling(30.0 - (DateTimeOffset.UtcNow - t).TotalSeconds))
        : 0;
    private bool IsIpExpired => _ipStartedAt is { } s && (DateTimeOffset.UtcNow - s).TotalSeconds >= 300;
    private bool CanQueryIp => !_ipBusy && NormalizedIp is not null && (_regSelected || _routingSelected) && RemainingWaitSeconds == 0;

    private void Render()
    {
        var root = new StackPanel { Orientation = Orientation.Vertical };

        // Top toolbar
        var bar = new Grid { Margin = new Thickness(0, 0, 0, 12) };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var areaCombo = new ComboBox { Width = 170 };
        areaCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("服务器网络"), Tag = "服务器网络" });
        areaCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("IP 资料"), Tag = "IP 资料" });
        areaCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("服务诊断"), Tag = "服务诊断" });
        foreach (ComboBoxItem item in areaCombo.Items)
        {
            if (Equals(item.Tag, _area)) { areaCombo.SelectedItem = item; break; }
        }
        areaCombo.SelectionChanged += (_, _) =>
        {
            if ((areaCombo.SelectedItem as ComboBoxItem)?.Tag is string a && a != _area)
            {
                _area = a;
                Render();
            }
        };
        Grid.SetColumn(areaCombo, 0);
        bar.Children.Add(areaCombo);

        if (_area == "服务器网络")
        {
            var readBtn = new Button
            {
                Content = "↻  " + L10n.Text("读取服务器网络"),
                IsEnabled = !_store.Busy
            };
            readBtn.Click += async (_, _) => await _store.InspectNetworkAsync(_server);
            Grid.SetColumn(readBtn, 2);
            bar.Children.Add(readBtn);
        }

        root.Children.Add(bar);

        if (_area == "服务器网络") root.Children.Add(BuildServerNetwork());
        else if (_area == "IP 资料") root.Children.Add(BuildIpLookup());
        else root.Children.Add(BuildServiceDiagnostics());

        Content = root;
    }

    private UIElement BuildServerNetwork()
    {
        var panel = new StackPanel();
        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("从所选服务器通过 SSH 只读获取，不更改网络、客户端或访问权限。"),
            FontSize = 11,
            Margin = new Thickness(0, 0, 0, 8)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var hasInv = _store.NetworkInventories.TryGetValue(_server.Id, out var inv);
        var statusRow = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        statusRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        statusRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (_store.NetworkStatus.TryGetValue(_server.Id, out var ns))
        {
            statusRow.Children.Add(new TextBlock { Text = L10n.Text(ns), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        if (hasInv && inv is not null)
        {
            var cap = new TextBlock { Text = L10n.Format("服务器采样时间：%@", inv.CapturedAt), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            Grid.SetColumn(cap, 1);
            statusRow.Children.Add(cap);
        }
        panel.Children.Add(statusRow);

        if (!hasInv || inv is null)
        {
            var empty = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 48, 0, 48), MaxWidth = 420 };
            empty.Children.Add(new TextBlock { Text = L10n.Text("尚无服务器网络信息"), FontSize = 15, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center });
            empty.Children.Add(new TextBlock
            {
                Text = L10n.Text("点击读取，查看接口、IPv4/IPv6 路由、监听服务和只读客户端状态。"),
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center,
                Margin = new Thickness(0, 8, 0, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            panel.Children.Add(empty);
            return panel;
        }

        if (inv.Warnings.Count > 0)
        {
            panel.Children.Add(new TextBlock
            {
                Text = "⚠  " + L10n.Text("部分信息无法读取，空列表不代表不存在。"),
                FontSize = 12,
                Margin = new Thickness(0, 0, 0, 6)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "WarningBrush"));
            var wList = new StackPanel();
            foreach (var w in inv.Warnings) wList.Children.Add(NookUi.SelectableText(w, 11));
            panel.Children.Add(NookUi.Disclosure(L10n.Text("读取限制"), wList));
        }

        var left = new StackPanel();
        left.Children.Add(BuildInterfaces(inv));
        left.Children.Add(NookUi.Divider(14));
        left.Children.Add(BuildListeners(inv));

        var right = new StackPanel();
        right.Children.Add(BuildRoutes(inv));
        right.Children.Add(NookUi.Divider(14));
        right.Children.Add(BuildWarp(inv));

        panel.Children.Add(NookUi.ResponsiveColumns(left, right));
        panel.Children.Add(NookUi.Divider(14));

        // SSH identity & authorized_keys fingerprints
        var accPanel = new StackPanel();
        accPanel.Children.Add(NookUi.FactRow(L10n.Text("账户"), $"{inv.Access.CurrentUser} · UID {inv.Access.Uid}"));
        accPanel.Children.Add(NookUi.FactRow(L10n.Text("用户组"), string.Join("、", inv.Access.Groups)));
        accPanel.Children.Add(new TextBlock
        {
            Text = AccessStateText(inv.Access.AuthorizedKeysState),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 4, 0, 6)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        foreach (var fp in inv.Access.KeyFingerprints)
            accPanel.Children.Add(NookUi.SelectableText(fp, 11, mono: true));

        var scopePanel = new StackPanel();
        scopePanel.Children.Add(NookUi.SelectableText(inv.Access.AuthorizedKeysState, 11, mono: true));
        scopePanel.Children.Add(new TextBlock
        {
            Text = L10n.Text("仅检查当前用户默认授权文件的公钥指纹；未读取私钥、其他用户文件或密钥注释。文件中的指纹不等于完整有效权限，仍受 SSH/PAM/外部授权规则影响。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        accPanel.Children.Add(NookUi.Disclosure(L10n.Text("读取范围"), scopePanel));

        panel.Children.Add(NookUi.Disclosure(L10n.Text("当前 SSH 身份与访问事实"), accPanel));
        return panel;
    }

    private static UIElement BuildInterfaces(ServerNetworkInventory inv)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("网络接口与地址")));
        if (inv.Interfaces.Count == 0)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("未获得接口信息。"), Margin = new Thickness(0, 8, 0, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        for (var i = 0; i < inv.Interfaces.Count; i++)
        {
            if (i > 0) panel.Children.Add(NookUi.Divider(6));
            var item = inv.Interfaces[i];
            var hdr = new Grid { Margin = new Thickness(0, 6, 0, 3) };
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hdr.Children.Add(new TextBlock { Text = item.Name, FontWeight = FontWeights.Medium });
            var st = new TextBlock { Text = L10n.Text(item.State), FontSize = 11 }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            Grid.SetColumn(st, 1);
            hdr.Children.Add(st);
            panel.Children.Add(hdr);
            panel.Children.Add(NookUi.SelectableText(item.Addresses.Count == 0 ? L10n.Text("未报告地址") : string.Join("\n", item.Addresses), 11, mono: true));
        }
        return panel;
    }

    private static UIElement BuildRoutes(ServerNetworkInventory inv)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("IPv4 / IPv6 路由与默认出口"), L10n.Text("主路由表；未检查策略路由或实际公网出口。")));
        if (inv.Routes.Count == 0)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("未获得路由信息。"), Margin = new Thickness(0, 8, 0, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        for (var i = 0; i < inv.Routes.Count; i++)
        {
            if (i > 0) panel.Children.Add(NookUi.Divider(6));
            var r = inv.Routes[i];
            panel.Children.Add(new TextBlock
            {
                Text = r.Family + " · " + r.Destination + (r.IsDefault ? L10n.Text(" · 默认路由") : ""),
                FontWeight = r.IsDefault ? FontWeights.Medium : FontWeights.Normal,
                Margin = new Thickness(0, 6, 0, 2)
            });
            panel.Children.Add(NookUi.SelectableText(
                L10n.Format("网关：%@ · 接口：%@ · 源地址：%@", r.Gateway ?? L10n.Text("未报告"), r.Device ?? L10n.Text("未知"), r.PreferredSource ?? L10n.Text("未报告")),
                11, foregroundKey: "SecondaryTextBrush"));
        }
        return panel;
    }

    private static UIElement BuildListeners(ServerNetworkInventory inv)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("本地监听服务")));
        if (inv.Listeners.Count == 0)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("未获得监听端口信息。"), Margin = new Thickness(0, 8, 0, 0) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        for (var i = 0; i < inv.Listeners.Count; i++)
        {
            if (i > 0) panel.Children.Add(NookUi.Divider(6));
            var l = inv.Listeners[i];
            var addr = NookUi.SelectableText($"{l.Transport} · {l.LocalAddress}", 12, mono: true);
            addr.Margin = new Thickness(0, 6, 0, 2);
            panel.Children.Add(addr);
            panel.Children.Add(NookUi.SelectableText(l.Process ?? L10n.Text("进程未知／权限不足"), 11, foregroundKey: "SecondaryTextBrush"));
        }
        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("仅列出当前服务器的监听端口，不扫描其他主机。进程信息可能受读取权限限制。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 8, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        return panel;
    }

    private static UIElement BuildWarp(ServerNetworkInventory inv)
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("官方 WARP 客户端 · 只读")));
        var row1 = NookUi.FactRow(L10n.Text("安装证据"), WarpInstallText(inv.Warp.Installation));
        if (row1 is FrameworkElement r1) r1.Margin = new Thickness(0, 8, 0, 4);
        panel.Children.Add(row1);
        panel.Children.Add(NookUi.FactRow(L10n.Text("版本"), inv.Warp.Version ?? L10n.Text("未知")));
        panel.Children.Add(NookUi.FactRow(L10n.Text("客户端报告"), WarpConnText(inv.Warp.ClientState)));
        panel.Children.Add(NookUi.Divider(6));
        panel.Children.Add(new TextBlock { Text = L10n.Text("实际流量是否经过客户端"), FontSize = 11 }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        panel.Children.Add(new TextBlock { Text = L10n.Text("未知，不能由进程或连接状态推定"), Margin = new Thickness(0, 2, 0, 6) });

        var ev = new StackPanel();
        ev.Children.Add(NookUi.SelectableText(inv.Warp.ServiceState, 11, mono: true));
        if (!string.IsNullOrEmpty(inv.Warp.ClientOutput))
            ev.Children.Add(NookUi.SelectableText(inv.Warp.ClientOutput, 11));
        ev.Children.Add(new TextBlock
        {
            Text = L10n.Text("不区分已注册消费者或组织角色，不接受条款、安装、注册、提取身份或更改连接与路由。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 6, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        panel.Children.Add(NookUi.Disclosure(L10n.Text("服务与状态证据"), ev));
        return panel;
    }

    private UIElement BuildServiceDiagnostics()
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("单个 HTTP / HTTPS 服务诊断")));

        var urlBox = new TextBox
        {
            Text = _serviceUrl,
            Width = 380,
            HorizontalAlignment = HorizontalAlignment.Left,
            ToolTip = L10n.Text("服务地址，例如 https://service.example.com/"),
            Margin = new Thickness(0, 10, 0, 8)
        };
        var authCheck = new CheckBox
        {
            Content = L10n.Text("我拥有或获准诊断这个服务"),
            IsChecked = _serviceAuthorized,
            Margin = new Thickness(0, 0, 0, 8)
        };
        var runBtn = new Button
        {
            Content = L10n.Text("从服务器诊断服务"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = !_store.Busy && _serviceAuthorized && !string.IsNullOrWhiteSpace(_serviceUrl),
            Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style,
            Margin = new Thickness(0, 6, 0, 10)
        };

        urlBox.TextChanged += (_, _) =>
        {
            _serviceUrl = urlBox.Text;
            _serviceAuthorized = false;
            authCheck.IsChecked = false;
            runBtn.IsEnabled = false;
        };
        authCheck.Checked += (_, _) => { _serviceAuthorized = true; runBtn.IsEnabled = !_store.Busy && !string.IsNullOrWhiteSpace(_serviceUrl); };
        authCheck.Unchecked += (_, _) => { _serviceAuthorized = false; runBtn.IsEnabled = false; };
        runBtn.Click += async (_, _) =>
        {
            try
            {
                var target = new NetworkDiagnosticTarget(_serviceUrl.Trim(), _serviceAuthorized);
                await _store.DiagnoseServiceAsync(_server, target);
            }
            catch (Exception ex)
            {
                _store.Notice = ex.Message;
            }
        };

        panel.Children.Add(urlBox);
        panel.Children.Add(authCheck);
        panel.Children.Add(NookUi.Disclosure(L10n.Text("查询范围"), new TextBlock
        {
            Text = L10n.Text("从所选服务器执行 DNS、一次选定地址的 TCP、TLS 与 HTTP HEAD 请求。不跟随重定向，不读取响应正文，不批量扫描；地址不得含账号、查询参数或片段。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush")));
        panel.Children.Add(runBtn);

        if (_store.NetworkStatus.TryGetValue(_server.Id, out var ns) && ns != "服务器网络清单已更新。")
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text(ns), FontSize = 11, Margin = new Thickness(0, 0, 0, 8) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        if (_store.ServiceDiagnostics.TryGetValue(_server.Id, out var diag))
        {
            panel.Children.Add(NookUi.Divider(10));
            var stages = new StackPanel();
            stages.Children.Add(NookUi.SectionHeading(L10n.Text("服务器侧诊断结果")));
            var targetLine = NookUi.SelectableText(diag.TargetUrl, 11, mono: true);
            targetLine.Margin = new Thickness(0, 6, 0, 8);
            stages.Children.Add(targetLine);
            stages.Children.Add(StageBlock(L10n.Text("DNS 解析"), diag.Dns));
            stages.Children.Add(NookUi.Divider(6));
            stages.Children.Add(StageBlock(L10n.Text("TCP 建连"), diag.Tcp));
            stages.Children.Add(NookUi.Divider(6));
            stages.Children.Add(StageBlock(L10n.Text("TLS 握手与验证"), diag.Tls));
            stages.Children.Add(NookUi.Divider(6));
            stages.Children.Add(StageBlock(L10n.Text("HTTP HEAD 响应"), diag.Http));
            if (diag.HttpStatus is { } code) stages.Children.Add(NookUi.FactRow(L10n.Text("HTTP 状态码"), code.ToString()));
            stages.Children.Add(NookUi.FactRow(L10n.Text("本次总耗时"), $"{diag.TotalMilliseconds:F1} ms"));

            var cert = new StackPanel();
            cert.Children.Add(NookUi.SectionHeading(L10n.Text("HTTPS 证书")));
            if (diag.Certificate is { } c)
            {
                cert.Children.Add(NookUi.FactRow(L10n.Text("主体"), c.Subject));
                cert.Children.Add(NookUi.FactRow(L10n.Text("签发者"), c.Issuer));
                cert.Children.Add(NookUi.FactRow(L10n.Text("生效时间"), c.NotBefore ?? L10n.Text("未知")));
                cert.Children.Add(NookUi.FactRow(L10n.Text("到期时间"), c.NotAfter ?? L10n.Text("未知")));
                cert.Children.Add(NookUi.FactRow(L10n.Text("剩余天数"), c.DaysRemaining?.ToString() ?? L10n.Text("未知")));
                cert.Children.Add(NookUi.FactRow(L10n.Text("系统信任与域名验证"),
                    c.HostnameVerified.HasValue ? L10n.Text(c.HostnameVerified.Value ? "通过" : "未通过") : L10n.Text("未知")));
            }
            else if (diag.Tls.State != "notApplicable")
            {
                cert.Children.Add(new TextBlock
                {
                    Text = L10n.Text("证书详情未知：TLS 验证未通过或尚未取得证书；不会绕过验证重试。"),
                    FontSize = 11,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 8, 0, 8)
                }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            }
            else
            {
                cert.Children.Add(new TextBlock { Text = L10n.Text("不适用"), Margin = new Thickness(0, 8, 0, 8) }
                    .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            }
            cert.Children.Add(NookUi.Divider(6));
            cert.Children.Add(NookUi.FactRow(L10n.Text("解析地址"), string.Join("、", diag.ResolvedAddresses)));
            cert.Children.Add(NookUi.FactRow(L10n.Text("本次选定地址"), diag.ConnectedAddress ?? L10n.Text("未建立连接")));

            panel.Children.Add(NookUi.ResponsiveColumns(stages, cert));
            panel.Children.Add(new TextBlock
            {
                Text = L10n.Text("各阶段分别计时。Mac 到服务器的 SSH 或 ICMP 延迟另计。当前选定地址失败时，其他 IPv4/IPv6 地址的可达性仍未知。"),
                FontSize = 11,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 10, 0, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        return panel;
    }

    private UIElement BuildIpLookup()
    {
        var panel = new StackPanel();
        panel.Children.Add(NookUi.SectionHeading(L10n.Text("IP 注册与路由")));

        var ipBox = new TextBox
        {
            Text = _ipInput,
            Width = 320,
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 10, 0, 6)
        };
        ipBox.TextChanged += (_, _) =>
        {
            if (ipBox.Text == _ipInput) return;
            _ipInput = ipBox.Text;
            InvalidateIpResults();
            Render();
        };
        panel.Children.Add(ipBox);

        var norm = NormalizedIp;
        if (norm is not null)
            panel.Children.Add(NookUi.FactRow(L10n.Text("地址类型"), norm.IsIPv6 ? "IPv6" : "IPv4"));
        else if (!string.IsNullOrEmpty(_ipInput))
            panel.Children.Add(new TextBlock { Text = L10n.Text("请输入普通公网 IP，不查询内网、特殊用途地址或域名。"), FontSize = 12, Margin = new Thickness(0, 2, 0, 6) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var toggles = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 6) };
        var regCb = new CheckBox { Content = L10n.Text("RDAP 注册信息"), IsChecked = _regSelected, Margin = new Thickness(0, 0, 16, 0) };
        regCb.Checked += (_, _) => { _regSelected = true; InvalidateIpResults(); Render(); };
        regCb.Unchecked += (_, _) => { _regSelected = false; InvalidateIpResults(); Render(); };
        var routCb = new CheckBox { Content = L10n.Text("ASN 与路由宣告"), IsChecked = _routingSelected };
        routCb.Checked += (_, _) => { _routingSelected = true; InvalidateIpResults(); Render(); };
        routCb.Unchecked += (_, _) => { _routingSelected = false; InvalidateIpResults(); Render(); };
        toggles.Children.Add(regCb);
        toggles.Children.Add(routCb);
        panel.Children.Add(toggles);

        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("按需从这台 Mac 向 IANA／官方 RIR、RIPEstat 查询所填公网地址；这些信息不证明服务器的实际出口。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 8)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var btns = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 6) };
        var queryBtn = new Button
        {
            Content = L10n.Text("查询所选来源"),
            IsEnabled = CanQueryIp,
            Margin = new Thickness(0, 0, 8, 0),
            Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style
        };
        queryBtn.Click += async (_, _) => await RunIpQueryAsync();
        btns.Children.Add(queryBtn);

        if (_ipBusy)
        {
            var cancelBtn = new Button { Content = L10n.Text("取消") };
            cancelBtn.Click += (_, _) => { InvalidateIpResults(); _ipNotice = L10n.Text("已取消查询，没有复用旧结果。"); Render(); };
            btns.Children.Add(cancelBtn);
        }
        else
        {
            var clearBtn = new Button { Content = L10n.Text("清除结果") };
            clearBtn.Click += (_, _) => { InvalidateIpResults(); _ipNotice = L10n.Text("结果已清除，未保存查询历史。"); Render(); };
            btns.Children.Add(clearBtn);
        }

        if (RemainingWaitSeconds > 0)
        {
            btns.Children.Add(new TextBlock
            {
                Text = L10n.Format("重新查询等待：%d 秒", RemainingWaitSeconds),
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(10, 0, 0, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        panel.Children.Add(btns);

        if (!string.IsNullOrEmpty(_ipNotice))
        {
            panel.Children.Add(new TextBlock { Text = _ipNotice, FontSize = 11, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 8) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        panel.Children.Add(NookUi.Divider(8));

        if (IsIpExpired)
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("查询结果已过期，请主动重新查询。"), Margin = new Thickness(0, 4, 0, 8) }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        else if (norm is not null)
        {
            var currentEv = Enum.GetValues<IpSource>()
                .Where(s => _ipEvidence.TryGetValue(s, out var e) && e.Ip.Equals(norm))
                .Select(s => _ipEvidence[s])
                .ToList();

            foreach (var ev in currentEv)
            {
                panel.Children.Add(BuildEvidenceCard(ev));
                panel.Children.Add(NookUi.Divider(8));
            }

            var netEv = currentEv.FirstOrDefault(e => e.Source == IpSource.Network)?.Network;
            var prefEv = currentEv.FirstOrDefault(e => e.Source == IpSource.Prefix)?.PrefixOverview;
            if (netEv is not null && prefEv is not null &&
                !netEv.Asns.ToHashSet().SetEquals(prefEv.Origins.Select(o => o.Asn)))
            {
                panel.Children.Add(new TextBlock
                {
                    Text = "⚠  " + L10n.Text("两次采样的起源 ASN 不一致，保留各自结果，暂不合并为确定结论。"),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 4, 0, 8)
                }.WithDynamicBrush(TextBlock.ForegroundProperty, "WarningBrush"));
            }
        }

        panel.Children.Add(BuildDropSection(norm));
        panel.Children.Add(NookUi.Divider(10));

        var aboutSources = new StackPanel();
        aboutSources.Children.Add(new TextBlock
        {
            Text = L10n.Text("登记国家不等于实际位置；登记机构与 BGP 宣告机构可能不同。住宅、移动、机房性质及完整滥用历史均为未知。"),
            FontSize = 11, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 4)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        aboutSources.Children.Add(new TextBlock
        {
            Text = L10n.Text("注册和路由结果只保留在当前会话内存，五分钟失效；不保存查询历史。DROP 官方名单单独保存本机缓存，至少间隔二十四小时更新。查询服务可看到请求来源地址。"),
            FontSize = 11, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        aboutSources.Children.Add(NookUi.HyperlinkText(L10n.Text("IANA RDAP 引导说明"), "https://www.iana.org/assignments/rdap-ipv4/"));
        aboutSources.Children.Add(NookUi.HyperlinkText(L10n.Text("RIPEstat 使用条款"), "https://www.ripe.net/about-us/legal/ripestat-service-terms-and-conditions/"));
        aboutSources.Children.Add(NookUi.HyperlinkText(L10n.Text("Spamhaus DROP 合理使用政策"), "https://www.spamhaus.org/blocklists/drop-fair-use-policy/"));
        panel.Children.Add(NookUi.Disclosure(L10n.Text("来源、缓存与未知属性"), aboutSources));

        return panel;
    }

    private UIElement BuildEvidenceCard(IpEvidence ev)
    {
        var card = new StackPanel { Margin = new Thickness(0, 4, 0, 4) };
        var hdr = new Grid { Margin = new Thickness(0, 0, 0, 6) };
        hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        hdr.Children.Add(new TextBlock { Text = ev.Source.Title(), FontWeight = FontWeights.SemiBold });
        var st = new TextBlock { Text = L10n.Text(ev.State.Key()), FontSize = 11 }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
        Grid.SetColumn(st, 1);
        hdr.Children.Add(st);
        card.Children.Add(hdr);

        if (ev.Registration is { } reg)
        {
            card.Children.Add(NookUi.FactRow(L10n.Text("注册机构"), reg.Registry.DisplayName()));
            card.Children.Add(NookUi.FactRow(L10n.Text("登记网络名"), reg.NetworkName ?? L10n.Text("未知")));
            card.Children.Add(NookUi.FactRow(L10n.Text("登记持有者"), reg.Registrant ?? L10n.Text("未知")));
            card.Children.Add(NookUi.FactRow(L10n.Text("登记国家／地区（非定位）"), reg.Country ?? L10n.Text("未知")));
            card.Children.Add(NookUi.FactRow(L10n.Text("登记范围"), $"{reg.Start} — {reg.End}", mono: true));
            if (reg.Registry.TermsUrl() is { } terms)
                card.Children.Add(NookUi.HyperlinkText(L10n.Text("注册来源说明与条款"), terms));
        }
        else if (ev.Network is { } net)
        {
            card.Children.Add(NookUi.FactRow(L10n.Text("路由前缀"), net.Prefix ?? L10n.Text("未知"), mono: true));
            card.Children.Add(NookUi.FactRow(L10n.Text("起源 ASN"),
                net.Asns.Count == 0 ? L10n.Text("未知") : string.Join("、", net.Asns.Select(a => "AS" + a))));
        }
        else if (ev.PrefixOverview is { } po)
        {
            card.Children.Add(NookUi.FactRow(L10n.Text("采样前缀"), po.Prefix, mono: true));
            card.Children.Add(NookUi.FactRow(L10n.Text("BGP 宣告"),
                po.Announced.HasValue ? L10n.Text(po.Announced.Value ? "采样中有宣告" : "采样中未见宣告") : L10n.Text("未知")));
            if (po.Origins.Count == 0)
                card.Children.Add(NookUi.FactRow(L10n.Text("宣告机构"), L10n.Text("未知")));
            foreach (var o in po.Origins)
                card.Children.Add(NookUi.FactRow("AS" + o.Asn, o.Holder ?? L10n.Text("机构名未知")));
        }

        card.Children.Add(new TextBlock { Text = ev.Reason, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var meta = new StackPanel();
        meta.Children.Add(NookUi.FactRow(L10n.Text("本次获取"), ev.RetrievedAt.LocalDateTime.ToString("g", L10n.ResolvedCulture)));
        meta.Children.Add(NookUi.FactRow(L10n.Text("来源数据时间"), ev.SourceTime ?? L10n.Text("来源未提供")));
        if (!string.IsNullOrEmpty(ev.Cache))
            meta.Children.Add(new TextBlock { Text = ev.Cache, FontSize = 11 }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        if (ev.Endpoint is not null)
            meta.Children.Add(NookUi.HyperlinkText(ev.Endpoint.AbsoluteUri, ev.Endpoint.AbsoluteUri));
        card.Children.Add(NookUi.Disclosure(L10n.Text("数据时间与来源"), meta));
        return card;
    }

    private UIElement BuildDropSection(PublicIp? ip)
    {
        var panel = new StackPanel();
        var hdr = new Grid { Margin = new Thickness(0, 0, 0, 6) };
        hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        hdr.Children.Add(new TextBlock { Text = L10n.Text("Spamhaus DROP 网段核对"), FontWeight = FontWeights.SemiBold });
        var titleTb = new TextBlock { Text = DropTitle(), FontSize = 11 }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
        Grid.SetColumn(titleTb, 1);
        hdr.Children.Add(titleTb);
        panel.Children.Add(hdr);

        panel.Children.Add(new TextBlock { Text = DropExplanation(), FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var canUpdate = !_dropBusy && _dropRepo is not null && (_dropSnapshot?.NextUpdate is not { } nu || DateTimeOffset.UtcNow >= nu);
        var checkBtn = new Button
        {
            Content = L10n.Text("使用本机名单核对"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = ip is not null && !_dropBusy && _dropRepo is not null,
            Margin = new Thickness(0, 0, 0, 6)
        };
        checkBtn.Click += async (_, _) => { if (ip is not null) await RunDropAsync(ip, update: false); };
        panel.Children.Add(checkBtn);

        var updateBtn = new Button
        {
            Content = L10n.Text("下载／更新所选地址族名单"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = ip is not null && canUpdate,
            Margin = new Thickness(0, 0, 0, 6)
        };
        updateBtn.Click += async (_, _) => { if (ip is not null) await RunDropAsync(ip, update: true); };
        panel.Children.Add(updateBtn);

        panel.Children.Add(new TextBlock
        {
            Text = L10n.Text("下载只请求官方 IPv4／IPv6 网段名单，不发送待核对 IP。未命中不代表绝对安全或无滥用历史。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 6)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        if (_dropSnapshot is { } snap)
        {
            var detail = new StackPanel();
            detail.Children.Add(NookUi.HyperlinkText("The Spamhaus Project · " + snap.Family.Title(), snap.Family.SourceUri().AbsoluteUri));
            if (snap.List is { } list)
            {
                detail.Children.Add(new TextBlock { Text = list.Copyright, FontSize = 11, TextWrapping = TextWrapping.Wrap });
                detail.Children.Add(NookUi.FactRow(L10n.Text("生成时间"), list.GeneratedAt.LocalDateTime.ToString("g", L10n.ResolvedCulture)));
                detail.Children.Add(NookUi.FactRow(L10n.Text("名单有效至"), list.ExpiresAt.LocalDateTime.ToString("g", L10n.ResolvedCulture)));
                detail.Children.Add(NookUi.FactRow(L10n.Text("网段记录数"), list.Entries.Count.ToString()));
                detail.Children.Add(NookUi.HyperlinkText(L10n.Text("数据使用条款"), list.Terms));
            }
            if (snap.DownloadedAt is { } dl) detail.Children.Add(NookUi.FactRow(L10n.Text("下载时间"), dl.LocalDateTime.ToString("g", L10n.ResolvedCulture)));
            if (snap.NextUpdate is { } nxt) detail.Children.Add(NookUi.FactRow(L10n.Text("下次可更新"), nxt.LocalDateTime.ToString("g", L10n.ResolvedCulture)));
            if (_dropResult is { } res && (DateTimeOffset.UtcNow - res.CheckedAt).TotalSeconds < 300)
            {
                detail.Children.Add(NookUi.FactRow(L10n.Text("本地核对时间"), res.CheckedAt.LocalDateTime.ToString("g", L10n.ResolvedCulture)));
                foreach (var m in res.Matches.Take(20))
                    detail.Children.Add(NookUi.SelectableText($"{m.Cidr} · {m.SblId} · {m.Registry}", 11, mono: true));
                if (res.Matches.Count > 20)
                    detail.Children.Add(new TextBlock { Text = L10n.Text("此处仅显示前二十条匹配记录。"), FontSize = 11 });
            }
            panel.Children.Add(NookUi.Disclosure(L10n.Text("名单来源与核对详情"), detail));
        }
        else
        {
            panel.Children.Add(new TextBlock { Text = L10n.Text("来源：The Spamhaus Project。没有名单时不作命中判断。"), FontSize = 11 }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        return panel;
    }

    private async Task RunIpQueryAsync()
    {
        if (!CanQueryIp || NormalizedIp is not { } ip) return;
        InvalidateIpResults();
        _ipInput = ip.Address;
        _ipBusy = true;
        _ipStartedAt = DateTimeOffset.UtcNow;
        _ipLastAttempt = DateTimeOffset.UtcNow;
        _ipCts = new CancellationTokenSource();
        var ct = _ipCts.Token;
        Render();

        var sources = new List<IpSource>();
        if (_regSelected) sources.Add(IpSource.Registration);
        if (_routingSelected) { sources.Add(IpSource.Network); sources.Add(IpSource.Prefix); }

        string? prefix = null;
        foreach (var src in sources)
        {
            if (ct.IsCancellationRequested) return;
            try
            {
                if (src == IpSource.Prefix && prefix is null)
                {
                    _ipEvidence[src] = new IpEvidence(src, ip, IpQueryState.Insufficient,
                        L10n.Text("尚无可核验的路由前缀，未向 Prefix Overview 发出请求。"), DateTimeOffset.UtcNow);
                    Render();
                    continue;
                }
                var res = await _ipClient.LookupAsync(ip, src, prefix, ct);
                if (ct.IsCancellationRequested) return;
                _ipEvidence[src] = res;
                if (res.Network is not null) prefix = res.Network.Prefix;
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception ex)
            {
                var safe = ex as IpCheckException ?? new IpCheckException(IpCheckErrorKind.Network);
                var st = safe.Kind switch
                {
                    IpCheckErrorKind.Authorization or IpCheckErrorKind.Payment => IpQueryState.NeedsConfiguration,
                    IpCheckErrorKind.Unavailable or IpCheckErrorKind.RateLimited or IpCheckErrorKind.UnapprovedRegistry => IpQueryState.Unavailable,
                    _ => IpQueryState.Failed
                };
                _ipEvidence[src] = new IpEvidence(src, ip, st, safe.Message, DateTimeOffset.UtcNow);
            }
            Render();
        }

        if (!ct.IsCancellationRequested)
        {
            _ipBusy = false;
            _ipNotice = L10n.Text("本次查询已结束；各来源独立判断，缺失或失败不代表无风险。");
            Render();
        }
    }

    private async Task RunDropAsync(PublicIp ip, bool update)
    {
        if (_dropRepo is null || _dropBusy) return;
        _dropCts?.Cancel();
        _dropCts = new CancellationTokenSource();
        var ct = _dropCts.Token;
        _dropBusy = true;
        _dropDownloading = update;
        _dropError = null;
        _dropResult = null;
        Render();

        var family = DropFamilyExtensions.ForIp(ip);
        try
        {
            var now = DateTimeOffset.UtcNow;
            var snap = update
                ? await _dropRepo.UpdateAsync(family, now, ct)
                : await _dropRepo.ReadAsync(family, now, ct);
            if (ct.IsCancellationRequested) return;
            _dropSnapshot = snap;
            if (!snap.Interrupted && snap.List is { } list && list.IsFresh(DateTimeOffset.UtcNow))
            {
                _dropResult = (ip, DateTimeOffset.UtcNow, list.Matches(ip));
            }
        }
        catch (OperationCanceledException) { return; }
        catch (Exception ex)
        {
            try { _dropSnapshot = await _dropRepo.ReadAsync(family, DateTimeOffset.UtcNow, CancellationToken.None); } catch { }
            _dropError = ex is DropException or IpCheckException ? ex.Message : new DropException(DropErrorKind.Cache).Message;
        }
        finally
        {
            if (!ct.IsCancellationRequested)
            {
                _dropBusy = false;
                _dropDownloading = false;
                Render();
            }
        }
    }

    private void InvalidateIpResults()
    {
        _ipCts?.Cancel();
        _ipCts = null;
        _ipBusy = false;
        _ipEvidence.Clear();
        _ipStartedAt = null;
        _ipNotice = null;
        _dropCts?.Cancel();
        _dropBusy = false;
        _dropResult = null;
        _dropError = null;
    }

    private string DropTitle()
    {
        if (_dropBusy) return L10n.Text(_dropDownloading ? "正在更新名单" : "正在本地核对");
        if (_dropError is not null || _dropSnapshot?.Interrupted == true) return L10n.Text("名单不可用");
        if (_dropSnapshot is null) return L10n.Text("尚无检测依据");
        if (_dropSnapshot.List is not { } list) return L10n.Text("尚未下载");
        if (!list.IsFresh(DateTimeOffset.UtcNow)) return L10n.Text("名单已过期");
        if (_dropResult is not { } r || (DateTimeOffset.UtcNow - r.CheckedAt).TotalSeconds >= 300)
            return L10n.Text(_dropResult is null ? "尚未核对" : "核对结果已过期");
        return L10n.Text(r.Matches.Count == 0 ? "未命中当前名单" : "命中 Spamhaus DROP");
    }

    private string DropExplanation()
    {
        if (_dropError is not null) return _dropError;
        if (_dropSnapshot?.Interrupted == true) return new DropException(DropErrorKind.Interrupted).Message;
        if (_dropResult is { } r && (DateTimeOffset.UtcNow - r.CheckedAt).TotalSeconds < 300)
        {
            return L10n.Text(r.Matches.Count == 0
                ? "这份有效名单未包含该 IP，不代表纯净、无恶意历史或住宅属性。"
                : "该 IP 属于 Spamhaus 列出的高风险网络段，不等于已证明它亲自实施攻击。");
        }
        if (_dropSnapshot?.List is { } list && !list.IsFresh(DateTimeOffset.UtcNow))
            return L10n.Text("当前名单已失效，请在冷却结束后主动更新，不能沿用旧判断。");
        return L10n.Text("使用本机名单核对，不向 Spamhaus 发送待查 IP。首次使用需主动下载名单。");
    }

    private static UIElement StageBlock(string title, DiagnosticStage stage)
    {
        var panel = new StackPanel();
        var top = new Grid();
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.Medium });
        var right = new StackPanel { Orientation = Orientation.Horizontal };
        right.Children.Add(new TextBlock { Text = StageLabel(stage.State), FontSize = 11 });
        if (stage.Milliseconds is { } ms)
            right.Children.Add(new TextBlock { Text = $"  {ms:F1} ms", FontSize = 11, FontFamily = NookUi.MonoFont }
                .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        Grid.SetColumn(right, 1);
        top.Children.Add(right);
        panel.Children.Add(top);
        panel.Children.Add(NookUi.Disclosure(L10n.Text("技术详情（服务器原文）"),
            NookUi.SelectableText(stage.Detail, 11, mono: true, foregroundKey: "SecondaryTextBrush")));
        return panel;
    }

    private static string StageLabel(string s) => s switch
    {
        "passed" => L10n.Text("通过"),
        "failed" => L10n.Text("失败"),
        "notRun" => L10n.Text("未运行"),
        "notApplicable" => L10n.Text("不适用"),
        _ => L10n.Text("未知")
    };

    private static string AccessStateText(string s) => s switch
    {
        "observed fingerprints from current user default authorized_keys only; other authorization sources unknown" =>
            L10n.Text("已读取默认授权文件的公钥指纹；其他授权来源未知。"),
        "default authorized_keys not observed; effective authorization unknown" =>
            L10n.Text("未发现默认授权文件；实际访问权限未知。"),
        _ => L10n.Text("默认授权文件无法确认；实际访问权限未知。")
    };

    private static string WarpInstallText(string v) => v switch
    {
        "cliAvailable" => L10n.Text("发现客户端 CLI，产品角色未核实"),
        "packageInstalled" => L10n.Text("软件包报告已安装"),
        "serviceObserved" => L10n.Text("发现服务配置，完整安装状态未知"),
        _ => L10n.Text("信息不足，无法确认安装状态")
    };

    private static string WarpConnText(string v) => v switch
    {
        "connected" => L10n.Text("客户端报告已连接"),
        "disconnected" => L10n.Text("客户端报告未连接"),
        "connecting" => L10n.Text("客户端报告正在连接"),
        "disconnecting" => L10n.Text("客户端报告正在断开"),
        _ => L10n.Text("未知／状态不可读取")
    };
}
