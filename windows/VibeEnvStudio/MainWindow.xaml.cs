using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using Microsoft.Win32;
using VibeEnvStudio.Core;
using VibeEnvStudio.Models;
using VibeEnvStudio.Views;

namespace VibeEnvStudio
{
    public partial class MainWindow : Window
    {
        private readonly SystemSummary _summary = new SystemSummary();
        private List<InstalledVersion> _installedPythons = new List<InstalledVersion>();
        private List<InstalledVersion> _installedNodes = new List<InstalledVersion>();
        private List<RemoteVersionItem> _remotePythons = new List<RemoteVersionItem>();
        private List<RemoteVersionItem> _remoteNodes = new List<RemoteVersionItem>();
        private SoftwareStatus _trae = new SoftwareStatus { Id = "trae", Name = "Trae CN" };
        private SoftwareStatus _git = new SoftwareStatus { Id = "git", Name = "Git" };
        private List<ExtensionStatus> _extensions = new List<ExtensionStatus>();
        private readonly ObservableCollection<string> _logs = new ObservableCollection<string>();

        private RuntimeKind _activeRuntimeTab = RuntimeKind.Python;
        private string _courseDir = CourseDeployer.DefaultCourseDirectory;
        private bool _courseDeployed;
        private bool _isBusy;
        private bool _isScanning = true;
        private bool _hasCompletedInitialScan;
        private bool _isInitializingCombo = true;
        private UpdateCheckResult? _updateResult;
        private string _updateStatusText = "未检测";

        public MainWindow()
        {
            InitializeComponent();
            LogListBox.ItemsSource = _logs;
            CoursePathText.Text = _courseDir;

            SourceInitialized += (_, _) => NativeInterop.ApplyWindows11Backdrop(this);
            Loaded += async (_, _) =>
            {
                MirrorManager.Shared.EnsureDefaultMirrorsWrittenIfNeeded();
                InitMirrorCombos();
                AppendLog($"已初始化 VibeEnv v{UpdateManager.Shared.CurrentAppVersion}（默认国内源：pip 清华大学 / npm 淘宝 npmmirror）");
                await RefreshAllAsync();
                _ = CheckForUpdatesAsync(silent: true);
            };
        }

        // MARK: - 初始化与日志

        private void InitMirrorCombos()
        {
            _isInitializingCombo = true;
            var cfg = MirrorManager.Shared.Config;
            CmbPipMirror.ItemsSource = cfg.pipMirrors;
            CmbPipMirror.SelectedItem = MirrorManager.Shared.ActivePipMirror;

            CmbNpmMirror.ItemsSource = cfg.npmMirrors;
            CmbNpmMirror.SelectedItem = MirrorManager.Shared.ActiveNpmMirror;

            CmbInstallerMirror.ItemsSource = cfg.installerMirrors;
            CmbInstallerMirror.SelectedItem = MirrorManager.Shared.ActiveInstallerMirror;
            _isInitializingCombo = false;
        }

        private void AppendLog(string message, string level = "INFO")
        {
            Dispatcher.Invoke(() =>
            {
                var entry = new LogEntry { Level = level, Message = message };
                _logs.Add(entry.Formatted);
                if (_logs.Count > 400) _logs.RemoveAt(0);
                LogCountText.Text = $"执行日志 ({_logs.Count})";
                if (_logs.Count > 0) LogListBox.ScrollIntoView(_logs[_logs.Count - 1]);
            });
        }

        private void SetBusy(bool busy, string? title = null, string? detail = null, double? fraction = null, string? speed = null)
        {
            Dispatcher.Invoke(() =>
            {
                _isBusy = busy;
                BtnRefresh.IsEnabled = !busy;
                BtnOneClickSetup.IsEnabled = !busy;
                BtnDeployCourse.IsEnabled = !busy;
                BtnInstallTrae.IsEnabled = !busy;
                BtnInstallGit.IsEnabled = !busy;

                if (busy && title != null)
                {
                    ProgressRow.Visibility = Visibility.Visible;
                    TaskTitleText.Text = title;
                    TaskDetailText.Text = detail ?? "";
                    TaskSpeedText.Text = fraction.HasValue
                        ? $"{(string.IsNullOrEmpty(speed) ? "" : speed + "   ")}{(int)(fraction.Value * 100)}%"
                        : (speed ?? "");
                    TaskProgressBar.IsIndeterminate = !fraction.HasValue;
                    if (fraction.HasValue) TaskProgressBar.Value = fraction.Value * 100.0;
                }
                else if (!busy)
                {
                    ProgressRow.Visibility = Visibility.Collapsed;
                }

                UpdateFooterVisibility();
            });
        }

        private void UpdateFooterVisibility()
        {
            FooterPanel.Visibility = (ProgressRow.Visibility == Visibility.Visible || LogDrawerPanel.Visibility == Visibility.Visible)
                ? Visibility.Visible
                : Visibility.Collapsed;
        }

        // MARK: - 全机状态刷新与渲染

        private async Task RefreshAllAsync()
        {
            _isScanning = true;
            BtnRefresh.IsEnabled = false;
            ScanProgressBar.Visibility = Visibility.Visible;
            RenderAllViews();
            try
            {
                ProcessRunner.RefreshCurrentProcessPath();
                _summary.WindowsVersion = SystemProbe.WindowsVersionString();
                _summary.Architecture = SystemProbe.CurrentArchitecture();

                var pyTask = SystemProbe.ScanPythonInstallationsAsync();
                var nodeTask = SystemProbe.ScanNodeInstallationsAsync();
                var traeTask = SystemProbe.DetectTraeCNAsync();
                var gitTask = SystemProbe.DetectGitAsync();
                var mirrorTask = MirrorManager.Shared.ReadLiveMirrorSettingsAsync();

                await Task.WhenAll(pyTask, nodeTask, traeTask, gitTask, mirrorTask);

                _installedPythons = pyTask.Result.List;
                _summary.ActivePythonVersion = pyTask.Result.ActiveVersion;
                _summary.ActivePythonPath = pyTask.Result.ActivePath;

                _installedNodes = nodeTask.Result.List;
                _summary.ActiveNodeVersion = nodeTask.Result.ActiveVersion;
                _summary.ActiveNodePath = nodeTask.Result.ActivePath;

                _trae = traeTask.Result;
                _git = gitTask.Result;
                _extensions = MirrorManager.Shared.Config.traeExtensions.Count > 0
                    ? await SystemProbe.ScanTraeExtensionsAsync(_trae.CliPath, MirrorManager.Shared.Config.traeExtensions)
                    : new List<ExtensionStatus>();

                _summary.ActivePipMirror = mirrorTask.Result.PipUrl;
                _summary.ActiveNpmRegistry = mirrorTask.Result.NpmRegistry;

                var pathCheck = SystemProbe.CheckGlobalPathPriority(_summary.ActivePythonPath);
                _summary.PathPriorityOk = pathCheck.Ok;
                _summary.PathWarning = pathCheck.Warning;

                _courseDeployed = Directory.Exists(System.IO.Path.Combine(_courseDir, "01-starter"));

                _isScanning = false;
                _hasCompletedInitialScan = true;
                RenderAllViews();
                await RefreshRemoteCatalogsAsync();
            }
            finally
            {
                _isScanning = false;
                _hasCompletedInitialScan = true;
                ScanProgressBar.Visibility = Visibility.Collapsed;
                BtnRefresh.IsEnabled = !_isBusy;
                RenderAllViews();
            }
        }

