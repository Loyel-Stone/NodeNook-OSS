using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using NodeNook.Core.Store;

namespace NodeNook.App.Dialogs;

public sealed class ServerEditorWindow : Window
{
    private readonly NodeStore _store;
    private readonly NodeConfiguration? _existing;
    private readonly TextBox _hostBox;
    private readonly TextBox _portBox;
    private readonly TextBox _userBox;
    private readonly PasswordBox _passwordBox;
    private readonly StackPanel _passwordRow;
    private readonly TextBox _nameBox;
    private readonly TextBox _notesBox;
    private readonly ComboBox _authCombo;
    private readonly TextBox _identityBox;
    private readonly StackPanel _identityPanel;
    private readonly Button _rescanButton;
    private readonly StackPanel _fingerprintPanel;
    private readonly TextBox _fingerprintText;
    private readonly TextBlock _progressLabel;
    private readonly TextBlock _errorLabel;
    private readonly Button _actionButton;

    private CancellationTokenSource? _scanCts;
    private (string Host, ushort Port, SshHostKey Key)? _observed;

    public NodeConfiguration? SavedServer { get; private set; }
    public bool ShouldPreflight { get; private set; }

    public ServerEditorWindow(NodeStore store, NodeConfiguration? existing)
    {
        _store = store;
        _existing = existing;

        Title = L10n.Text(existing is null ? "添加服务器" : "编辑服务器");
        Width = 560;
        SizeToContent = SizeToContent.Height;
        MaxHeight = 760;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;

        var initialAuth = existing is null
            ? "密码"
            : existing.UseAgent ? "SSH Agent" : (string.IsNullOrEmpty(existing.IdentityFile) ? "密码" : "密钥文件");

        var root = new StackPanel { Margin = new Thickness(24) };

        root.Children.Add(new TextBlock
        {
            Text = L10n.Text(existing is null ? "添加服务器" : "编辑服务器"),
            FontSize = 18,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 14)
        });

        // Login section
        root.Children.Add(FieldLabel(L10n.Text("服务器 IP")));
        _hostBox = new TextBox { Text = existing?.Host ?? string.Empty, Margin = new Thickness(0, 0, 0, 10) };
        root.Children.Add(_hostBox);

        var portUserGrid = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        portUserGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
        portUserGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
        portUserGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var portPanel = new StackPanel();
        portPanel.Children.Add(FieldLabel(L10n.Text("SSH 端口")));
        _portBox = new TextBox { Text = (existing?.SshPort ?? 22).ToString() };
        portPanel.Children.Add(_portBox);
        Grid.SetColumn(portPanel, 0);

        var userPanel = new StackPanel();
        userPanel.Children.Add(FieldLabel(L10n.Text("Linux 用户名")));
        _userBox = new TextBox { Text = existing?.SshUser ?? "root" };
        userPanel.Children.Add(_userBox);
        Grid.SetColumn(userPanel, 2);

        portUserGrid.Children.Add(portPanel);
        portUserGrid.Children.Add(userPanel);
        root.Children.Add(portUserGrid);

        _passwordRow = new StackPanel { Margin = new Thickness(0, 0, 0, 10) };
        _passwordRow.Children.Add(FieldLabel(L10n.Text(existing is null ? "SSH 密码" : "新密码（留空保留）")));
        _passwordBox = new PasswordBox();
        _passwordRow.Children.Add(_passwordBox);
        root.Children.Add(_passwordRow);

