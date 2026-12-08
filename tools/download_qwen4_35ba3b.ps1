<#
.SYNOPSIS
  Download Qwen4-35B-A3B IQ3_S and prepare the Strata-data/qwen4 layout on Windows.

.DESCRIPTION
  This downloader writes below Strata-data\qwen4\ (or -Root) and reuses completed files.
  It downloads ISTA-DASLab's IQ3_S model and BF16 ngram/PLE table from ModelScope
  directly under the model's expected second-shard filename,
  extracts the in-file MTP runtime, and (unless -NoDFlash2 is set) fetches and packs
  RadixArk's separate Qwen4 DFlash2 drafter.
#>
[CmdletBinding()]
param(
  [string]$Root = (Join-Path (Get-Location) 'Strata-data\qwen4'),
  [string]$Repo = 'ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF',
  [ValidateSet('IQ3_S')]
  [string]$Quant = 'IQ3_S',
  [ValidateSet('ModelScope','HuggingFace')]
  [string]$Source = 'ModelScope',
  [string]$Revision = 'master',
  [string]$Mirror = 'https://huggingface.co',
  [string]$Python = '',
  [switch]$NoDFlash2,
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
$QuantLabel = $Quant.ToLowerInvariant()
$Names = @(
  "Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf",
  "Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00002-of-00002.gguf"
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
$modelDir = Join-Path $Root ("models\" + $QuantLabel); New-Item -ItemType Directory -Force -Path $modelDir | Out-Null
Fetch ($Base + $Names[0]) (Join-Path $modelDir $Names[0])

$mmproj = Join-Path $Root 'models\mmproj-Qwen4-35B-A3B-BF16.gguf'
try { Fetch ($Base + 'mmproj-Qwen4-35B-A3B-BF16.gguf') $mmproj }
catch { Write-Warning "mmproj-Qwen4-35B-A3B-BF16.gguf was not found; vision files can be added separately." }
$modelShard2 = Join-Path $modelDir $Names[1]
$ngramUrl = $Base + 'ngram/Qwen4-35B-A3B-ngram-BF16.gguf'
$legacyNgram = Join-Path $Root 'ngram\Qwen4-35B-A3B-ngram-BF16.gguf'

# Older versions downloaded the table to a separate ngram directory and then
# linked/copied it as shard 2. Reuse that file if needed, then remove the
# redundant legacy name once the expected shard is safely present.
if (-not (Test-Path -LiteralPath $modelShard2) -and (Test-Path -LiteralPath $legacyNgram)) {
  $expectedNgramSize = Remote-Size $ngramUrl
  $legacySize = (Get-Item -LiteralPath $legacyNgram).Length
  if (($expectedNgramSize -eq 0) -or ($legacySize -eq $expectedNgramSize)) {
    Move-Item -LiteralPath $legacyNgram -Destination $modelShard2
    Write-Host "MOVE $([IO.Path]::GetFileName($legacyNgram)) -> $([IO.Path]::GetFileName($modelShard2))"
  }
}
Fetch $ngramUrl $modelShard2
if (Test-Path -LiteralPath $legacyNgram) {
  $shardSize = (Get-Item -LiteralPath $modelShard2).Length
  $legacySize = (Get-Item -LiteralPath $legacyNgram).Length
  if ($legacySize -eq $shardSize) {
    Remove-Item -LiteralPath $legacyNgram -Force
    Write-Host 'Removed redundant legacy ngram copy; model shard 2 is retained.'
    $legacyDir = Split-Path -Parent $legacyNgram
    if (-not (Get-ChildItem -LiteralPath $legacyDir -Force | Select-Object -First 1)) {
      Remove-Item -LiteralPath $legacyDir -Force
    }
  } else {
    Write-Warning 'Kept legacy ngram file because its size differs from model shard 2.'
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('strata-qwen4-tools-' + [guid]::NewGuid()); New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
  $zip = Join-Path $tmp 'pr.zip'
  Fetch 'https://codeload.github.com/Niko1221/Strata/zip/refs/tags/v0.2.28' $zip
  Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
  $src = Get-ChildItem -Directory $tmp | Where-Object Name -like 'Strata-*' | Select-Object -First 1
  $tools = Join-Path $src.FullName 'terminal\tools'
  $first = Join-Path $modelDir $Names[0]; $trunk = Join-Path $modelDir 'Qwen4-35B-A3B-GSQ-RCO-IQ3_S-trunk40.gguf'
  & $py (Join-Path $tools 'qwen4_split_gguf.py') --gguf $first --out $trunk
  if ($LASTEXITCODE -ne 0) { throw 'qwen4_split_gguf.py failed' }
  $pack = Join-Path $Root ("packs\" + $QuantLabel)
  & $py (Join-Path $tools 'iq_pack.py') --gguf $trunk --out $pack --compat-bf16
  if ($LASTEXITCODE -ne 0) { throw 'iq_pack.py failed' }
  # The trunk view intentionally removes blk.40. Rebuild that in-file MTP block
  # as Strata's runtime files from the original shard, and include the shared
  # Qwen vocabulary subset used by both MTP and DFlash2.
  $mtpDir = Join-Path $Root 'mtp\rt'
  & $py (Join-Path $tools 'qwen4_mtp_rt.py') --gguf $first --out $mtpDir --experts iq4_nl
  if ($LASTEXITCODE -ne 0) { throw 'qwen4_mtp_rt.py failed' }
  Copy-Item (Join-Path $src.FullName 'terminal\data\draft_vocab.bin') (Join-Path $mtpDir 'draft_vocab.bin') -Force
  if (-not $NoDFlash2) {
    $dfDir = Join-Path $Root 'dflash2'
    $dfSource = Join-Path $dfDir 'source'
    New-Item -ItemType Directory -Force -Path $dfSource | Out-Null
    $dfRevision = '162f0a55c9d0649a91eaf7d4514df15f6c5c95c8'
    $dfBase = "https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2/resolve/$dfRevision/"
    $dfConfig = Join-Path $dfSource 'config.json'
    $dfWeights = Join-Path $dfSource 'model.safetensors'
    Fetch ($dfBase + 'config.json') $dfConfig
    Fetch ($dfBase + 'model.safetensors') $dfWeights
    $dfPack = Join-Path $dfDir 'qwen4-35b-a3b-dflash2-q4_0.pack'
    & $py (Join-Path $tools 'dflash2_pack.py') $dfWeights $dfConfig $dfPack --q4_0 --q4_0-selector
    if ($LASTEXITCODE -ne 0) { throw 'Qwen4 DFlash2 pack generation failed' }
  }
  $profileCode = @(
    'import argparse, struct'
    'ap = argparse.ArgumentParser()'
    'ap.add_argument("--out", required=True)'
    'a = ap.parse_args()'
    'layers, experts = 40, 256'
    'pairs = [(layer, expert) for layer in range(layers) for expert in range(experts)]'
    'table = [[-1] * experts for _ in range(layers)]'
    'for slot, (layer, expert) in enumerate(pairs): table[layer][expert] = slot'
    'with open(a.out, "wb") as f:'
    '    f.write(b"STRP" + struct.pack("<5I", 1, layers, experts, len(pairs), len(pairs)))'
    '    for layer, expert in pairs: f.write(struct.pack("<HH", layer, expert))'
    '    for row in table: f.write(struct.pack("<%di" % experts, *row))'
  )
  ($profileCode -join [Environment]::NewLine) | Set-Content -LiteralPath (Join-Path $tmp 'make_qwen4_profile.py') -Encoding UTF8
  $profileDir = Join-Path $Root 'data'
  New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
  & $py (Join-Path $tmp 'make_qwen4_profile.py') --out (Join-Path $profileDir 'expert-profile-qwen4-40x256.bin')
  if ($LASTEXITCODE -ne 0) { throw 'Qwen4 expert profile generation failed' }
  Copy-Item (Join-Path $src.FullName 'docs\QWEN4_35B.md') (Join-Path $Root 'QWEN4_35B.md') -Force
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
Write-Host ''
Write-Host "Done. Qwen4 data: $Root"
Write-Host "Source: $Source"
Write-Host "Model files: $modelDir"
Write-Host "Quant: $Quant"
Write-Host "Trunk GGUF: $(Join-Path $modelDir 'Qwen4-35B-A3B-GSQ-RCO-IQ3_S-trunk40.gguf')"
Write-Host "Pack: $(Join-Path $Root ("packs\" + $QuantLabel))"
Write-Host "MTP runtime: $(Join-Path $Root 'mtp\rt')"
Write-Host "Ngram/PLE table (model shard 2): $modelShard2"
Write-Host "Profile: $(Join-Path $Root 'data\expert-profile-qwen4-40x256.bin')"
if (-not $NoDFlash2) { Write-Host "DFlash2 pack: $(Join-Path $Root 'dflash2\qwen4-35b-a3b-dflash2-q4_0.pack')" }