        private async Task RefreshRemoteCatalogsAsync()
        {
            var pyCat = GlobalEnvManager.Shared.FetchRemotePythonVersionsAsync(_installedPythons);
            var nodeCat = GlobalEnvManager.Shared.FetchRemoteNodeVersionsAsync(_installedNodes);
            await Task.WhenAll(pyCat, nodeCat);
            _remotePythons = pyCat.Result;
            _remoteNodes = nodeCat.Result;
            RenderVersionManager();
        }

        private (int Ready, int Total) GetReadinessScore()
        {
            var requiredExts = MirrorManager.Shared.Config.traeExtensions.Where(e => e.required).ToList();
            int ready = 0;
            int total = 3 + requiredExts.Count;
            if (!string.IsNullOrEmpty(_summary.ActivePythonVersion)) ready++;
            if (_trae.Installed) ready++;
            foreach (var req in requiredExts)
            {
                if (_extensions.FirstOrDefault(e => e.Spec.id.Equals(req.id, StringComparison.OrdinalIgnoreCase))?.Installed == true)
                    ready++;
            }
            if (_git.Installed) ready++;
            return (ready, total);
        }

        private void RenderAllViews()
        {
            var (ready, total) = GetReadinessScore();
            bool allReady = ready == total;

            if (_isScanning)
            {
                SidebarDot.Fill = new SolidColorBrush(Color.FromRgb(59, 130, 246));
                SidebarReadinessText.Text = "正在体检...";
                SetBadge(QuickReadyBadge, QuickReadyBadgeText, "正在检测全机环境...", BadgeTone.Blue);
                BtnOneClickSetup.Visibility = Visibility.Collapsed;
            }
            else
            {
                SidebarDot.Fill = new SolidColorBrush(allReady ? Color.FromRgb(22, 163, 74) : Color.FromRgb(245, 158, 11));
                SidebarReadinessText.Text = $"就绪 {ready}/{total}";
                SetBadge(QuickReadyBadge, QuickReadyBadgeText, allReady ? $"全部就绪 ({ready}/{total})" : $"就绪 {ready}/{total}", allReady ? BadgeTone.Green : BadgeTone.Orange);
                BtnOneClickSetup.Visibility = allReady ? Visibility.Collapsed : Visibility.Visible;
            }
            SidebarArchText.Text = $"VibeEnv v{UpdateManager.Shared.CurrentAppVersion} · {_summary.ArchDisplay}";
            QuickSystemInfoText.Text = $"{_summary.WindowsVersion} · {_summary.ArchDisplay}";

            PathWarningBanner.Visibility = _summary.PathPriorityOk ? Visibility.Collapsed : Visibility.Visible;
            PathWarningText.Text = _summary.PathWarning ?? "";

            SetBadge(CourseStatusBadge, CourseStatusBadgeText, _courseDeployed ? "已部署" : "内置离线", _courseDeployed ? BadgeTone.Green : BadgeTone.Blue);
            BtnDeployCourse.Content = _courseDeployed ? "重新释放" : "释放课程包";
            BtnOpenCourseTrae.IsEnabled = _courseDeployed;
            BtnOpenCourseExplorer.IsEnabled = _courseDeployed;

            RenderQuickChecklist();
            RenderVersionManager();
            RenderSoftwarePlugins();
            RenderSettings();
        }

        private void RenderQuickChecklist()
        {
            QuickChecklistPanel.Children.Clear();

            var extInstalled = _extensions.Count(e => e.Installed);
            var extTotal = _extensions.Count;
            var extSummary = string.Join("   ", _extensions.Select(e => $"{(e.Installed ? "✓" : "○")} {e.Spec.name}"));

            var rows = new List<(string Icon, string Title, string Sub, bool Ready, bool Optional, string? StatusText, string Action, Action OnClick)>
            {
                ("icon_python.png", "Python", _summary.ActivePythonVersion ?? $"推荐 {MirrorManager.Shared.Config.recommendedPython}",
                    _summary.ActivePythonVersion != null, false, null, _summary.ActivePythonVersion == null ? "安装" : "切换",
                    () =>
                    {
                        if (_summary.ActivePythonVersion == null)
                        {
                            var rec = _remotePythons.FirstOrDefault(x => x.Version == MirrorManager.Shared.Config.recommendedPython) ?? _remotePythons.FirstOrDefault();
                            if (rec != null) _ = InstallRemoteVersionAsync(rec, true);
                        }
                        else
                        {
                            TabPython.IsChecked = true;
                            NavVersionManager.IsChecked = true;
                        }
                    }),
                ("icon_node.png", "Node.js", _summary.ActiveNodeVersion ?? "可选 · LTS",
                    _summary.ActiveNodeVersion != null, true, null, _summary.ActiveNodeVersion == null ? "安装" : "切换",
                    () =>
                    {
                        if (_summary.ActiveNodeVersion == null)
                        {
                            var rec = _remoteNodes.FirstOrDefault(x => x.Tag == "LTS 推荐")
                                ?? _remoteNodes.FirstOrDefault(x => x.Tag != null && x.Tag.StartsWith("LTS"))
                                ?? _remoteNodes.FirstOrDefault();
                            if (rec != null) _ = InstallRemoteVersionAsync(rec, true);
                        }
                        else
                        {
                            TabNode.IsChecked = true;
                            NavVersionManager.IsChecked = true;
                        }
                    }),
                ("icon_trae.png", "Trae CN", _trae.Installed ? $"v{_trae.Version}" : "官方国内节点 (trae.cn)",
                    _trae.Installed, false, null, _trae.Installed ? "打开" : "安装",
                    () =>
                    {
                        if (_trae.Installed) LaunchApp(_trae.Path);
                        else _ = InstallTraeAsync();
                    })
            };

            if (MirrorManager.Shared.Config.traeExtensions.Count > 0)
            {
                rows.Add(("icon_dbcode.png", "Trae CN 插件", string.IsNullOrEmpty(extSummary) ? "检测中" : extSummary,
                    extTotal > 0 && extInstalled == extTotal, false,
                    extTotal > 0 ? (extInstalled == extTotal ? $"✓ 已装 {extInstalled}/{extTotal}" : $"缺 {extTotal - extInstalled} 项") : "检测中",
                    extInstalled == extTotal ? "管理" : "安装",
                    () =>
                    {
                        if (extInstalled == extTotal) NavSoftwarePlugins.IsChecked = true;
                        else _ = InstallAllExtensionsAsync();
                    }));
            }

            rows.Add(("icon_git.png", "Git", _git.Installed ? $"v{_git.Version}" : "淘宝国内镜像",
                    _git.Installed, false, null, _git.Installed ? "已就绪" : "安装",
                    () =>
                    {
                        if (!_git.Installed) _ = InstallGitAsync();
                    }));

            for (int i = 0; i < rows.Count; i++)
            {
                var r = rows[i];
                var grid = new Grid { Margin = new Thickness(0, 6, 0, 6) };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(36) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(120) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(74) });

