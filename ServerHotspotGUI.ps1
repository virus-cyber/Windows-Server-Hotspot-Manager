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

# Потокобезопасное хранилище для фонового сбора статистики (чтобы окно не тормозило при перетаскивании)
$syncData = [hashtable]::Synchronized(@{
    Speed   = "Линк: Проверка..."
    Bssid   = "Адаптер: Поиск..."
    Traffic = "Скачано: 0 МБ | Отдано: 0 МБ"
    Nat     = "NAT: Проверка..."
    Clients = @()
    Running = $true
    ForceNetSetup = $false
})

# Фоновый поток мониторинга сети и настройки IP/NAT (не блокирует интерфейс!)
$bgRunspace = [runspacefactory]::CreateRunspace()
$bgRunspace.Open()
$bgRunspace.SessionStateProxy.SetVariable("syncData", $syncData)
$bgPs = [powershell]::Create().AddScript({
    while ($syncData.Running) {
        try {
            $vWifi = Get-NetAdapter -IncludeHidden | Where-Object {$_.InterfaceDescription -like "*Virtual Adapter*" -and $_.Status -eq "Up"} | Select-Object -First 1
            
            # Если запрошена настройка шлюза и NAT после включения раздачи
            if ($syncData.ForceNetSetup -and $vWifi) {
                $syncData.ForceNetSetup = $false
                Remove-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
                New-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -IPAddress 192.168.137.1 -PrefixLength 24 -ErrorAction SilentlyContinue | Out-Null
                Set-NetIPInterface -InterfaceIndex $vWifi.InterfaceIndex -Forwarding Enabled -ErrorAction SilentlyContinue
                Get-NetAdapter | Where-Object {$_.Status -eq "Up" -and $_.InterfaceIndex -ne $vWifi.InterfaceIndex} | Set-NetIPInterface -Forwarding Enabled -ErrorAction SilentlyContinue
                Get-NetConnectionProfile -InterfaceIndex $vWifi.InterfaceIndex -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue
                if (-not (Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue)) {
                    New-NetNat -Name "WiFiHotspotNAT" -InternalIPInterfaceAddressPrefix 192.168.137.0/24 -ErrorAction SilentlyContinue | Out-Null
                }
            }

            if ($vWifi) {
                $syncData.Speed = "Линк: $($vWifi.LinkSpeed)"
                $syncData.Bssid = "Адаптер: $($vWifi.Name) ($($vWifi.MacAddress))"
                $stats = Get-NetAdapterStatistics -Name $vWifi.Name -IncludeHidden -ErrorAction SilentlyContinue
                if ($stats) {
                    $rx = [math]::Round($stats.ReceivedBytes/1MB, 2)
                    $tx = [math]::Round($stats.SentBytes/1MB, 2)
                    $syncData.Traffic = "Скачано: $rx МБ | Отдано: $tx МБ"
                }
                
                $neighbors = @(Get-NetNeighbor -InterfaceIndex $vWifi.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
                    $_.IPAddress -like "192.168.137.*" -and 
                    $_.IPAddress -ne "192.168.137.1" -and 
                    $_.IPAddress -ne "192.168.137.255" -and 
                    $_.LinkLayerAddress -ne "00-00-00-00-00-00" -and
                    ($_.State -in @("Reachable","Stale","Delay","Probe"))
                })
                $syncData.Clients = @(foreach ($n in $neighbors) {
                    [PSCustomObject]@{
                        IP = $n.IPAddress
                        MAC = $n.LinkLayerAddress
                        Host = if ($n.State -eq "Reachable") { "Онлайн (Активен)" } else { "Подключен (Ожидание)" }
                    }
                })
            } else {
                $syncData.Speed = "Линк: Нет активного интерфейса"
                $syncData.Bssid = "MAC: Ожидание запуска"
                $syncData.Clients = @()
            }

            $nat = Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue
            $syncData.Nat = if ($nat) { "NAT Активен (192.168.137.1)" } else { "NAT Отключен" }
        } catch {}
        Start-Sleep -Milliseconds 1200
    }
})
$bgPs.Runspace = $bgRunspace
$bgHandle = $bgPs.BeginInvoke()

