param([switch]$Silent)

# Защита от запуска второй копии программы (Mutex + сигнал на разворачивание из трея)
$createdNew = $false
$script:appMutex = New-Object System.Threading.Mutex($true, "Global\ServerHotspotManager_SingleInstance", [ref]$createdNew)

if (-not $createdNew) {
    # Если программа уже запущена, отправляем ей сигнал по NamedPipe, чтобы она развернулась из трея
    if (-not $Silent) {
        try {
            $pipeClient = New-Object System.IO.Pipes.NamedPipeClientStream(".", "ServerHotspotManager_Pipe", [System.IO.Pipes.PipeDirection]::Out)
            $pipeClient.Connect(500)
            $writer = New-Object System.IO.StreamWriter($pipeClient)
            $writer.WriteLine("SHOW")
            $writer.Flush()
            $pipeClient.Dispose()
        } catch {}
    }
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

# 1. Инициализация сетевого профиля (приоритет Hyper-V vEthernet, иначе основной интернет)
$hvGuid = (Get-NetAdapter | Where-Object {$_.InterfaceDescription -like "*Hyper-V Virtual Ethernet*" -and $_.Status -eq "Up"} | Select-Object -First 1).InterfaceGuid
if ($hvGuid) {
    $profile = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]::GetConnectionProfiles() | Where-Object {$_.NetworkAdapter.NetworkAdapterId -eq $hvGuid}
} else {
    $profile = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]::GetInternetConnectionProfile()
}
$manager = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]::CreateFromConnectionProfile($profile)