                bool scanningInitial = _isScanning && !_hasCompletedInitialScan;
                var img = new Image
                {
                    Source = LoadPackImage(r.Icon),
                    Width = 26,
                    Height = 26,
                    Opacity = (r.Ready || scanningInitial) ? 1.0 : 0.45,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Center
                };
                RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
                Grid.SetColumn(img, 0);
                grid.Children.Add(img);

                var title = new TextBlock
                {
                    Text = r.Title,
                    FontSize = 14.5,
                    FontWeight = FontWeights.SemiBold,
                    VerticalAlignment = VerticalAlignment.Center
                };
                Grid.SetColumn(title, 1);
                grid.Children.Add(title);

                var sub = new TextBlock
                {
                    Text = scanningInitial ? "检测中..." : r.Sub,
                    FontSize = 13,
                    Foreground = (Brush)FindResource("TextSecondaryBrush"),
                    VerticalAlignment = VerticalAlignment.Center,
                    TextTrimming = TextTrimming.CharacterEllipsis
                };
                Grid.SetColumn(sub, 2);
                grid.Children.Add(sub);

                var badge = scanningInitial
                    ? CreateBadge("检测中...", BadgeTone.Gray)
                    : CreateBadge(
                        r.StatusText ?? (r.Ready ? "✓ 已安装" : "未安装"),
                        r.Ready ? BadgeTone.Green : (r.Optional ? BadgeTone.Gray : BadgeTone.Orange));
                badge.Margin = new Thickness(10, 0, 12, 0);
                Grid.SetColumn(badge, 3);
                grid.Children.Add(badge);

                if (!scanningInitial && !(r.Ready && r.Action == "已就绪"))
                {
                    var btn = new Button
                    {
                        Content = r.Action,
                        Style = (Style)FindResource((!r.Ready && !r.Optional) ? "PrimaryButtonStyle" : "SecondaryButtonStyle"),
                        HorizontalAlignment = HorizontalAlignment.Right,
                        MinWidth = 60,
                        IsEnabled = !_isBusy && !_isScanning
                    };
                    btn.Click += (_, _) => r.OnClick();
                    Grid.SetColumn(btn, 4);
                    grid.Children.Add(btn);
                }

