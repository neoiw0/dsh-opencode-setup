#Requires -Version 5.1
<#
  备选安装方式：从源码构建 deepseek-harness（npm 方式失败时使用）
  1. 下载便携版 Node.js 22（国内 npmmirror 镜像）
  2. 通过 gh-proxy 国内镜像克隆官方仓库
  3. pnpm install + pnpm run build
  4. 调用 setup.ps1 完成配置/密钥/启动
#>
[CmdletBinding()]
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$script:dry = $DryRun.IsPresent
$script:root = $PSScriptRoot
$script:toolsDir = Join-Path $env:LOCALAPPDATA 'dsh-opencode-tools'
$script:repo = Join-Path $script:toolsDir 'deepseek-harness'

function Write-Step { param([string]$Text) Write-Host "`n==> $Text" -ForegroundColor Cyan }
function Write-Info { param([string]$Text) Write-Host "    $Text" }
function Write-Ok { param([string]$Text) Write-Host "    [OK] $Text" -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host "    [!!] $Text" -ForegroundColor Yellow }
function Write-Fail { param([string]$Text) Write-Host "    [FAIL] $Text" -ForegroundColor Red }

function Get-UsableNode {
    $portable = Join-Path $script:toolsDir 'node\node.exe'
    if (Test-Path -LiteralPath $portable) { return $portable }
    $cmd = Get-Command node -ErrorAction SilentlyContinue
    if ($cmd) {
        try {
            $verText = & $cmd.Source --version 2>$null
            if ($verText -match '^v(\d+)\.') { if ([int]$Matches[1] -ge 22) { return $cmd.Source } }
        } catch { }
    }
    return $null
}

function Install-PortableNode {
    Write-Step '下载便携版 Node.js 22（npmmirror 镜像）'
    if ($script:dry) { return (Join-Path $script:toolsDir 'node\node.exe') }
    New-Item -ItemType Directory -Force -Path $script:toolsDir | Out-Null
    $idx = Invoke-RestMethod -Uri 'https://npmmirror.com/mirrors/node/index.json' -TimeoutSec 60
    $ver = ($idx | Where-Object { $_.version -like 'v22.*' -and $_.version -notmatch '-' } |
        Sort-Object { [version]$_.version.Substring(1) } -Descending | Select-Object -First 1).version
    if (-not $ver) { throw '无法获取 Node 22 版本号' }
    $zipName = "node-$ver-win-x64.zip"
    $zipPath = Join-Path $env:TEMP $zipName
    Write-Info "下载 $zipName ..."
    Invoke-WebRequest -Uri "https://npmmirror.com/mirrors/node/$ver/$zipName" -OutFile $zipPath -TimeoutSec 300
    $dest = Join-Path $script:toolsDir 'node'
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    tar -xf $zipPath -C $dest
    $nodeDir = Get-ChildItem -LiteralPath $dest -Directory | Where-Object { $_.Name -like "node-v22*" } | Select-Object -First 1
    if (-not $nodeDir) { throw 'Node 解压失败' }
    return (Join-Path $nodeDir.FullName 'node.exe')
}

function Main {
    Write-Host ''
    Write-Host '====================================================' -ForegroundColor Cyan
    Write-Host '  DeepSeek Harness 源码构建安装（备选方案）'
    Write-Host '====================================================' -ForegroundColor Cyan
    try {
        $nodeExe = Get-UsableNode
        if (-not $nodeExe) { $nodeExe = Install-PortableNode }
        $nodeDir = Split-Path $nodeExe
        $env:Path = "$nodeDir;$env:Path"
        Write-Ok "Node: $nodeExe"

        if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw '未检测到 git（源码构建需要，请先安装 Git for Windows）' }

        Write-Step '获取源码（gh-proxy 国内镜像，GitHub 直连很慢）'
        if ($script:dry) {
            Write-Info '[DryRun] 将克隆 https://github.com/deepseek-ai/deepseek-harness'
        } elseif (-not (Test-Path -LiteralPath (Join-Path $script:repo '.git'))) {
            Write-Info '克隆 deepseek-harness（浅克隆，只需要最新版）...'
            git clone --depth 1 "https://gh-proxy.com/https://github.com/deepseek-ai/deepseek-harness.git" $script:repo
            if ($LASTEXITCODE -ne 0) {
                Write-Warn 'gh-proxy 失败，改用 ghfast.top ...'
                git clone --depth 1 "https://ghfast.top/https://github.com/deepseek-ai/deepseek-harness.git" $script:repo
            }
            if ($LASTEXITCODE -ne 0) { throw '克隆失败，请稍后重试或手动下载源码' }
        } else {
            Write-Info '源码已存在，更新到最新 ...'
            git -C $script:repo fetch --depth 1 origin
            git -C $script:repo checkout FETCH_HEAD
        }
        Write-Ok "源码就绪: $script:repo"

        if ($script:dry) {
            Write-Info '[DryRun] 将执行 pnpm install 与 pnpm run build（耗时较长）'
        } else {
            Write-Step '安装依赖并构建（首次约 10-20 分钟）'
            $npmCmd = Join-Path $nodeDir 'npm.cmd'
            & $npmCmd install -g pnpm@11 --registry=https://registry.npmmirror.com --no-fund --no-audit
            if ($LASTEXITCODE -ne 0) { throw 'pnpm 安装失败' }
            Push-Location $script:repo
            try {
                pnpm install --registry=https://registry.npmmirror.com
                if ($LASTEXITCODE -ne 0) { throw 'pnpm install 失败' }
                pnpm run build
                if ($LASTEXITCODE -ne 0) { throw 'pnpm run build 失败' }
            } finally {
                Pop-Location
            }
            Write-Ok '构建完成'
        }

        Write-Step '继续配置 OpenCode 并启动（调用 setup.ps1）'
        if ($script:dry) {
            Write-Info '[DryRun] 将调用 setup.ps1 完成配置/密钥/启动'
        } else {
            $setup = Join-Path $script:root 'setup.ps1'
            $pnpmCmd = Join-Path $nodeDir 'pnpm.cmd'
            if (-not (Test-Path -LiteralPath $pnpmCmd)) {
                $pnpmCmd = (Get-Command pnpm -ErrorAction SilentlyContinue).Source
            }
            & powershell -NoProfile -ExecutionPolicy Bypass -File $setup -SkipInstall -DshCmd $pnpmCmd -DshWorkDir $script:repo
        }
    } catch {
        Write-Fail "发生错误: $($_.Exception.Message)"
        exit 1
    }
}

Main