# Функция запуска и настройки маршрутизации (для фонового режима -Silent)
function Start-ServerHotspotCore {
    $cfg = $manager.GetCurrentAccessPointConfiguration()
    $null = $manager.StopTetheringAsync()
    Start-Sleep -Seconds 2
    
    $cfg.AuthenticationKind = if ($cfg.Band -eq [Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz) {
        [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3
    } else {
        [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2
    }
    
    $null = $manager.ConfigureAccessPointAsync($cfg)
    Start-Sleep -Seconds 2
    $null = $manager.StartTetheringAsync()
    Start-Sleep -Seconds 3

    $vWifi = Get-NetAdapter -IncludeHidden | Where-Object {($_.InterfaceDescription -like "*Virtual Adapter*" -or $_.InterfaceDescription -like "*#3*" -or $_.InterfaceDescription -like "*#4*") -and $_.Status -eq "Up"} | Select-Object -First 1
    if ($vWifi) {
        Remove-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
        New-NetIPAddress -InterfaceIndex $vWifi.InterfaceIndex -IPAddress 192.168.137.1 -PrefixLength 24 -ErrorAction SilentlyContinue | Out-Null
        Set-NetIPInterface -InterfaceIndex $vWifi.InterfaceIndex -Forwarding Enabled -ErrorAction SilentlyContinue
        Get-NetAdapter | Where-Object {$_.Status -eq "Up" -and $_.InterfaceIndex -ne $vWifi.InterfaceIndex} | Set-NetIPInterface -Forwarding Enabled -ErrorAction SilentlyContinue
        Get-NetConnectionProfile -InterfaceIndex $vWifi.InterfaceIndex -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue
        if (-not (Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue)) {
            New-NetNat -Name "WiFiHotspotNAT" -InternalIPInterfaceAddressPrefix 192.168.137.0/24 -ErrorAction SilentlyContinue | Out-Null
        }
    }
}

if ($Silent) {
    Start-Sleep -Seconds 10
    Start-ServerHotspotCore
    exit
}

# 2. Графический интерфейс (WPF XAML)
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows Server Wi-Fi Hotspot Manager" Height="680" Width="1080"
        WindowStartupLocation="CenterScreen" ResizeMode="CanResize"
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
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Border Grid.Row="0" Background="#252526" CornerRadius="8" Padding="15" Margin="0,0,0,12">
            <Grid>
                <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="МОБИЛЬНЫЙ ХОТ-СПОТ СЕРВЕРА" FontSize="12" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                        <Ellipse x:Name="StatusDot" Width="12" Height="12" Fill="#F44336" Margin="0,0,8,0"/>
                        <TextBlock x:Name="StatusText" Text="Отключено" FontSize="18" FontWeight="Bold"/>
                    </StackPanel>
                </StackPanel>
                <Button x:Name="BtnToggle" Content="Включить раздачу" HorizontalAlignment="Right" Width="165" Height="40" Background="#0078D4" FontWeight="Bold" FontSize="14"/>
            </Grid>
        </Border>

        <Border Grid.Row="1" Background="#252526" CornerRadius="8" Padding="15" Margin="0,0,0,12">
            <StackPanel>
                <TextBlock Text="ПАРАМЕТРЫ СЕТИ И МАРШРУТИЗАЦИИ" FontSize="12" Foreground="#9E9E9E" FontWeight="SemiBold" Margin="0,0,0,8"/>
                <Grid Margin="0,0,0,10">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="1.2*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="Имя сети (SSID)" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <TextBox x:Name="TxtSsid"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                        <TextBlock Text="Пароль (мин. 8 символов)" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <TextBox x:Name="TxtPass"/>
                    </StackPanel>
                    <StackPanel Grid.Column="4">
                        <TextBlock Text="Откуда брать интернет (WAN)" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <ComboBox x:Name="CmbWan" Height="32" FontSize="13"/>
                    </StackPanel>
                </Grid>
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="110"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="130"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="Диапазон частот" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <ComboBox x:Name="CmbBand" Height="32" FontSize="13">
                            <ComboBoxItem Content="2.4 ГГц"/>
                            <ComboBoxItem Content="5 ГГц"/>
                            <ComboBoxItem Content="6 ГГц (Wi-Fi 7)"/>
                        </ComboBox>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                        <TextBlock Text="Шифрование" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <ComboBox x:Name="CmbAuth" Height="32" FontSize="13">
                            <ComboBoxItem Content="WPA2 (Совместимый)"/>
                            <ComboBoxItem Content="WPA2 / WPA3 (Смешанный)"/>
                            <ComboBoxItem Content="WPA3 (Только новые)"/>
                        </ComboBox>
                    </StackPanel>
                    <StackPanel Grid.Column="4">
                        <TextBlock Text="Лимит клиентов" Foreground="#CCCCCC" Margin="0,0,0,4"/>
                        <TextBox x:Name="TxtMaxClients" Text="8" HorizontalContentAlignment="Center"/>
                    </StackPanel>
                    <Button x:Name="BtnSave" Grid.Column="6" Content="Применить" VerticalAlignment="Bottom" Height="32" Background="#2E7D32" FontWeight="SemiBold"/>
                </Grid>
            </StackPanel>
        </Border>

        <!-- Блок 2: Расширенная телеметрия из 3 колонок -->
        <Border Grid.Row="2" Background="#252526" CornerRadius="8" Padding="12" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="1.1*"/>
                    <ColumnDefinition Width="12"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="12"/>
                    <ColumnDefinition Width="1.1*"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="АППАРАТНЫЙ МОДУЛЬ" FontSize="11" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <TextBlock x:Name="LblHwName" Text="Карта: Определение..." Margin="0,4,0,2" Foreground="#FFFFFF" FontSize="12" TextTrimming="CharacterEllipsis"/>
                    <TextBlock x:Name="LblHwBands" Text="Диапазоны: 2.4 / 5 / 6 ГГц" Foreground="#81C784" FontSize="11" Margin="0,2,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                    <TextBlock Text="РАДИОЭФИР И КАНАЛ" FontSize="11" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <TextBlock x:Name="LblSpeed" Text="Линк: Н/Д" Margin="0,4,0,2" Foreground="#4FC3F7" FontSize="12"/>
                    <TextBlock x:Name="LblBssid" Text="Интерфейс: Н/Д" Foreground="#CCCCCC" FontSize="11"/>
                    <TextBlock x:Name="LblWidth" Text="Ширина / Стандарт: Н/Д" Foreground="#BA68C8" FontSize="11" Margin="0,2,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="4">
                    <TextBlock Text="МАРШРУТИЗАЦИЯ И WAN" FontSize="11" Foreground="#9E9E9E" FontWeight="SemiBold"/>
                    <TextBlock x:Name="LblNat" Text="Шлюз: 192.168.137.1" Margin="0,4,0,2" Foreground="#81C784" FontSize="12"/>
                    <TextBlock x:Name="LblTraffic" Text="Трафик: 0 МБ / 0 МБ" Foreground="#CCCCCC" FontSize="11"/>
                    <TextBlock x:Name="LblWanInfo" Text="WAN IP: Проверка..." Foreground="#FFB74D" FontSize="11" Margin="0,2,0,0"/>
                </StackPanel>
            </Grid>
        </Border>

        <TextBlock Grid.Row="3" x:Name="LblClientsHeader" Text="ПОДКЛЮЧЕННЫЕ УСТРОЙСТВА (0 / 8)" FontSize="12" Foreground="#9E9E9E" FontWeight="SemiBold" Margin="0,0,0,6"/>
        
        <DataGrid Grid.Row="4" x:Name="GridClients" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Single"
                  Background="#252526" Foreground="White" RowBackground="#252526" AlternatingRowBackground="#2D2D30"
                  BorderThickness="0" GridLinesVisibility="None" HeadersVisibility="Column" Margin="0,0,0,10">
            <DataGrid.ColumnHeaderStyle>
                <Style TargetType="DataGridColumnHeader">
                    <Setter Property="Background" Value="#333337"/>
                    <Setter Property="Foreground" Value="#CCCCCC"/>
                    <Setter Property="Padding" Value="8,6"/>
                </Style>
            </DataGrid.ColumnHeaderStyle>
              <DataGrid.Columns>
                <DataGridTextColumn Header="IP-адрес" Binding="{Binding IP}" Width="110"/>
                <DataGridTextColumn Header="Устройство / MAC" Binding="{Binding Device}" Width="200"/>
                <DataGridTextColumn Header="Вход (В сети)" Binding="{Binding TimeInfo}" Width="150"/>
                <DataGridTextColumn Header="Канал / Ширина" Binding="{Binding ChannelInfo}" Width="115">
                   <DataGridTextColumn.ElementStyle>
                     <Style TargetType="TextBlock">
                       <Setter Property="HorizontalAlignment" Value="Center"/>
                       <Setter Property="VerticalAlignment" Value="Center"/>
                     </Style>
                   </DataGridTextColumn.ElementStyle>
                 </DataGridTextColumn>

                <DataGridTextColumn Header="Скорость (↓ / ↑)" Binding="{Binding Speed}" Width="130"/>
                <DataGridTextColumn Header="Трафик (↓ Скач / ↑ Отд)" Binding="{Binding Traffic}" Width="155">
                   <DataGridTextColumn.ElementStyle>
                     <Style TargetType="TextBlock">
                       <Setter Property="HorizontalAlignment" Value="Center"/>
                       <Setter Property="VerticalAlignment" Value="Center"/>
                     </Style>
                   </DataGridTextColumn.ElementStyle>
                </DataGridTextColumn>        
                <DataGridTextColumn Header="Активный сайт / Сервис" Binding="{Binding CurrentSite}" Width="175"/>
                <DataGridTextColumn Header="Статус" Binding="{Binding Status}" Width="*"/>
              </DataGrid.Columns>
        </DataGrid>

        <!-- Кнопки управления -->
        <Grid Grid.Row="5" Margin="0,0,0,12">
            <Button x:Name="BtnFactoryReset" Content="Сбросить все настройки Windows" HorizontalAlignment="Left" Background="#424242" Padding="10,6" ToolTip="Удаляет правила NAT, баны брандмауэра, автозапуск и возвращает лимит 8 клиентов"/>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="BtnKick" Content="Отключить (Сброс)" Background="#D84315" Padding="10,6" Margin="0,0,8,0"/>
                <Button x:Name="BtnBan" Content="Заблокировать доступ" Background="#B71C1C" Padding="10,6" Margin="0,0,8,0"/>
                <Button x:Name="BtnUnban" Content="Разблокировать" Background="#2E7D32" Padding="10,6"/>
            </StackPanel>
        </Grid>

        <Grid Grid.Row="6">
            <CheckBox x:Name="ChkAutoStart" Content="Автозапуск при старте Windows Server" Foreground="#CCCCCC" VerticalAlignment="Center"/>
            <TextBlock Text="v2.0 • Pro Control Edition" HorizontalAlignment="Right" Foreground="#666666" VerticalAlignment="Center"/>
        </Grid>
    </Grid>
</Window>
"@

$reader = (New-Object System.Xml.XmlNodeReader $xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

try {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 0, 120, 212))), 1, 1, 30, 30)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), 2.5
    $g.DrawArc($pen, 7, 9, 18, 18, 225, 90)
    $g.DrawArc($pen, 11, 13, 10, 10, 225, 90)
    $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)), 14, 21, 4, 4)
    $g.Dispose()
    $window.Icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($bmp.GetHicon(), [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
} catch {}

$LblHwName = $window.FindName("LblHwName")
$LblWidth = $window.FindName("LblWidth")
$LblWanInfo = $window.FindName("LblWanInfo")

# Заполняем аппаратную информацию о физической Wi-Fi карте один раз при старте
$physWifi = Get-NetAdapter | Where-Object {$_.InterfaceDescription -like "*Wi-Fi*" -or $_.InterfaceDescription -like "*Wireless*"} | Select-Object -First 1
if ($physWifi) {
    $LblHwName.Text = $physWifi.InterfaceDescription
}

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
$BtnKick = $window.FindName("BtnKick")
$BtnBan = $window.FindName("BtnBan")
$BtnUnban = $window.FindName("BtnUnban")
$ChkAutoStart = $window.FindName("ChkAutoStart")

$initCfg = $manager.GetCurrentAccessPointConfiguration()
$TxtSsid.Text = $initCfg.Ssid
$TxtPass.Text = $initCfg.Passphrase
$CmbBand.SelectedIndex = switch ($initCfg.Band) {
    ([Windows.Networking.NetworkOperators.TetheringWiFiBand]::FiveGigahertz) { 1 }
    ([Windows.Networking.NetworkOperators.TetheringWiFiBand]::SixGigahertz) { 2 }
    default { 0 }
}

$CmbWan = $window.FindName("CmbWan")
$TxtMaxClients = $window.FindName("TxtMaxClients")

# Заполняем список доступных сетевых адаптеров для раздачи интернета
$wanAdapters = @(Get-NetAdapter | Where-Object {$_.Status -eq "Up" -and $_.InterfaceDescription -notlike "*Virtual Adapter*" -and $_.InterfaceDescription -notlike "*Wi-Fi Direct*"} | Select-Object Name, InterfaceDescription, InterfaceIndex, InterfaceGuid)
foreach ($wa in $wanAdapters) {
    $item = New-Object System.Windows.Controls.ComboBoxItem
    $item.Content = "$($wa.Name) ($($wa.InterfaceDescription))"
    $item.Tag = $wa.InterfaceIndex
    $CmbWan.Items.Add($item) | Out-Null
    if ($wa.InterfaceDescription -like "*Hyper-V Virtual Ethernet*") { $CmbWan.SelectedItem = $item }
}
if ($CmbWan.SelectedIndex -lt 0 -and $CmbWan.Items.Count -gt 0) { $CmbWan.SelectedIndex = 0 }

# Читаем текущий лимит клиентов из реестра или API
$regMax = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings" -Name "WifiMaxPeerCount" -ErrorAction SilentlyContinue).WifiMaxPeerCount
$TxtMaxClients.Text = if ($regMax) { "$regMax" } else { "$($manager.MaxClientCount)" }

$CmbAuth = $window.FindName("CmbAuth")
$CmbAuth.SelectedIndex = switch ($initCfg.AuthenticationKind) {
    ([Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3TransitionMode) { 1 }
    ([Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3) { 2 }
    default { 0 }
}

$ChkAutoStart.IsChecked = [bool](Get-ScheduledTask -TaskName "ServerHotspotAutoStart" -ErrorAction SilentlyContinue)

$syncData = [hashtable]::Synchronized(@{
    Speed         = "Линк: Проверка..."
    Bssid         = "Адаптер: Поиск..."
    Traffic       = "Скачано: 0 МБ | Отдано: 0 МБ"
    Nat           = "NAT: Проверка..."
    SelectedWanIndex = 0
    Clients       = @()
    ClientsRaw = ""
    ClientHistory = @{}
    Running       = $true
    ForceNetSetup = $false
    WanDetails   = "WAN: Проверка..."
    WidthDetails = "Шлюз: 192.168.137.1 | MTU: 1500"
    SiteLogs = [hashtable]::Synchronized(@{})
})

$bgRunspace = [runspacefactory]::CreateRunspace()
$bgRunspace.Open()
$bgRunspace.SessionStateProxy.SetVariable("syncData", $syncData)
$bgPs = [powershell]::Create().AddScript({
    Import-Module NetTCPIP -ErrorAction SilentlyContinue
    Import-Module NetAdapter -ErrorAction SilentlyContinue

    function Format-BytesPretty($bytes) {
        if ($bytes -lt 0) { $bytes = 0 }
        if ($bytes -ge 1GB) { return "{0:N2} ГБ" -f ($bytes / 1GB) }
        elseif ($bytes -ge 1MB) { return "{0:N1} МБ" -f ($bytes / 1MB) }
        elseif ($bytes -ge 1KB) { return "{0:N0} КБ" -f ($bytes / 1KB) }
        else { return "{0:N0} Б" -f $bytes }
    }

    function Format-SpeedPretty($bytesPerSec) {
        if ($bytesPerSec -le 512) { return "0 КБ/с" }
        $mbps = ($bytesPerSec * 8) / 1MB
        if ($mbps -ge 1) { return "{0:N1} Мбит/с" -f $mbps }
        else { return "{0:N0} КБ/с" -f ($bytesPerSec / 1KB) }
    }

    function Get-DeviceVendor($mac) {
        $clean = $mac -replace "[:-]", ""
        if ($clean.Length -lt 6) { return "Устройство" }
        $secondChar = $clean.Substring(1,1).ToUpper()
        if ($secondChar -in @("2","6","A","E")) { return "Смартфон (Private MAC)" }
        $oui = $clean.Substring(0,6).ToUpper()
        switch -Regex ($oui) {
            "^(0017F2|D0034B|F01898|3C22FB|A483E7|88665A)" { return "Apple" }
            "^(0012FB|001599|28395E|5001BB|8425DB|BC1485)" { return "Samsung" }
            "^(009EC8|14F65A|286C07|640980|7811DC|F8A45F)" { return "Xiaomi" }
            "^(001B21|001E64|3C970E|6805CA|8086F2|A4C3F0)" { return "Intel PC" }
            default { return "Клиент Wi-Fi" }
        }
    }
    
    $dnsCache = @{}
    function Resolve-ServicePretty($extIp) {
        if (-not $extIp -or $extIp -eq "0.0.0.0") { return "—" }
        if ($dnsCache.ContainsKey($extIp)) { return $dnsCache[$extIp] }
        $hostName = $extIp
        try {
            $task = [System.Net.Dns]::GetHostEntryAsync($extIp)
            if ($task.Wait(150) -and $task.Result.HostName) {
                $raw = $task.Result.HostName.ToLower()
                if ($raw -match "1e100\.net|google|youtube|ggpht") { $hostName = "YouTube / Google" }
                elseif ($raw -match "vk\.com|userapi|vkontakte|mail\.ru") { $hostName = "VK / Mail.ru" }
                elseif ($raw -match "telegram|t\.me") { $hostName = "Telegram" }
                elseif ($raw -match "whatsapp|fbcdn|instagram|facebook") { $hostName = "WhatsApp / Meta" }
                elseif ($raw -match "yandex|ya\.ru") { $hostName = "Яндекс" }
                elseif ($raw -match "tiktok|byteoversea") { $hostName = "TikTok" }
                elseif ($raw -match "cloudflare") { $hostName = "Cloudflare" }
                elseif ($raw -match "amazonaws|cloudfront") { $hostName = "AWS Cloud" }
                elseif ($raw -match "apple|icloud") { $hostName = "Apple / iCloud" }
                elseif ($raw -match "microsoft|msedge|windows") { $hostName = "Microsoft" }
                else {
                    $parts = $raw -split "\."
                    if ($parts.Count -ge 2) { $hostName = "$($parts[-2]).$($parts[-1])" } else { $hostName = $raw }
                }
            }
        } catch {}
        $dnsCache[$extIp] = $hostName
        return $hostName
    }

    # Локальный словарь истории внутри самого фонового потока (работает в 10 раз быстрее и без конфликтов потоков!)
    $localHistory = @{}
    $lastRx = 0.0
    $lastTx = 0.0
    $lastTime = Get-Date

    $localSiteStats = @{}
    
    while ($syncData.Running) {
        try {
            $gwIp = Get-NetIPAddress -IPAddress "192.168.137.1" -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $gwIp) {
                $gwIp = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {$_.InterfaceAlias -like "*Беспроводная*" -or $_.InterfaceAlias -like "*Wi-Fi*" -or $_.InterfaceAlias -like "*Local Area Connection*"} | Where-Object {$_.IPAddress -like "169.254.*"} | Select-Object -First 1
            }

            if ($syncData.ForceNetSetup -and $gwIp) {
                $syncData.ForceNetSetup = $false
                $idx = $gwIp.InterfaceIndex
                Remove-NetIPAddress -InterfaceIndex $idx -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
                New-NetIPAddress -InterfaceIndex $idx -IPAddress 192.168.137.1 -PrefixLength 24 -ErrorAction SilentlyContinue | Out-Null
                $wanIdx = $syncData.SelectedWanIndex
                if ($wanIdx -gt 0) {
                    Set-NetIPInterface -InterfaceIndex $wanIdx -Forwarding Enabled -ErrorAction SilentlyContinue
                } else {
                    Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {$_.InterfaceIndex -ne $idx} | Set-NetIPInterface -Forwarding Enabled -ErrorAction SilentlyContinue
                }
                Get-NetConnectionProfile -InterfaceIndex $idx -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue
                if (-not (Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue)) {
                    New-NetNat -Name "WiFiHotspotNAT" -InternalIPInterfaceAddressPrefix 192.168.137.0/24 -ErrorAction SilentlyContinue | Out-Null
                }
            }

            if ($gwIp -and $gwIp.IPAddress -eq "192.168.137.1") {
                $idx = $gwIp.InterfaceIndex
                $syncData.Speed = "Линк: Активен (Индекс $idx)"
                $syncData.Bssid = "Интерфейс: $($gwIp.InterfaceAlias)"
                
                $totalRx = 0.0
                $totalTx = 0.0
                try {
                    $stats = Get-NetAdapterStatistics -Name $gwIp.InterfaceAlias -IncludeHidden -ErrorAction Stop
                    $totalRx = [double]$stats.ReceivedBytes
                    $totalTx = [double]$stats.SentBytes
                } catch {
                    # Запасной способ чтения байтов, если имя скрытого адаптера недоступно
                    $allStats = Get-NetAdapterStatistics -IncludeHidden -ErrorAction SilentlyContinue | Where-Object {$_.Name -eq $gwIp.InterfaceAlias}
                    if ($allStats) {
                        $totalRx = [double]$allStats.ReceivedBytes
                        $totalTx = [double]$allStats.SentBytes
                    }
                }
                $syncData.Traffic = "Скачано: $(Format-BytesPretty $totalRx) | Отдано: $(Format-BytesPretty $totalTx)"
                
                $natSessions = @()
                try { $natSessions = @(Get-NetNatSession -ErrorAction SilentlyContinue) } catch {}
                
                # --- НАЧАЛО НОВОГО БЛОКА (WAN, NAT-сессии и параметры линка) ---
                $wanIpObj = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {$_.InterfaceIndex -ne $idx -and $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*"} | Select-Object -First 1
                $syncData.WanDetails = if ($wanIpObj) { "WAN: $($wanIpObj.IPAddress) | Сессий NAT: $($natSessions.Count)" } else { "WAN: Нет IP | Сессий NAT: $($natSessions.Count)" }
                
                $vStats = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object {$_.InterfaceIndex -eq $idx}
                $spdStr = if ($vStats -and $vStats.LinkSpeed) { $vStats.LinkSpeed } else { "Активен" }
                
                # Вычисляем ширину канала по скорости линка
                $chWidth = "Авто"
                if ($spdStr -match "([\d\.]+)\s*(Gbps|Mbps)") {
                    $mbpsVal = [double]$Matches[1]
                    if ($Matches[2] -eq "Gbps") { $mbpsVal = $mbpsVal * 1000 }
                    if ($mbpsVal -gt 2882) { $chWidth = "320 МГц (Wi-Fi 7)" }
                    elseif ($mbpsVal -gt 1441) { $chWidth = "160 МГц" }
                    elseif ($mbpsVal -gt 600) { $chWidth = "80 МГц" }
                    elseif ($mbpsVal -gt 200) { $chWidth = "40 МГц" }
                    elseif ($mbpsVal -gt 0) { $chWidth = "20 МГц" }
                }
                
                $syncData.Speed = "Линк: $spdStr (Индекс $idx)"
                $syncData.WidthDetails = "Ширина канала: $chWidth"

                # --- КОНЕЦ НОВОГО БЛОКА ---
                $bannedRules = @()
                try { $bannedRules = @(Get-NetFirewallRule -DisplayName "HotspotBan_*" -ErrorAction SilentlyContinue | ForEach-Object { $_.DisplayName -replace "HotspotBan_", "" }) } catch {}

                $neighbors = @(Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
                    $_.IPAddress -like "192.168.137.*" -and 
                    $_.IPAddress -ne "192.168.137.1" -and 
                    $_.IPAddress -ne "192.168.137.255" -and
                    $_.LinkLayerAddress -ne "00-00-00-00-00-00" -and
                    $_.LinkLayerAddress -ne ""
                })

                $now = Get-Date
                if ($lastRx -eq 0 -and $lastTx -eq 0) {
                    $lastRx = $totalRx; $lastTx = $totalTx; $lastTime = $now
                }
                $dt = ($now - $lastTime).TotalSeconds
                $deltaDown = [math]::Max(0, $totalTx - $lastTx)
                $deltaUp   = [math]::Max(0, $totalRx - $lastRx)
                if ($dt -gt 0.2) {
                    $lastRx = $totalRx; $lastTx = $totalTx; $lastTime = $now
                }

                $clientSessions = @{}
                $totalActiveWeight = 0
                foreach ($n in $neighbors) {
                    $ip = $n.IPAddress
                    $sCount = @($natSessions | Where-Object {$_.InternalIPAddress -eq $ip}).Count
                    $weight = if ($sCount -gt 0) { $sCount } elseif ($n.State -eq "Reachable") { 1 } else { 0 }
                    $clientSessions[$ip] = @{ Count = $sCount; Weight = $weight }
                    $totalActiveWeight += $weight
                    
                    # Структурированный учет сайтов для клиента: [IP клиента] -> @{ "Сайт" = @{ FirstTime; LastTime; Bytes; Hits; Endpoint } }
                    if (-not $localSiteStats.ContainsKey($ip)) {
                        $localSiteStats[$ip] = @{}
                    }
                    $uSites = $localSiteStats[$ip]

                    $userSessions = @($natSessions | Where-Object {$_.InternalIPAddress -eq $ip})
                    $webSessions = @($userSessions | Where-Object {$_.ExternalDestinationPort -in @(443, 80)})
                    if ($webSessions.Count -eq 0) { $webSessions = $userSessions }

                    $siteCol = "—"
                    if ($webSessions.Count -gt 0) {
                        $lastSess = $webSessions | Select-Object -Last 1
                        $siteCol = Resolve-ServicePretty $lastSess.ExternalDestinationAddress
                        $proto = if ($lastSess.Protocol -eq 6) { "TCP" } elseif ($lastSess.Protocol -eq 17) { "UDP" } else { "$($lastSess.Protocol)" }
                        $epStr = "$($lastSess.ExternalDestinationAddress):$($lastSess.ExternalDestinationPort) ($proto)"
                        $timeNowStr = $now.ToString("dd.MM HH:mm:ss")

                        # Распределяем скачанный за этот тик трафик клиента на активный сайт
                        $siteDeltaBytes = if ($dt -gt 0.2 -and $totalActiveWeight -gt 0) { ($deltaDown + $deltaUp) * ($cInfo.Weight / $totalActiveWeight) } else { 0 }

                        if (-not $uSites.ContainsKey($siteCol)) {
                            $uSites[$siteCol] = @{
                                FirstTime = $timeNowStr
                                LastTime  = $timeNowStr
                                Bytes     = [double]$siteDeltaBytes
                                Hits      = 1
                                Endpoint  = $epStr
                            }
                        } else {
                            $uSites[$siteCol].LastTime = $timeNowStr
                            $uSites[$siteCol].Bytes   += [double]$siteDeltaBytes
                            $uSites[$siteCol].Hits    += 1
                            $uSites[$siteCol].Endpoint = $epStr
                        }
                    }

                    # Формируем компактную строку журнала для передачи в UI (сортируем по последнему обращению)
                    $logLines = foreach ($k in $uSites.Keys) {
                        $st = $uSites[$k]
                        $mbStr = Format-BytesPretty $st.Bytes
                        "[$($st.LastTime)]  $k  |  Трафик: $mbStr  |  Запросов: $($st.Hits)  |  Сервер: $($st.Endpoint)  (Вход: $($st.FirstTime))"
                    }
                    $syncData.SiteLogs[$ip] = ($logLines | Sort-Object -Descending) -join "`n"                 
                }

                $rawRows = foreach ($n in $neighbors) {
                    $ip = $n.IPAddress
                    $mac = $n.LinkLayerAddress
                    if (-not $localHistory.ContainsKey($ip)) {
                        $hName = ""
                        try { $hName = (([System.Net.Dns]::GetHostEntry($ip)).HostName) -replace "\.mshome\.net$", "" } catch {}
                        if (-not $hName -or $hName -eq $ip) { $hName = Get-DeviceVendor $mac }

                        $localHistory[$ip] = @{
                            TimeObj   = $now
                            TimeStr   = ($now.ToString("dd.MM.yyyy HH:mm"))
                            DownBytes = 0.0
                            UpBytes   = 0.0
                            Name      = $hName
                        }
                    }
                    $hist = $localHistory[$ip]
                    $cInfo = $clientSessions[$ip]

                    if ($totalActiveWeight -gt 0 -and $cInfo.Weight -gt 0 -and $dt -gt 0.2) {
                        $share = $cInfo.Weight / $totalActiveWeight
                        $myDeltaDown = $deltaDown * $share
                        $myDeltaUp   = $deltaUp * $share
                        $hist.DownBytes += $myDeltaDown
                        $hist.UpBytes   += $myDeltaUp
                        $spdDownBytes = $myDeltaDown / $dt
                        $spdUpBytes   = $myDeltaUp / $dt
                    } else {
                        $spdDownBytes = 0; $spdUpBytes = 0
                    }

                    $speedCol = "↓ $(Format-SpeedPretty $spdDownBytes)  ↑ $(Format-SpeedPretty $spdUpBytes)"
                    $trafficCol = "↓ $(Format-BytesPretty $hist.DownBytes)  ↑ $(Format-BytesPretty $hist.UpBytes)"

                    $span = $now - $hist.TimeObj
                    $uptime = if ($span.TotalHours -ge 1) { "{0}ч {1}м" -f [math]::Floor($span.TotalHours), $span.Minutes } else { "{0} мин" -f [math]::Max(1, [math]::Floor($span.TotalMinutes)) }
                    $timeCol = "$($hist.TimeStr) ($uptime)"

                    $isBanned = $bannedRules -contains $ip
                    $statusStr = if ($isBanned) { "Заблокирован" }
                       elseif ($cInfo.Count -gt 0) { "Активен ($($cInfo.Count) соед.)" }
                       elseif ($n.State -eq "Reachable") { "В сети (Простой)" }
                       else { "Спящий режим" }

                    $deviceCol = "$($hist.Name) ($mac)"
                    "$ip|$deviceCol|$timeCol|$chWidth|$speedCol|$trafficCol|$siteCol|$statusStr"
                }
                $syncData.ClientsRaw = ($rawRows -join ";")
            } else {
                $syncData.ClientsRaw = ""
            }

            $nat = Get-NetNat -Name "WiFiHotspotNAT" -ErrorAction SilentlyContinue
            $syncData.Nat = if ($nat) { "NAT Активен (192.168.137.1)" } else { "NAT Отключен" }
        } catch {}
        
        # Принудительная очистка памяти .NET для удержания ОЗУ в пределах 40-60 МБ
        [System.GC]::Collect()
        [System.GC]::WaitForPendingFinalizers()
        try {
            $proc = [System.Diagnostics.Process]::GetCurrentProcess()
            $proc.MinWorkingSet = [IntPtr]1048576
            $proc.MaxWorkingSet = [IntPtr]52428800
        } catch {}
        Start-Sleep -Milliseconds 1200
    }
})

$bgPs.Runspace = $bgRunspace
$bgHandle = $bgPs.BeginInvoke()

$script:isBusy = $false
function Start-HotspotNonBlocking {
    param([bool]$ApplyConfig = $false)
    if ($script:isBusy) { return }
    
    # Если нажата кнопка "Применить", сначала переключаем источник интернета (WAN) и лимит клиентов
    if ($ApplyConfig) {
        if ($CmbWan.SelectedItem) {
            $wanIdx = [int]$CmbWan.SelectedItem.Tag
            $syncData.SelectedWanIndex = $wanIdx
            $wanGuid = (Get-NetAdapter -InterfaceIndex $wanIdx -ErrorAction SilentlyContinue).InterfaceGuid
            if ($wanGuid) {
                $newProfile = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]::GetConnectionProfiles() | Where-Object {$_.NetworkAdapter.NetworkAdapterId -eq $wanGuid}
                if ($newProfile) {
                    $script:profile = $newProfile
                    $script:manager = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]::CreateFromConnectionProfile($script:profile)
                }
            }
        }

        $newMax = 8
        if ([int]::TryParse($TxtMaxClients.Text, [ref]$newMax)) {
            $newMax = [math]::Max(1, [math]::Min(32, $newMax))
            $TxtMaxClients.Text = "$newMax"
            $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings"
            if (-not (Test-Path $regPath)) { New-Item -Path $regPath -Force | Out-Null }
            Set-ItemProperty -Path $regPath -Name "WifiMaxPeerCount" -Value $newMax -Type DWord -Force
        }
    }

    $cfg = $script:manager.GetCurrentAccessPointConfiguration()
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
    
    $targetAuth = switch ($CmbAuth.SelectedIndex) {
        1 { [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3TransitionMode }
        2 { [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa3 }
        default { [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2 }
    }

    if ($ApplyConfig -and -not $cfg.IsAuthenticationKindSupported($targetAuth, $cfg.Band)) {
        [System.Windows.MessageBox]::Show("Выбранный режим шифрования ($($CmbAuth.SelectedItem.Content)) не поддерживается драйвером адаптера для диапазона $($CmbBand.SelectedItem.Content). Будет использован стандартный WPA2.", "Ограничение драйвера", "OK", "Information")
        $CmbAuth.SelectedIndex = 0
        $targetAuth = [Windows.Networking.NetworkOperators.TetheringWiFiAuthenticationKind]::Wpa2
    }
    $cfg.AuthenticationKind = $targetAuth

    $script:isBusy = $true
    $BtnToggle.IsEnabled = $false; $BtnSave.IsEnabled = $false
    $StatusDot.Fill = "#FFC107"
    $StatusText.Text = "Остановка старой сессии..."

    $stepTimer = New-Object System.Windows.Threading.DispatcherTimer
    $stepTimer.Interval = [TimeSpan]::FromMilliseconds(1500)
    $stepTimer.Tag = @{ Step = 0; Config = $cfg; RestartSvc = $ApplyConfig }
    
    $stepTimer.Add_Tick({
        $state = $this.Tag
        $state.Step++
        switch ($state.Step) {
            1 { 
                $null = $script:manager.StopTetheringAsync()
                if ($state.RestartSvc) { 
                    Restart-Service icssvc -Force -WarningAction SilentlyContinue -ErrorAction SilentlyContinue 
                }
                $StatusText.Text = "Применение параметров..." 
            }
            2 { 
                if ($state.RestartSvc) {
                    $script:manager = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]::CreateFromConnectionProfile($script:profile)
                }
                $null = $script:manager.ConfigureAccessPointAsync($state.Config)
                $StatusText.Text = "Запуск радиомодуля..." 
            }
            3 { 
                $null = $script:manager.StartTetheringAsync()
                $StatusText.Text = "Настройка шлюза и NAT..." 
            }
            4 {
                $this.Stop()
                $syncData.ForceNetSetup = $true
                $script:isBusy = $false
                $BtnToggle.IsEnabled = $true; $BtnSave.IsEnabled = $true
            }
        }
    })
    $stepTimer.Start()
}

$uiTimer = New-Object System.Windows.Threading.DispatcherTimer
$uiTimer.Interval = [TimeSpan]::FromMilliseconds(800)
$uiTimer.Add_Tick({
    if (-not $script:isBusy) {
        if ($script:manager.TetheringOperationalState -eq "On") {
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
    $LblWanInfo.Text = $syncData.WanDetails
    $LblWidth.Text = $syncData.WidthDetails

    $uiList = @()
    if ($syncData.ClientsRaw -ne "") {
        foreach ($row in ($syncData.ClientsRaw -split ";")) {
            $parts = $row -split "\|"
            if ($parts.Count -eq 8) {
                $uiList += [PSCustomObject]@{
                    IP          = $parts[0]
                    Device      = $parts[1]
                    TimeInfo    = $parts[2]
                    ChannelInfo = $parts[3]
                    Speed       = $parts[4]
                    Traffic     = $parts[5]
                    CurrentSite = $parts[6] 
                    Status      = $parts[7]
                }
            }
        }
    }
    $count = [math]::Max($script:manager.ClientCount, $uiList.Count)
    $LblClientsHeader.Text = "ПОДКЛЮЧЕННЫЕ УСТРОЙСТВА ($count / $($manager.MaxClientCount))"
    
    $selectedIp = if ($GridClients.SelectedItem) { $GridClients.SelectedItem.IP } else { $null }
    $GridClients.ItemsSource = $uiList
    if ($selectedIp) {
        foreach ($item in $GridClients.Items) {
            if ($item.IP -eq $selectedIp) { $GridClients.SelectedItem = $item; break }
        }
    }
    if ($pipeSync.ShowRequested) {
        $pipeSync.ShowRequested = $false
        $window.Show()
        $window.WindowState = "Normal"
        $window.Activate()
    }

    # Обновление текста подсказки в трее (внутри таймера!)
    if ($notifyIcon) {
        $stShort = if ($script:manager.TetheringOperationalState -eq "On") { "ВКЛ" } else { "ВЫКЛ" }
        $tipText = "Wi-Fi: $stShort | Клиентов: $count/$($script:manager.MaxClientCount)`n$($syncData.Traffic -replace 'Скачано: ','↓' -replace ' \| Отдано: ',' ↑')"
        if ($tipText.Length -gt 63) { $tipText = $tipText.Substring(0, 63) }
        $notifyIcon.Text = $tipText
    }
    [System.Windows.Forms.Application]::DoEvents()
})
$uiTimer.Start()

$BtnKick.Add_Click({
    $sel = $GridClients.SelectedItem
    if (-not $sel) { 
        [System.Windows.MessageBox]::Show("Выберите устройство в таблице!", "Внимание", "OK", "Information")
        return 
    }
    
    $targetIp = $sel.IP
    # Извлекаем MAC-адрес из колонки "Устройство / MAC" (формат XX-XX-XX-XX-XX-XX)
    $targetMac = ""
    if ($sel.Device -match "([0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2}[:-][0-9A-Fa-f]{2})") {
        $targetMac = ($Matches[1] -replace "[:-]", "").ToUpper()
    }

    # 1. Физически выкидываем устройство из Wi-Fi Direct через удаление его PnP-сессии
    if ($targetMac -ne "") {
        $pnpDevices = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like "*$targetMac*" }
        foreach ($dev in $pnpDevices) {
            pnputil /remove-device "$($dev.InstanceId)" | Out-Null
        }
    }

    # 2. Сбрасываем ARP-запись и историю статистики
    Get-NetNeighbor -IPAddress $targetIp -ErrorAction SilentlyContinue | Remove-NetNeighbor -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    $syncData.ClientHistory.Remove($targetIp)

    # 3. Временно (на 8 секунд) блокируем трафик, чтобы телефон окончательно разорвал сессию и не переподключился мгновенно
    $tempRule = "HotspotTempKick_$targetIp"
    New-NetFirewallRule -DisplayName $tempRule -Direction Inbound -RemoteAddress $targetIp -Action Block -ErrorAction SilentlyContinue | Out-Null
    New-NetFirewallRule -DisplayName $tempRule -Direction Outbound -RemoteAddress $targetIp -Action Block -ErrorAction SilentlyContinue | Out-Null

    $kickTimer = New-Object System.Windows.Threading.DispatcherTimer
    $kickTimer.Interval = [TimeSpan]::FromSeconds(8)
    $kickTimer.Tag = $tempRule
    $kickTimer.Add_Tick({
        $this.Stop()
        Remove-NetFirewallRule -DisplayName $this.Tag -ErrorAction SilentlyContinue | Out-Null
    })
    $kickTimer.Start()

    [System.Windows.MessageBox]::Show("Устройство $targetIp отключено от Wi-Fi (сброс сессии на 8 сек).", "Клиент отключен", "OK", "Information")
})


$BtnBan.Add_Click({
    $sel = $GridClients.SelectedItem
    if (-not $sel) { [System.Windows.MessageBox]::Show("Выберите устройство в таблице!", "Внимание", "OK", "Information"); return }
    
    $ruleName = "HotspotBan_$($sel.IP)"
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -RemoteAddress $sel.IP -Action Block | Out-Null
        New-NetFirewallRule -DisplayName $ruleName -Direction Outbound -RemoteAddress $sel.IP -Action Block | Out-Null
    }
    [System.Windows.MessageBox]::Show("Доступ в интернет и локальную сеть для $($sel.IP) полностью заблокирован!", "Блокировка", "OK", "Warning")
})

$BtnUnban.Add_Click({
    $sel = $GridClients.SelectedItem
    if (-not $sel) {
        Get-NetFirewallRule -DisplayName "HotspotBan_*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule | Out-Null
        [System.Windows.MessageBox]::Show("Все блокировки клиентов сняты.", "Разблокировка", "OK", "Information")
    } else {
        Remove-NetFirewallRule -DisplayName "HotspotBan_$($sel.IP)" -ErrorAction SilentlyContinue | Out-Null
        [System.Windows.MessageBox]::Show("Блокировка с устройства $($sel.IP) снята.", "Разблокировка", "OK", "Information")
    }
})

$GridClients.Add_MouseDoubleClick({
    $sel = $GridClients.SelectedItem
    if (-not $sel) { return }
    
    $targetIp = $sel.IP
    $devTitle = $sel.Device
    $historyText = $syncData.SiteLogs[$targetIp]
    if ([string]::IsNullOrWhiteSpace($historyText)) {
        $historyText = "История обращений для этого устройства пока пуста (ожидание трафика)..."
    }

    [xml]$logXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Детальная статистика клиента: $devTitle [$targetIp]" Height="520" Width="840"
        WindowStartupLocation="CenterOwner" Background="#1E1E1E" Foreground="White" FontFamily="Segoe UI">
    <Grid Margin="15">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Border Grid.Row="0" Background="#252526" CornerRadius="6" Padding="10" Margin="0,0,0,10">
            <StackPanel>
                <TextBlock Text="СВОДКА ПО УСТРОЙСТВУ" FontSize="11" Foreground="#9E9E9E" FontWeight="Bold"/>
                <TextBlock Text="Устройство: $devTitle  |  IP: $targetIp  |  В сети с: $($sel.TimeInfo)" Foreground="#FFFFFF" Margin="0,4,0,2"/>
                <TextBlock Text="Канал: $($sel.ChannelInfo)  |  Общий трафик: $($sel.Traffic)  |  Статус: $($sel.Status)" Foreground="#81C784"/>
            </StackPanel>
        </Border>
        <TextBlock Grid.Row="1" Text="ЖУРНАЛ ПОСЕЩЕННЫХ РЕСУРСОВ (ВРЕМЯ, ПОТРАЧЕННЫЙ ТРАФИК, ЗАПРОСЫ, IP:ПОРТ):" FontSize="11" Foreground="#4FC3F7" FontWeight="Bold" Margin="0,0,0,8"/>
        <TextBox Grid.Row="2" x:Name="TxtLogBox" IsReadOnly="True" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                 Background="#252526" Foreground="#E0E0E0" BorderBrush="#3F3F46" Padding="10" FontFamily="Consolas" FontSize="12"/>
        <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
            <Button x:Name="BtnClearLog" Content="Очистить журнал" Background="#D84315" Foreground="White" Padding="12,6" Margin="0,0,10,0" BorderThickness="0"/>
            <Button x:Name="BtnCloseLog" Content="Закрыть" Background="#2D2D30" Foreground="White" Padding="15,6" BorderThickness="0"/>
        </StackPanel>
    </Grid>
</Window>
"@
    $logWin = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $logXaml))
    $logWin.Owner = $window
    $txtBox = $logWin.FindName("TxtLogBox")
    $txtBox.Text = $historyText

    $logWin.FindName("BtnClearLog").Add_Click({
        $syncData.SiteLogs[$targetIp] = ""
        $txtBox.Text = "Журнал очищен."
    })
    $logWin.FindName("BtnCloseLog").Add_Click({ $logWin.Close() })
    $null = $logWin.ShowDialog()
})

