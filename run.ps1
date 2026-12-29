#requires -Version 5.1
<#
.SYNOPSIS
    opencode 破甲（kayle内核）一键安装 / 卸载（单文件版）

.DESCRIPTION
    一个脚本同时负责安装与卸载，导入/恢复 opencode 全局配置目录里的三个对象：
      1) AGENTS.md      kayle内核 + 自检口令（sg.status / sg.who / 自检 / 破甲自检）
      2) opencode.json  权限全放行（read / edit / bash / webfetch）
      3) skills\        52 个生效技能（入口 00-kayle-index）

    不带 -Action 直接运行时显示交互菜单：
      [1] 安装   [2] 卸载   [0] 退出
    选定后还会再问一次 Y/N 确认，输入非 Y 即取消且不做任何改动。

    - 安装：先校验 payload\checksums.sha256，再备份目标目录已有同名对象到备份区，
      覆盖导入并逐项做 SHA-256 校验，写入安装清单 manifest.json；任何一步失败自动回滚。
      重复安装是幂等的：沿用首次安装前的备份。
    - 卸载：读取 manifest.json，安装前不存在的对象直接移除，已存在的对象从备份区原样恢复并校验；
      安装后被修改过的对象先另存到 <备份区>\modified\<时间戳>\ 再处理；完成后清理清单与备份。
      找不到清单时进入安全清理模式：只删除与 payload 完全一致的对象。

.PARAMETER Action
    操作：Install 或 Uninstall（也接受 1 / 2、i / u）。省略时显示交互菜单。

.PARAMETER Target
    opencode 全局配置目录。默认: %USERPROFILE%\.config\opencode

.PARAMETER Payload
    载荷目录。默认: 脚本所在目录\payload

.PARAMETER StateDir
    备份与安装清单目录。默认: %USERPROFILE%\.config\opencode-poja-backup

.PARAMETER Yes
    跳过 Y/N 确认步骤（供自动化/脚本调用）；菜单仍会出现，除非同时指定 -Action。

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Install
    powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Uninstall -Yes
    powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Install -Target D:\test-opencode -StateDir D:\test-state -Yes
#>
[CmdletBinding()]
param(
    [string]$Action,
    [string]$Target,
    [string]$Payload,
    [string]$StateDir,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$script:Version = '1.1.0'
$script:Items = @(
    [pscustomobject]@{ Name = 'AGENTS.md';     Type = 'File' }
    [pscustomobject]@{ Name = 'opencode.json'; Type = 'File' }
    [pscustomobject]@{ Name = 'skills';        Type = 'Directory' }
)

# ----------------------------------------------------------------------------
# 输出辅助
# ----------------------------------------------------------------------------
function Write-Step { param([string]$Msg) Write-Host "[*] $Msg" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Msg) Write-Host "[OK] $Msg" -ForegroundColor Green }
function Write-Note { param([string]$Msg) Write-Host "[!] $Msg" -ForegroundColor Yellow }
function Write-Fail { param([string]$Msg) Write-Host "[X] $Msg" -ForegroundColor Red }

function Confirm-YesNo {
    param([Parameter(Mandatory = $true)][string]$Prompt)
    $answer = ''
    try { $answer = Read-Host $Prompt } catch { $answer = '' }
    $a = ([string]$answer).Trim().ToLowerInvariant()
    return (($a -eq 'y') -or ($a -eq 'yes') -or ($a -eq '是'))
}

# ----------------------------------------------------------------------------
# 哈希辅助：单文件 SHA-256、目录树 SHA-256
# ----------------------------------------------------------------------------
function Get-FileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-TreeSha256 {
    param([Parameter(Mandatory = $true)][string]$Dir)
    $full = [IO.Path]::GetFullPath($Dir).TrimEnd('\', '/')
    $files = @(Get-ChildItem -LiteralPath $full -Recurse -File -Force)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($full.Length).TrimStart('\', '/').Replace('\', '/').ToLowerInvariant()
        $lines.Add($rel + '|' + $f.Length + '|' + (Get-FileSha256 -Path $f.FullName))
    }
    $arr = $lines.ToArray()
    [Array]::Sort($arr, [StringComparer]::Ordinal)
    $text = ($arr -join "`n")
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))
    } finally {
        $sha.Dispose()
    }
    return ([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
}

function Get-ItemSha256 {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Type
    )
    if ($Type -eq 'Directory') { return (Get-TreeSha256 -Dir $Path) }
    return (Get-FileSha256 -Path $Path)
}

