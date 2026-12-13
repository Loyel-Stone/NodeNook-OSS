using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.Json;

namespace NodeNook.Core.Localization;

public static class L10n
{
    private static readonly object Sync = new();
    private static readonly Dictionary<string, string> EnTable;
    private static readonly Dictionary<string, string> ZhTable;
    private static string _language = "system";

    public static event Action? LanguageChanged;

    static L10n()
    {
        EnTable = LoadTable("en.json");
        ZhTable = LoadTable("zh-Hans.json");
    }

    private static Dictionary<string, string> LoadTable(string fileName)
    {
        var assembly = typeof(L10n).Assembly;
        var resourceName = assembly.GetManifestResourceNames()
            .FirstOrDefault(n => n.EndsWith("." + fileName, StringComparison.OrdinalIgnoreCase))
            ?? throw new InvalidOperationException($"Missing localization resource: {fileName}");
        using var stream = assembly.GetManifestResourceStream(resourceName)!;
        return JsonSerializer.Deserialize<Dictionary<string, string>>(stream)
            ?? new Dictionary<string, string>(StringComparer.Ordinal);
    }

    public static IReadOnlyDictionary<string, string> EnglishKeys => EnTable;
    public static IReadOnlyDictionary<string, string> ChineseKeys => ZhTable;

    public static string Language
    {
        get { lock (Sync) return _language; }
        set
        {
            var normalized = value is "en" or "zh-Hans" ? value : "system";
            bool changed;
            lock (Sync)
            {
                changed = _language != normalized;
                _language = normalized;
            }
            if (changed) LanguageChanged?.Invoke();
        }
    }

    public static string ResolvedLanguage
    {
        get
        {
            var chosen = Language;
            if (chosen != "system") return chosen;
            var uiName = CultureInfo.CurrentUICulture.Name;
            return uiName.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "zh-Hans" : "en";
        }
    }

    public static CultureInfo ResolvedCulture =>
        ResolvedLanguage == "zh-Hans" ? CultureInfo.GetCultureInfo("zh-CN") : CultureInfo.GetCultureInfo("en-US");

    public static string Text(string key)
    {
        if (string.IsNullOrEmpty(key)) return key;
        var table = ResolvedLanguage == "zh-Hans" ? ZhTable : EnTable;
        return table.TryGetValue(key, out var value) ? value : key;
    }

    /// <summary>
    /// Formats inherited v2.0.0 printf-style templates (%@, %d, %s) as well as .NET placeholders.
    /// </summary>
    public static string Format(string key, params object?[] args)
    {
        var template = Text(key);
        if (args.Length == 0) return template;

        var sb = new StringBuilder(template.Length + 32);
        var argIndex = 0;
        var culture = ResolvedCulture;

        for (var i = 0; i < template.Length; i++)
        {
            if (template[i] == '%' && i + 1 < template.Length)
            {
                var next = template[i + 1];
                if (next == '%')
                {
                    sb.Append('%');
                    i++;
                    continue;
                }
                if (next is '@' or 'd' or 's' or 'i' or 'u')
                {
                    if (argIndex < args.Length)
                    {
                        var val = args[argIndex++];
                        sb.Append(val is IFormattable f ? f.ToString(null, culture) : val?.ToString() ?? string.Empty);
                    }
                    else
                    {
                        sb.Append('%').Append(next);
                    }
                    i++;
                    continue;
                }
            }
            sb.Append(template[i]);
        }

        return sb.ToString();
    }

    public static string FormatBytesBinary(long bytes)
    {
        if (bytes < 0) bytes = 0;
        string[] units = ["B", "KB", "MB", "GB", "TB"];
        double value = bytes;
        var unitIndex = 0;
        while (value >= 1024.0 && unitIndex < units.Length - 1)
        {
            value /= 1024.0;
            unitIndex++;
        }
        return unitIndex == 0
            ? $"{bytes} B"
            : $"{value.ToString(value >= 100 ? "0.#" : "0.##", ResolvedCulture)} {units[unitIndex]}";
    }

    public static string FormatBytesDecimal(long bytes)
    {
        if (bytes < 0) bytes = 0;
        string[] units = ["B", "KB", "MB", "GB", "TB"];
        double value = bytes;
        var unitIndex = 0;
        while (value >= 1000.0 && unitIndex < units.Length - 1)
        {
            value /= 1000.0;
            unitIndex++;
        }
        return unitIndex == 0
            ? $"{bytes} B"
            : $"{value.ToString(value >= 100 ? "0.#" : "0.##", ResolvedCulture)} {units[unitIndex]}";
    }
}