# Кнопка полного сброса всех настроек Windows в исходное состояние
$BtnFactoryReset = $window.FindName("BtnFactoryReset")
$BtnFactoryReset.Add_Click({
    $ans = [System.Windows.MessageBox]::Show("Вы уверены? Будут удалены все правила NAT, блокировки клиентов в брандмауэре, задача автозапуска и восстановлен стандартный лимит 8 клиентов.", "Полный сброс настроек", "YesNo", "Warning")
    if ($ans -eq "Yes") {
        if ($script:manager.TetheringOperationalState -eq "On") { $null = $script:manager.StopTetheringAsync() }
        Unregister-ScheduledTask -TaskName "ServerHotspotAutoStart" -Confirm:$false -ErrorAction SilentlyContinue
        Remove-NetNat -Name "WiFiHotspotNAT" -Confirm:$false -ErrorAction SilentlyContinue
        Get-NetFirewallRule -DisplayName "HotspotBan_*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule | Out-Null
        Get-NetFirewallRule -DisplayName "HotspotTempKick_*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule | Out-Null
        Remove-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings" -Name "WifiMaxPeerCount" -ErrorAction SilentlyContinue
        $ChkAutoStart.IsChecked = $false
        $TxtMaxClients.Text = "8"
        [System.Windows.MessageBox]::Show("Все следы и настройки программы успешно очищены из системы Windows.", "Сброс выполнен", "OK", "Information")
    }
})