# Пошаговый неблокирующий запуск WinRT в STA-потоке (без зависаний окна!)
$script:isBusy = $false
function Start-HotspotNonBlocking {
    param([bool]$ApplyConfig = $false)
    if ($script:isBusy) { return }
    
    $cfg = $manager.GetCurrentAccessPointConfiguration()
    if ($ApplyConfig) {
        $targetBand = switch ($CmbBand.SelectedIndex) {
            1 { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::FiveGigahertz }
            2 { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz }
            default { [Windows.Networking.NetworkOperators.TetheringWiFiBand]::TwoPointFourGigahertz }
        }
        if (-not $cfg.IsBandSupported($targetBand)) {
            [System.Windows.MessageBox]::Show("Выбранный диапазон заблокирован драйвером или региональными настройками адаптера (LAR).", "Ограничение оборудования", "OK", "Warning")
            return
        }
        $cfg.Ssid = $TxtSsid.Text
        $cfg.Passphrase = $TxtPass.Text
        $cfg.Band = $targetBand
    }
    
    $cfg.AuthenticationKind = if ($cfg.Band -eq [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz) {
        [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3
    } else {
        [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2
    }

    $script:isBusy = $true
    $BtnToggle.IsEnabled = $false; $BtnSave.IsEnabled = $false
    $StatusDot.Fill = "#FFC107"
    $StatusText.Text = "Остановка старой сессии..."

    $step = 0
    $stepTimer = New-Object System.Windows.Threading.DispatcherTimer
    $stepTimer.Interval = [TimeSpan]::FromMilliseconds(1500)
    $stepTimer.Add_Tick({
        $script:step++
        switch ($script:step) {
            1 {
                $null = $manager.StopTetheringAsync()
                $StatusText.Text = "Применение параметров..."
            }
            2 {
                $null = $manager.ConfigureAccessPointAsync($cfg)
                $StatusText.Text = "Запуск радиомодуля..."
            }
            3 {
                $null = $manager.StartTetheringAsync()
                $StatusText.Text = "Настройка шлюза и NAT..."
            }
            4 {
                $syncData.ForceNetSetup = $true
                $stepTimer.Stop()
                $script:isBusy = $false
                $BtnToggle.IsEnabled = $true; $BtnSave.IsEnabled = $true
            }
        }
    })
    $stepTimer.Start()
}

# Мгновенная отрисовка из памяти (0 мс задержки)
$uiTimer = New-Object System.Windows.Threading.DispatcherTimer
$uiTimer.Interval = [TimeSpan]::FromMilliseconds(800)
$uiTimer.Add_Tick({
    if (-not $script:isBusy) {
        if ($manager.TetheringOperationalState -eq "On") {
            $StatusDot.Fill = "#4CAF50"
            $StatusText.Text = "Активно (В эфире)"
            $BtnToggle.Content = "Выключить раздачу"
            $BtnToggle.Background = "#C62828"
        } else {
            $StatusDot.Fill = "#F44336"
            $StatusText.Text = "Отключено"
            $BtnToggle.Content = "Включить раздачу"
            $BtnToggle.Background = "#0078D4"
        }
    }
    $LblSpeed.Text = $syncData.Speed
    $LblBssid.Text = $syncData.Bssid
    $LblTraffic.Text = $syncData.Traffic
    $LblNat.Text = $syncData.Nat
    
    $count = [math]::Max($manager.ClientCount, $syncData.Clients.Count)
    $LblClientsHeader.Text = "ПОДКЛЮЧЕННЫЕ УСТРОЙСТВА ($count / $($manager.MaxClientCount))"
    $GridClients.ItemsSource = $syncData.Clients
})
$uiTimer.Start()

$BtnToggle.Add_Click({
    if ($manager.TetheringOperationalState -eq "On") {
        $null = $manager.StopTetheringAsync()
    } else {
        Start-HotspotNonBlocking -ApplyConfig $false
    }
})

$BtnSave.Add_Click({
    if ($TxtPass.Text.Length -lt 8) {
        [System.Windows.MessageBox]::Show("Пароль должен содержать минимум 8 символов!", "Ошибка", "OK", "Warning")
        return
    }
    Start-HotspotNonBlocking -ApplyConfig $true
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
$window.Add_Closed({
$syncData.Running = $false
$uiTimer.Stop()
$bgPs.Dispose()
$bgRunspace.Close()
})
$null = $window.ShowDialog()

