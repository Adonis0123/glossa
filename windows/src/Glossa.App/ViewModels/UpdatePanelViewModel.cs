using System.IO;
using Glossa.App.Services;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed class UpdatePanelViewModel : ObservableObject
{
    private readonly AppUpdaterService _service;
    private readonly Settings _settings;
    private readonly Action _persist;
    private bool _saveFailed;

    internal UpdatePanelViewModel(AppUpdaterService service, Settings settings, Action persist)
    {
        _service = service;
        _settings = settings;
        _persist = persist;
        _service.StateChanged += Refresh;
    }

    internal event Action? RestartRequested;
    internal void Detach() => _service.StateChanged -= Refresh;
    internal void Refresh() => OnPropertyChanged(string.Empty);

    public string VersionDisplay => $"v{_service.CurrentVersion}";
    public string ReleasesLabel => UIStrings.Text("GitHub Releases ↗", "GitHub 发布页 ↗");
    public bool CanUpdate => _service.CanUpdate;
    public bool CanAct => !_service.Busy;
    public bool Downloading => _service.Phase == UpdatePhase.Downloading;
    public bool HasIssue => _service.Phase == UpdatePhase.Failed;
    public bool ShowAddress => _service.Issue == UpdateIssue.Browser;
    public string ReleasesAddress => Packaging.UpdateSignatureVerifier.CanonicalReleasesUrl;
    public int Percent => _service.DownloadPercent;
    public string AutoLabel => UIStrings.Text("Automatic updates", "自动更新");

    public bool Automatic
    {
        get => _settings.AutomaticUpdates;
        set
        {
            var previous = Automatic;
            if (previous == value || !CanUpdate) return;
            _settings.AutomaticUpdates = value;
            try
            {
                _persist();
                _saveFailed = false;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                _settings.AutomaticUpdates = previous;
                _saveFailed = true;
            }
            if (!_saveFailed) _service.SetAutomatic(value);
            Refresh();
        }
    }

    public string AutoDescription => Automatic switch
    {
        _ when _saveFailed => UIStrings.Text("Couldn’t save. Previous setting restored. Check write access and retry.",
                                           "未能保存，已恢复原设置。请检查写入权限后重试。"),
        true => UIStrings.Text("Check every 12 hours. Download in the background and install when you quit Keyling.",
                               "每 12 小时检查一次，后台下载，退出 Keyling 时安装。"),
        false => UIStrings.Text("You choose when to check, download and restart.", "由你手动检查、下载并重启安装。")
    };

    public string Status => _service.Phase switch
    {
        UpdatePhase.Checking => UIStrings.Text("Checking for updates…", "正在检查更新…"),
        UpdatePhase.Current => UIStrings.Text("You’re up to date", "已是最新版本"),
        UpdatePhase.Available => UIStrings.Text($"Version {_service.AvailableVersion} is available", $"发现新版本 {_service.AvailableVersion}"),
        UpdatePhase.Downloading => UIStrings.Text($"Downloading {_service.AvailableVersion} · {Percent}%", $"正在下载 {_service.AvailableVersion} · {Percent}%"),
        UpdatePhase.Ready => UIStrings.Text($"Version {_service.AvailableVersion} is ready", $"新版本 {_service.AvailableVersion} 已就绪"),
        UpdatePhase.Installing => UIStrings.Text("Verifying the download…", "正在核对安装包…"),
        UpdatePhase.Failed => UIStrings.Text("Update unavailable", "更新未完成"),
        _ when _service.IsPortable => UIStrings.Text("Portable edition", "便携版"),
        _ when !CanUpdate => UIStrings.Text("Manual updates", "手动更新"),
        _ => UIStrings.Text("No checks yet", "尚未检查更新")
    };

    public string Detail => _service.Phase switch
    {
        UpdatePhase.Current => UIStrings.Text($"Last checked {_service.LastChecked:yyyy-MM-dd HH:mm}",
                                             $"上次检查 {_service.LastChecked:yyyy-MM-dd HH:mm}"),
        UpdatePhase.Checking => UIStrings.Text("Looking for a Windows release on GitHub.", "正在获取 Windows 版本信息。"),
        UpdatePhase.Available => UIStrings.Text("The update signature is valid.", "更新清单已通过签名验证。"),
        UpdatePhase.Downloading => UIStrings.Text("You can close Settings and keep translating.", "可以关掉设置，继续翻译。"),
        UpdatePhase.Ready when Automatic => UIStrings.Text("Installs on exit. You can also restart now.", "退出时自动安装，也可以立即重启。"),
        UpdatePhase.Ready => UIStrings.Text("Choose “Restart & update” to install.", "点「重启并更新」安装新版本。"),
        UpdatePhase.Installing => UIStrings.Text("Keyling will close once verification succeeds.", "校验通过后将关闭 Keyling。"),
        UpdatePhase.Failed => _service.Issue switch
        {
            UpdateIssue.Network => UIStrings.Text("Couldn’t reach the release. Check your connection and retry.", "无法获取更新，请检查网络后重试。"),
            UpdateIssue.Storage => UIStrings.Text("Couldn’t save the download. Check free space and retry.", "无法保存更新，请检查磁盘空间后重试。"),
            UpdateIssue.NoRelease => UIStrings.Text("No stable Windows release was found.", "暂未找到 Windows 正式版。"),
            UpdateIssue.Install => UIStrings.Text("Couldn’t start the installer. Your current version is still available.", "无法启动安装程序，仍可使用当前版本。"),
            _ => UIStrings.Text("Couldn’t verify the update. Nothing was installed.", "更新未通过验证，已停止安装。")
        },
        _ when _service.IsPortable => UIStrings.Text("Download the new Windows ZIP from GitHub and extract it to a new folder.",
                                                    "请从 GitHub 下载新版 Windows 便携版 ZIP，解压到新文件夹。"),
        _ when !CanUpdate => UIStrings.Text("Download Glossa-win-Setup.exe from the Windows release on GitHub.",
                                           "请前往 GitHub 的 Windows 发布页下载 Glossa-win-Setup.exe。"),
        _ when Automatic => UIStrings.Text("Keyling will check in the background.", "Keyling 会在后台检查更新。"),
        _ => UIStrings.Text("Check when you’re ready.", "可随时手动检查更新。")
    };

    public string ActionLabel => _service.Phase switch
    {
        UpdatePhase.Checking => UIStrings.Text("Checking…", "检查中…"),
        UpdatePhase.Available => UIStrings.Text("Download", "下载更新"),
        UpdatePhase.Downloading => UIStrings.Text("Downloading…", "下载中…"),
        UpdatePhase.Ready => UIStrings.Text("Restart & update", "重启并更新"),
        UpdatePhase.Installing => UIStrings.Text("Verifying…", "校验中…"),
        UpdatePhase.Failed => UIStrings.Text("Try again", "重试"),
        _ => UIStrings.Text("Check now", "检查更新")
    };

    public string SecurityNote => UIStrings.Text(
        "Keyling verifies the signed release and the downloaded file before installation. Update requests never include your text or screenshots.",
        "安装前会核对更新签名和文件内容。检查更新不会发送你的原文或截图。");

    internal void OpenReleases() => _service.OpenCanonicalReleasesPage();

    internal async Task RunActionAsync()
    {
        if (!CanUpdate || !CanAct) return;
        if (_service.Phase == UpdatePhase.Ready) RestartRequested?.Invoke();
        else if (_service.Phase == UpdatePhase.Available) await _service.DownloadAsync();
        else await _service.CheckForUpdatesAsync();
    }
}
