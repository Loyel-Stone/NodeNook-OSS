using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using NodeNook.App.Controls;
using NodeNook.App.Dialogs;
using NodeNook.App.Services;
using NodeNook.Core.Localization;
using NodeNook.Core.Storage;
using NodeNook.Core.Store;

namespace NodeNook.App.Views;

public static class SettingsViewBuilder
{
    public static UIElement Build(
        Window owner,
        NodeStore store,
        AppPreferences preferences,
        bool autoRefresh,
        Action<bool> setAutoRefresh)
    {
        var root = new StackPanel { Orientation = Orientation.Vertical };

        // Left: Preferences
        var prefPanel = new StackPanel();
        prefPanel.Children.Add(NookUi.SectionHeading(L10n.Text("偏好设置")));

        var langLabel = new TextBlock { Text = L10n.Text("语言"), FontSize = 12, Margin = new Thickness(0, 12, 0, 4) };
        var langCombo = new ComboBox { Width = 200, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 10) };
        langCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("跟随系统"), Tag = "system" });
        langCombo.Items.Add(new ComboBoxItem { Content = "English", Tag = "en" });
        langCombo.Items.Add(new ComboBoxItem { Content = "简体中文", Tag = "zh-Hans" });
        SelectTag(langCombo, preferences.Language);
        langCombo.SelectionChanged += (_, _) =>
        {
            if ((langCombo.SelectedItem as ComboBoxItem)?.Tag is string tag) preferences.Language = tag;
        };
        prefPanel.Children.Add(langLabel);
        prefPanel.Children.Add(langCombo);

        var appLabel = new TextBlock { Text = L10n.Text("外观"), FontSize = 12, Margin = new Thickness(0, 0, 0, 4) };
        var appCombo = new ComboBox { Width = 200, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 12) };
        appCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("跟随系统"), Tag = "system" });
        appCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("浅色"), Tag = "light" });
        appCombo.Items.Add(new ComboBoxItem { Content = L10n.Text("深色"), Tag = "dark" });
        SelectTag(appCombo, preferences.Appearance);
        appCombo.SelectionChanged += (_, _) =>
        {
            if ((appCombo.SelectedItem as ComboBoxItem)?.Tag is string tag) preferences.Appearance = tag;
        };
        prefPanel.Children.Add(appLabel);
        prefPanel.Children.Add(appCombo);

        var autoCheck = new CheckBox
        {
            Content = L10n.Text("每分钟只读刷新所选服务器"),
            IsChecked = autoRefresh
        };
        autoCheck.Checked += (_, _) => setAutoRefresh(true);
        autoCheck.Unchecked += (_, _) => setAutoRefresh(false);
        prefPanel.Children.Add(autoCheck);

        // Right: Encrypted Backup
        var backupPanel = new StackPanel();
        backupPanel.Children.Add(NookUi.SectionHeading(L10n.Text("加密备份"),
            L10n.Text("备份包含服务器配置，不包含密码或私钥。恢复后需重新配置本机凭据。")));

        var passLabel = new TextBlock { Text = L10n.Text("备份口令（至少 12 个字符）"), FontSize = 12, Margin = new Thickness(0, 12, 0, 4) };
        var passBox = new PasswordBox { Width = 300, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 8) };
        var confirmLabel = new TextBlock { Text = L10n.Text("导出口令确认"), FontSize = 12, Margin = new Thickness(0, 0, 0, 4) };
        var confirmBox = new PasswordBox { Width = 300, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 0, 0, 12) };
        backupPanel.Children.Add(passLabel);
        backupPanel.Children.Add(passBox);
        backupPanel.Children.Add(confirmLabel);
        backupPanel.Children.Add(confirmBox);

        var exportBtn = new Button
        {
            Content = L10n.Text("加密导出服务器配置…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = store.StorageReady && !store.Busy,
            Margin = new Thickness(0, 0, 0, 8)
        };
        exportBtn.Click += (_, _) =>
        {
            if (passBox.Password != confirmBox.Password)
            {
                store.Notice = L10n.Text("两次备份口令不一致。");
                return;
            }
            var dlg = new SaveFileDialog
            {
                FileName = "NodeNookPublic-servers.encrypted.json",
                Filter = "Encrypted Backup (*.json)|*.json|All Files (*.*)|*.*"
            };
            if (dlg.ShowDialog(owner) != true) return;
            try
            {
                var plain = LocalWorkspaceBackup.EncodeArchive(store.Servers);
                var encrypted = LocalWorkspaceEncryption.Encrypt(plain, passBox.Password);
                LocalWorkspaceBackup.WriteAtomic(encrypted, dlg.FileName);
                passBox.Password = string.Empty;
                confirmBox.Password = string.Empty;
                store.Notice = L10n.Text("配置已导出。请妥善保管其中的服务器信息。");
            }
            catch (Exception ex) { store.Notice = ex.Message; }
        };

        var importBtn = new Button
        {
            Content = L10n.Text("解密导入公开版配置…"),
            HorizontalAlignment = HorizontalAlignment.Left,
            IsEnabled = store.StorageReady && !store.Busy
        };
        importBtn.Click += (_, _) =>
        {
            var dlg = new OpenFileDialog
            {
                Multiselect = false,
                Filter = "Encrypted Backup (*.json)|*.json|All Files (*.*)|*.*"
            };
            if (dlg.ShowDialog(owner) != true) return;
            try
            {
                var data = LocalWorkspaceBackup.ReadData(dlg.FileName, LocalWorkspaceEncryption.MaximumEnvelopeBytes);
                var plain = LocalWorkspaceEncryption.Decrypt(data, passBox.Password);
                var archive = LocalWorkspaceBackup.DecodeArchive(plain);
                store.ImportMetadata(archive);
                passBox.Password = string.Empty;
                confirmBox.Password = string.Empty;
            }
            catch (Exception ex) { store.Notice = ex.Message; }
        };

        backupPanel.Children.Add(exportBtn);
        backupPanel.Children.Add(importBtn);

        root.Children.Add(NookUi.ResponsiveColumns(prefPanel, backupPanel, 340));
        root.Children.Add(NookUi.Divider(18));

        var privacyText = NookUi.SelectableText(
            L10n.Text("数据目录：~/Library/Application Support/NodeNookPublic\nSSH 密码保存在此版本独立的钥匙串命名空间。备份只包含服务器配置，不包含密码或私钥。"),
            12, foregroundKey: "SecondaryTextBrush");
        root.Children.Add(NookUi.Disclosure(L10n.Text("数据与隐私"), privacyText));

        var aboutBtn = new Button
        {
            Content = L10n.Text("关于 NodeNook"),
            HorizontalAlignment = HorizontalAlignment.Left,
            Margin = new Thickness(0, 12, 0, 0)
        };
        aboutBtn.Click += (_, _) => new AboutWindow { Owner = owner }.ShowDialog();
        root.Children.Add(aboutBtn);

        return root;
    }

    private static void SelectTag(ComboBox combo, string tag)
    {
        foreach (ComboBoxItem item in combo.Items)
        {
            if (Equals(item.Tag, tag)) { combo.SelectedItem = item; return; }
        }
        combo.SelectedIndex = 0;
    }
}
