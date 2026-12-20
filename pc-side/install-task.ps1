# Register the PC IP publisher task using pythonw.exe (no console window).
# Triggers: current user logon + every N minutes; script only uploads when IP changes.
param(
    [string]$TaskName = 'PcProxyIpPublisher',
    [int]$IntervalMinutes = 2
)

$ErrorActionPreference = 'Stop'
$publisher = Join-Path $PSScriptRoot 'publish_pc_ip.py'
if (-not (Test-Path $publisher)) { throw "Missing $publisher" }
$pythonwCmd = Get-Command pythonw.exe -ErrorAction SilentlyContinue
if (-not $pythonwCmd) { throw 'pythonw.exe not found in PATH' }
$pythonw = $pythonwCmd.Source

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$sid = $identity.User.Value
$interval = "PT${IntervalMinutes}M"
$startBoundary = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$xmlPublisher = [Security.SecurityElement]::Escape($publisher)
$xmlCommand = [Security.SecurityElement]::Escape($pythonw)

$xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Publish this PC WLAN IPv4 to pc.luowb.cn for the PcProxy KernelSU module</Description>
  </RegistrationInfo>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$sid</UserId>
    </LogonTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>$interval</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>$startBoundary</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$sid</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT2M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$xmlCommand</Command>
      <Arguments>-B &quot;$xmlPublisher&quot;</Arguments>
    </Exec>
  </Actions>
</Task>
"@

$xmlPath = Join-Path $env:TEMP 'PcProxyIpPublisher.xml'
Set-Content -Path $xmlPath -Value $xml -Encoding Unicode
& schtasks.exe /Create /TN $TaskName /XML $xmlPath /F | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Failed to register task' }
Remove-Item $xmlPath -Force -ErrorAction SilentlyContinue

& schtasks.exe /Run /TN $TaskName | Out-Null
Write-Output "Registered $TaskName ($pythonw, logon + every $IntervalMinutes min)."