$BtnToggle.Add_Click({
    if ($script:manager.TetheringOperationalState -eq "On") { $null = $script:manager.StopTetheringAsync() }
    else { Start-HotspotNonBlocking -ApplyConfig $false }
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
    if ($exePath -like "*ServerHotspotManager.exe") { $action = New-ScheduledTaskAction -Execute $exePath -Argument "-Silent" }
    elseif ($scriptPath) { $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" -Silent" }
    if ($action) {
        $trigger = New-ScheduledTaskTrigger -AtStartup
        Register-ScheduledTask -TaskName "ServerHotspotAutoStart" -Action $action -Trigger $trigger -User "SYSTEM" -RunLevel Highest -Force | Out-Null
    }
})

$ChkAutoStart.Add_Unchecked({
    Unregister-ScheduledTask -TaskName "ServerHotspotAutoStart" -Confirm:$false -ErrorAction SilentlyContinue
})

# --- СИСТЕМНЫЙ ТРЕЙ (NOTIFY ICON) ---
$script:allowExit = $false
$notifyIcon = New-Object System.Windows.Forms.NotifyIcon
$notifyIcon.Visible = $true

# Используем ту же красивую иконку Wi-Fi для трея
try {
    $bmpTray = New-Object System.Drawing.Bitmap 32, 32
    $gT = [System.Drawing.Graphics]::FromImage($bmpTray)
    $gT.SmoothingMode = 'AntiAlias'
    $gT.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 0, 120, 212))), 1, 1, 30, 30)
    $penT = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), 2.5
    $gT.DrawArc($penT, 7, 9, 18, 18, 225, 90)
    $gT.DrawArc($penT, 11, 13, 10, 10, 225, 90)
    $gT.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)), 14, 21, 4, 4)
    $gT.Dispose()
    $notifyIcon.Icon = [System.Drawing.Icon]::FromHandle($bmpTray.GetHicon())
} catch {}

