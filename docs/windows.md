# Monitoring Windows servers

Windows servers use [windows_exporter](https://github.com/prometheus-community/windows_exporter) on port **9182**. obsidock pulls from it like any exporter. It has its own alert rules (`config/prometheus/rules/windows.yml`) and a **Windows overview** dashboard.

Default collectors used: cpu, logical_disk, memory, net, os, physical_disk, service, system. No extra configuration is needed.

## 1. On the Windows server (PowerShell as Administrator)

### Check what's there already

```powershell
Get-Service windows_exporter -ErrorAction SilentlyContinue      # installed? running?
Get-NetFirewallRule | Where-Object DisplayName -like "*windows_exporter*" |
  ForEach-Object { "{0}  remote: {1}" -f $_.DisplayName, (($_ | Get-NetFirewallAddressFilter).RemoteAddress -join ",") }
```

If a firewall rule shows `remote: Any`, port 9182 is open to everyone. The install below replaces that with an allow list.

### Download and verify

Check the [latest release](https://github.com/prometheus-community/windows_exporter/releases) and set `$v` to it.

```powershell
$v    = "0.31.8"
$msi  = "windows_exporter-$v-amd64.msi"
$base = "https://github.com/prometheus-community/windows_exporter/releases/download/v$v"
Invoke-WebRequest "$base/$msi" -OutFile "$env:TEMP\$msi" -UseBasicParsing
Invoke-WebRequest "$base/sha256sums.txt" -OutFile "$env:TEMP\sha256sums.txt" -UseBasicParsing
$expected = ((Select-String -Path "$env:TEMP\sha256sums.txt" -Pattern ([regex]::Escape($msi))).Line -split '\s+')[0]
$actual   = (Get-FileHash "$env:TEMP\$msi" -Algorithm SHA256).Hash.ToLower()
if ($expected -eq $actual) { "checksum OK" } else { throw "checksum MISMATCH, do not install" }
```

### Install or upgrade

The installer creates a Windows Firewall rule for 9182 that only allows the IPs in `REMOTE_ADDR`. List your obsidock server, plus any old monitor that still scrapes this server, separated by commas. Installing over an older version upgrades it.

```powershell
$allow = "OBSIDOCK_IP"            # e.g. "203.0.113.10" or "203.0.113.10,198.51.100.20"
Start-Process msiexec.exe -Wait -ArgumentList "/i `"$env:TEMP\$msi`" /qn /norestart ADDLOCAL=FirewallException REMOTE_ADDR=$allow /l*v `"$env:TEMP\windows_exporter-install.log`""
```

> Use `Start-Process` as shown. Calling `msiexec` directly from PowerShell splits `a,b` into two arguments and the allow list breaks.

### Verify

```powershell
Get-Service windows_exporter                                                     # Running
(Invoke-WebRequest http://localhost:9182/metrics -UseBasicParsing).StatusCode    # 200
Get-NetFirewallRule | Where-Object DisplayName -like "*windows_exporter*" |
  ForEach-Object { "{0}  enabled: {1}  remote: {2}" -f $_.DisplayName, $_.Enabled, (($_ | Get-NetFirewallAddressFilter).RemoteAddress -join ",") }
```

The rule should list only your monitoring IPs. If an older rule still says `remote: Any`, remove it with `Remove-NetFirewallRule -DisplayName "<its name>"`.

### Cloud firewall

If the provider has its own firewall in front of the server (Hetzner Cloud Firewall, AWS security group, Azure NSG, GCP VPC firewall), also allow **TCP 9182 from your obsidock IP only** there.

## 2. On the obsidock server

```bash
./obsidock server add my-windows-server 203.0.113.30 --windows
```

It checks that port 9182 answers, adds the server with an `os: windows` label, waits until it's UP, and prints the **Windows overview** dashboard link.

## Alerts for Windows servers

| Alert | When |
|---|---|
| TargetDown | obsidock can't reach port 9182 for 2 minutes (server down, service stopped, or firewall) |
| WindowsHighCpuUsage | CPU above 90% for 10 minutes |
| WindowsLowMemory | less than 10% of physical memory available for 10 minutes |
| WindowsDiskSpaceWarning | a drive (C:, D:...) more than 85% full for 15 minutes (Windows reports disk space with a 10-15 minute lag) |
| WindowsDiskSpaceCritical | a drive more than 95% full for 15 minutes; mutes the warning for that drive |
| WindowsHighDiskUtilisation (info) | a disk busy more than 90% for 15 minutes |
| WindowsRebooted (info) | the server booted in the last 10 minutes |

To send a server's alerts to its own Telegram group as well as the default destinations:

```bash
./obsidock notify route add my-team --hosts my-windows-server --telegram-chat -1001234567890 --also-default
./obsidock notify test --host my-windows-server
```

## Uninstall

```powershell
Get-Package windows_exporter | Uninstall-Package
```
