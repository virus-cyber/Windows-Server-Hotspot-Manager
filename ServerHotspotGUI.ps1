param([switch]$Silent)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# 1. Инициализация сетевого профиля (приоритет Hyper-V vEthernet, иначе основной интернет)
$hvGuid = (Get-NetAdapter | Where-Object {$_.InterfaceDescription -like "*Hyper-V Virtual Ethernet*" -and $_.Status -eq "Up"} | Select-Object -First 1).InterfaceGuid
if ($hvGuid) {
    $profile = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]::GetConnectionProfiles() | Where-Object {$_.NetworkAdapter.NetworkAdapterId -eq $hvGuid}
} else {
    $profile = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]::GetInternetConnectionProfile()
}
$manager = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]::CreateFromConnectionProfile($profile)

# Функция запуска и настройки маршрутизации
function Start-ServerHotspotCore {
    param(
        [string]$CustomSsid = "",
        [string]$CustomPass = "",
        [int]$BandIndex = -1
    )
    
    $cfg = $manager.GetCurrentAccessPointConfiguration()
    if ($BandIndex -ge 0) {
        $targetBand = switch ($BandIndex) {
            1 { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::FiveGigahertz }
            2 { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz }
            default { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::TwoPointFourGigahertz }
        }
        if (-not $cfg.IsBandSupported($targetBand)) {
            return "UNSUPPORTED_BAND"
        }
        $cfg.Band = $targetBand
    }
    if ($CustomSsid -ne "") { $cfg.Ssid = $CustomSsid }
    if ($CustomPass -ne "") { $cfg.Passphrase = $CustomPass }

    $null = $manager.StopTetheringAsync()
    Start-Sleep -Seconds 2
    
    if ($cfg.Band -eq [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz) {
        $cfg.AuthenticationKind = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3
    } else {
        $cfg.AuthenticationKind = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2
    }
    
    $null = $manager.ConfigureAccessPointAsync($cfg)
    Start-Sleep -Seconds 2
    $null = $manager.StartTetheringAsync()
    Start-Sleep -Seconds 3

    # Настройка виртуального шлюза 192.168.137.1, Forwarding и NAT
    $vWifi = Get-NetAdapter -IncludeHidden | Where-Object {$_.InterfaceDescription -like "*Virtual Adapter*" -and $_.Status -eq "Up"} | Select-Object -First 1
    if ($vWifi) {
        Remove-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
        New-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -IPAddress 192.168.137.1 -PrefixLength 24 -ErrorAction SilentlyContinue | Out-Null
        Set-NetIPInterface -InterfaceIndex $vWifi.InterfaceIndex -Forwarding Enabled -ErrorAction SilentlyContinue
        Get-NetAdapter | Where-Object {$_.Status -eq "Up" -and $_.InterfaceIndex -ne $vWifi.InterfaceIndex} | Set-NetIPInterface -Forwarding Enabled -ErrorAction SilentlyContinue
        Get-NetConnectionProfile -InterfaceIndex $vWifi.InterfaceIndex -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue
        
        if (-not (Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue)) {
            New-NetNat -Name "WiFiHotspotNAT" -InternalIPInterfaceAddressPrefix 192.168.137.0/24 | Out-Null
        }
    }
    return "OK"
}

if ($Silent) {
    Start-Sleep -Seconds 10
    Start-ServerHotspotCore | Out-Null
    exit
}
# 2. Графический интерфейс (WPF XAML)
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows Server Wi-Fi Hotspot Manager" Height="640" Width="540"
        WindowStartupLocation="CenterScreen" ResizeMode="CanMinimize"
        Background="#1E1E1E" Foreground="#FFFFFF" FontFamily="Segoe UI">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="Background" Value="#2D2D30"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="12,8"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter Property="Background" Value="#3E3E42"/>
                </Trigger>
            </Style.Triggers>
        </Style>
        <Style TargetType="TextBox">
            <Setter Property="Background" Value="#252526"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="BorderBrush" Value="#3F3F46"/>
            <Setter Property="Padding" Value="8,6"/>
            <Setter Property="FontSize" Value="14"/>
        </Style>
    </Window.Resources>

    <Grid Margin="20">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Border Grid.Row="0" Background="#252526" CornerRadius="8" Padding="15" Margin="0,0,0,15">
            <Grid>
                <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="МОБИЛЬНЫЙ ХОТ-СПОТ СЕРВЕРА" FontSize="12" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                        <Ellipse x:Name="StatusDot" Width="12" Height="12" Fill="#F44336" Margin="0,0,8,0"/>
                        <TextBlock x:Name="StatusText" Text="Отключено" FontSize="18" FontWeight="Bold"/>
                    </StackPanel>
                </StackPanel>
                <Button x:Name="BtnToggle" Content="Включить раздачу" HorizontalAlignment="Right" Width="160" Height="40" Background="#0078D4" FontWeight="Bold" FontSize="14"/>
            </Grid>
        </Border>

        <Border Grid.Row="1" Background="#252526" CornerRadius="8" Padding="15" Margin="0,0,0,15">
            <StackPanel>
                <TextBlock Text="ПАРАМЕТРЫ СЕТИ (WPA2 / WPA3)" FontSize="12" Foreground="#9E9E9E" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <Grid Margin="0,0,0,10">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="15"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="Имя сети (SSID)" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <TextBox x:Name="TxtSsid"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                        <TextBlock Text="Пароль (мин. 8 символов)" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <TextBox x:Name="TxtPass"/>
                    </StackPanel>
                </Grid>
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="15"/>
                        <ColumnDefinition Width="160"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="Диапазон частот" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <ComboBox x:Name="CmbBand" Height="32" FontSize="14">
                            <ComboBoxItem Content="2.4 ГГц (Макс. дальность, WPA2)" Tag="2.4"/>
                            <ComboBoxItem Content="5 ГГц (Макс. скорость, WPA2)" Tag="5"/>
                            <ComboBoxItem Content="6 ГГц (Wi-Fi 6E/7 320 МГц, WPA3)" Tag="6"/>
                        </ComboBox>
                    </StackPanel>
                    <Button x:Name="BtnSave" Grid.Column="2" Content="Применить" VerticalAlignment="Bottom" Height="32" Background="#2E7D32" FontWeight="SemiBold"/>
                </Grid>
            </StackPanel>
        </Border>

        <Border Grid.Row="2" Background="#252526" CornerRadius="8" Padding="15" Margin="0,0,0,15">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="РАДИОМОДУЛЬ" FontSize="11" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <TextBlock x:Name="LblSpeed" Text="Линк: Н/Д" Margin="0,4,0,2" Foreground="#4FC3F7"/>
                    <TextBlock x:Name="LblBssid" Text="MAC: Н/Д" Foreground="#CCCCCC" FontSize="12"/>
                </StackPanel>
                <StackPanel Grid.Column="1">
                    <TextBlock Text="ШЛЮЗ И ТРАФИК (NAT)" FontSize="11" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <TextBlock x:Name="LblNat" Text="Шлюз: 192.168.137.1" Margin="0,4,0,2" Foreground="#81C784"/>
                    <TextBlock x:Name="LblTraffic" Text="Трафик: 0 МБ / 0 МБ" Foreground="#CCCCCC" FontSize="12"/>
                </StackPanel>
            </Grid>
        </Border>

        <TextBlock Grid.Row="3" x:Name="LblClientsHeader" Text="ПОДКЛЮЧЕННЫЕ УСТРОЙСТВА (0 / 8)" FontSize="12" Foreground="#9E9E9E" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <DataGrid Grid.Row="4" x:Name="GridClients" AutoGenerateColumns="False" IsReadOnly="True"
                  Background="#252526" Foreground="White" RowBackground="#252526" AlternatingRowBackground="#2D2D30"
                  BorderThickness="0" GridLinesVisibility="None" HeadersVisibility="Column" Margin="0,0,0,15">
            <DataGrid.ColumnHeaderStyle>
                <Style TargetType="DataGridColumnHeader">
                    <Setter Property="Background" Value="#333337"/>
                    <Setter Property="Foreground" Value="#CCCCCC"/>
                    <Setter Property="Padding" Value="8,6"/>
                </Style>
            </DataGrid.ColumnHeaderStyle>
            <DataGrid.Columns>
                <DataGridTextColumn Header="IP-адрес" Binding="{Binding IP}" Width="120"/>
                <DataGridTextColumn Header="MAC-адрес" Binding="{Binding MAC}" Width="140"/>
                <DataGridTextColumn Header="Статус / Имя" Binding="{Binding Host}" Width="*"/>
            </DataGrid.Columns>
        </DataGrid>

        <Grid Grid.Row="5">
            <CheckBox x:Name="ChkAutoStart" Content="Автозапуск при старте Windows Server" Foreground="#CCCCCC" VerticalAlignment="Center"/>
            <TextBlock Text="v1.2 • All-In-One Edition" HorizontalAlignment="Right" Foreground="#666666" VerticalAlignment="Center"/>
        </Grid>
    </Grid>
</Window>
"@
$reader = (New-Object System.Xml.XmlNodeReader $xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

$StatusDot = $window.FindName("StatusDot")
$StatusText = $window.FindName("StatusText")
$BtnToggle = $window.FindName("BtnToggle")
$TxtSsid = $window.FindName("TxtSsid")
$TxtPass = $window.FindName("TxtPass")
$CmbBand = $window.FindName("CmbBand")
$BtnSave = $window.FindName("BtnSave")
$LblSpeed = $window.FindName("LblSpeed")
$LblBssid = $window.FindName("LblBssid")
$LblNat = $window.FindName("LblNat")
$LblTraffic = $window.FindName("LblTraffic")
$LblClientsHeader = $window.FindName("LblClientsHeader")
$GridClients = $window.FindName("GridClients")
$ChkAutoStart = $window.FindName("ChkAutoStart")

$initCfg = $manager.GetCurrentAccessPointConfiguration()
$TxtSsid.Text = $initCfg.Ssid
$TxtPass.Text = $initCfg.Passphrase
$CmbBand.SelectedIndex = switch ($initCfg.Band) {
    ([Windows.Networking.NetworkOperators.TetheringWiFiBand]::FiveGigahertz) { 1 }
    ([Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz) { 2 }
    default { 0 }
}
$ChkAutoStart.IsChecked = [bool](Get-ScheduledTask -TaskName "ServerHotspotAutoStart" -ErrorAction SilentlyContinue)

function Update-UI {
    $isOn = ($manager.TetheringOperationalState -eq "On")
    if ($isOn) {
        if ($BtnToggle.IsEnabled) {
            $StatusDot.Fill = "#4CAF50"
            $StatusText.Text = "Активно (В эфире)"
            $BtnToggle.Content = "Выключить раздачу"
            $BtnToggle.Background = "#C62828"
        }
    } else {
        if ($BtnToggle.IsEnabled) {
            $StatusDot.Fill = "#F44336"
            $StatusText.Text = "Отключено"
            $BtnToggle.Content = "Включить раздачу"
            $BtnToggle.Background = "#0078D4"
        }
    }

    $vWifi = Get-NetAdapter -IncludeHidden | Where-Object {$_.InterfaceDescription -like "*Virtual Adapter*" -and $_.Status -eq "Up"} | Select-Object -First 1
    if ($vWifi) {
        $LblSpeed.Text = "Линк: $($vWifi.LinkSpeed)"
        $LblBssid.Text = "Адаптер: $($vWifi.Name) ($($vWifi.MacAddress))"
        $stats = Get-NetAdapterStatistics -Name $vWifi.Name -IncludeHidden -ErrorAction SilentlyContinue
        if ($stats) {
            $rx = [math]::Round($stats.ReceivedBytes/1MB, 2)
            $tx = [math]::Round($stats.SentBytes/1MB, 2)
            $LblTraffic.Text = "Скачано: $rx МБ | Отдано: $tx МБ"
        }
    } else {
        $LblSpeed.Text = "Линк: Нет активного интерфейса"
        $LblBssid.Text = "MAC: Ожидание запуска"
    }

    $nat = Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue
    $LblNat.Text = if ($nat) { "NAT Активен (192.168.137.1)" } else { "NAT Отключен" }

    # Мгновенный поиск клиентов без тормозящего Resolve-DnsName
    $allVirt = @(Get-NetAdapter -IncludeHidden | Where-Object {$_.InterfaceDescription -like "*Virtual Adapter*" -and $_.Status -eq "Up"}).InterfaceIndex
    if ($allVirt.Count -gt 0) {
        $neighbors = @(Get-NetNeighbor -InterfaceIndex $allVirt -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
            $_.IPAddress -like "192.168.137.*" -and 
            $_.IPAddress -ne "192.168.137.1" -and 
            $_.IPAddress -ne "192.168.137.255" -and 
            $_.LinkLayerAddress -ne "00-00-00-00-00-00" -and
            ($_.State -in @("Reachable","Stale","Delay","Probe"))
        })
    } else {
        $neighbors = @()
    }
    
    $count = [math]::Max($manager.ClientCount, $neighbors.Count)
    $LblClientsHeader.Text = "ПОДКЛЮЧЕННЫЕ УСТРОЙСТВА ($count / $($manager.MaxClientCount))"
    
    $list = foreach ($n in $neighbors) {
        [PSCustomObject]@{ 
            IP = $n.IPAddress
            MAC = $n.LinkLayerAddress
            Host = if ($n.State -eq "Reachable") { "Онлайн (Активен)" } else { "Подключен (Ожидание)" }
        }
    }
    $GridClients.ItemsSource = @($list)
}

# Таймер обновления каждую 1 секунду
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(1)
$timer.Add_Tick({ Update-UI })
$timer.Start()


function Run-HotspotAsync {
    param([string]$Ssid = "", [string]$Pass = "", [int]$Band = -1)
    
    $BtnToggle.IsEnabled = $false
    $BtnSave.IsEnabled = $false
    $StatusText.Text = "Применение настроек..."
    $StatusDot.Fill = "#FFC107"

    # Запускаем тяжелую сетевую задачу в фоновом потоке, чтобы окно не зависало
    $ps = [powershell]::Create().AddScript({
        param($mgr, $s, $p, $b)
        $cfg = $mgr.GetCurrentAccessPointConfiguration()
        if ($b -ge 0) {
            $targetBand = switch ($b) {
                1 { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::FiveGigahertz }
                2 { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz }
                default { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::TwoPointFourGigahertz }
            }
            if (-not $cfg.IsBandSupported($targetBand)) { return "UNSUPPORTED_BAND" }
            $cfg.Band = $targetBand
        }
        if ($s -ne "") { $cfg.Ssid = $s }
        if ($p -ne "") { $cfg.Passphrase = $p }

        $null = $mgr.StopTetheringAsync()
        Start-Sleep -Seconds 2
        
        if ($cfg.Band -eq [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz) {
            $cfg.AuthenticationKind = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3
        } else {
            $cfg.AuthenticationKind = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2
        }
        
        $null = $mgr.ConfigureAccessPointAsync($cfg)
        Start-Sleep -Seconds 2
        $null = $mgr.StartTetheringAsync()
        Start-Sleep -Seconds 3

        $vWifi = Get-NetAdapter -IncludeHidden | Where-Object {$_.InterfaceDescription -like "*Virtual Adapter*" -and $_.Status -eq "Up"} | Select-Object -First 1
        if ($vWifi) {
            Remove-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
            New-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -IPAddress 192.168.137.1 -PrefixLength 24 -ErrorAction SilentlyContinue | Out-Null
            Set-NetIPInterface -InterfaceIndex $vWifi.InterfaceIndex -Forwarding Enabled -ErrorAction SilentlyContinue
            Get-NetAdapter | Where-Object {$_.Status -eq "Up" -and $_.InterfaceIndex -ne $vWifi.InterfaceIndex} | Set-NetIPInterface -Forwarding Enabled -ErrorAction SilentlyContinue
            Get-NetConnectionProfile -InterfaceIndex $vWifi.InterfaceIndex -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue
            if (-not (Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue)) {
                New-NetNat -Name "WiFiHotspotNAT" -InternalIPInterfaceAddressPrefix 192.168.137.0/24 | Out-Null
            }
        }
        return "OK"
    }).AddArgument($manager).AddArgument($Ssid).AddArgument($Pass).AddArgument($Band)

    $handle = $ps.BeginInvoke()

    # Проверяем завершение фоновой задачи без блокировки окна
    $checkTimer = New-Object System.Windows.Threading.DispatcherTimer
    $checkTimer.Interval = [TimeSpan]::FromMilliseconds(300)
    $checkTimer.Add_Tick({
        if ($handle.IsCompleted) {
            $checkTimer.Stop()
            $res = $ps.EndInvoke($handle)
            $ps.Dispose()
            if ($res -eq "UNSUPPORTED_BAND") {
                [System.Windows.MessageBox]::Show("Выбранный диапазон заблокирован драйвером или региональными настройками адаптера (LAR).", "Ограничение оборудования", "OK", "Warning")
            }
            $BtnToggle.IsEnabled = $true
            $BtnSave.IsEnabled = $true
            Update-UI
        }
    })
    $checkTimer.Start()
}

$BtnToggle.Add_Click({
    if ($manager.TetheringOperationalState -eq "On") {
        $BtnToggle.IsEnabled = $false
        $StatusText.Text = "Остановка..."
        $null = $manager.StopTetheringAsync()
        Start-Sleep -Seconds 1
        $BtnToggle.IsEnabled = $true
        Update-UI
    } else {
        Run-HotspotAsync
    }
})

$BtnSave.Add_Click({
    if ($TxtPass.Text.Length -lt 8) {
        [System.Windows.MessageBox]::Show("Пароль должен содержать минимум 8 символов!", "Ошибка", "OK", "Warning")
        return
    }
    Run-HotspotAsync -Ssid $TxtSsid.Text -Pass $TxtPass.Text -Band $CmbBand.SelectedIndex
})

$ChkAutoStart.Add_Checked({
    $exePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $scriptPath = $MyInvocation.MyCommand.Path
    if ($exePath -like "*ServerHotspotManager.exe") {
        $action = New-ScheduledTaskAction -Execute $exePath -Argument "-Silent"
    } elseif ($scriptPath) {
        $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" -Silent"
    }
    if ($action) {
        $trigger = New-ScheduledTaskTrigger -AtStartup
        Register-ScheduledTask -TaskName "ServerHotspotAutoStart" -Action $action -Trigger $trigger -User "SYSTEM" -RunLevel Highest -Force | Out-Null
    }
})

$ChkAutoStart.Add_Unchecked({
    Unregister-ScheduledTask -TaskName "ServerHotspotAutoStart" -Confirm:$false -ErrorAction SilentlyContinue
})

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(3)
$timer.Add_Tick({ Update-UI })
$timer.Start()

Update-UI
$null = $window.ShowDialog()