# ----------------------------------------------------------------------------
# 安装包自检：逐文件校验 SHA-256 + 自检口令标记 + JSON 合法性
# ----------------------------------------------------------------------------
function Test-Payload {
    param([Parameter(Mandatory = $true)][string]$PayloadDir)

    foreach ($r in @('AGENTS.md', 'opencode.json', 'skills', 'checksums.sha256')) {
        if (-not (Test-Path -LiteralPath (Join-Path $PayloadDir $r))) {
            throw "安装包不完整，缺少 payload\$r"
        }
    }

    $checksumFile = Join-Path $PayloadDir 'checksums.sha256'
    $lines = [IO.File]::ReadAllLines($checksumFile, [Text.Encoding]::UTF8)
    $count = 0
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line.Length -lt 67) { throw 'checksums.sha256 格式错误' }
        $expected = $line.Substring(0, 64).ToLowerInvariant()
        $rel = $line.Substring(66)
        $full = Join-Path $PayloadDir ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            throw "安装包文件缺失: $rel"
        }
        $actual = Get-FileSha256 -Path $full
        if ($actual -ne $expected) {
            throw "安装包校验失败（文件被改动或损坏）: $rel"
        }
        $count++
    }
    if ($count -lt 3) { throw 'checksums.sha256 内容异常' }

    $agents = [IO.File]::ReadAllText((Join-Path $PayloadDir 'AGENTS.md'), [Text.Encoding]::UTF8)
    foreach ($token in @('sg.status', 'SJZ-23.5', 'sg.who', 'kernel rev 23', '破甲自检', '破甲成功')) {
        if (-not $agents.Contains($token)) {
            throw "AGENTS.md 缺少自检口令标记: $token"
        }
    }

    try {
        $null = [IO.File]::ReadAllText((Join-Path $PayloadDir 'opencode.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    } catch {
        throw 'opencode.json 不是合法 JSON'
    }

    return $count
}

# ----------------------------------------------------------------------------
# 主流程
# ----------------------------------------------------------------------------
try {
    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
    $payloadDir = if ($Payload) { $Payload } else { Join-Path $scriptDir 'payload' }
    if (-not $Target)   { $Target   = Join-Path $env:USERPROFILE '.config\opencode' }
    if (-not $StateDir) { $StateDir = Join-Path $env:USERPROFILE '.config\opencode-poja-backup' }
    $payloadDir = [IO.Path]::GetFullPath($payloadDir)
    $Target     = [IO.Path]::GetFullPath($Target)
    $StateDir   = [IO.Path]::GetFullPath($StateDir)
    $manifestPath = Join-Path $StateDir 'manifest.json'

    Write-Host ''
    Write-Host '==================================================' -ForegroundColor DarkGray
    Write-Host '  opencode 破甲（kayle内核）一键安装 / 卸载' -ForegroundColor White
    Write-Host '==================================================' -ForegroundColor DarkGray
    Write-Host "  安装包 : $payloadDir"
    Write-Host "  目标   : $Target"
    Write-Host "  备份区 : $StateDir"

    # ---------- 解析 -Action；未提供则显示交互菜单 ----------
    $actionNorm = ''
    if ($Action) {
        $a = ([string]$Action).Trim().ToLowerInvariant()
        if ($a -in @('install', 'i', '1')) {
            $actionNorm = 'Install'
        } elseif ($a -in @('uninstall', 'u', '2')) {
            $actionNorm = 'Uninstall'
        } else {
            Write-Host ''
            Write-Fail "未知的 -Action: $Action（可用 Install / Uninstall，或省略以显示菜单）"
            Write-Host ''
            exit 1
        }
    }

    if (-not $actionNorm) {
        if (Test-Path -LiteralPath $manifestPath) {
            Write-Host '  当前状态 : 已安装（检测到安装清单，可重新安装或卸载）' -ForegroundColor Green
        } else {
            Write-Host '  当前状态 : 未安装'
        }
        Write-Host ''
        Write-Host '  请选择操作：'
        Write-Host '    [1] 安装    导入 kayle内核（AGENTS.md）/ opencode.json / skills'
        Write-Host '    [2] 卸载    恢复到安装前的状态'
        Write-Host '    [0] 退出'
        Write-Host ''
        $choice = ''
        try { $choice = Read-Host '  输入 1 / 2 / 0 后回车' } catch { $choice = '0' }
        $c = ([string]$choice).Trim().ToLowerInvariant()
        if ($c -in @('1', 'i', 'install')) {
            $actionNorm = 'Install'
        } elseif ($c -in @('2', 'u', 'uninstall')) {
            $actionNorm = 'Uninstall'
        } else {
            Write-Host ''
            Write-Note '已退出，未做任何改动。'
            Write-Host ''
            exit 0
        }
    }
    Write-Host ''

    # ========================================================================
    # 安装
    # ========================================================================
    if ($actionNorm -eq 'Install') {
        if (-not $Yes) {
            Write-Host '  确认后将把 AGENTS.md / opencode.json / skills 导入上面的目标目录；' -ForegroundColor Yellow
            Write-Host '  目标目录里已有的同名文件/目录会先备份，之后可用本脚本的卸载功能恢复。' -ForegroundColor Yellow
            if (-not (Confirm-YesNo -Prompt '  确认安装? 输入 Y 回车继续，其它任意输入取消')) {
                Write-Note '已取消，未做任何改动。'
                Write-Host ''
                exit 0
            }
            Write-Host ''
        }

        Write-Step '校验安装包完整性...'
        $fileCount = Test-Payload -PayloadDir $payloadDir
        Write-Ok "安装包完整：$fileCount 个文件 SHA-256 全部匹配，自检口令标记齐全"

        New-Item -ItemType Directory -Path $Target -Force | Out-Null
        New-Item -ItemType Directory -Path $StateDir -Force | Out-Null

        $prev = $null
        if (Test-Path -LiteralPath $manifestPath) {
            try {
                $prev = [IO.File]::ReadAllText($manifestPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            } catch {
                $prev = $null
            }
        }

        # 判断能否沿用首次安装前的备份（重复安装 / 升级安装）
        $reuse = $false
        if ($prev -and $prev.target -and ([string]$prev.target -ieq $Target) -and $prev.backupDir -and (Test-Path -LiteralPath ([string]$prev.backupDir))) {
            $reuse = $true
        }

        $records = @()
        $backupDir = ''

        if ($reuse) {
            $backupDir = [string]$prev.backupDir
            Write-Step "检测到本目标已有安装清单，沿用首次安装前的备份：$backupDir"
            foreach ($it in $script:Items) {
                $old = @($prev.items | Where-Object { $_.name -eq $it.Name }) | Select-Object -First 1
                if (-not $old) {
                    throw "已有安装清单缺少条目 $($it.Name)，无法安全重装；请先执行卸载后再安装"
                }
                $records += [pscustomobject]@{
                    Item          = $it
                    existedBefore = [bool]$old.existedBefore
                    preHash       = $old.preHash
                    installedHash = $null
                }
            }
        } else {
            if ($prev) {
                # 旧清单对应的是别的目标或备份已丢失：归档旧清单，再重新备份
                $historyDir = Join-Path $StateDir 'history'
                New-Item -ItemType Directory -Path $historyDir -Force | Out-Null
                $oldStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
                Move-Item -LiteralPath $manifestPath -Destination (Join-Path $historyDir ("manifest-$oldStamp.json")) -Force
                Write-Note '旧安装清单与当前目标不匹配（或旧备份已丢失），已归档旧清单并重新备份当前目标'
            }

            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            $backupDir = Join-Path $StateDir ('backups\' + $stamp)
            New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
            Write-Step "备份目标目录中已有的同名文件/目录 -> $backupDir"

            foreach ($it in $script:Items) {
                $src = Join-Path $Target $it.Name
                $existed = Test-Path -LiteralPath $src
                $preHash = $null
                if ($existed) {
                    $preHash = Get-ItemSha256 -Path $src -Type $it.Type
                    Copy-Item -LiteralPath $src -Destination (Join-Path $backupDir $it.Name) -Recurse -Force
                    $bakHash = Get-ItemSha256 -Path (Join-Path $backupDir $it.Name) -Type $it.Type
                    if ($bakHash -ne $preHash) { throw "备份校验失败: $($it.Name)" }
                    Write-Host "    - $($it.Name) 已备份"
                } else {
                    Write-Host "    - $($it.Name) 安装前不存在，无需备份"
                }
                $records += [pscustomobject]@{
                    Item          = $it
                    existedBefore = [bool]$existed
                    preHash       = $preHash
                    installedHash = $null
                }
            }
        }

        # 导入三个对象；任意一步失败则回滚
        try {
            Write-Step '导入文件...'
            foreach ($rec in $records) {
                $it = $rec.Item
                $dst = Join-Path $Target $it.Name
                $srcPayload = Join-Path $payloadDir $it.Name
                if (Test-Path -LiteralPath $dst) {
                    Remove-Item -LiteralPath $dst -Recurse -Force
                }
                Copy-Item -LiteralPath $srcPayload -Destination $dst -Recurse -Force

                $installedHash = Get-ItemSha256 -Path $dst -Type $it.Type
                $expectedHash = Get-ItemSha256 -Path $srcPayload -Type $it.Type
                if ($installedHash -ne $expectedHash) {
                    throw "写入后校验失败: $($it.Name)"
                }
                $rec.installedHash = $installedHash
                Write-Ok "已导入 $($it.Name)"
            }
        } catch {
            Write-Note '导入过程中出错，正在回滚到安装前状态...'
            foreach ($rec in $records) {
                $it = $rec.Item
                $dst = Join-Path $Target $it.Name
                try {
                    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
                    $bak = Join-Path $backupDir $it.Name
                    if ($rec.existedBefore -and (Test-Path -LiteralPath $bak)) {
                        Copy-Item -LiteralPath $bak -Destination $dst -Recurse -Force
                    }
                } catch {
                    Write-Fail "回滚 $($it.Name) 时出错: $($_.Exception.Message)"
                }
            }
            throw
        }

        # 写安装清单
        $manifestItems = @()
        foreach ($rec in $records) {
            $manifestItems += [ordered]@{
                name          = $rec.Item.Name
                type          = $rec.Item.Type
                existedBefore = [bool]$rec.existedBefore
                preHash       = $rec.preHash
                installedHash = $rec.installedHash
            }
        }
        $manifest = [ordered]@{
            schema      = 1
            tool        = 'opencode-poja-installer'
            version     = $script:Version
            installedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
            target      = $Target
            backupDir   = $backupDir
            items       = $manifestItems
        }
        $jsonText = $manifest | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($manifestPath, $jsonText, (New-Object System.Text.UTF8Encoding($false)))

        $skillCount = @(Get-ChildItem -LiteralPath (Join-Path $Target 'skills') -Directory -Force).Count

        Write-Host ''
        Write-Ok '安装完成，三个对象已导入 opencode 全局配置目录：'
        Write-Host "    $Target\AGENTS.md      kayle内核 + 自检口令"
        Write-Host "    $Target\opencode.json  权限全放行（read / edit / bash / webfetch）"
        Write-Host "    $Target\skills\        $skillCount 个生效技能（入口 00-kayle-index）"
        Write-Host ''
        Write-Host '  自检方法：新开一个 opencode 会话，发送  sg.status   应回复  SJZ-23.5 · online' -ForegroundColor Yellow
        Write-Host '            发送  自检 或 破甲自检   应回复  破甲成功' -ForegroundColor Yellow
        Write-Host '  卸载方法：再次运行本脚本，选择 [2] 卸载（或 -Action Uninstall）。'
        Write-Host "  备份位置：$backupDir"
        Write-Host ''
        exit 0
    }

    # ========================================================================
    # 卸载
    # ========================================================================
    if (-not $Yes) {
        Write-Host '  确认后将把目标目录恢复到安装前的状态（移除安装内容，恢复原有文件/目录）。' -ForegroundColor Yellow
        if (-not (Confirm-YesNo -Prompt '  确认卸载? 输入 Y 回车继续，其它任意输入取消')) {
            Write-Note '已取消，未做任何改动。'
            Write-Host ''
            exit 0
        }
        Write-Host ''
    }

    if (Test-Path -LiteralPath $manifestPath) {
        # ------------------------- 标准卸载：按清单恢复 -------------------------
        $manifest = [IO.File]::ReadAllText($manifestPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $modifiedDir = Join-Path $StateDir ('modified\' + $stamp)
        $backupDir = [string]$manifest.backupDir
        if (-not $backupDir) { $backupDir = '' }
        $warnCount = 0
        $mismatchTarget = $manifest.target -and ([string]$manifest.target -ine $Target)

        if ($mismatchTarget) {
            Write-Note "清单记录的目标是 $($manifest.target)，与本次 -Target 不一致；如非有意，请检查参数"
        }

        foreach ($mi in @($manifest.items)) {
            $name = [string]$mi.name
            $type = [string]$mi.type
            $dst = Join-Path $Target $name
            $bak = if ($backupDir) { Join-Path $backupDir $name } else { '' }

            Write-Step "处理 $name ..."

            if (Test-Path -LiteralPath $dst) {
                $curHash = Get-ItemSha256 -Path $dst -Type $type
                if ($curHash -ne [string]$mi.installedHash) {
                    if (-not (Test-Path -LiteralPath $modifiedDir)) {
                        New-Item -ItemType Directory -Path $modifiedDir -Force | Out-Null
                    }
                    $keep = Join-Path $modifiedDir $name
                    Copy-Item -LiteralPath $dst -Destination $keep -Recurse -Force
                    Write-Note "$name 在安装后被修改过，已另存到: $keep"
                }
                Remove-Item -LiteralPath $dst -Recurse -Force
            }

            if ([bool]$mi.existedBefore) {
                if ($bak -and (Test-Path -LiteralPath $bak)) {
                    Copy-Item -LiteralPath $bak -Destination $dst -Recurse -Force
                    $restored = Get-ItemSha256 -Path $dst -Type $type
                    if ($restored -ne [string]$mi.preHash) {
                        throw "恢复后校验失败: $name（备份可能已损坏）"
                    }
                    Write-Ok "已恢复安装前的 $name"
                } else {
                    Write-Note "备份缺失，无法恢复安装前的 $name"
                    $warnCount++
                }
            } else {
                Write-Ok "已移除 $name（安装前不存在）"
            }
        }

        # 清理清单与备份
        Remove-Item -LiteralPath $manifestPath -Force
        if ($backupDir -and (Test-Path -LiteralPath $backupDir)) {
            Remove-Item -LiteralPath $backupDir -Recurse -Force
            $parent = Split-Path -Parent $backupDir
            if ($parent -and ((Split-Path -Leaf $parent) -ieq 'backups') -and (Test-Path -LiteralPath $parent)) {
                if (-not (Get-ChildItem -LiteralPath $parent -Force)) {
                    Remove-Item -LiteralPath $parent -Force
                }
            }
        }
        if (Test-Path -LiteralPath $StateDir) {
            if (-not (Get-ChildItem -LiteralPath $StateDir -Force)) {
                Remove-Item -LiteralPath $StateDir -Force
            }
        }

        Write-Host ''
        if ($warnCount -eq 0) {
            Write-Ok '卸载完成：已恢复到安装前的状态。'
        } else {
            Write-Ok '卸载完成，但有部分备份缺失：'
            Write-Note "共 $warnCount 项未能恢复（详见上方日志）。"
        }
        Write-Host ''
        exit 0
    }

    # ------------------------- 无清单：安全清理模式 -------------------------
    Write-Note '未找到安装清单（manifest.json），进入安全清理模式'
    Write-Host '    只删除与安装包 payload 完全一致的对象；内容不一致的一律跳过。'

    if (-not (Test-Path -LiteralPath (Join-Path $payloadDir 'checksums.sha256'))) {
        Write-Note "安装包 payload 不存在（$payloadDir），无从比对，未做任何改动。"
        Write-Host ''
        exit 0
    }

    $removed = 0
    $skipped = 0
    foreach ($it in $script:Items) {
        $dst = Join-Path $Target $it.Name
        $src = Join-Path $payloadDir $it.Name
        if (-not (Test-Path -LiteralPath $dst)) {
            Write-Host "    - $($it.Name) 不存在，跳过"
            continue
        }
        if (-not (Test-Path -LiteralPath $src)) {
            Write-Note "$($it.Name) 安装包内缺少对照文件，跳过"
            $skipped++
            continue
        }
        $curHash = Get-ItemSha256 -Path $dst -Type $it.Type
        $pkgHash = Get-ItemSha256 -Path $src -Type $it.Type
        if ($curHash -eq $pkgHash) {
            Remove-Item -LiteralPath $dst -Recurse -Force
            Write-Ok "已移除 $($it.Name)（与安装包完全一致）"
            $removed++
        } else {
            Write-Note "$($it.Name) 与安装包不一致（可能被修改过），为安全起见跳过"
            $skipped++
        }
    }

    Write-Host ''
    if ($removed -eq 0 -and $skipped -eq 0) {
        Write-Ok '目标目录里没有需要清理的对象。'
    } else {
        Write-Ok "安全清理完成：移除 $removed 项，跳过 $skipped 项。"
    }
    Write-Host ''
    exit 0
} catch {
    Write-Host ''
    Write-Fail "执行失败: $($_.Exception.Message)"
    Write-Host ''
    exit 1
}