                QuickChecklistPanel.Children.Add(grid);
                if (i < rows.Count - 1)
                    QuickChecklistPanel.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromRgb(238, 240, 245)) });
            }
        }

        private void RenderVersionManager()
        {
            bool isPy = _activeRuntimeTab == RuntimeKind.Python;
            ActiveRuntimeIcon.Source = LoadPackImage(isPy ? "icon_python.png" : "icon_node.png");
            ActiveRuntimeTitle.Text = isPy ? "当前全机 Python" : "当前全机 Node.js";

            var activeVer = isPy ? _summary.ActivePythonVersion : _summary.ActiveNodeVersion;
            var activePath = isPy ? _summary.ActivePythonPath : _summary.ActiveNodePath;
            SetBadge(ActiveRuntimeBadge, ActiveRuntimeBadgeText, activeVer ?? "未安装", activeVer != null ? BadgeTone.Green : BadgeTone.Orange);
            ActiveRuntimePathText.Text = activePath ?? "未检测到";
            BtnVerRepairPath.Visibility = (isPy && !_summary.PathPriorityOk) ? Visibility.Visible : Visibility.Collapsed;

            var installed = isPy ? _installedPythons : _installedNodes;
            InstalledCountText.Text = $"{installed.Count} 个版本";
            InstalledVersionsPanel.Children.Clear();

            if (installed.Count == 0)
            {
                InstalledVersionsPanel.Children.Add(new TextBlock
                {
                    Text = "暂未检测到，请从下方国内镜像直接安装。",
                    FontSize = 13.5,
                    Foreground = (Brush)FindResource("TextSecondaryBrush"),
                    Margin = new Thickness(0, 6, 0, 6)
                });
            }
            else
            {
                for (int i = 0; i < installed.Count; i++)
                {
                    var item = installed[i];
                    var dock = new DockPanel { Margin = new Thickness(0, 6, 0, 6) };

                    var rightPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    if (!item.IsGlobalActive)
                    {
                        var btnSwitch = new Button { Content = "设为默认", Style = (Style)FindResource("PrimaryButtonStyle"), Margin = new Thickness(0, 0, 8, 0), IsEnabled = !_isBusy };
                        btnSwitch.Click += (_, _) => _ = SetGlobalDefaultAsync(item);
                        rightPanel.Children.Add(btnSwitch);
                    }
                    if (item.CanUninstall)
                    {
                        var btnDel = new Button { Content = "卸载", Style = (Style)FindResource("SecondaryButtonStyle"), IsEnabled = !_isBusy };
                        btnDel.Click += (_, _) =>
                        {
                            if (MessageBox.Show($"确认卸载全机 {item.Kind} {item.Version}？\n{item.RootDirectory}", "确认卸载", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
                                _ = UninstallVersionAsync(item);
                        };
                        rightPanel.Children.Add(btnDel);
                    }
                    DockPanel.SetDock(rightPanel, Dock.Right);
                    dock.Children.Add(rightPanel);

                    var left = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                    var titleRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    titleRow.Children.Add(new TextBlock { Text = item.Version, FontSize = 14.5, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center });
                    titleRow.Children.Add(CreateBadge(item.SourceLabel, BadgeTone.Blue));
                    if (item.IsGlobalActive)
                    {
                        var defBadge = CreateBadge("✓ 全机默认", BadgeTone.Green);
                        defBadge.Margin = new Thickness(6, 0, 0, 0);
                        titleRow.Children.Add(defBadge);
                    }
                    left.Children.Add(titleRow);
                    left.Children.Add(new TextBlock
                    {
                        Text = item.ExecutablePath,
                        FontFamily = (FontFamily)FindResource("MonoFont"),
                        FontSize = 12,
                        Foreground = (Brush)FindResource("TextSecondaryBrush"),
                        Margin = new Thickness(0, 3, 0, 0)
                    });
                    dock.Children.Add(left);

                    InstalledVersionsPanel.Children.Add(dock);
                    if (i < installed.Count - 1)
                        InstalledVersionsPanel.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromRgb(238, 240, 245)) });
                }
            }

            var remotes = isPy ? _remotePythons : _remoteNodes;
            RemoteVersionsPanel.Children.Clear();
            foreach (var item in remotes)
            {
                var card = new Border
                {
                    Width = 250,
                    Background = new SolidColorBrush(Color.FromRgb(247, 248, 251)),
                    BorderBrush = new SolidColorBrush(Color.FromRgb(230, 234, 240)),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(12, 10, 12, 10),
                    Margin = new Thickness(0, 0, 10, 10)
                };

                var dock = new DockPanel();
                var btn = new Button
                {
                    Content = item.ActionLabel,
                    Style = (Style)FindResource("SecondaryButtonStyle"),
                    Padding = new Thickness(11, 5, 11, 5),
                    IsEnabled = !_isBusy
                };
                btn.Click += (_, _) => _ = InstallRemoteVersionAsync(item, ChkSetDefaultAfterInstall.IsChecked == true);
                DockPanel.SetDock(btn, Dock.Right);
                dock.Children.Add(btn);

                var info = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                info.Children.Add(new TextBlock { Text = item.Version, FontSize = 14, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
                if (!string.IsNullOrEmpty(item.Tag))
                {
                    var tag = CreateBadge(item.Tag!, item.Tag!.Contains("推荐") ? BadgeTone.Blue : BadgeTone.Purple);
                    tag.Margin = new Thickness(6, 0, 0, 0);
                    info.Children.Add(tag);
                }
                dock.Children.Add(info);
                card.Child = dock;
                RemoteVersionsPanel.Children.Add(card);
            }
        }

        private void RenderSoftwarePlugins()
        {
            SetBadge(SwTraeBadge, SwTraeBadgeText, _trae.Installed ? $"✓ 已安装 · v{_trae.Version}" : "未安装", _trae.Installed ? BadgeTone.Green : BadgeTone.Orange);
            BtnOpenTrae.Visibility = _trae.Installed ? Visibility.Visible : Visibility.Collapsed;
            BtnUninstallTrae.Visibility = _trae.Installed ? Visibility.Visible : Visibility.Collapsed;
            BtnInstallTrae.Content = _trae.Installed ? "重装" : "安装";
            BtnInstallTrae.Style = (Style)FindResource(_trae.Installed ? "SecondaryButtonStyle" : "PrimaryButtonStyle");

            SetBadge(SwGitBadge, SwGitBadgeText, _git.Installed ? $"✓ 已安装 · v{_git.Version}" : "未安装", _git.Installed ? BadgeTone.Green : BadgeTone.Orange);
            BtnUninstallGit.Visibility = _git.Installed ? Visibility.Visible : Visibility.Collapsed;
            BtnInstallGit.Visibility = _git.Installed ? Visibility.Collapsed : Visibility.Visible;

            ExtensionsCard.Visibility = MirrorManager.Shared.Config.traeExtensions.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            ExtensionsListPanel.Children.Clear();
            for (int i = 0; i < _extensions.Count; i++)
            {
                var ext = _extensions[i];
                var dock = new DockPanel { Margin = new Thickness(0, 7, 0, 7) };

                var rightBtns = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                if (ext.Installed)
                {
                    var btnDel = new Button
                    {
                        Content = "卸载",
                        Style = (Style)FindResource("SecondaryButtonStyle"),
                        Foreground = new SolidColorBrush(Color.FromRgb(220, 38, 38)),
                        Margin = new Thickness(0, 0, 8, 0),
                        IsEnabled = _trae.Installed && !_isBusy
                    };
                    btnDel.Click += (_, _) =>
                    {
                        if (MessageBox.Show($"确认卸载插件 {ext.Spec.name} ({ext.Spec.id})？", "确认卸载", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
                            _ = UninstallSingleExtensionAsync(ext.Spec);
                    };
                    rightBtns.Children.Add(btnDel);
                }

                var btn = new Button
                {
                    Content = ext.ActionLabel,
                    Style = (Style)FindResource(ext.Installed ? "SecondaryButtonStyle" : "PrimaryButtonStyle"),
                    VerticalAlignment = VerticalAlignment.Center,
                    IsEnabled = _trae.Installed && !_isBusy
                };
                btn.Click += (_, _) => _ = InstallSingleExtensionAsync(ext.Spec);
                rightBtns.Children.Add(btn);
                DockPanel.SetDock(rightBtns, Dock.Right);
                dock.Children.Add(rightBtns);

                var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                var icon = new Image
                {
                    Source = new BitmapImage(new Uri(ext.IconResourceUri)),
                    Width = 32,
                    Height = 32,
                    Opacity = ext.Installed ? 1.0 : 0.45,
                    Margin = new Thickness(0, 0, 12, 0)
                };
                RenderOptions.SetBitmapScalingMode(icon, BitmapScalingMode.HighQuality);
                left.Children.Add(icon);

                var textCol = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                var topLine = new StackPanel { Orientation = Orientation.Horizontal };
                topLine.Children.Add(new TextBlock { Text = ext.Spec.name, FontSize = 14.5, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center });
                topLine.Children.Add(CreateBadge(ext.StatusText, ext.Installed ? BadgeTone.Green : BadgeTone.Orange));
                textCol.Children.Add(topLine);
                textCol.Children.Add(new TextBlock { Text = ext.Spec.description, FontSize = 12.5, Foreground = (Brush)FindResource("TextSecondaryBrush"), Margin = new Thickness(0, 2, 0, 0) });

                left.Children.Add(textCol);
                dock.Children.Add(left);

                ExtensionsListPanel.Children.Add(dock);
                if (i < _extensions.Count - 1)
                    ExtensionsListPanel.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromRgb(238, 240, 245)) });
            }
        }

        private void RenderSettings()
        {
            AppVersionBadgeText.Text = $"v{UpdateManager.Shared.CurrentAppVersion}";
            UpdateStatusText.Text = $"资源版本：{UpdateManager.Shared.CurrentResourcesVersion} · {_updateStatusText}";
            if (_updateResult != null && (_updateResult.HasAppUpdate || _updateResult.HasResourceUpdate))
            {
                UpdateActionPanel.Visibility = Visibility.Visible;
                UpdateNoticeTitle.Text = _updateResult.HasAppUpdate
                    ? $"发现新版 VibeEnv v{_updateResult.Manifest.appVersion}"
                    : $"发现最新课程与环境资源 v{_updateResult.Manifest.resourcesVersion}";
                UpdateNoticeNotes.Text = _updateResult.Manifest.notes ?? "";
                BtnHotUpdateRes.Visibility = (!_updateResult.HasAppUpdate && _updateResult.HasResourceUpdate)
                    ? Visibility.Visible
                    : Visibility.Collapsed;
                BtnUpdateApp.Visibility = _updateResult.HasAppUpdate ? Visibility.Visible : Visibility.Collapsed;
            }
            else
            {
                UpdateActionPanel.Visibility = Visibility.Collapsed;
            }
            LivePipMirrorText.Text = _summary.ActivePipMirror ?? "未生效";
            LiveNpmMirrorText.Text = _summary.ActiveNpmRegistry ?? "未生效";
            CacheSizeText.Text = $"下载缓存：{DownloadEngine.FormatBytes(DownloadEngine.Shared.GetCacheSizeBytes())}";
        }

        // MARK: - 导航与交互事件

        private void OnNavChanged(object sender, RoutedEventArgs e)
        {
            if (!IsLoaded) return;
            PageQuickStart.Visibility = NavQuickStart.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageVersionManager.Visibility = NavVersionManager.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageSoftwarePlugins.Visibility = NavSoftwarePlugins.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageSettings.Visibility = NavSettings.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;

            PageHeaderTitle.Text = NavQuickStart.IsChecked == true ? "一键开课"
                : NavVersionManager.IsChecked == true ? "环境版本"
                : NavSoftwarePlugins.IsChecked == true ? "软件管理" : "镜像设置";
        }

        private void OnGoVersionManagerClick(object sender, RoutedEventArgs e) => NavVersionManager.IsChecked = true;

        private void OnRuntimeTabChanged(object sender, RoutedEventArgs e)
        {
            if (!IsLoaded) return;
            _activeRuntimeTab = TabPython.IsChecked == true ? RuntimeKind.Python : RuntimeKind.Node;
            RenderVersionManager();
        }

        private async void OnRefreshClick(object sender, RoutedEventArgs e) => await RefreshAllAsync();

        private void OnToggleLogClick(object sender, RoutedEventArgs e)
        {
            LogDrawerPanel.Visibility = LogDrawerPanel.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
            UpdateFooterVisibility();
        }

        private void OnOpenVerifyTerminalClick(object sender, RoutedEventArgs e)
            => GlobalEnvManager.OpenVerificationTerminal(_activeRuntimeTab);

        private async void OnRepairPathClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy) return;
            SetBusy(true, "修复全机 PATH", "将 Python 路径置顶于 WindowsApps 之前...");
            try
            {
                await GlobalEnvManager.Shared.RepairGlobalPathAsync(_summary.ActivePythonPath);
                AppendLog("已修复全机 PATH 优先级并广播生效", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"修复 PATH 失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "修复失败", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async Task InstallRemoteVersionAsync(RemoteVersionItem item, bool setDefault)
        {
            if (_isBusy) return;
            SetBusy(true, $"安装 {item.Kind} {item.Version}", "准备下载...", 0);
            AppendLog($"开始全机安装 {item.Kind} {item.Version}");
            try
            {
                if (item.Kind == RuntimeKind.Python)
                {
                    await GlobalEnvManager.Shared.InstallPythonAsync(item, setDefault, (d, f, s) =>
                        SetBusy(true, $"安装 Python {item.Version}", d, f, s));
                }
                else
                {
                    await GlobalEnvManager.Shared.InstallNodeAsync(item, setDefault, (d, f, s) =>
                        SetBusy(true, $"安装 Node.js {item.Version}", d, f, s));
                }
                AppendLog($"全机安装 {item.Kind} {item.Version} 成功，已自动写入国内镜像", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"安装失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "安装未完成", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async Task SetGlobalDefaultAsync(InstalledVersion item)
        {
            if (_isBusy) return;
            SetBusy(true, $"切换全机 {item.Kind}", $"正在切换至 {item.Version}...");
            try
            {
                if (item.Kind == RuntimeKind.Python)
                    await GlobalEnvManager.Shared.SetGlobalPythonAsync(item);
                else
                    await GlobalEnvManager.Shared.SetGlobalNodeAsync(item);
                AppendLog($"已将全机默认 {item.Kind} 切换为 {item.Version}", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"切换失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "切换失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async Task UninstallVersionAsync(InstalledVersion item)
        {
            if (_isBusy) return;
            SetBusy(true, $"卸载 {item.Kind} {item.Version}", "正在卸载并清理全机环境...");
            try
            {
                if (item.Kind == RuntimeKind.Python)
                    await GlobalEnvManager.Shared.UninstallPythonAsync(item);
                else
                    await GlobalEnvManager.Shared.UninstallNodeAsync(item);
                AppendLog($"已卸载 {item.Kind} {item.Version}", "OK");

                // 若卸载的是当前默认版本，自动回退到本机剩余版本
                if (item.IsGlobalActive)
                {
                    if (item.Kind == RuntimeKind.Python)
                    {
                        var (rest, _, _) = await SystemProbe.ScanPythonInstallationsAsync();
                        var next = rest.FirstOrDefault(x => x.Id != item.Id);
                        if (next != null)
                        {
                            await GlobalEnvManager.Shared.SetGlobalPythonAsync(next);
                            AppendLog($"已自动将全机默认 Python 回退为 {next.Version}", "INFO");
                        }
                    }
                    else
                    {
                        var (rest, _, _) = await SystemProbe.ScanNodeInstallationsAsync();
                        var next = rest.FirstOrDefault(x => x.Id != item.Id);
                        if (next != null)
                        {
                            await GlobalEnvManager.Shared.SetGlobalNodeAsync(next);
                            AppendLog($"已自动将全机默认 Node.js 回退为 {next.Version}", "INFO");
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                AppendLog($"卸载失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "卸载失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnOneClickSetupClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy) return;
            AppendLog("开始一键补齐课程缺失项...");
            try
            {
                if (_summary.ActivePythonVersion == null)
                {
                    var rec = _remotePythons.FirstOrDefault(x => x.Version == MirrorManager.Shared.Config.recommendedPython) ?? _remotePythons.FirstOrDefault();
                    if (rec != null)
                    {
                        await GlobalEnvManager.Shared.InstallPythonAsync(rec, true, (d, f, s) =>
                            SetBusy(true, $"一键补齐 · Python {rec.Version}", d, f, s));
                        AppendLog($"Python {rec.Version} 就绪", "OK");
                    }
                }
                if (!_trae.Installed)
                {
                    await AppPluginInstaller.Shared.InstallTraeCNAsync((d, f, s) =>
                        SetBusy(true, "一键补齐 · Trae CN", d, f, s));
                    AppendLog("Trae CN 就绪", "OK");
                }
                if (!_git.Installed)
                {
                    await AppPluginInstaller.Shared.InstallGitFromDomesticMirrorAsync((d, f, s) =>
                        SetBusy(true, "一键补齐 · Git", d, f, s));
                    AppendLog("Git 就绪", "OK");
                }

                if (MirrorManager.Shared.Config.traeExtensions.Count > 0)
                {
                    var tr = await SystemProbe.DetectTraeCNAsync();
                    var exts = await SystemProbe.ScanTraeExtensionsAsync(tr.CliPath, MirrorManager.Shared.Config.traeExtensions);
                    foreach (var ext in exts.Where(x => !x.Installed))
                    {
                        SetBusy(true, $"一键补齐 · 插件 {ext.Spec.name}", "解析安装包...");
                        await AppPluginInstaller.Shared.InstallTraeExtensionAsync(ext.Spec.id, (d, f, s) =>
                            SetBusy(true, $"一键补齐 · 插件 {ext.Spec.name}", d, f, s));
                        AppendLog($"插件 {ext.Spec.name} 就绪", "OK");
                    }
                }
            }
            catch (Exception ex)
            {
                AppendLog($"一键补齐中断：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "补齐提示", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private void OnOpenTraeClick(object sender, RoutedEventArgs e) => LaunchApp(_trae.Path);
        private async void OnInstallTraeClick(object sender, RoutedEventArgs e) => await InstallTraeAsync();

        private async Task InstallTraeAsync()
        {
            if (_isBusy) return;
            SetBusy(true, "安装 Trae CN", "连接官方国内节点...", 0);
            try
            {
                await AppPluginInstaller.Shared.InstallTraeCNAsync((d, f, s) =>
                    SetBusy(true, "安装 Trae CN", d, f, s));
                AppendLog("Trae CN 安装完成", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"Trae CN 安装失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "安装失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private void OnOpenTraeSiteClick(object sender, RoutedEventArgs e)
            => Process.Start(new ProcessStartInfo(MirrorManager.Shared.Config.traeCn.downloadPageUrl) { UseShellExecute = true });

        private async void OnInstallTraeFromDownloadsClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy) return;
            var found = AppPluginInstaller.Shared.FindDownloadedTraeInstaller();
            if (found == null)
            {
                var dlg = new OpenFileDialog { Title = "选择已下载的 Trae CN 安装包", Filter = "安装程序 (*.exe)|*.exe" };
                if (dlg.ShowDialog() != true) return;
                found = dlg.FileName;
            }
            SetBusy(true, "安装 Trae CN", System.IO.Path.GetFileName(found));
            try
            {
                await AppPluginInstaller.Shared.InstallTraeCNFromLocalFileAsync(found, (d, f, s) =>
                    SetBusy(true, "安装 Trae CN", d, f, s));
                AppendLog($"Trae CN 安装完成（{System.IO.Path.GetFileName(found)}）", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"Trae CN 安装失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "安装失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async Task InstallSingleExtensionAsync(TraeExtensionSpec spec)
        {
            if (_isBusy) return;
            SetBusy(true, $"安装插件 · {spec.name}", "解析最新 VSIX...", 0);
            try
            {
                await AppPluginInstaller.Shared.InstallTraeExtensionAsync(spec.id, (d, f, s) =>
                    SetBusy(true, $"安装插件 · {spec.name}", d, f, s));
                AppendLog($"插件 {spec.name} 安装成功", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"插件 {spec.name} 失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "安装失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async Task UninstallSingleExtensionAsync(TraeExtensionSpec spec)
        {
            if (_isBusy) return;
            SetBusy(true, "卸载 Trae CN 插件", $"正在卸载 {spec.name}...");
            try
            {
                await AppPluginInstaller.Shared.UninstallTraeExtensionAsync(spec.id);
                AppendLog($"已卸载插件：{spec.name}", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"卸载插件失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "卸载失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnUninstallTraeClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy || !_trae.Installed) return;
            if (MessageBox.Show("确认卸载 Trae CN？", "确认卸载", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes) return;
            SetBusy(true, "卸载 Trae CN", "正在静默卸载...");
            try
            {
                await AppPluginInstaller.Shared.UninstallTraeCNAsync(_trae.Path);
                AppendLog("已卸载 Trae CN", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"卸载 Trae CN 失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "卸载失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnUninstallGitClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy || !_git.Installed) return;
            if (MessageBox.Show("确认卸载 Git for Windows？", "确认卸载", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes) return;
            SetBusy(true, "卸载 Git for Windows", "正在静默卸载...");
            try
            {
                await AppPluginInstaller.Shared.UninstallGitAsync();
                AppendLog("已卸载 Git", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"卸载 Git 失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "卸载失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnInstallAllExtensionsClick(object sender, RoutedEventArgs e) => await InstallAllExtensionsAsync();

        private async Task InstallAllExtensionsAsync()
        {
            if (_isBusy) return;
            var missing = _extensions.Where(x => !x.Installed).Select(x => x.Spec).ToList();
            if (missing.Count == 0)
            {
                MessageBox.Show("DBCode 插件已安装就绪。", "插件齐全", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            try
            {
                for (int i = 0; i < missing.Count; i++)
                {
                    var spec = missing[i];
                    var prefix = $"安装插件 ({i + 1}/{missing.Count}) · {spec.name}";
                    SetBusy(true, prefix, "解析最新 VSIX...", 0);
                    await AppPluginInstaller.Shared.InstallTraeExtensionAsync(spec.id, (d, f, s) =>
                        SetBusy(true, prefix, d, f, s));
                    AppendLog($"已安装插件：{spec.name}", "OK");
                }
            }
            catch (Exception ex)
            {
                AppendLog($"插件安装失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "插件安装失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnInstallLocalVsixClick(object sender, RoutedEventArgs e)
        {
            var dlg = new OpenFileDialog { Title = "选择离线 .vsix 插件", Filter = "扩展插件 (*.vsix)|*.vsix" };
            if (dlg.ShowDialog() != true) return;
            SetBusy(true, "安装离线插件", System.IO.Path.GetFileName(dlg.FileName));
            try
            {
                await AppPluginInstaller.Shared.InstallTraeExtensionAsync(dlg.FileName);
                AppendLog($"离线插件安装成功：{System.IO.Path.GetFileName(dlg.FileName)}", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"离线插件失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "安装失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnInstallGitClick(object sender, RoutedEventArgs e) => await InstallGitAsync();

        private async Task InstallGitAsync()
        {
            if (_isBusy) return;
            SetBusy(true, "安装 Git for Windows", "连接淘宝镜像...", 0);
            try
            {
                await AppPluginInstaller.Shared.InstallGitFromDomesticMirrorAsync((d, f, s) =>
                    SetBusy(true, "安装 Git for Windows", d, f, s));
                AppendLog("Git 安装完成", "OK");
            }
            catch (Exception ex)
            {
                AppendLog($"Git 安装失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "Git 安装失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        // MARK: - 课程包部署

        private void OnChooseCourseDirClick(object sender, RoutedEventArgs e)
        {
            using var dlg = new System.Windows.Forms.FolderBrowserDialog
            {
                Description = "选择团团笔记课程包存放目录",
                SelectedPath = _courseDir
            };
            if (dlg.ShowDialog() == System.Windows.Forms.DialogResult.OK && !string.IsNullOrWhiteSpace(dlg.SelectedPath))
            {
                _courseDir = dlg.SelectedPath;
                CoursePathText.Text = _courseDir;
                _courseDeployed = Directory.Exists(System.IO.Path.Combine(_courseDir, "01-starter"));
                RenderAllViews();
            }
        }

        private async void OnDeployCourseClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy) return;
            SetBusy(true, "部署 2 天课程包", "释放内置团团笔记初始包...");
            try
            {
                var studentDir = await CourseDeployer.Shared.DeployStudentPackAsync(
                    _courseDir,
                    ChkLiquidGlass.IsChecked == true,
                    ChkInstallDeps.IsChecked == true,
                    _summary.ActivePythonPath,
                    detail => SetBusy(true, "部署 2 天课程包", detail));
                _courseDeployed = true;
                AppendLog($"课程资源释放成功：{studentDir}", "OK");
                MessageBox.Show($"已释放到：{_courseDir}\n点击「Trae CN 打开」即可上课！", "部署成功", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                AppendLog($"课程部署失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "部署失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                await RefreshAllAsync();
            }
        }

        private async void OnUnlockCompleteClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy) return;
            var dlg = new PasscodeDialog { Owner = this };
            if (dlg.ShowDialog() != true) return;
            SetBusy(true, "解锁参考版", "校验口令并释放 02-complete...");
            try
            {
                var dir = await CourseDeployer.Shared.UnlockCompleteReferenceAsync(_courseDir, dlg.Passcode);
                AppendLog($"已解锁释放 02-complete：{dir}", "OK");
                MessageBox.Show($"完整参考工程已释放到：\n{dir}", "解锁成功", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                AppendLog($"解锁失败：{ex.Message}", "WARN");
                MessageBox.Show(ex.Message, "解锁失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
            }
        }

        private async void OnOpenCourseTraeClick(object sender, RoutedEventArgs e)
        {
            var stu = System.IO.Path.Combine(_courseDir, "01-starter");
            var target = Directory.Exists(stu) ? stu : _courseDir;
            if (!await CourseDeployer.Shared.OpenInTraeCNAsync(target))
                MessageBox.Show("请先在「软件插件」中安装 Trae CN。", "未找到 Trae CN", MessageBoxButton.OK, MessageBoxImage.Warning);
        }

        private void OnOpenCourseExplorerClick(object sender, RoutedEventArgs e)
            => CourseDeployer.RevealInExplorer(_courseDir);

        private void OnOpenPromptSheetClick(object sender, RoutedEventArgs e)
        {
            if (!CourseDeployer.OpenPromptSheetInBrowser(_courseDir))
                MessageBox.Show("未找到内置练习单资源。", "无法打开", MessageBoxButton.OK, MessageBoxImage.Warning);
        }

        // MARK: - 镜像设置与诊断

        private async void OnPipMirrorChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_isInitializingCombo || !(CmbPipMirror.SelectedItem is PipMirror m)) return;
            try
            {
                MirrorManager.Shared.ApplyPipMirror(m);
                AppendLog($"已切换 pip 镜像：{m.name} ({m.indexUrl})", "OK");
                var live = await MirrorManager.Shared.ReadLiveMirrorSettingsAsync();
                _summary.ActivePipMirror = live.PipUrl;
                RenderSettings();
            }
            catch (Exception ex) { MessageBox.Show(ex.Message, "配置失败"); }
        }

        private async void OnSyncSystemPipClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy || !(CmbPipMirror.SelectedItem is PipMirror m)) return;
            SetBusy(true, "写入全机 pip 镜像", m.name);
            try
            {
                await MirrorManager.Shared.ApplyPipMirrorSystemWideAsync(m);
                AppendLog($"已将 pip 镜像写入全机（所有用户生效）：{m.name}", "OK");
            }
            catch (Exception ex)
            {
                MessageBox.Show(ex.Message, "全机写入失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
            }
        }

        private async void OnNpmMirrorChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_isInitializingCombo || !(CmbNpmMirror.SelectedItem is NpmMirror m)) return;
            try
            {
                MirrorManager.Shared.ApplyNpmMirror(m);
                AppendLog($"已切换 npm 镜像：{m.name} ({m.registry})", "OK");
                var live = await MirrorManager.Shared.ReadLiveMirrorSettingsAsync();
                _summary.ActiveNpmRegistry = live.NpmRegistry;
                RenderSettings();
            }
            catch (Exception ex) { MessageBox.Show(ex.Message, "配置失败"); }
        }

        private async void OnInstallerMirrorChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_isInitializingCombo || !(CmbInstallerMirror.SelectedItem is InstallerMirror m)) return;
            MirrorManager.Shared.SelectedInstallerMirrorId = m.id;
            AppendLog($"已切换安装包下载源：{m.name}");
            await RefreshRemoteCatalogsAsync();
        }

        private async void OnLatencyTestClick(object sender, RoutedEventArgs e)
        {
            BtnLatencyTest.IsEnabled = false;
            BtnLatencyTest.Content = "测速中...";
            try
            {
                var results = await MirrorManager.Shared.TestAllMirrorLatenciesAsync();
                LatencyListPanel.Children.Clear();
                foreach (var r in results)
                {
                    var dock = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
                    var msColor = !r.Reachable || !r.LatencyMs.HasValue
                        ? Color.FromRgb(220, 38, 38)
                        : r.LatencyMs.Value < 300 ? Color.FromRgb(22, 163, 74) : Color.FromRgb(217, 119, 6);

                    var msText = new TextBlock
                    {
                        Text = r.LatencyText,
                        FontFamily = (FontFamily)FindResource("MonoFont"),
                        FontSize = 13,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = new SolidColorBrush(msColor)
                    };
                    DockPanel.SetDock(msText, Dock.Right);
                    dock.Children.Add(msText);

                    var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    left.Children.Add(new Ellipse { Width = 8, Height = 8, Fill = new SolidColorBrush(msColor), Margin = new Thickness(0, 0, 8, 0) });
                    left.Children.Add(new TextBlock { Text = r.Name, FontSize = 13.5 });
                    dock.Children.Add(left);

                    LatencyListPanel.Children.Add(dock);
                }
            }
            finally
            {
                BtnLatencyTest.Content = "测速";
                BtnLatencyTest.IsEnabled = true;
            }
        }

        private void OnClearCacheClick(object sender, RoutedEventArgs e)
        {
            DownloadEngine.Shared.ClearCache();
            RenderSettings();
            AppendLog("已清理本地安装包下载缓存", "OK");
        }

        private async void OnCheckUpdateClick(object sender, RoutedEventArgs e)
            => await CheckForUpdatesAsync(silent: false);

        private async Task CheckForUpdatesAsync(bool silent)
        {
            BtnCheckUpdate.IsEnabled = false;
            if (!silent)
            {
                _updateStatusText = "正在检测 Gitee / GitHub 更新...";
                RenderSettings();
            }
            try
            {
                var res = await UpdateManager.Shared.CheckForUpdatesAsync();
                _updateResult = res;
                if (res.HasAppUpdate)
                {
                    _updateStatusText = $"发现新版 VibeEnv v{res.Manifest.appVersion}";
                    AppendLog($"发现新版 VibeEnv v{res.Manifest.appVersion}（来源：{res.SourceUrl}）");
                }
                else if (res.HasResourceUpdate)
                {
                    _updateStatusText = $"发现新课程资源 v{res.Manifest.resourcesVersion}";
                    AppendLog($"发现最新课程与环境资源 v{res.Manifest.resourcesVersion}");
                }
                else
                {
                    _updateStatusText = $"已是最新（v{UpdateManager.Shared.CurrentAppVersion}）";
                    if (!silent)
                        MessageBox.Show($"当前 VibeEnv v{UpdateManager.Shared.CurrentAppVersion} 与课程资源 v{UpdateManager.Shared.CurrentResourcesVersion} 均为最新。", "已是最新版本", MessageBoxButton.OK, MessageBoxImage.Information);
                }
            }
            catch (Exception ex)
            {
                _updateStatusText = ex.Message.Contains("尚未配置") ? "待绑定仓库地址" : "检测失败";
                if (!silent)
                {
                    AppendLog($"检查更新失败：{ex.Message}", "WARN");
                    MessageBox.Show(ex.Message, "检查更新", MessageBoxButton.OK, MessageBoxImage.Information);
                }
            }
            finally
            {
                BtnCheckUpdate.IsEnabled = true;
                RenderSettings();
            }
        }

        private async void OnHotUpdateResourcesClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy || _updateResult == null) return;
            SetBusy(true, "热更新课程与环境资源", "准备下载...", 0);
            try
            {
                await UpdateManager.Shared.ApplyResourceHotUpdateAsync(_updateResult.Manifest, (d, f, s) =>
                    SetBusy(true, "热更新课程与环境资源", d, f, s));
                AppendLog($"课程与环境资源已热更新至 v{_updateResult.Manifest.resourcesVersion}", "OK");
                MessageBox.Show($"最新课程包与环境配置（v{_updateResult.Manifest.resourcesVersion}）已生效，重新释放课程包即可使用新版。", "热更新完成", MessageBoxButton.OK, MessageBoxImage.Information);
                await CheckForUpdatesAsync(silent: true);
            }
            catch (Exception ex)
            {
                AppendLog($"热更新失败：{ex.Message}", "ERR");
                MessageBox.Show(ex.Message, "热更新失败", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
                RenderSettings();
            }
        }

        private async void OnUpdateAppClick(object sender, RoutedEventArgs e)
        {
            if (_isBusy || _updateResult == null) return;
            SetBusy(true, $"更新 VibeEnv v{_updateResult.Manifest.appVersion}", "准备从 Gitee / 国内节点下载...", 0);
            try
            {
                await UpdateManager.Shared.ApplyAppUpdateAsync(_updateResult.Manifest, (d, f, s) =>
                    SetBusy(true, $"更新 VibeEnv v{_updateResult.Manifest.appVersion}", d, f, s));
            }
            catch (Exception ex)
            {
                AppendLog($"自动更新失败：{ex.Message}", "ERR");
                MessageBox.Show($"{ex.Message}\n可点击「Gitee 发布页」手动下载安装。", "自动更新未完成", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            finally
            {
                SetBusy(false);
            }
        }

        private void OnOpenGiteeReleasesClick(object sender, RoutedEventArgs e)
        {
            var url = MirrorManager.Shared.Config.update?.giteeReleasesUrl ?? "";
            if (!string.IsNullOrEmpty(url) && !url.Contains("YOUR_GITEE_USER"))
                Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
            else
                MessageBox.Show("请在 defaults.json 中将 YOUR_GITEE_USER 替换为你的 Gitee 用户名。", "尚未绑定 Gitee 仓库", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private void OnCopyDiagnosticClick(object sender, RoutedEventArgs e)
        {
            var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string Redact(string? s) => string.IsNullOrEmpty(s) ? "-" : s!.Replace(userProfile, "%USERPROFILE%");

            var sb = new StringBuilder();
            sb.AppendLine($"=== VibeEnv v{UpdateManager.Shared.CurrentAppVersion} (Windows .NET 4.8) 诊断报告（已脱敏） ===");
            sb.AppendLine($"系统: {_summary.WindowsVersion} | 架构: {_summary.ArchDisplay}");
            sb.AppendLine($"PATH 状态: {(_summary.PathPriorityOk ? "正常" : _summary.PathWarning)}");
            sb.AppendLine($"当前全机 Python: {_summary.ActivePythonVersion ?? "未安装"} ({Redact(_summary.ActivePythonPath)})");
            sb.AppendLine($"当前全机 Node.js: {_summary.ActiveNodeVersion ?? "未安装"} ({Redact(_summary.ActiveNodePath)})");
            sb.AppendLine($"生效 pip 镜像: {_summary.ActivePipMirror ?? "-"}");
            sb.AppendLine($"生效 npm 镜像: {_summary.ActiveNpmRegistry ?? "-"}");
            sb.AppendLine($"Trae CN: {(_trae.Installed ? _trae.Version : "未安装")} ({Redact(_trae.CliPath)})");
            sb.AppendLine($"Git: {(_git.Installed ? _git.Version : "未安装")}");
            sb.AppendLine("[Trae CN 插件]");
            foreach (var ext in _extensions)
                sb.AppendLine($"  - {ext.Spec.name} ({ext.Spec.id}): {ext.StatusText}");

            Clipboard.SetText(sb.ToString());
            AppendLog("已复制脱敏诊断报告到剪贴板", "OK");
            MessageBox.Show("诊断报告已复制（已隐藏用户名且不含任何密钥），可直接发给助教排错。", "已复制", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        // MARK: - 视觉辅助方法

        private enum BadgeTone { Green, Orange, Blue, Purple, Gray }

        private static Border CreateBadge(string text, BadgeTone tone)
        {
            var tb = new TextBlock { Text = text, FontSize = 12, FontWeight = FontWeights.SemiBold };
            var border = new Border { CornerRadius = new CornerRadius(11), Padding = new Thickness(9, 3, 9, 3), Child = tb, VerticalAlignment = VerticalAlignment.Center };
            SetBadge(border, tb, text, tone);
            return border;
        }

        private static void SetBadge(Border border, TextBlock tb, string text, BadgeTone tone)
        {
            tb.Text = text;
            Color bg, fg;
            switch (tone)
            {
                case BadgeTone.Green: bg = Color.FromRgb(220, 252, 231); fg = Color.FromRgb(21, 128, 61); break;
                case BadgeTone.Orange: bg = Color.FromRgb(254, 243, 199); fg = Color.FromRgb(180, 83, 9); break;
                case BadgeTone.Blue: bg = Color.FromRgb(219, 234, 254); fg = Color.FromRgb(29, 78, 216); break;
                case BadgeTone.Purple: bg = Color.FromRgb(243, 232, 255); fg = Color.FromRgb(126, 34, 206); break;
                default: bg = Color.FromRgb(241, 245, 249); fg = Color.FromRgb(100, 116, 139); break;
            }
            border.Background = new SolidColorBrush(bg);
            tb.Foreground = new SolidColorBrush(fg);
        }

        private static BitmapImage LoadPackImage(string fileName)
            => new BitmapImage(new Uri($"pack://application:,,,/Resources/{fileName}"));

        private static void LaunchApp(string path)
        {
            if (!string.IsNullOrEmpty(path) && File.Exists(path))
                Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
    }
}
