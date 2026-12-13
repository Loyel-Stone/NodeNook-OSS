using System.Windows;
using System.Windows.Controls;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using NodeNook.Core.Store;

namespace NodeNook.App.Dialogs;

public sealed class ServerMetadataWindow : Window
{
    public ServerMetadataWindow(NodeStore store, NodeConfiguration server)
    {
        Title = L10n.Text("编辑名称和备注");
        Width = 460;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;

        var root = new StackPanel { Margin = new Thickness(22) };
        root.Children.Add(new TextBlock
        {
            Text = L10n.Text("编辑名称和备注"),
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 4)
        });
        root.Children.Add(new TextBlock
        {
            Text = server.Host,
            FontFamily = NookUi.MonoFont,
            FontSize = 12,
            Margin = new Thickness(0, 0, 0, 12)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        root.Children.Add(new TextBlock { Text = L10n.Text("名称（可选，默认使用 IP）"), FontSize = 12, Margin = new Thickness(0, 0, 0, 4) });
        var nameBox = new TextBox
        {
            Text = server.Name == server.Host ? string.Empty : server.Name,
            Margin = new Thickness(0, 0, 0, 12)
        };
        root.Children.Add(nameBox);

        root.Children.Add(new TextBlock { Text = L10n.Text("备注（可选）"), FontSize = 12, Margin = new Thickness(0, 0, 0, 4) });
        var notesBox = new TextBox
        {
            Text = server.Notes ?? string.Empty,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Height = 72,
            VerticalContentAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 0, 0, 8)
        };
        root.Children.Add(notesBox);

        var issueText = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(0, 0, 0, 8)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "DangerBrush");
        root.Children.Add(issueText);

        var footer = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 8, 0, 0)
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
                store.SaveServerMetadata(server.Id, nameBox.Text, notesBox.Text);
                DialogResult = true;
                Close();
            }
            catch (Exception ex)
            {
                issueText.Text = ex.Message;
                issueText.Visibility = Visibility.Visible;
            }
        };
        footer.Children.Add(cancelBtn);
        footer.Children.Add(saveBtn);
        root.Children.Add(footer);

        Content = root;
    }
}
