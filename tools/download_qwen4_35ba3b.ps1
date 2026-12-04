<#
.SYNOPSIS
  Download Qwen4-35B-A3B Q4_K_M and prepare the PR #7774 Strata pack on Windows.

.DESCRIPTION
  This isolated downloader writes only below Qwen4-data\ and never changes
  Strata-data\ or an existing Strata installation. Qwen4 MTP is not built:
  PR #7774 has not completed its Qwen4 MTP port yet.
#>
[CmdletBinding()]
param(
  [string]$Root = (Join-Path (Get-Location) 'Qwen4-data'),
  [string]$Repo = 'unsloth/Qwen4-35B-A3B-GGUF',
  [ValidateSet('ModelScope','HuggingFace')]
  [string]$Source = 'ModelScope',
  [string]$Revision = 'main',
  [string]$Mirror = 'https://huggingface.co',
  [string]$Python = '',
  [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'Continue'
try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch { }
if ($PSVersionTable.PSVersion.Major -lt 7) { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
if ($Source -eq 'ModelScope') {
  $Base = "https://www.modelscope.cn/models/$Repo/resolve/$Revision/"
} else {
  $Base = "$($Mirror.TrimEnd('/'))/$Repo/resolve/$Revision/"
}
$Names = @(
  'Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf',
  'Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf'
)

function Remote-Size([string]$Url) {
  try {
    $h = [System.Net.Http.HttpClient]::new()
    $h.Timeout = [TimeSpan]::FromMinutes(5)
    $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Head, $Url)
    $r = $h.SendAsync($req).GetAwaiter().GetResult()
    if ($r.IsSuccessStatusCode -and $r.Content.Headers.ContentLength) { return [Int64]$r.Content.Headers.ContentLength }
  } catch { }
  return 0
}
function Fetch([string]$Url, [string]$Out) {
  $dir = Split-Path -Parent $Out; New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $expected = Remote-Size $Url
  if ((Test-Path -LiteralPath $Out) -and -not $Force) {
    $len = (Get-Item -LiteralPath $Out).Length
    if (($expected -eq 0) -or ($len -eq $expected)) { Write-Host "OK  $([IO.Path]::GetFileName($Out))"; return }
    Remove-Item -Force -LiteralPath $Out
  }
  $part = "$Out.part"
  for ($try = 1; $try -le 5; $try++) {
    try {
      $start = if (Test-Path -LiteralPath $part) { (Get-Item -LiteralPath $part).Length } else { 0 }
      $client = [System.Net.Http.HttpClient]::new(); $client.Timeout = [TimeSpan]::FromHours(24)
      $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $Url)
      $req.Headers.UserAgent.ParseAdd('Strata-Qwen4-Downloader/1.0')
      if ($start -gt 0) { $req.Headers.Range = New-Object System.Net.Http.Headers.RangeHeaderValue($start, $null) }
      $res = $client.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
      $null = $res.EnsureSuccessStatusCode(); $stream = $res.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
      $append = ($start -gt 0 -and $res.StatusCode -eq [System.Net.HttpStatusCode]::PartialContent)
      if (-not $append) { $start = 0 }
      $mode = if ($append) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
      $file = [IO.File]::Open($part, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
      $buffer = New-Object byte[] (4MB); $done = $start; $clock = [Diagnostics.Stopwatch]::StartNew()
      try {
        while (($n = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
          $file.Write($buffer, 0, $n); $done += $n
          if ($clock.ElapsedMilliseconds -gt 500) {
            $pct = if ($expected -gt 0) { [Math]::Min(100, [Math]::Floor($done * 100 / $expected)) } else { 0 }
            $rate = $done / [Math]::Max(1, $clock.Elapsed.TotalSeconds) / 1MB
            Write-Progress -Activity "Download $([IO.Path]::GetFileName($Out))" -Status ("{0:N2} GiB  {1:N1}%  {2:N1} MiB/s" -f ($done/1GB), $pct, $rate) -PercentComplete $pct
            $clock.Restart()
          }
        }
      } finally { $file.Dispose(); $stream.Dispose(); $res.Dispose(); $req.Dispose(); $client.Dispose(); Write-Progress -Activity 'download' -Completed }
      if ($expected -gt 0 -and (Get-Item -LiteralPath $part).Length -ne $expected) { throw 'download size does not match server' }
      Move-Item -Force -LiteralPath $part -Destination $Out; Write-Host "OK  $([IO.Path]::GetFileName($Out))"; return
    } catch { Write-Warning "attempt $try failed: $($_.Exception.Message)"; if ($try -eq 5) { throw }; Start-Sleep -Seconds ([Math]::Min(30, 2*$try)) }
  }
}

$py = $Python
if (-not $py) { $py = (Get-Command py -ErrorAction SilentlyContinue).Source }
if (-not $py) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
if (-not $py) { throw 'Python 3.10+ is required. Install Python, then run this script again.' }
& $py -c 'import numpy' 2>$null
if ($LASTEXITCODE -ne 0) { & $py -m pip install --user --upgrade numpy; if ($LASTEXITCODE -ne 0) { throw 'numpy installation failed' } }
$modelDir = Join-Path $Root 'models\q4_k_m'; New-Item -ItemType Directory -Force -Path $modelDir | Out-Null
foreach ($n in $Names) { Fetch ($Base + 'UD-Q4_K_M/' + $n) (Join-Path $modelDir $n) }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('strata-qwen4-pr7774-' + [guid]::NewGuid()); New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
  $zip = Join-Path $tmp 'pr.zip'
  Fetch 'https://codeload.github.com/Niko1221/Strata/zip/fd8d1a2d6c6621f153d89a37516a2c156cbb9e2d' $zip
  Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
  $src = Get-ChildItem -Directory $tmp | Where-Object Name -like 'Strata-*' | Select-Object -First 1
  $tools = Join-Path $src.FullName 'terminal\tools'
  $first = Join-Path $modelDir $Names[0]; $trunk = Join-Path $modelDir 'Qwen4-35B-A3B-UD-Q4_K_M-trunk40.gguf'
  & $py (Join-Path $tools 'qwen4_split_gguf.py') --gguf $first --out $trunk
  if ($LASTEXITCODE -ne 0) { throw 'qwen4_split_gguf.py failed' }
  $pack = Join-Path $Root 'packs\q4_k_m'
  & $py (Join-Path $tools 'iq_pack.py') --gguf $trunk --out $pack --compat-bf16
  if ($LASTEXITCODE -ne 0) { throw 'iq_pack.py failed' }
  Copy-Item (Join-Path $src.FullName 'docs\QWEN4_35B.md') (Join-Path $Root 'QWEN4_35B_PR7774.md') -Force
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
Write-Host ''
Write-Host "Done. Qwen4 data: $Root"
Write-Host "Source: $Source"
Write-Host "Model files: $modelDir"
Write-Host "Trunk GGUF: $(Join-Path $modelDir 'Qwen4-35B-A3B-UD-Q4_K_M-trunk40.gguf')"
Write-Host "Pack: $(Join-Path $Root 'packs\q4_k_m')"
Write-Host 'MTP is not generated: PR #7774 has not completed the Qwen4 MTP port.'
