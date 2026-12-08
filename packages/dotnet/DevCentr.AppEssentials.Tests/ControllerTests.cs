using DevCentr.AppEssentials;
using Xunit;

namespace DevCentr.AppEssentials.Tests;

public class ControllerTests
{
    [Fact]
    public void GeneratesRedactedReportAndExport()
    {
        var tmp = Path.Combine(Path.GetTempPath(), "app-essentials-dotnet-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            var ctrl = new AppEssentialsController(new AppEssentialsOptions
            {
                AppId = "demo-dotnet",
                AppName = "DemoDotnet",
                Version = "0.1.0",
                RepoSlug = "HCI-Nerdz/demo",
                LogsDir = Path.Combine(tmp, "logs"),
                ConfigDir = Path.Combine(tmp, "config"),
                DataDir = Path.Combine(tmp, "data"),
                ExtraFieldsProvider = () => new Dictionary<string, string>
                {
                    ["API_TOKEN"] = "ghp_1234567890abcdef",
                    ["Mode"] = "wpf",
                },
            });
            var snap = ctrl.Snapshot();
            Assert.Contains("**API_TOKEN**: [REDACTED]", snap.DebugReportMarkdown);
            Assert.DoesNotContain("ghp_1234567890abcdef", snap.DebugReportMarkdown);
            var dump = ctrl.ExportDebugDump();
            Assert.True(File.Exists(dump));
        }
        finally
        {
            if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        }
    }
}
