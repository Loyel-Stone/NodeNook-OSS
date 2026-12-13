using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using NodeNook.App.Controls;
using NodeNook.Core.Localization;

namespace NodeNook.App.Dialogs;

public sealed class AboutWindow : Window
{
    private readonly TextBox _contentBox;
    private readonly StackPanel _tabs;
    private bool _showingLicense;

    public AboutWindow()
    {
        Title = L10n.Text("关于 NodeNook");
        Width = 570;
        Height = 500;
        MinWidth = 420;
        MinHeight = 360;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;

        var grid = new Grid { Margin = new Thickness(22) };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var header = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 14) };
        try
        {
            var img = new Image
            {
                Source = new BitmapImage(new Uri("pack://application:,,,/Assets/app-icon.png")),
                Width = 48,
                Height = 48,
                Margin = new Thickness(0, 0, 12, 0)
            };
            header.Children.Add(img);
        }
        catch { }

        var titleStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        titleStack.Children.Add(new TextBlock { Text = "NodeNook", FontSize = 18, FontWeight = FontWeights.Bold });
        titleStack.Children.Add(new TextBlock { Text = "2.0.0 · Windows Edition", FontSize = 12 }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        header.Children.Add(titleStack);
        Grid.SetRow(header, 0);
        grid.Children.Add(header);

        _tabs = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 10) };
        Grid.SetRow(_tabs, 1);
        grid.Children.Add(_tabs);

        var div = NookUi.Divider(0);
        Grid.SetRow(div, 2);
        grid.Children.Add(div);

        _contentBox = new TextBox
        {
            IsReadOnly = true,
            BorderThickness = new Thickness(0),
            Background = System.Windows.Media.Brushes.Transparent,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Margin = new Thickness(0, 10, 0, 0),
            FontSize = 12
        };
        Grid.SetRow(_contentBox, 3);
        grid.Children.Add(_contentBox);

        Content = grid;
        Render();
    }

    private void Render()
    {
        _tabs.Children.Clear();
        _tabs.Children.Add(NookUi.MakeTabButton(L10n.Text("使用声明"), !_showingLicense, () => { _showingLicense = false; Render(); }));
        _tabs.Children.Add(NookUi.MakeTabButton(L10n.Text("MIT 许可证"), _showingLicense, () => { _showingLicense = true; Render(); }));

        var file = _showingLicense ? "LICENSE.txt" : "DISCLAIMER.md";
        var full = Path.Combine(AppContext.BaseDirectory, "Assets", "Legal", file);
        _contentBox.FontFamily = _showingLicense ? NookUi.MonoFont : FontFamily;
        _contentBox.Text = File.Exists(full)
            ? File.ReadAllText(full)
            : L10n.Text("此构建未包含所选法律文档。");
    }
}
