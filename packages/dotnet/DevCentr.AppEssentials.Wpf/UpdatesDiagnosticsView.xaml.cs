using System.Windows;
using System.Windows.Controls;

namespace DevCentr.AppEssentials.Wpf;

public partial class UpdatesDiagnosticsView : UserControl
{
    private AppEssentialsController? _controller;

    public UpdatesDiagnosticsView()
    {
        InitializeComponent();
    }

    public void Bind(AppEssentialsController controller)
    {
        if (_controller is not null) _controller.StateChanged -= OnStateChanged;
        _controller = controller;
        _controller.StateChanged += OnStateChanged;
        RefreshUi();
    }

    private void OnStateChanged() => Dispatcher.Invoke(RefreshUi);

    private void RefreshUi()
    {
        if (_controller is null) return;
        var snap = _controller.Snapshot();
        VersionBadge.Text = $"v{snap.CurrentVersion}";
        ChannelBadge.Text = $"channel: {snap.InstallChannel}";
        BuildMetaText.Text = $"Build {snap.BuildId} · {snap.Triplet} · {snap.DaemonStatus}";
        StatusText.Text = snap.StatusMessage;
        CheckBtn.IsEnabled = !snap.Busy;
        InstallBtn.Visibility = snap.CanApply ? Visibility.Visible : Visibility.Collapsed;
        InstallBtn.IsEnabled = !snap.Busy;
        AutoCheckBox.IsChecked = snap.AutoCheckEnabled;
        VerboseLogBox.IsChecked = snap.VerboseLogging;
        DebugPreviewBox.Text = snap.DebugReportMarkdown;
        LogPathText.Text = $"Log file: {snap.LogFilePath}";
        LogsDirText.Text = $"Logs folder: {snap.LogsDir}";
    }

    private async void OnCheckClicked(object sender, RoutedEventArgs e)
    {
        if (_controller is not null) await _controller.CheckForUpdatesAsync();
    }

    private async void OnInstallClicked(object sender, RoutedEventArgs e)
    {
        if (_controller is not null) await _controller.InstallUpdateAsync();
    }

    private void OnAutoCheckClicked(object sender, RoutedEventArgs e)
    {
        _controller?.SetAutoCheck(AutoCheckBox.IsChecked == true);
    }

    private void OnVerboseClicked(object sender, RoutedEventArgs e)
    {
        _controller?.SetVerboseLogging(VerboseLogBox.IsChecked == true);
    }

    private void OnCopyDebugClicked(object sender, RoutedEventArgs e)
    {
        if (_controller is null) return;
        Clipboard.SetText(_controller.Snapshot().DebugReportMarkdown);
        FeedbackText.Text = "Copied debug info to clipboard.";
    }

    private void OnExportDumpClicked(object sender, RoutedEventArgs e)
    {
        if (_controller is null) return;
        var path = _controller.ExportDebugDump();
        FeedbackText.Text = $"Exported: {path}";
    }

    private void OnOpenLogClicked(object sender, RoutedEventArgs e) => _controller?.OpenLogFile();
    private void OnOpenLogsFolderClicked(object sender, RoutedEventArgs e) => _controller?.OpenLogsFolder();
}