        // Optional metadata on Add
        _nameBox = new TextBox { Text = existing?.Name ?? string.Empty, Margin = new Thickness(0, 0, 0, 10) };
        _notesBox = new TextBox
        {
            Text = existing?.Notes ?? string.Empty,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Height = 56,
            VerticalContentAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 0, 0, 10)
        };
        if (existing is null)
        {
            root.Children.Add(FieldLabel(L10n.Text("名称（可选，默认使用 IP）")));
            root.Children.Add(_nameBox);
            root.Children.Add(FieldLabel(L10n.Text("备注（可选）")));
            root.Children.Add(_notesBox);
        }

        // Advanced Options disclosure
        var advPanel = new StackPanel();
        advPanel.Children.Add(FieldLabel(L10n.Text("认证方式")));
        _authCombo = new ComboBox { Margin = new Thickness(0, 0, 0, 10), Width = 220, HorizontalAlignment = HorizontalAlignment.Left };
        _authCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("密码"), Tag = "密码" });
        _authCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("密钥文件"), Tag = "密钥文件" });
        _authCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("SSH Agent"), Tag = "SSH Agent" });
        SelectAuth(initialAuth);
        advPanel.Children.Add(_authCombo);

        _identityPanel = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        _identityPanel.Children.Add(FieldLabel(L10n.Text("私钥绝对路径")));
        var idRow = new Grid();
        idRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        idRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
        idRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _identityBox = new TextBox { Text = existing?.IdentityFile ?? string.Empty };
        var browseKeyBtn = new Button { Content = L10n.Text("浏览") };
        browseKeyBtn.Click += (_, _) =>
        {
            var dlg = new OpenFileDialog { Title = L10n.Text("私钥绝对路径") };
            if (dlg.ShowDialog(this) == true) _identityBox.Text = dlg.FileName;
        };
        Grid.SetColumn(_identityBox, 0);
        Grid.SetColumn(browseKeyBtn, 2);
        idRow.Children.Add(_identityBox);
        idRow.Children.Add(browseKeyBtn);
        _identityPanel.Children.Add(idRow);
        _identityPanel.Children.Add(new TextBlock
        {
            Text = L10n.Text("加密私钥请先载入 SSH Agent。"),
            FontSize = 11,
            Margin = new Thickness(0, 4, 0, 0)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        advPanel.Children.Add(_identityPanel);

        _rescanButton = new Button
        {
            Content = L10n.Text("重新获取服务器指纹"),
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 4, 0, 0)
        };
        _rescanButton.Click += (_, _) => _ = DiscoverHostAsync();
        advPanel.Children.Add(_rescanButton);

        var advExpander = NookUi.Disclosure(L10n.Text("高级选项"), advPanel, expanded: initialAuth != "密码");
        root.Children.Add(advExpander);

        // Progress indicator
        _progressLabel = new TextBlock
        {
            Text = L10n.Text("正在获取服务器指纹…"),
            FontSize = 12,
            Margin = new Thickness(0, 8, 0, 0),
            Visibility = Visibility.Collapsed
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
        root.Children.Add(_progressLabel);

        // Fingerprint confirmation block
        _fingerprintPanel = new StackPanel { Margin = new Thickness(0, 10, 0, 4), Visibility = Visibility.Collapsed };
        _fingerprintPanel.Children.Add(new TextBlock
        {
            Text = L10n.Text("核对服务器指纹"),
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 4)
        });
        _fingerprintText = NookUi.SelectableText(string.Empty, 12, mono: true);
        _fingerprintPanel.Children.Add(_fingerprintText);
        _fingerprintPanel.Children.Add(new TextBlock
        {
            Text = L10n.Text("请与 VPS 服务商控制台或其他独立可信来源的指纹核对，完全一致才继续。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 4, 0, 6)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var helpContent = new StackPanel();
        helpContent.Children.Add(new TextBlock
        {
            Text = L10n.Text("可在 VPS 服务商控制台运行下面的只读命令。"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        helpContent.Children.Add(NookUi.SelectableText("ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub", 11, mono: true));
        _fingerprintPanel.Children.Add(NookUi.Disclosure(L10n.Text("如何查看控制台指纹"), helpContent));
        root.Children.Add(_fingerprintPanel);

        // Error label
        _errorLabel = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 8, 0, 0),
            Visibility = Visibility.Collapsed
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "DangerBrush");
        root.Children.Add(_errorLabel);

        // Footer buttons
        var footer = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 16, 0, 0)
        };
        var cancelBtn = new Button { Content = L10n.Text("取消"), IsCancel = true, Margin = new Thickness(0, 0, 8, 0) };
        cancelBtn.Click += (_, _) => { _scanCts?.Cancel(); DialogResult = false; Close(); };

        _actionButton = new Button
        {
            IsDefault = true,
            Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style
        };
        _actionButton.Click += (_, _) => OnPrimaryAction();

        footer.Children.Add(cancelBtn);
        footer.Children.Add(_actionButton);
        root.Children.Add(footer);

        Content = new ScrollViewer { Content = root, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

        _hostBox.TextChanged += (_, _) => OnEndpointChanged();
        _portBox.TextChanged += (_, _) => OnEndpointChanged();
        _authCombo.SelectionChanged += (_, _) => UpdateVisibility();
        Closed += (_, _) => _scanCts?.Cancel();

        UpdateVisibility();
    }

    private string SelectedAuth => (_authCombo.SelectedItem as ComboBoxItem)?.Tag as string ?? "密码";

    private void SelectAuth(string tag)
    {
        foreach (ComboBoxItem item in _authCombo.Items)
        {
            if (Equals(item.Tag, tag)) { _authCombo.SelectedItem = item; return; }
        }
        _authCombo.SelectedIndex = 0;
    }

    private (string Host, ushort Port)? CurrentEndpoint
    {
        get
        {
            var host = _hostBox.Text.Trim();
            if (ushort.TryParse(_portBox.Text.Trim(), out var port) && port > 0 && !string.IsNullOrEmpty(host))
                return (host, port);
            return null;
        }
    }

    private SshHostKey? SavedPin
    {
        get
        {
            if (_existing is null || CurrentEndpoint is not { } ep) return null;
            if (_existing.Host == ep.Host && _existing.SshPort == ep.Port) return _existing.ParsedHostKey;
            return null;
        }
    }

    private SshHostKey? ObservedPin
    {
        get
        {
            if (_observed is not { } obs || CurrentEndpoint is not { } ep) return null;
            return obs.Host == ep.Host && obs.Port == ep.Port ? obs.Key : null;
        }
    }

    private void OnEndpointChanged()
    {
        _observed = null;
        _errorLabel.Visibility = Visibility.Collapsed;
        UpdateVisibility();
    }

    private void UpdateVisibility()
    {
        var auth = SelectedAuth;
        _passwordRow.Visibility = auth == "密码" ? Visibility.Visible : Visibility.Collapsed;
        if (auth != "密码") _passwordBox.Password = string.Empty;
        _identityPanel.Visibility = auth == "密钥文件" ? Visibility.Visible : Visibility.Collapsed;

        var scanning = _scanCts is not null;
        _progressLabel.Visibility = scanning ? Visibility.Visible : Visibility.Collapsed;
        _hostBox.IsEnabled = !scanning;
        _portBox.IsEnabled = !scanning;
        _userBox.IsEnabled = !scanning;
        _passwordBox.IsEnabled = !scanning;
        _authCombo.IsEnabled = !scanning;
        _identityBox.IsEnabled = !scanning;

        var obs = ObservedPin;
        var saved = SavedPin;
        _fingerprintPanel.Visibility = obs is not null ? Visibility.Visible : Visibility.Collapsed;
        if (obs is not null) _fingerprintText.Text = obs.Fingerprint;
        _rescanButton.Visibility = saved is not null && obs is null ? Visibility.Visible : Visibility.Collapsed;
        _rescanButton.IsEnabled = !scanning;

        if (obs is not null)
        {
            _actionButton.Content = L10n.Text("指纹一致，保存并预检");
            _actionButton.IsEnabled = !scanning;
        }
        else if (saved is not null)
        {
            _actionButton.Content = L10n.Text("保存");
            _actionButton.IsEnabled = !scanning;
        }
        else
        {
            _actionButton.Content = L10n.Text("获取服务器指纹");
            _actionButton.IsEnabled = !scanning && !string.IsNullOrWhiteSpace(_hostBox.Text);
        }
    }

    private void OnPrimaryAction()
    {
        if (ObservedPin is { } obs) SaveServer(obs, preflight: true);
        else if (SavedPin is { } saved) SaveServer(saved, preflight: false);
        else _ = DiscoverHostAsync();
    }

    private (string Host, ushort Port, string User) ValidateEndpoint()
    {
        var host = _hostBox.Text.Trim();
        var user = _userBox.Text.Trim();
        NodeConfiguration.ValidateAddress(host, user);
        if (!ushort.TryParse(_portBox.Text.Trim(), out var port) || port == 0)
            throw NodeNookException.Configuration("SSH 端口无效。");
        if (SelectedAuth == "密码" && _existing is null && string.IsNullOrEmpty(_passwordBox.Password))
            throw new MaintenanceException(MaintenanceErrorKind.InvalidPassword);
        if (SelectedAuth == "密钥文件" && string.IsNullOrWhiteSpace(_identityBox.Text))
            throw NodeNookException.Configuration("请填写私钥文件路径。");
        return (host, port, user);
    }

    private async Task DiscoverHostAsync()
    {
        if (_scanCts is not null) return;
        _errorLabel.Visibility = Visibility.Collapsed;
        try
        {
            var ep = ValidateEndpoint();
            _scanCts = new CancellationTokenSource();
            UpdateVisibility();
            try
            {
                var key = await _store.ObserveHostKeyAsync(ep.Host, ep.Port, _scanCts.Token);
                if (CurrentEndpoint is { } current && current.Host == ep.Host && current.Port == ep.Port)
                {
                    _observed = (ep.Host, ep.Port, key);
                }
            }
            catch (OperationCanceledException)
            {
                // Cancelled
            }
            catch (Exception ex)
            {
                ShowError(ex.Message);
            }
            finally
            {
                _scanCts.Dispose();
                _scanCts = null;
                UpdateVisibility();
            }
        }
        catch (Exception ex)
        {
            ShowError(ex.Message);
        }
    }

    private void SaveServer(SshHostKey pin, bool preflight)
    {
        try
        {
            var ep = ValidateEndpoint();
            var label = _nameBox.Text.Trim();
            var usesDefaultName = string.IsNullOrEmpty(label) || (_existing is not null && _existing.Name == _existing.Host);
            var node = new NodeConfiguration
            {
                Id = _existing?.Id ?? Guid.NewGuid(),
                Name = _existing is null ? (string.IsNullOrEmpty(label) ? ep.Host : label) : (usesDefaultName ? ep.Host : _existing.Name),
                Notes = _existing is null ? (string.IsNullOrWhiteSpace(_notesBox.Text) ? null : _notesBox.Text.Trim()) : _existing.Notes,
                Host = ep.Host,
                SshPort = ep.Port,
                SshUser = ep.User,
                SshHostKey = pin.PublicKey,
                IdentityFile = SelectedAuth == "密钥文件" ? _identityBox.Text.Trim() : null,
                UseAgent = SelectedAuth == "SSH Agent"
            };
            _store.Save(node, SelectedAuth == "密码" ? _passwordBox.Password : null);
            SavedServer = node;
            ShouldPreflight = preflight;
            DialogResult = true;
            Close();
        }
        catch (Exception ex)
        {
            ShowError(ex.Message);
        }
    }

    private void ShowError(string message)
    {
        _errorLabel.Text = message;
        _errorLabel.Visibility = Visibility.Visible;
    }

    private static TextBlock FieldLabel(string text) => new()
    {
        Text = text,
        FontSize = 12,
        Margin = new Thickness(0, 0, 0, 4)
    };
}
