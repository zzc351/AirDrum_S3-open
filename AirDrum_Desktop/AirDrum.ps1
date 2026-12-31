$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
try {
    if ($PSVersionTable.PSEdition -ne 'Desktop') {
        throw '请使用 Windows 10/11 自带的 Windows PowerShell 5.1。'
    }
    $sourcePath = Join-Path $PSScriptRoot 'Source'
    Add-Type -Path (Join-Path $sourcePath 'WinRtEvents.cs')
    . (Join-Path $sourcePath 'Acceptance.ps1')
    [xml]$layout = Get-Content -LiteralPath (Join-Path $sourcePath 'Window.xaml') -Encoding UTF8 -Raw
    $reader = [System.Xml.XmlNodeReader]::new($layout)
    try { $window = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Close() }

    $ui = @{}
    foreach ($name in @('PlayTab','TestTab','AppStatus','PlayPage','TestPage','RightStatus','LeftStatus',
        'RightConnect','LeftConnect','StageCanvas','StageArt','Latest','Tests','TestTitle','TestInstructions','HandRow','TestHand',
        'Start','Cancel','Export','ProgressText','Progress','ResultText','LogView')) {
        $ui[$name] = $window.FindName($name)
    }

    $tests = [ordered]@{
        B2 = @{ Title = '检出率'; Instructions = '单槌跟随 60 BPM，每拍挥一次。连续 50 拍，同时统计前 20 拍。达标线 ≥90%。'; Seconds = 50; Beats = $true }
        B3 = @{ Title = '误触发'; Instructions = '自然挥手、走动或放下鼓槌，60 秒内不要有意敲击。加上同一槌的 B2 重复触发，合计 ≤3 次达标。'; Seconds = 60; Beats = $false }
        B4 = @{ Title = '力度分级'; Instructions = '同一根槌按轻、中、重各挥 10 次。每档单独开始，三档平均力度应严格递增。'; Seconds = 10; Beats = $true }
        B5 = @{ Title = '快速连敲'; Instructions = ('用同一根槌在 10 秒内连续快敲，自定速度。达标线 ≥{0} 次/秒。' -f $b5MinimumRate); Seconds = 10; Beats = $false }
        B6 = @{ Title = '双槌同击'; Instructions = '按节拍同时挥动两根槌，共 10 次。按时间给左右 HIT 配对，时间差 ≤50 ms，每条只配一次。至少 8 对达标。'; Seconds = 10; Beats = $true }
    }
    $stages = @('轻档','中档','重档')
    $noteOrder = @(36, 38, 42, 46, 45, 49)
    $sounds = @{ 36 = '大鼓'; 38 = '军鼓'; 42 = '闭踩镲'; 46 = '开踩镲'; 45 = '通鼓'; 49 = '碎音镲' }
    # Coordinates of each playing surface in the 1672 × 941 stage artwork.
    $stageRegions = @{
        36 = @{ Left = 506; Top = 367; Width = 639; Height = 348; LabelTop = 661 }
        38 = @{ Left = 95; Top = 475; Width = 325; Height = 161; LabelTop = 592 }
        42 = @{ Left = 141; Top = 164; Width = 284; Height = 116; LabelTop = 230 }
        46 = @{ Left = 1227; Top = 118; Width = 348; Height = 170; LabelTop = 237 }
        45 = @{ Left = 1241; Top = 421; Width = 301; Height = 140; LabelTop = 516 }
        49 = @{ Left = 563; Top = 60; Width = 547; Height = 243; LabelTop = 248 }
    }
    $voices = @{}
    $stageGlows = @{}
    $strokeBrush = [Windows.Media.BrushConverter]::new()
    $colorOn = $strokeBrush.ConvertFromString('#AFE8CB')
    $colorMuted = $strokeBrush.ConvertFromString('#AAB4C2')
    $testButtons = @{}
    $session = @{ Test = 'B2'; Run = $null; Results = @{}; BLEError = $null; Watcher = $null; ScanEvents = $null }
    $sticks = @{
        R = @{ Label = '右槌'; Name = 'AirDrum-S3 Pro Right'; Phase = 'Off'; Button = $ui.RightConnect; Status = $ui.RightStatus }
        L = @{ Label = '左槌'; Name = 'AirDrum-S3 Pro Left'; Phase = 'Off'; Button = $ui.LeftConnect; Status = $ui.LeftStatus }
    }

    $stageBitmap = [Windows.Media.Imaging.BitmapImage]::new()
    $stageBitmap.BeginInit()
    $stageBitmap.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $stageBitmap.UriSource = [uri]::new((Join-Path $PSScriptRoot 'Assets\Stage.png'))
    $stageBitmap.EndInit()
    $stageBitmap.Freeze()
    $ui.StageArt.Source = $stageBitmap
    $ui.StageArt.Width = $ui.StageCanvas.Width = $stageBitmap.PixelWidth
    $ui.StageArt.Height = $ui.StageCanvas.Height = $stageBitmap.PixelHeight

    foreach ($note in $noteOrder) {
        $region = $stageRegions[$note]
        $key = 1 + [Array]::IndexOf($noteOrder, $note)
        $glow = [Windows.Shapes.Ellipse]::new()
        $glow.Width = $region.Width
        $glow.Height = $region.Height
        $glow.Opacity = 0
        $glow.IsHitTestVisible = $false
        $glow.Fill = $window.Resources['StageHitGlow']
        $glow.Stroke = $window.Resources['Accent']
        $glow.StrokeThickness = 3
        [Windows.Controls.Canvas]::SetLeft($glow, $region.Left)
        [Windows.Controls.Canvas]::SetTop($glow, $region.Top)
        [void]$ui.StageCanvas.Children.Add($glow)
        $stageGlows[$note] = $glow

        $pad = [Windows.Controls.Button]::new()
        $pad.Style = $window.Resources['StagePad']
        $pad.Width = $region.Width
        $pad.Height = $region.Height
        $pad.Tag = $note
        [Windows.Automation.AutomationProperties]::SetName($pad, ('{0}，快捷键 {1}' -f $sounds[$note], $key))
        $pad.Add_Click({ param($sender, $eventData) Play-Drum ([int]$sender.Tag) 100 '试听' })
        [Windows.Controls.Canvas]::SetLeft($pad, $region.Left)
        [Windows.Controls.Canvas]::SetTop($pad, $region.Top)
        [void]$ui.StageCanvas.Children.Add($pad)

        $caption = [Windows.Controls.Border]::new()
        $caption.Style = $window.Resources['StageLabel']
        $caption.Width = 156
        $captionText = [Windows.Controls.TextBlock]::new()
        $captionText.TextAlignment = [Windows.TextAlignment]::Center
        $captionText.FontSize = 29
        $keyText = [Windows.Documents.Run]::new(('{0}  ' -f $key))
        $keyText.Foreground = $window.Resources['Accent']
        $keyText.FontWeight = [Windows.FontWeights]::Bold
        $captionText.Inlines.Add($keyText)
        $captionText.Inlines.Add([Windows.Documents.Run]::new($sounds[$note]))
        $caption.Child = $captionText
        [Windows.Controls.Canvas]::SetLeft($caption, ($region.Left + ($region.Width - $caption.Width) / 2))
        [Windows.Controls.Canvas]::SetTop($caption, $region.LabelTop)
        [void]$ui.StageCanvas.Children.Add($caption)

        $uri = [uri]::new((Join-Path $PSScriptRoot "Sounds\$note.wav"))
        $players = @()
        foreach ($voice in 1..4) {
            $player = [Windows.Media.MediaPlayer]::new()
            $player.Open($uri)
            $players += $player
        }
        $voices[$note] = @{ Players = $players; Next = 0 }
    }

    function Play-Drum([int]$note, [int]$velocity, [string]$label) {
        if (-not $voices.ContainsKey($note)) { return }
        $bank = $voices[$note]
        $player = $bank.Players[$bank.Next]
        $bank.Next = ($bank.Next + 1) % $bank.Players.Count
        $player.Stop()
        $player.Volume = 0.74 * [Math]::Pow(($velocity / 127.0), 0.75)
        $player.Position = [TimeSpan]::Zero
        $player.Play()
        $brightness = 0.60 + 0.40 * ($velocity / 127.0)
        $duration = [Windows.Duration]::new([TimeSpan]::FromMilliseconds(260))
        $pulse = [Windows.Media.Animation.DoubleAnimation]::new($brightness, 0.0, $duration)
        $pulse.FillBehavior = [Windows.Media.Animation.FillBehavior]::Stop
        $stageGlows[$note].BeginAnimation([Windows.UIElement]::OpacityProperty, $pulse)
        $ui.Latest.Text = '{0} · {1} · 力度 {2}' -f $label, $sounds[$note], $velocity
    }

    $window.Add_PreviewKeyDown({
        param($sender, $eventData)
        if ($ui.PlayPage.Visibility -ne 'Visible' -or $eventData.IsRepeat -or $window.IsKeyboardFocusWithin -eq $false) { return }
        $keyName = $eventData.Key.ToString()
        if ($keyName -match '^(?:D|NumPad)([1-6])$' -and [Windows.Input.Keyboard]::Modifiers -eq 'None') {
            Play-Drum ($noteOrder[([int]$Matches[1] - 1)]) 100 '试听'
            $eventData.Handled = $true
        }
    })

    function Show-Page([bool]$recording) {
        $ui.PlayPage.Visibility = if ($recording) { 'Collapsed' } else { 'Visible' }
        $ui.TestPage.Visibility = if ($recording) { 'Visible' } else { 'Collapsed' }
        if ($recording) {
            $ui.TestTab.Style = $window.Resources['Primary']
            $ui.PlayTab.ClearValue([Windows.FrameworkElement]::StyleProperty)
        } else {
            $ui.PlayTab.Style = $window.Resources['Primary']
            $ui.TestTab.ClearValue([Windows.FrameworkElement]::StyleProperty)
        }
    }
    $ui.PlayTab.Add_Click({ Show-Page $false })
    $ui.TestTab.Add_Click({ Show-Page $true })

    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $bleType = [Windows.Devices.Bluetooth.BluetoothLEDevice, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $watcherType = [Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementWatcher, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $characteristicType = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristic, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $serviceResultType = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattDeviceServicesResult, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $characteristicResultType = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristicsResult, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $commType = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $writeResultType = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattWriteResult, Windows.Devices.Bluetooth, ContentType=WindowsRuntime]
        $midiValueProperty = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattValueChangedEventArgs, Windows.Devices.Bluetooth, ContentType=WindowsRuntime].GetProperty("CharacteristicValue")
        $midiBufferReader = [Windows.Storage.Streams.DataReader, Windows.Storage.Streams, ContentType=WindowsRuntime].GetMethod("FromBuffer")
        $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetGenericArguments().Count -eq 1 -and
            $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        } | Select-Object -First 1
        if (-not $asTask) { throw '无法加载 Windows 蓝牙异步接口。' }
        $serviceUuid = [guid]'03b80e5a-ede8-4b33-a751-6ce34ec4c700'
        $midiUuid = [guid]'7772e5db-3868-4112-a1a9-f2669d106bf3'
    } catch {
        $session.BLEError = $_.Exception.GetBaseException().Message
        $ui.AppStatus.Text = '蓝牙初始化失败。试听仍可使用。' + $session.BLEError
    }

    $bleStageNames = @{
        Device = '打开蓝牙设备'
        Service = '查找 BLE MIDI 服务'
        Characteristic = '查找 MIDI 通知通道'
        Notifications = '订阅 MIDI 通知'
        On = '接收 MIDI 数据'
    }

    function Begin-BleTask($stick, $operation, [type]$resultType, [string]$phase) {
        $typed = $asTask.MakeGenericMethod([type[]]@($resultType))
        $stick.Task = $typed.Invoke($null, [object[]]@($operation))
        $stick.Operation = $operation
        $stick.Phase = $phase
        $stick.Deadline = [AirDrum.Clock]::Milliseconds + 16000
    }

    function Start-BleStage($stick, [string]$phase, [bool]$retry = $false) {
        $stick.Phase = $phase
        $stick.Retry = $retry
        $stick.Status.Text = '已找到 · ' + $bleStageNames[$phase]
        if ($retry) { $stick.Status.Text += '（重试）' }
        switch ($phase) {
            'Device' {
                $operation = if ($retry -or $null -eq $stick.AddressType) {
                    $bleType::FromBluetoothAddressAsync($stick.Address)
                } else {
                    $bleType::FromBluetoothAddressAsync($stick.Address, $stick.AddressType)
                }
                Begin-BleTask $stick $operation $bleType $phase
            }
            'Service' {
                $cacheMode = if ($retry) { 'Cached' } else { 'Uncached' }
                Begin-BleTask $stick ($stick.Device.GetGattServicesAsync($cacheMode)) $serviceResultType $phase
            }
            'Characteristic' {
                $cacheMode = if ($retry) { 'Uncached' } else { 'Cached' }
                Begin-BleTask $stick ($stick.Service.GetCharacteristicsAsync($cacheMode)) $characteristicResultType $phase
            }
            'Notifications' {
                if ($retry) {
                    $operation = $stick.Characteristic.WriteClientCharacteristicConfigurationDescriptorAsync('Notify')
                    Begin-BleTask $stick $operation $commType $phase
                } else {
                    $operation = $stick.Characteristic.WriteClientCharacteristicConfigurationDescriptorWithResultAsync('Notify')
                    Begin-BleTask $stick $operation $writeResultType $phase
                }
            }
        }
    }

    function Set-BleFailure([string]$id, [System.Exception]$exception) {
        $stage = $bleStageNames[$sticks[$id].Phase]
        Clear-Stick $id '连接失败 · 点击搜索重试'
        $ui.AppStatus.Text = '{0}失败 · {1}（0x{2:X8}）' -f $stage, $exception.Message, $exception.HResult
    }

    function Clear-Stick([string]$id, [string]$detail) {
        $stick = $sticks[$id]
        if ($stick.Task -and -not $stick.Task.IsCompleted) {
            try { $stick.Operation.Cancel() } catch { Write-Verbose $_ }
        }
        foreach ($name in @('Events','Service','Device')) {
            if ($null -ne $stick[$name]) {
                try { $stick[$name].Dispose() } catch { Write-Verbose $_ }
                $stick.Remove($name)
            }
        }
        foreach ($name in @('Task','Operation','Characteristic','ReadyAt','Address','AddressType','Retry')) { $stick.Remove($name) }
        $stick.Phase = 'Off'
        $stick.Status.Text = $detail
        $stick.Status.Foreground = $colorMuted
        $stick.Button.Content = '搜索' + $stick.Label
        $stick.Button.IsEnabled = $true
    }

    function Start-Stick([string]$id) {
        $stick = $sticks[$id]
        if ($session.BLEError) { $ui.AppStatus.Text = $session.BLEError; return }
        if ($stick.Phase -eq 'On') { Clear-Stick $id '未连接'; return }
        try {
            if (-not $session.Watcher) {
                $watcher = [Activator]::CreateInstance($watcherType)
                $watcher.ScanningMode = 'Active'
                $session.ScanEvents = [AirDrum.WinRtEvent]::new($watcher, $watcherType, 'Received')
                $session.Watcher = $watcher
            }
            $session.Watcher.Start()
            $stick.Phase = 'Scan'
            $stick.Deadline = [AirDrum.Clock]::Milliseconds + 12000
            $stick.Button.IsEnabled = $false
            $stick.Status.Text = '搜索中 · ' + $stick.Name
            $ui.AppStatus.Text = '请保持鼓槌开机，并断开曾连接这根槌的其他应用。'
        } catch {
            Clear-Stick $id '蓝牙搜索失败'
            $ui.AppStatus.Text = $_.Exception.GetBaseException().Message
        }
    }
    $ui.RightConnect.Add_Click({ Start-Stick 'R' })
    $ui.LeftConnect.Add_Click({ Start-Stick 'L' })

    function Receive-Hit([string]$id, $notice) {
        # Use WinRT metadata so PowerShell 5.1 can read the native buffer.
        $value = $midiValueProperty.GetValue($notice.Args)
        $bufferReader = $midiBufferReader.Invoke($null, [object[]]@($value))
        try {
            if ($bufferReader.UnconsumedBufferLength -ne 5) { return }
            $data = New-Object byte[] 5
            $bufferReader.ReadBytes($data)
        } finally { $bufferReader.Dispose() }
        if ($data[2] -ne 0x99 -or $data[4] -eq 0) { return }
        $note = [int]$data[3]
        if (-not $sounds.ContainsKey($note)) { return }
        $velocity = [int]$data[4]
        Play-Drum $note $velocity $sticks[$id].Label
        $run = $session.Run
        if ($null -ne $run -and $run.Recording -and $notice.Time -ge $run.Begin -and $notice.Time -lt $run.End -and
            ($run.Hand -eq 'RL' -or $id -eq $run.Hand)) {
            $row = [pscustomobject]@{ Hand = $id; Time = $notice.Time; Velocity = $velocity; Sound = $sounds[$note]; Stage = $run.Stage }
            $run.Rows.Add($row)
            $ui.LogView.AppendText((Get-HitLines @($row)) + [Environment]::NewLine)
        }
    }

    function Update-Bluetooth([double]$now) {
        $advertisement = $null
        $scans = 0
        while ($session.ScanEvents -and $scans -lt 200 -and $session.ScanEvents.Queue.TryDequeue([ref]$advertisement)) {
            $scans++
            $argsObject = $advertisement.Args
            $localName = $argsObject.Advertisement.LocalName
            foreach ($id in @('R','L')) {
                $stick = $sticks[$id]
                if ($stick.Phase -eq 'Scan' -and $localName -ceq $stick.Name) {
                    $stick.Address = $argsObject.BluetoothAddress
                    $stick.AddressType = $argsObject.BluetoothAddressType
                    $stick.Phase = 'Device'
                }
            }
        }
        if ($session.Watcher -and $session.Watcher.Status -eq 'Started' -and
            $sticks.R.Phase -notin @('Scan','Device') -and $sticks.L.Phase -notin @('Scan','Device')) { $session.Watcher.Stop() }
        foreach ($id in @('R','L')) {
            $stick = $sticks[$id]
            if ($stick.Phase -eq 'Off') { continue }
            try {
                if ($stick.Phase -eq 'Device' -and $null -eq $stick.Task) {
                    Start-BleStage $stick 'Device'
                    continue
                }
                if ($stick.Phase -eq 'On') {
                    $notice = $null
                    while ($stick.Events.Queue.TryDequeue([ref]$notice)) { Receive-Hit $id $notice }
                    if ($now -gt $stick.ReadyAt + 2500 -and $stick.Device.ConnectionStatus -ne 'Connected') {
                        Clear-Stick $id '连接断开'
                    }
                    continue
                }
                if ($now -gt $stick.Deadline) {
                    $reason = if ($stick.Phase -eq 'Scan') { '未找到 · 请检查固件名称和供电' } else { '连接超时 · 点击搜索重试' }
                    if ($stick.Phase -ne 'Scan') { $ui.AppStatus.Text = $bleStageNames[$stick.Phase] + '超时。' }
                    Clear-Stick $id $reason
                    continue
                }
                if ($stick.Phase -eq 'Scan' -or -not $stick.Task.IsCompleted) { continue }
                $result = $stick.Task.GetAwaiter().GetResult()
                switch ($stick.Phase) {
                    'Device' {
                        if ($null -eq $result -and -not $stick.Retry -and $null -ne $stick.AddressType) {
                            Start-BleStage $stick 'Device' $true
                            continue
                        }
                        if ($null -eq $result) { throw 'Windows 无法打开该鼓槌。' }
                        $stick.Device = $result
                        Start-BleStage $stick 'Service'
                    }
                    'Service' {
                        if ($result.Status -ne 'Success') { throw ('Windows 返回 {0}。' -f $result.Status) }
                        foreach ($service in $result.Services) {
                            if ($service.Uuid -eq $serviceUuid -and $null -eq $stick.Service) {
                                $stick.Service = $service
                            } else {
                                try { $service.Dispose() } catch { Write-Verbose $_ }
                            }
                        }
                        if ($null -eq $stick.Service) { throw '没有发现 BLE MIDI 服务。' }
                        Start-BleStage $stick 'Characteristic'
                    }
                    'Characteristic' {
                        if ($result.Status -ne 'Success') { throw ('Windows 返回 {0}。' -f $result.Status) }
                        foreach ($characteristic in $result.Characteristics) {
                            if ($characteristic.Uuid -eq $midiUuid) {
                                $stick.Characteristic = $characteristic
                                break
                            }
                        }
                        if ($null -eq $stick.Characteristic -and -not $stick.Retry) {
                            Start-BleStage $stick 'Characteristic' $true
                            continue
                        }
                        if ($null -eq $stick.Characteristic) { throw '没有发现 BLE MIDI 通知通道。' }
                        $stick.Events = [AirDrum.WinRtEvent]::new($stick.Characteristic, $characteristicType, 'ValueChanged')
                        Start-BleStage $stick 'Notifications'
                    }
                    'Notifications' {
                        if ($stick.Retry) {
                            if ($result -ne 'Success') { throw ('Windows 返回 {0}。' -f $result) }
                        } elseif ($result.Status -ne 'Success') {
                            $detail = 'Windows 返回 {0}。' -f $result.Status
                            if ($null -ne $result.ProtocolError) { $detail += ' ATT 错误 0x{0:X2}。' -f $result.ProtocolError }
                            throw $detail
                        }
                        $stick.Phase = 'On'
                        $stick.ReadyAt = $now
                        $stick.Status.Text = '已连接 · ' + $stick.Name
                        $stick.Status.Foreground = $colorOn
                        $stick.Button.Content = '断开' + $stick.Label
                        $stick.Button.IsEnabled = $true
                        $ui.AppStatus.Text = $stick.Label + '已连接，可以挥动试音。'
                        $stick.Remove('Task')
                        $stick.Remove('Operation')
                    }
                }
            } catch {
                $failure = $_.Exception.GetBaseException()
                if (-not $stick.Retry -and $stick.Phase -ne 'On' -and $failure.HResult -eq 0x80070016) {
                    try {
                        Start-BleStage $stick $stick.Phase $true
                        continue
                    } catch { $failure = $_.Exception.GetBaseException() }
                }
                Set-BleFailure $id $failure
            }
        }
    }

    function Active-Hand {
        if ($session.Test -eq 'B6') { return 'RL' }
        return [string]$ui.TestHand.SelectedItem.Tag
    }

    function Report-Key([string]$id, [string]$hand) { return "$id-$hand" }

    function Set-Controls {
        $runInProgress = $null -ne $session.Run
        $recording = $runInProgress -and $session.Run.Recording
        $ui.Start.IsEnabled = -not $recording
        $ui.Start.Content = if ($runInProgress -and $session.Run.Id -eq 'B4') { '开始' + $stages[$session.Run.Stage] } else { '开始测试' }
        $ui.Cancel.IsEnabled = $runInProgress
        $ui.TestHand.IsEnabled = -not $runInProgress
        $ui.Export.IsEnabled = $session.Results.Count -gt 0 -and -not $runInProgress
        foreach ($id in $testButtons.Keys) { $testButtons[$id].IsEnabled = -not $runInProgress }
    }

    function Show-Result {
        $result = $session.Results[(Report-Key $session.Test (Active-Hand))]
        if ($null -eq $result) {
            $ui.ResultText.Text = ''
            $ui.LogView.Text = ''
        } else {
            $ui.ResultText.Text = $result.Summary
            $ui.LogView.Text = $result.Lines -join [Environment]::NewLine
        }
    }

    function Show-Test {
        $id = $session.Test
        $ui.TestTitle.Text = "$id · " + $tests[$id].Title
        $ui.TestInstructions.Text = $tests[$id].Instructions
        $ui.HandRow.Visibility = if ($id -eq 'B6') { 'Collapsed' } else { 'Visible' }
        $ui.Progress.Value = 0
        $ui.ProgressText.Text = '等待开始'
        foreach ($testId in $testButtons.Keys) {
            if ($testId -eq $id) {
                $testButtons[$testId].Style = $window.Resources['Primary']
            } else {
                $testButtons[$testId].ClearValue([Windows.FrameworkElement]::StyleProperty)
            }
        }
        Set-Controls
        Show-Result
    }

    foreach ($testId in $tests.Keys) {
        $button = [Windows.Controls.Button]::new()
        $button.Margin = [Windows.Thickness]::new(0,0,0,8)
        $button.HorizontalContentAlignment = 'Left'
        $button.Content = "$testId  " + $tests[$testId].Title
        $button.Tag = $testId
        $button.Add_Click({ param($sender, $eventData) $session.Test = [string]$sender.Tag; Show-Test })
        $testButtons[$testId] = $button
        [void]$ui.Tests.Children.Add($button)
    }

    function Required-SticksReady([string]$hand) {
        if ($hand -eq 'RL') { return $sticks.R.Phase -eq 'On' -and $sticks.L.Phase -eq 'On' }
        return $sticks[$hand].Phase -eq 'On'
    }

    function Begin-Test {
        $id = $session.Test
        $hand = Active-Hand
        if (-not (Required-SticksReady $hand)) {
            $ui.ProgressText.Text = '请先在演奏台连接本项测试需要的鼓槌。'
            return
        }
        if ($null -eq $session.Run) {
            $session.Run = @{ Id = $id; Hand = $hand; Stage = 0; Rows = [System.Collections.Generic.List[object]]::new(); Windows = [System.Collections.Generic.List[object]]::new() }
        }
        $run = $session.Run
        if ($run.Recording) { return }
        $run.Begin = [AirDrum.Clock]::Milliseconds + 3000
        $run.FirstBeat = $run.Begin + 500
        $run.End = $run.Begin + $tests[$id].Seconds * 1000
        $run.LastBeat = -1
        $run.Windows.Add([pscustomobject]@{ Stage = $run.Stage; Begin = $run.Begin; FirstBeat = $run.FirstBeat; End = $run.End })
        $run.Recording = $true
        $ui.ResultText.Text = ''
        $ui.LogView.Text = ''
        $ui.Progress.Value = 0
        Set-Controls
    }

    function Stop-Test([string]$message) {
        $session.Run = $null
        Set-Controls
        Show-Result
        $ui.Progress.Value = 0
        $ui.ProgressText.Text = $message
    }

    function Complete-Test {
        $run = $session.Run
        if ($run.Id -eq 'B4' -and $run.Stage -lt 2) {
            $stageCount = @($run.Rows | Where-Object { $_.Stage -eq $run.Stage }).Count
            $completed = $stages[$run.Stage]
            $run.Stage++
            $run.Recording = $false
            $ui.ProgressText.Text = '{0}已录制 {1} 击。准备好后开始{2}。' -f $completed, $stageCount, $stages[$run.Stage]
            $ui.LogView.Text = @(Get-HitLines $run.Rows) -join [Environment]::NewLine
            Set-Controls
            return
        }
        $duplicates = $null
        if ($run.Id -eq 'B3') {
            $prior = $session.Results[(Report-Key 'B2' $run.Hand)]
            if ($prior) { $duplicates = $prior.Duplicates }
        }
        $result = Get-TestResult $run $duplicates
        $session.Results[(Report-Key $run.Id $run.Hand)] = $result
        if ($run.Id -eq 'B2') {
            $b3Key = Report-Key 'B3' $run.Hand
            $b3 = $session.Results[$b3Key]
            if ($b3) { $session.Results[$b3Key] = Get-TestResult $b3 $result.Duplicates }
        }
        $session.Run = $null
        $ui.Progress.Value = 100
        $ui.ProgressText.Text = '测试完成'
        Set-Controls
        Show-Result
    }

    function Update-Test([double]$now) {
        $run = $session.Run
        if ($null -eq $run) { return }
        if (-not (Required-SticksReady $run.Hand)) {
            Stop-Test '鼓槌连接中断。本次未计入成绩，重新连接后再测。'
            return
        }
        if (-not $run.Recording) { return }
        if ($now -lt $run.Begin) {
            $ui.ProgressText.Text = '准备 · ' + [Math]::Ceiling(($run.Begin - $now) / 1000)
            return
        }
        if ($now -ge $run.End) { Complete-Test; return }
        $seconds = $tests[$run.Id].Seconds
        $elapsed = ($now - $run.Begin) / 1000
        $ui.Progress.Value = 100 * $elapsed / $seconds
        $heading = if ($run.Id -eq 'B4') { $stages[$run.Stage] + ' · ' } else { '' }
        if ($tests[$run.Id].Beats) {
            if ($now -ge $run.FirstBeat) {
                $beat = [int][Math]::Floor(($now - $run.FirstBeat) / 1000)
                if ($beat -ne $run.LastBeat) {
                    $run.LastBeat = $beat
                    $ui.ProgressText.Text = "$heading" + ('节拍 {0}/{1} · 60 BPM' -f ($beat + 1), $seconds)
                    $metronome.Stop()
                    $metronome.Position = [TimeSpan]::Zero
                    $metronome.Play()
                }
            } else {
                $ui.ProgressText.Text = $heading + '等第一拍'
            }
        } else {
            $ui.ProgressText.Text = '录制中 · 剩余 {0} 秒 · 已记录 {1} 击' -f [Math]::Ceiling($seconds - $elapsed), $run.Rows.Count
        }
    }

    $metronome = [Windows.Media.MediaPlayer]::new()
    $metronome.Open([uri]::new((Join-Path $PSScriptRoot 'Sounds\metronome.wav')))
    $metronome.Volume = 0.50
    $ui.TestHand.Add_SelectionChanged({ Show-Test })
    $ui.Start.Add_Click({ Begin-Test })
    $ui.Cancel.Add_Click({ Stop-Test '已停止。本次未计入成绩。' })
    $ui.Export.Add_Click({
        $dialog = [Microsoft.Win32.SaveFileDialog]::new()
        $dialog.Filter = 'ZIP 压缩包 (*.zip)|*.zip'
        $dialog.FileName = 'AirDrum-Results-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.zip'
        if ($dialog.ShowDialog($window) -ne $true) { return }
        try {
            Add-Type -AssemblyName System.IO.Compression
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $stream = [System.IO.File]::Open($dialog.FileName, [System.IO.FileMode]::Create)
            try {
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
                try {
                    $files = @{}
                    $summary = @('测试,鼓槌,达标,结果')
                    $timing = @('test,stick,stage,start_ms,first_beat_ms,end_ms')
                    foreach ($key in ($session.Results.Keys | Sort-Object)) {
                        $result = $session.Results[$key]
                        $passed = if ($null -eq $result.Passed) { '待判定' } else { $result.Passed }
                        $summary += '{0},{1},{2},"{3}"' -f $result.Id, $result.Hand, $passed, $result.Summary.Replace('"', '""')
                        foreach ($segment in $result.Windows) {
                            $timing += '{0},{1},{2},{3},{4},{5}' -f $result.Id, $result.Hand, $segment.Stage,
                                (Get-LogMilliseconds $segment.Begin), (Get-LogMilliseconds $segment.FirstBeat), (Get-LogMilliseconds $segment.End)
                        }
                        $files["$key-HIT.txt"] = $result.Lines -join "`r`n"
                        if ($result.Id -eq 'B4') {
                            $folderNames = @('light','medium','heavy')
                            foreach ($stage in 0..2) {
                                $group = @($result.Rows | Where-Object { $_.Stage -eq $stage })
                                $files["$key-$($folderNames[$stage])-HIT.txt"] = @(Get-HitLines $group) -join "`r`n"
                            }
                        }
                    }
                    $files['Test-Timing.csv'] = $timing -join "`r`n"
                    $files['Results.csv'] = [string][char]0xFEFF + ($summary -join "`r`n")
                    foreach ($fileName in $files.Keys) {
                        $entry = $archive.CreateEntry($fileName)
                        $writer = [System.IO.StreamWriter]::new($entry.Open(), $utf8)
                        try {
                            if ($files[$fileName].Length -gt 0) { $writer.WriteLine($files[$fileName]) }
                        } finally { $writer.Dispose() }
                    }
                } finally { $archive.Dispose() }
            } finally { $stream.Dispose() }
            $ui.AppStatus.Text = '已导出 ' + $dialog.FileName
        } catch {
            $ui.AppStatus.Text = '导出失败。' + $_.Exception.GetBaseException().Message
        }
    })

    $timer = [Windows.Threading.DispatcherTimer]::new([Windows.Threading.DispatcherPriority]::Background)
    $timer.Interval = [TimeSpan]::FromMilliseconds(15)
    $timer.Add_Tick({
        try {
            $now = [AirDrum.Clock]::Milliseconds
            if (-not $session.BLEError) { Update-Bluetooth $now }
            Update-Test $now
        } catch {
            $ui.AppStatus.Text = $_.Exception.GetBaseException().Message
            if ($session.Run) { Stop-Test '测试中断 · 请重试' }
        }
    })
    Show-Test
    $timer.Start()
    try {
        [void]$window.ShowDialog()
    } finally {
        $timer.Stop()
        if ($session.Watcher) { try { $session.Watcher.Stop() } catch { Write-Verbose $_ } }
        if ($session.ScanEvents) { try { $session.ScanEvents.Dispose() } catch { Write-Verbose $_ } }
        Clear-Stick 'R' '未连接'
        Clear-Stick 'L' '未连接'
        $metronome.Close()
        foreach ($bank in $voices.Values) { foreach ($player in $bank.Players) { $player.Close() } }
    }
} catch {
    [void][Windows.MessageBox]::Show($_.Exception.GetBaseException().Message, 'AirDrum S3 启动失败')
}
