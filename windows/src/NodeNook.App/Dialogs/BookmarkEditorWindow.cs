using System.Windows;
using System.Windows.Controls;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;

namespace NodeNook.App.Dialogs;

public sealed class BookmarkEditorWindow : Window
{
    public WorkspaceBookmark? SavedBookmark { get; private set; }

    public BookmarkEditorWindow(
        WorkspaceBookmarkKind kind,
        NodeConfiguration server,
        WorkspaceBookmark? existing = null,
        string? initialService = null,
        IReadOnlyList<WorkspaceBookmark>? availablePanels = null)
    {
        var titleKey = kind switch
        {
            WorkspaceBookmarkKind.Command => existing is null ? "添加命令" : "编辑命令",
            WorkspaceBookmarkKind.Panel => existing is null ? "添加面板" : "编辑面板",
            _ => existing is null ? "添加已有应用" : "编辑已有应用"
        };

        Title = L10n.Text(titleKey);
        Width = 460;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;

        var root = new StackPanel { Margin = new Thickness(22) };
        root.Children.Add(new TextBlock
        {
            Text = L10n.Text(titleKey),
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 4)
        });
        root.Children.Add(new TextBlock
        {
            Text = server.Name,
            FontSize = 12,
            Margin = new Thickness(0, 0, 0, 12)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        root.Children.Add(new TextBlock { Text = L10n.Text("名称"), FontSize = 12, Margin = new Thickness(0, 0, 0, 4) });
        var nameBox = new TextBox { Text = existing?.Name ?? initialService ?? string.Empty, Margin = new Thickness(0, 0, 0, 10) };
        root.Children.Add(nameBox);

        var valueLabel = kind switch
        {
            WorkspaceBookmarkKind.Command => L10n.Text("命令"),
            WorkspaceBookmarkKind.Panel => L10n.Text("HTTP 或 HTTPS 地址"),
            _ => L10n.Text("systemd 服务名称")
        };
        root.Children.Add(new TextBlock { Text = valueLabel, FontSize = 12, Margin = new Thickness(0, 0, 0, 4) });

        var valueBox = new TextBox
        {
            Text = existing?.Value ?? initialService ?? string.Empty,
            Margin = new Thickness(0, 0, 0, 6)
        };
        if (kind == WorkspaceBookmarkKind.Command)
        {
            valueBox.FontFamily = NookUi.MonoFont;
            valueBox.AcceptsReturn = true;
            valueBox.TextWrapping = TextWrapping.Wrap;
            valueBox.Height = 88;
            valueBox.VerticalContentAlignment = VerticalAlignment.Top;
        }
        root.Children.Add(valueBox);

        if (kind == WorkspaceBookmarkKind.Command)
        {
            root.Children.Add(new TextBlock
            {
                Text = L10n.Text("命令保存在本机，请不要把密码或令牌写入收藏。"),
                FontSize = 11,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 10)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }

        ComboBox? panelCombo = null;
        if (kind == WorkspaceBookmarkKind.Service && availablePanels is { Count: > 0 })
        {
            root.Children.Add(new TextBlock { Text = L10n.Text("管理面板"), FontSize = 12, Margin = new Thickness(0, 4, 0, 4) });
            panelCombo = new ComboBox { Margin = new Thickness(0, 0, 0, 10) };
            panelCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("无"), Tag = null });
            foreach (var p in availablePanels)
            {
                panelCombo.Items.Add(new ComboBoxItem { Content = p.Name, Tag = p.Id });
            }
            panelCombo.SelectedIndex = 0;
            if (existing?.PanelId is { } pid)
            {
                foreach (ComboBoxItem item in panelCombo.Items)
                {
                    if (item.Tag is Guid g && g == pid) { panelCombo.SelectedItem = item; break; }
                }
            }
            root.Children.Add(panelCombo);
        }

        root.Children.Add(new TextBlock { Text = L10n.Text("备注"), FontSize = 12, Margin = new Thickness(0, 4, 0, 4) });
        var notesBox = new TextBox { Text = existing?.Notes ?? string.Empty, Margin = new Thickness(0, 0, 0, 8) };
        root.Children.Add(notesBox);

        var errText = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(0, 4, 0, 8)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "DangerBrush");
        root.Children.Add(errText);

        var footer = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 10, 0, 0)
        };
        var cancelBtn = new Button { Content = L10n.Text("取消"), IsCancel = true, Margin = new Thickness(0, 0, 8, 0) };
        cancelBtn.Click += (_, _) => { DialogResult = false; Close(); };
        var saveBtn = new Button
        {
            Content = L10n.Text("保存"),
            IsDefault = true,
            Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style
        };
        saveBtn.Click += (_, _) =>
        {
            try
            {
                var record = new WorkspaceBookmark
                {
                    Id = existing?.Id ?? Guid.NewGuid(),
                    Kind = kind,
                    Name = nameBox.Text,
                    Value = valueBox.Text,
                    Notes = notesBox.Text,
                    PanelId = (panelCombo?.SelectedItem as ComboBoxItem)?.Tag as Guid?
                };
                record.Validate();
                SavedBookmark = record;
                DialogResult = true;
                Close();
            }
            catch (Exception ex)
            {
                errText.Text = ex.Message;
                errText.Visibility = Visibility.Visible;
            }
        };
        footer.Children.Add(cancelBtn);
        footer.Children.Add(saveBtn);
        root.Children.Add(footer);

        Content = root;
    }
}
