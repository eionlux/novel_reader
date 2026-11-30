# 性能基线采集脚本（Windows profile）。
#
#   powershell -NoProfile -File tool\perf\run_perf.ps1 -Scenarios idle,open,flip_slide,flip_paper,flip_blur,nav,drawer
#
# 约定：
# - 每次运行使用独立的 APPDATA（build\perf_runs\appdata_<scenario>），不写用户真实书库索引；
# - 从真实数据复制 library_guest.json 以获得真实书单（只读书库文件，不改动）；
# - 日志写入 build\perf_runs\<scenario>.jsonl；
# - profile 构建产物在 build\windows\x64\runner\Profile，不覆盖 Release。

param(
  [string[]]$Scenarios = @('idle', 'open', 'flip_slide', 'flip_paper', 'flip_blur', 'nav', 'drawer'),
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$flutter = 'C:\src\flutter\bin\flutter.bat'
$outDir = Join-Path $project 'build\perf_runs'
$exe = Join-Path $project 'build\windows\x64\runner\Profile\novel_reader.exe'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

if (-not $SkipBuild) {
  Push-Location $project
  & $flutter build windows --profile -t tool/perf/app_perf_main.dart
  if ($LASTEXITCODE -ne 0) { Pop-Location; throw "build failed" }
  Pop-Location
}

$realAppData = Join-Path $env:APPDATA 'DanQingReader'
$oldAppData = $env:APPDATA

foreach ($scenario in $Scenarios) {
  $appData = Join-Path $outDir "appdata_$scenario"
  if (Test-Path -LiteralPath $appData) { Remove-Item -LiteralPath $appData -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $appData | Out-Null
  $seed = Join-Path $realAppData 'library_guest.json'
  if (Test-Path -LiteralPath $seed) {
    Copy-Item -LiteralPath $seed -Destination (Join-Path $appData 'library_guest.json')
  }
  $log = Join-Path $outDir "$scenario.jsonl"
  if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }

  $env:APPDATA = $appData
  $env:PERF_SCENARIO = $scenario
  $env:PERF_LOG = $log
  Write-Host "== $scenario =="
  $proc = Start-Process -FilePath $exe -PassThru
  if (-not $proc.WaitForExit(90000)) {
    $proc.Kill()
    Write-Warning "$scenario timed out"
  }
  $env:APPDATA = $oldAppData
  Remove-Item Env:PERF_SCENARIO -ErrorAction SilentlyContinue
  Remove-Item Env:PERF_LOG -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 500
}

Write-Host "logs in $outDir"
