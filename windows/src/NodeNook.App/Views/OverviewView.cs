using System.Windows;
using System.Windows.Controls;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;
using NodeNook.Core.Models;
using NodeNook.Core.Store;

namespace NodeNook.App.Views;

public static class OverviewViewBuilder
{
    public static UIElement Build(NodeStore store, NodeConfiguration server)
    {
        var root = new StackPanel { Orientation = Orientation.Vertical };

        if (!string.IsNullOrWhiteSpace(server.Notes))
        {
            root.Children.Add(NookUi.SectionHeading(L10n.Text("服务器备注")));
            var notes = NookUi.SelectableText(server.Notes, 13);
            notes.Margin = new Thickness(0, 8, 0, 12);
            root.Children.Add(notes);
            root.Children.Add(NookUi.Divider(6));
        }

        if (store.Snapshots.TryGetValue(server.Id, out var snap))
        {
            var resHeading = NookUi.SectionHeading(L10n.Text("当前资源"));
            if (resHeading is FrameworkElement rh) rh.Margin = new Thickness(0, 6, 0, 12);
            root.Children.Add(resHeading);

            var memUsed = Math.Max(0L, snap.MemoryTotalBytes - snap.MemoryAvailableBytes);
            var diskUsed = Math.Max(0L, snap.DiskTotalBytes - snap.DiskAvailableBytes);
            var resourcesBox = new Border
            {
                Padding = new Thickness(16),
                CornerRadius = new CornerRadius(6),
                Margin = new Thickness(0, 0, 0, 14),
                Child = NookUi.ResponsiveColumns(
                    NookUi.ResourceMetric(L10n.Text("内存已用"), memUsed, snap.MemoryTotalBytes),
                    NookUi.ResourceMetric(L10n.Text("根磁盘已用"), diskUsed, snap.DiskTotalBytes))
            }.WithDynamicBrush(Border.BackgroundProperty, "SurfaceBrush");
            root.Children.Add(resourcesBox);
            root.Children.Add(NookUi.Divider(8));

            var leftSys = new StackPanel();
            leftSys.Children.Add(NookUi.SectionHeading(L10n.Text("系统概况")));
            var osRow = NookUi.FactRow(L10n.Text("操作系统"), snap.Os);
            if (osRow is FrameworkElement or) or.Margin = new Thickness(0, 10, 0, 4);
            leftSys.Children.Add(osRow);
            leftSys.Children.Add(NookUi.Divider(4));
            leftSys.Children.Add(NookUi.FactRow("CPU", L10n.Format("%@ · %d 核", snap.Cpu, snap.CpuCount)));
            leftSys.Children.Add(NookUi.Divider(4));
            leftSys.Children.Add(NookUi.FactRow(L10n.Text("运行时间"), L10n.Format("%d 小时", (int)(snap.UptimeSeconds / 3600))));

            var rightHealth = new StackPanel();
            rightHealth.Children.Add(NookUi.SectionHeading(L10n.Text("健康检查详情")));
            rightHealth.Children.Add(new TextBlock
            {
                Text = snap.Load,
                FontFamily = NookUi.MonoFont,
                FontSize = 21,
                FontWeight = FontWeights.Medium,
                Margin = new Thickness(0, 10, 0, 4)
            });
            rightHealth.Children.Add(new TextBlock
            {
                Text = L10n.Text("系统负载（1 / 5 / 15 分钟）"),
                FontSize = 11,
                Margin = new Thickness(0, 0, 0, 10)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            rightHealth.Children.Add(NookUi.Divider(4));

            var ntpLabel = snap.NtpSynchronized.HasValue
                ? L10n.Text(snap.NtpSynchronized.Value ? "已同步" : "尚未同步")
                : L10n.Text("未知");
            rightHealth.Children.Add(NookUi.FactRow(L10n.Text("NTP 实际同步"), ntpLabel));

            if (!string.IsNullOrEmpty(snap.Health))
            {
                var headerKey = snap.Health == "No sampled resource or time-sync warnings (not a security audit)"
                    ? "本次采样未发现资源或时间同步警告"
                    : "健康检查有提示，请查看详情";
                rightHealth.Children.Add(NookUi.Disclosure(
                    L10n.Text(headerKey),
                    NookUi.SelectableText(snap.Health, 11, foregroundKey: "SecondaryTextBrush")));
            }

            var bottomCols = NookUi.ResponsiveColumns(leftSys, rightHealth);
            if (bottomCols is FrameworkElement bc) bc.Margin = new Thickness(0, 10, 0, 0);
            root.Children.Add(bottomCols);
        }
        else
        {
            var empty = new StackPanel
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 56, 0, 56),
                MaxWidth = 440
            };
            empty.Children.Add(new TextBlock
            {
                Text = L10n.Text("尚未读取 · 通过 SSH 获取当前状态"),
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                HorizontalAlignment = HorizontalAlignment.Center,
                TextAlignment = TextAlignment.Center
            });
            empty.Children.Add(new TextBlock
            {
                Text = L10n.Text("读取后显示系统、资源用量和运行状态。服务器需支持 SSH、Linux 和 Python 3。"),
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center,
                Margin = new Thickness(0, 8, 0, 0)
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
            root.Children.Add(empty);
        }

        return root;
    }
}