# Контекстное меню по правому клику на иконку в трее
$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$itemShow = $trayMenu.Items.Add("Открыть панель управления")
$itemStart = $trayMenu.Items.Add("Включить раздачу")
$itemStop = $trayMenu.Items.Add("Выключить раздачу")
$trayMenu.Items.Add("-") | Out-Null
$itemExit = $trayMenu.Items.Add("Полный выход")
$notifyIcon.ContextMenuStrip = $trayMenu

$itemShow.Add_Click({
    $window.Show()
    $window.WindowState = "Normal"
    $window.Activate()
})

$notifyIcon.Add_DoubleClick({
    $window.Show()
    $window.WindowState = "Normal"
    $window.Activate()
})

$itemStart.Add_Click({
    if ($script:manager.TetheringOperationalState -ne "On") { Start-HotspotNonBlocking -ApplyConfig $false }
})

$itemStop.Add_Click({
    if ($script:manager.TetheringOperationalState -eq "On") { $null = $script:manager.StopTetheringAsync() }
})

$itemExit.Add_Click({
    $script:allowExit = $true
    $window.Close()
})

# Сворачивание в трей при нажатии на "Свернуть" (_)
$window.Add_StateChanged({
    if ($window.WindowState -eq "Minimized") {
        $window.Hide()
    }
})

