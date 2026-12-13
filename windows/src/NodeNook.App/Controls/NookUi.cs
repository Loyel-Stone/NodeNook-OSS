using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using NodeNook.Core.Localization;

namespace NodeNook.App.Controls;

public static class NookUi
{
    public static readonly FontFamily MonoFont = new("Cascadia Mono, Consolas, Courier New");

    public static Brush Brush(string key) =>
        Application.Current?.TryFindResource(key) as Brush ?? Brushes.Gray;

    public static UIElement Divider(double topBottomMargin = 0) => new Border
    {
        Height = 1,
        Margin = new Thickness(0, topBottomMargin, 0, topBottomMargin),
        SnapsToDevicePixels = true
    }.WithDynamicBrush(Border.BackgroundProperty, "BorderBrushKey");

    public static UIElement SectionHeading(string title, string? subtitle = null)
    {
        var panel = new StackPanel { Orientation = Orientation.Vertical };
        panel.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap
        });
        if (!string.IsNullOrEmpty(subtitle))
        {
            panel.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 12,
                Margin = new Thickness(0, 4, 0, 0),
                TextWrapping = TextWrapping.Wrap
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        }
        return panel;
    }

    public static UIElement FactRow(string title, string value, bool mono = false)
    {
        var grid = new Grid { Margin = new Thickness(0, 5, 0, 5) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var label = new TextBlock
        {
            Text = title,
            FontSize = 13,
            Margin = new Thickness(0, 0, 16, 0),
            VerticalAlignment = VerticalAlignment.Top
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
        Grid.SetColumn(label, 0);

        var val = SelectableText(value, 13, mono, TextAlignment.Right);
        Grid.SetColumn(val, 1);

        grid.Children.Add(label);
        grid.Children.Add(val);
        return grid;
    }

    public static TextBox SelectableText(string text, double fontSize = 13, bool mono = false, TextAlignment alignment = TextAlignment.Left, string? foregroundKey = null)
    {
        var box = new TextBox
        {
            Text = text,
            IsReadOnly = true,
            MinHeight = 0,
            BorderThickness = new Thickness(0),
            Background = Brushes.Transparent,
            Padding = new Thickness(0),
            FontSize = fontSize,
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = alignment,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        if (mono) box.FontFamily = MonoFont;
        box.WithDynamicBrush(TextBox.ForegroundProperty, foregroundKey ?? "PrimaryTextBrush");
        return box;
    }

    public static UIElement ResourceMetric(string title, long used, long total)
    {
        double? fraction = total > 0 ? Math.Clamp((double)used / total, 0.0, 1.0) : null;
        var root = new StackPanel { Orientation = Orientation.Vertical };

        var top = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var titleTb = new TextBlock { Text = title, FontSize = 12, FontWeight = FontWeights.Medium }
            .WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
        top.Children.Add(titleTb);

        if (fraction is { } f)
        {
            var pct = new TextBlock
            {
                Text = Math.Round(f * 100).ToString("0") + "%",
                FontSize = 12,
                FontWeight = FontWeights.Medium
            }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush");
            Grid.SetColumn(pct, 1);
            top.Children.Add(pct);
        }
        root.Children.Add(top);

        var numbers = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 12) };
        numbers.Children.Add(new TextBlock
        {
            Text = L10n.FormatBytesBinary(used),
            FontSize = 26,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Bottom
        });
        numbers.Children.Add(new TextBlock
        {
            Text = " / " + L10n.FormatBytesBinary(total),
            FontSize = 12,
            Margin = new Thickness(4, 0, 0, 4),
            VerticalAlignment = VerticalAlignment.Bottom
        }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"));
        root.Children.Add(numbers);

        if (fraction is { } ratio)
        {
            var track = new Border
            {
                Height = 5,
                CornerRadius = new CornerRadius(2.5),
                ClipToBounds = true
            }.WithDynamicBrush(Border.BackgroundProperty, "TrackBrush");

            var barGrid = new Grid();
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.001, ratio), GridUnitType.Star) });
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.001, 1.0 - ratio), GridUnitType.Star) });

            var fill = new Border { CornerRadius = new CornerRadius(2.5) }
                .WithDynamicBrush(Border.BackgroundProperty, ratio > 0.85 ? "WarningBrush" : "MeterBrush");
            barGrid.Children.Add(fill);
            track.Child = barGrid;
            root.Children.Add(track);
        }

        return root;
    }

    public static UIElement ResponsiveColumns(UIElement leading, UIElement trailing, double minimumColumnWidth = 300)
    {
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        grid.Children.Add(leading);
        grid.Children.Add(trailing);

        void ApplyLayout(double width)
        {
            var paired = double.IsNaN(width) || width == 0 || width >= minimumColumnWidth * 2 + 24;
            if (paired)
            {
                grid.ColumnDefinitions[1].Width = new GridLength(24);
                grid.ColumnDefinitions[2].Width = new GridLength(1, GridUnitType.Star);
                Grid.SetColumn(leading, 0);
                Grid.SetRow(leading, 0);
                Grid.SetColumnSpan(leading, 1);
                Grid.SetColumn(trailing, 2);
                Grid.SetRow(trailing, 0);
                Grid.SetColumnSpan(trailing, 1);
                if (trailing is FrameworkElement fe) fe.Margin = new Thickness(0);
            }
            else
            {
                grid.ColumnDefinitions[1].Width = new GridLength(0);
                grid.ColumnDefinitions[2].Width = new GridLength(0);
                Grid.SetColumn(leading, 0);
                Grid.SetRow(leading, 0);
                Grid.SetColumnSpan(leading, 3);
                Grid.SetColumn(trailing, 0);
                Grid.SetRow(trailing, 1);
                Grid.SetColumnSpan(trailing, 3);
                if (trailing is FrameworkElement fe) fe.Margin = new Thickness(0, 18, 0, 0);
            }
        }

        ApplyLayout(minimumColumnWidth * 2 + 24);
        grid.SizeChanged += (_, e) => ApplyLayout(e.NewSize.Width);
        return grid;
    }

    public static Expander Disclosure(string header, UIElement content, bool expanded = false) => new()
    {
        Header = new TextBlock { Text = header, FontSize = 12 }.WithDynamicBrush(TextBlock.ForegroundProperty, "SecondaryTextBrush"),
        Content = new Border { Padding = new Thickness(0, 8, 0, 4), Child = content },
        IsExpanded = expanded,
        Margin = new Thickness(0, 4, 0, 4)
    };

    public static TextBlock HyperlinkText(string label, string url)
    {
        var tb = new TextBlock { FontSize = 12, Margin = new Thickness(0, 2, 0, 2), TextWrapping = TextWrapping.Wrap };
        var link = new Hyperlink(new Run(label)) { NavigateUri = new Uri(url) };
        link.RequestNavigate += (_, e) => OpenExternalUrl(e.Uri.AbsoluteUri);
        tb.Inlines.Add(link);
        return tb;
    }

    public static void OpenExternalUrl(string url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch
        {
            // Ignore shell open failures
        }
    }

    public static T WithDynamicBrush<T>(this T element, DependencyProperty prop, string resourceKey) where T : FrameworkElement
    {
        element.SetResourceReference(prop, resourceKey);
        return element;
    }

    public static Button MakeTabButton(string title, bool selected, Action onClick)
    {
        var btn = new Button
        {
            Content = title,
            FontSize = 13.5,
            FontWeight = selected ? FontWeights.SemiBold : FontWeights.Medium,
            Padding = new Thickness(12, 7, 12, 7),
            Margin = new Thickness(0, 0, 4, 0),
            Style = Application.Current?.TryFindResource("NookFlatButton") as Style
        };
        btn.WithDynamicBrush(Button.ForegroundProperty, selected ? "PrimaryTextBrush" : "SecondaryTextBrush");
        if (selected) btn.WithDynamicBrush(Button.BackgroundProperty, "SelectionBrush");
        btn.Click += (_, _) => onClick();
        return btn;
    }

    /// <summary>Original geometric linear two-unit server rack vector icon (MIT, aligned with macOS NodeNook sidebar).</summary>
    public static UIElement MakeServerRackIcon(string brushKey = "SecondaryTextBrush")
    {
        var canvas = new Canvas
        {
            Width = 16,
            Height = 16,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 10, 0),
            SnapsToDevicePixels = true
        };
        var outline = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse("M 2,2.5 H 14 A 1.2,1.2 0 0 1 15.2,3.7 V 6.3 A 1.2,1.2 0 0 1 14,7.5 H 2 A 1.2,1.2 0 0 1 0.8,6.3 V 3.7 A 1.2,1.2 0 0 1 2,2.5 Z M 2,9 H 14 A 1.2,1.2 0 0 1 15.2,10.2 V 12.8 A 1.2,1.2 0 0 1 14,14 H 2 A 1.2,1.2 0 0 1 0.8,12.8 V 10.2 A 1.2,1.2 0 0 1 2,9 Z"),
            StrokeThickness = 1.2,
            StrokeLineJoin = PenLineJoin.Round
        }.WithDynamicBrush(System.Windows.Shapes.Shape.StrokeProperty, brushKey);

        var indicators = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse("M 3.2,5 H 4.4 M 6.2,5 H 7.4 M 11.2,5 H 12.6 M 3.2,11.5 H 4.4 M 6.2,11.5 H 7.4 M 11.2,11.5 H 12.6"),
            StrokeThickness = 1.2,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round
        }.WithDynamicBrush(System.Windows.Shapes.Shape.StrokeProperty, brushKey);

        canvas.Children.Add(outline);
        canvas.Children.Add(indicators);
        return canvas;
    }

    public static UIElement MakeFileKindIcon(string kind)
    {
        var geom = kind switch
        {
            "dir" => "M 1.5,3.2 A 1,1 0 0 1 2.5,2.2 H 5.6 L 7.1,3.8 H 12.5 A 1,1 0 0 1 13.5,4.8 V 11.2 A 1,1 0 0 1 12.5,12.2 H 2.5 A 1,1 0 0 1 1.5,11.2 Z",
            "link" => "M 5.8,8.8 L 9.2,5.4 M 6.6,4.2 H 10.6 A 2.2,2.2 0 0 1 10.6,8.6 H 9.4 M 8.4,10.2 H 4.4 A 2.2,2.2 0 0 1 4.4,5.8 H 5.6",
            _ => "M 3.2,1.8 H 8.8 L 11.8,4.8 V 12.4 A 1,1 0 0 1 10.8,13.4 H 3.2 A 1,1 0 0 1 2.2,12.4 V 2.8 A 1,1 0 0 1 3.2,1.8 Z M 8.6,1.9 V 5 H 11.7"
        };
        return new System.Windows.Shapes.Path
        {
            Width = 14,
            Height = 14,
            Stretch = Stretch.Uniform,
            Data = Geometry.Parse(geom),
            StrokeThickness = 1.2,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 8, 0)
        }.WithDynamicBrush(System.Windows.Shapes.Shape.StrokeProperty, "SecondaryTextBrush");
    }
}
