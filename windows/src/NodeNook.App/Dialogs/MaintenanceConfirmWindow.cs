using System.Windows;
using System.Windows.Controls;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;

namespace NodeNook.App.Dialogs;

public sealed class MaintenanceConfirmWindow : Window
{
    public MaintenanceConfirmWindow(NodeConfiguration server, IReadOnlyList<string> summary)
    {
        Title = L10n.Text("确认执行范围");
        Width = 580;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;

        var root = new StackPanel { Margin = new Thickness(24) };
        root.Children.Add(new TextBlock
        {
            Text = L10n.Text("确认执行范围"),
            FontSize = 18,
            FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 6)
        });
        root.Children.Add(new TextBlock
        {
            Text = $"{server.Name} · {server.SshEndpoint}",
            FontFamily = NookUi.MonoFont,
            FontSize = 12,
            Margin = new Thickness(0, 0, 0, 12)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        root.Children.Add(NookUi.Divider(4));

        var list = new StackPanel { Margin = new Thickness(0, 8, 0, 12) };
        foreach (var item in summary)
        {
            list.Children.Add(new TextBlock
            {
                Text = "✓  " + L10n.Text(item),
                FontSize = 13,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 3, 0, 3)
            });
        }
        root.Children.Add(list);

        root.Children.Add(new TextBlock
        {
            Text = L10n.Text("应用将使用已保存的登录方式执行所列操作。需要管理员权限；执行期间请等待，结果不确定时先读取状态。"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 16)
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));

        var footer = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var cancelBtn = new Button { Content = L10n.Text("取消"), IsCancel = true, Margin = new Thickness(0, 0, 8, 0) };
        cancelBtn.Click += (_, _) => { DialogResult = false; Close(); };
        var confirmBtn = new Button
        {
            Content = L10n.Text("授权并自动执行"),
            IsDefault = true,
            Style = Application.Current?.TryFindResource("NookPrimaryButton") as Style
        };
        confirmBtn.Click += (_, _) => { DialogResult = true; Close(); };

        footer.Children.Add(cancelBtn);
        footer.Children.Add(confirmBtn);
        root.Children.Add(footer);
        Content = root;
    }
}