# Полная очистка ресурсов и жесткое завершение процесса при закрытии на крестик (X) или выходе из трея
$window.Add_Closed({
    $pipeSync.Running = $false
    $syncData.Running = $false
    $uiTimer.Stop()
    if ($notifyIcon) {
        $notifyIcon.Visible = $false
        $notifyIcon.Dispose()
    }
    if ($script:appMutex) { 
        try { $script:appMutex.ReleaseMutex() } catch {}
        $script:appMutex.Dispose() 
    }
    [System.Windows.Forms.Application]::ExitThread()
    [Environment]::Exit(0)
})

# Слушатель сигнала от второй копии для разворачивания окна из трея
$pipeSync = [hashtable]::Synchronized(@{ ShowRequested = $false; Running = $true })
$pipeRunspace = [runspacefactory]::CreateRunspace()
$pipeRunspace.Open()
$pipeRunspace.SessionStateProxy.SetVariable("pipeSync", $pipeSync)
$pipePs = [powershell]::Create().AddScript({
    while ($pipeSync.Running) {
        try {
            $pipeServer = New-Object System.IO.Pipes.NamedPipeServerStream("ServerHotspotManager_Pipe", [System.IO.Pipes.PipeDirection]::In)
            $pipeServer.WaitForConnection()
            $reader = New-Object System.IO.StreamReader($pipeServer)
            if ($reader.ReadLine() -eq "SHOW") { $pipeSync.ShowRequested = $true }
            $pipeServer.Dispose()
        } catch { Start-Sleep -Milliseconds 500 }
    }
})
$pipePs.Runspace = $pipeRunspace
$null = $pipePs.BeginInvoke()

# Показываем окно и запускаем нативный цикл сообщений Windows для идеальной работы трея
$window.Show()
[System.Windows.Forms.Application]::Run()
