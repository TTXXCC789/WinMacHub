param(
    [string]$MacIp = "",
    [string]$WinIp = "",
    [string]$Mode = "已建立连接"
)

$ErrorActionPreference = "SilentlyContinue"

# 1. Play crisp Windows notification chime (non-blocking)
try {
    $wavPath = "C:\Windows\Media\Windows Notify System Generic.wav"
    if (Test-Path $wavPath) {
        (New-Object System.Media.SoundPlayer $wavPath).Play()
    } else {
        [System.Media.SystemSounds]::Asterisk.Play()
    }
} catch {}

$macDisp = if ([string]::IsNullOrWhiteSpace($MacIp)) { "Mac" } else { $MacIp.Trim() }
$winDisp = if ([string]::IsNullOrWhiteSpace($WinIp)) { "本机" } else { $WinIp.Trim() }
$modeDisp = if ([string]::IsNullOrWhiteSpace($Mode)) { "已建立连接" } else { $Mode.Trim() }

# 2. Best-effort silent Windows Action Center toast via registered PowerShell AppID
try {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $escMac = [System.Security.SecurityElement]::Escape($macDisp)
    $escWin = [System.Security.SecurityElement]::Escape($winDisp)
    $toastXml = @"
<toast>
  <visual><binding template="ToastGeneric">
    <text>WinMac 办公套件 · 已连接 Mac</text>
    <text>Mac ($escMac) &lt;-&gt; Win ($escWin) 剪贴板同步与远控通道已就绪</text>
  </binding></visual>
  <audio silent="true"/>
</toast>
"@
    $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
    $doc.LoadXml($toastXml)
    $toast = [Windows.UI.Notifications.ToastNotification]::new($doc)
    $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
} catch {}

# 3. Sleek floating WPF HUD card (non-activating, Topmost)
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinMac 办公套件"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        Topmost="True"
        ShowInTaskbar="False"
        ShowActivated="False"
        ResizeMode="NoResize"
        Width="376"
        SizeToContent="Height"
        Opacity="0">
  <Border x:Name="Card"
          Margin="12"
          CornerRadius="16"
          Background="#F9FBFF"
          BorderBrush="#DCE3F2"
          BorderThickness="1"
          Cursor="Hand">
    <Border.Effect>
      <DropShadowEffect BlurRadius="18" ShadowDepth="4" Direction="270" Opacity="0.18" Color="#192A60"/>
    </Border.Effect>
    <Grid Margin="14,13,14,13">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" VerticalAlignment="Center">
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
          <Ellipse Width="8" Height="8" Fill="#059669" Margin="0,0,7,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="TitleText"
                     Text="WinMac 办公套件 · 已连接 Mac"
                     FontFamily="Microsoft YaHei UI, Segoe UI"
                     FontSize="13.5"
                     FontWeight="SemiBold"
                     Foreground="#111827"/>
        </StackPanel>
        <TextBlock x:Name="RouteText"
                   Margin="0,5,0,0"
                   FontFamily="Consolas, Microsoft YaHei UI"
                   FontSize="12"
                   FontWeight="SemiBold"
                   Foreground="#3B5BFF"
                   TextWrapping="Wrap"/>
        <TextBlock x:Name="SubText"
                   Margin="0,3,0,0"
                   FontFamily="Microsoft YaHei UI, Segoe UI"
                   FontSize="11.5"
                   Foreground="#4B5565"
                   Text="剪贴板双向同步与远控通道已就绪 · 点击关闭"
                   TextWrapping="Wrap"/>
      </StackPanel>
      <TextBlock x:Name="CloseBtn"
                 Grid.Column="1"
                 Text="✕"
                 FontSize="12"
                 Foreground="#8C97AB"
                 VerticalAlignment="Top"
                 Margin="8,0,0,0"/>
    </Grid>
  </Border>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$routeText = $window.FindName("RouteText")
$routeText.Text = "Mac ($macDisp)  <->  Win ($winDisp)  ·  $modeDisp"

$card = $window.FindName("Card")
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(4.5)

$closeAnimated = {
    $timer.Stop()
    $fadeOut = New-Object System.Windows.Media.Animation.DoubleAnimation(1.0, 0.0, [TimeSpan]::FromMilliseconds(220))
    $fadeOut.Add_Completed({
        $window.Close()
    })
    $window.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fadeOut)
}

$card.Add_MouseLeftButtonUp({
    & $closeAnimated
})

$timer.Add_Tick({
    & $closeAnimated
})

$window.Add_Loaded({
    $wa = [System.Windows.SystemParameters]::WorkArea
    $window.Left = $wa.Right - $window.ActualWidth - 8
    $window.Top = $wa.Bottom - $window.ActualHeight - 8
    $fadeIn = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, [TimeSpan]::FromMilliseconds(220))
    $window.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fadeIn)
    $timer.Start()
})

$window.Add_Closed({
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown([System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
})

$window.Show()
[System.Windows.Threading.Dispatcher]::Run()
