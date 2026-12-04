<#
.SYNOPSIS
    Standalone Windows downloader for the official Qwen3.8-Flash-Next IQ3_S files.

.DESCRIPTION
    This script does not require the Strata Terminal or a Strata checkout.  It writes the
    same layout used by Strata under Strata-data\: models\IQ3_S, packs\iq3_s, mtp\rt and
    dflash2.  GGUF/mmproj files are downloaded directly and checked against the official
    pinned SHA-256 values.  MTP and DFlash2 are prepared with the official tools from a
    temporary source checkout; Python 3.10+ and numpy are required for those two steps.

    Examples:
      powershell -ExecutionPolicy Bypass -File .\download_qwen_iq3_s.ps1
      .\download_qwen_iq3_s.ps1 -Root D:\Strata-data -NoVision -NoDFlash2
      .\download_qwen_iq3_s.ps1 -Root D:\Strata-data -Source HuggingFace -Mirror https://hf-mirror.com
#>
[CmdletBinding()]
param(
    [string]$Root = (Join-Path (Get-Location) 'Strata-data'),
    [ValidateSet('ModelScope','HuggingFace')]
    [string]$Source = 'ModelScope',
    [string]$Mirror = 'https://huggingface.co',
    [switch]$NoVision,
    [switch]$NoMtp,
    [switch]$NoDFlash2,
    [switch]$Force,
    [string]$Python = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'Continue'
try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch { }
if ($PSVersionTable.PSVersion.Major -lt 7) { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
$Revision = 'ed59f92082b1e93c0e96d60a8b11aab089b52f09'
$Repo = 'ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF'
if ($Source -eq 'ModelScope') {
    $Base = "https://www.modelscope.cn/models/$Repo/resolve/master/"
} else {
    $Base = "$($Mirror.TrimEnd('/'))/$Repo/resolve/$Revision/"
}
$Files = @(
    @{ Name='Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf'; Remote='IQ3_S/Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf'; Size=54817524224; Sha='4c1eb2ceb4915e1192f4f386021897bde56a97f40a0bb78bb86465e0f7d2aca3'; Path='models\IQ3_S' },
    @{ Name='Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00002-of-00002.gguf'; Remote='IQ3_S/Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00002-of-00002.gguf'; Size=28800138432; Sha='316b46f3a2dbd68c900f43136ab9449f9dcc3725dfd8c794847c204bc161e113'; Path='models\IQ3_S' }
)
if (-not $NoVision) {
    $Files += @{ Name='mmproj-Qwen3.8-Flash-Next-BF16.gguf'; Remote='mmproj-Qwen3.8-Flash-Next-BF16.gguf'; Size=907543008; Sha='b1a82259702816a5330d7bd7607cd9676b11780e79ff7348c21103ff3ce49bd0'; Path='models\IQ3_S' }
}

function Hash-File([string]$Path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant() }
function Fetch([string]$Url, [string]$Out, [Int64]$Size, [string]$Sha) {
    $dir = Split-Path -Parent $Out; New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if ((Test-Path -LiteralPath $Out) -and -not $Force) {
        $i = Get-Item -LiteralPath $Out
        if ($i.Length -eq $Size -and (Hash-File $Out) -eq $Sha) { Write-Host "OK  $([IO.Path]::GetFileName($Out))"; return }
        Remove-Item -Force -LiteralPath $Out
    }
    $part = "$Out.part"
    Write-Host "GET $Url"
    for ($try=1; $try -le 5; $try++) {
        try {
            $start = if (Test-Path -LiteralPath $part) { (Get-Item -LiteralPath $part).Length } else { 0 }
            $client = [System.Net.Http.HttpClient]::new()
            $client.Timeout = [TimeSpan]::FromHours(12)
            $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $Url)
            $request.Headers.UserAgent.ParseAdd('Strata-IQ3S-Downloader/1.1')
            if ($start -gt 0) { $request.Headers.Range = [System.Net.Http.Headers.RangeHeaderValue]::new($start, $null) }
            $response = $client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            $null = $response.EnsureSuccessStatusCode()
            $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $mode = if ($start -gt 0 -and $response.StatusCode -eq [System.Net.HttpStatusCode]::PartialContent) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
            if ($mode -eq [IO.FileMode]::Create) { $start = 0 }
            $file = [IO.File]::Open($part, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $buffer = New-Object byte[] (4MB); $done = $start; $clock = [Diagnostics.Stopwatch]::StartNew(); $last = 0L
            try {
                while (($n = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $file.Write($buffer, 0, $n); $done += $n
                    if ($clock.ElapsedMilliseconds -gt 500 -or $done -eq $Size) {
                        $speed = if ($clock.Elapsed.TotalSeconds -gt 0) { $done / $clock.Elapsed.TotalSeconds / 1MB } else { 0 }
                        $pct = [Math]::Min(100, [Math]::Floor($done * 100 / $Size))
                        Write-Progress -Activity "Download $([IO.Path]::GetFileName($Out))" -Status ("{0:N2}/{1:N2} GiB  {2:N1}%  {3:N1} MiB/s" -f ($done/1GB), ($Size/1GB), $pct, $speed) -PercentComplete $pct
                        $last = $done
                    }
                }
            } finally { $file.Dispose(); $stream.Dispose(); $response.Dispose(); $request.Dispose(); $client.Dispose(); Write-Progress -Activity "Download $([IO.Path]::GetFileName($Out))" -Completed }
            $got = Get-Item -LiteralPath $part
            if ($got.Length -ne $Size) { throw "size $($got.Length), expected $Size" }
            if ((Hash-File $part) -ne $Sha) { throw 'SHA256 mismatch' }
            Move-Item -Force -LiteralPath $part -Destination $Out
            Write-Host "OK  $([IO.Path]::GetFileName($Out))"; return
        } catch { Write-Warning "attempt $try failed: $($_.Exception.Message)"; if ($try -eq 5) { throw }; Start-Sleep -Seconds ([Math]::Min(30, 2*$try)) }
    }
}

New-Item -ItemType Directory -Force -Path $Root | Out-Null
foreach ($f in $Files) { Fetch ($Base + $f.Remote) (Join-Path $Root ($f.Path + '\' + $f.Name)) $f.Size $f.Sha }

# Fetch the official source tools only when a generated runtime is requested.  This keeps
# the normal model download independent of Git/Python and avoids leaving a source tree.
function Invoke-OfficialTool([string]$Mode) {
    if ($Mode -eq 'mtp' -and (Test-Path -LiteralPath (Join-Path $Root 'mtp\rt\experts.bin'))) {
        Write-Host 'OK  MTP runtime already exists'; return
    }
    if ($Mode -eq 'dflash2' -and (Test-Path -LiteralPath (Join-Path $Root 'dflash2\qwen3.8-flash-next-dflash2.q4_0.pack'))) {
        Write-Host 'OK  DFlash2 pack already exists'; return
    }
    $py = $Python
    if (-not $py) { $py = (Get-Command py -ErrorAction SilentlyContinue).Source }
    if (-not $py) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
    if (-not $py) { throw "Python 3.10+ is required for $Mode. Install the Windows build from python.org, then run this script again." }
    & $py -3 -c "import numpy" 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'numpy is missing; installing it for the current user...'
        & $py -3 -m pip install --user --upgrade numpy
        if ($LASTEXITCODE -ne 0) { throw 'Could not install numpy. Run: py -3 -m pip install --user numpy' }
    }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('strata-tools-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        if ($Source -eq 'ModelScope' -and $Mode -eq 'mtp') { $env:STRATA_SOURCE = 'modelscope' }
        $zip = Join-Path $tmp 'strata.zip'
        $toolZipUrl = 'https://codeload.github.com/Niko1221/Strata/zip/refs/tags/v0.2.23'
        $toolZipOk = $false
        for ($toolTry=1; $toolTry -le 5; $toolTry++) {
            try { Invoke-WebRequest -Uri $toolZipUrl -OutFile $zip -UseBasicParsing; $toolZipOk = $true; break }
            catch { Write-Warning "official tools download attempt $toolTry failed: $($_.Exception.Message)"; if ($toolTry -lt 5) { Start-Sleep -Seconds ([Math]::Min(30, 2*$toolTry)) } }
        }
        if (-not $toolZipOk) { throw 'Could not download the official tools archive. The model files are complete; retry later, or use -NoMtp -NoDFlash2.' }
        Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
        $src = Get-ChildItem -Directory $tmp | Where-Object Name -like 'Strata-*' | Select-Object -First 1
        if (-not $src) { throw 'The official Strata archive did not contain a source directory.' }
        # Since Strata 0.2.23, Terminal tools and data live below terminal\.
        # Keep this compatible with older archives too.
        $toolRoot = if (Test-Path -LiteralPath (Join-Path $src.FullName 'terminal\tools')) {
            Join-Path $src.FullName 'terminal'
        } else { $src.FullName }
        if ($Mode -eq 'mtp') {
            New-Item -ItemType Directory -Force -Path (Join-Path $Root 'mtp') | Out-Null
            & $py -3 (Join-Path $toolRoot 'tools\mtp_fetch.py') inventory --out (Join-Path $Root 'mtp-bf16')
            & $py -3 (Join-Path $toolRoot 'tools\mtp_fetch.py') fetch --out (Join-Path $Root 'mtp-bf16')
            & $py -3 (Join-Path $toolRoot 'tools\mtp_pack.py') --src (Join-Path $Root 'mtp-bf16') --experts q2_0 --out (Join-Path $Root 'mtp\mtp-q2_0.gguf')
            & $py -3 (Join-Path $toolRoot 'tools\mtp_rt.py') --gguf (Join-Path $Root 'mtp\mtp-q2_0.gguf') --out (Join-Path $Root 'mtp\rt')
            Copy-Item (Join-Path $toolRoot 'data\draft_vocab.bin') (Join-Path $Root 'mtp\rt\draft_vocab.bin') -Force
            Remove-Item -Recurse -Force (Join-Path $Root 'mtp-bf16') -ErrorAction SilentlyContinue
        } else {
            $d = Join-Path $Root 'dflash2'; $s = Join-Path $d 'src'; New-Item -ItemType Directory -Force -Path $s | Out-Null
            & $py -3 (Join-Path $toolRoot 'tools\dflash2_pack.py') --help | Out-Null
            $base = 'https://huggingface.co/incoai/Qwen3.8-Flash-Next-DFlash2/resolve/a22a1744e85c17364dcc54a6a420af7135d4c7f6/'
            Fetch ($base+'config.json') (Join-Path $s 'config.json') 1236 '2409575986f9ea24d455343eb469c0e6940def5edab1d1be503bb8eb4cc3b1b9'
            Fetch ($base+'model.safetensors') (Join-Path $s 'model.safetensors') 1206140008 'd6723f2a359eaf33ec0c95f22ae8edda896774020c552296a85e1913b4d3186f'
            & $py -3 (Join-Path $toolRoot 'tools\dflash2_pack.py') (Join-Path $s 'model.safetensors') (Join-Path $s 'config.json') (Join-Path $d 'qwen3.8-flash-next-dflash2.q4_0.pack') --q4_0
            Remove-Item -Recurse -Force $s
        }
        # The native IQ pack contains the tokenizer and expert index used by the
        # engine.  It is intentionally generated locally; the official model repo
        # publishes GGUF shards, not a machine-specific pack.
        if ($Mode -eq 'mtp') {
            $gguf = Join-Path $Root 'models\IQ3_S\Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf'
            $pack = Join-Path $Root 'packs\iq3_s'
            & $py -3 (Join-Path $toolRoot 'tools\iq_pack.py') --gguf $gguf --out $pack
            & $py -3 (Join-Path $toolRoot 'tools\strata_tokenizer.py') --gguf $gguf --out (Join-Path $pack 'tokenizer')
        }
        if ($LASTEXITCODE -ne 0) { throw "$Mode preparation failed (exit $LASTEXITCODE)" }
    } finally { if ($Source -eq 'ModelScope' -and $Mode -eq 'mtp') { Remove-Item Env:STRATA_SOURCE -ErrorAction SilentlyContinue }; Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}
if (-not $NoMtp) { Invoke-OfficialTool 'mtp' }
if (-not $NoDFlash2) { Invoke-OfficialTool 'dflash2' }
Write-Host "`nDone. Data directory: $Root"
Write-Host "Source: $Source"
Write-Host "Model: $Root\models\IQ3_S"
Write-Host "Pack: $Root\packs\iq3_s"
Write-Host "MTP: $Root\mtp\rt"
Write-Host "DFlash2: $Root\dflash2\qwen3.8-flash-next-dflash2.q4_0.pack"
