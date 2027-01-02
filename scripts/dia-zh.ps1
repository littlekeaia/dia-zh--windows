<#
.SYNOPSIS
  dia-zh--windows: Dia (Windows) 简体中文补丁。
  本仓库不含 Dia 官方二进制/JS/HTML/用户数据；所有被修改的文件都在安装时
  从你本机已安装的官方 Dia 现场生成。

.DESCRIPTION
  两种模式:
    Official   直接把汉化写进官方 MSIX 包（需管理员；官方更新会整包覆盖，
               更新后重跑 apply 即可）。这是原作者实测的路线。
    SideBySide 复制官方包到一个目录、应用汉化、注册为并排的「Dia ZH」
               （不需管理员，独立 profile，可设为默认浏览器）。

  汉化覆盖层（安装时现场生成，不依赖预制二进制）:
    1. Chromium 语言包 Locales\zh-CN.pak / en-US.pak
       按 translations\pak-zh.json（782 条）逐资源 ID 替换未译文案后重打包。
    2. *.lproj\Localizable.strings(.utf8)
       由 translations\Localizable.strings.utf8（3440 条）生成 UTF-16 与 UTF-8 两份。
    3. XBF 字面文本等长替换（Share / Search tabs）。
    4. 聊天界面 JS 文案替换（translations\web-chat.tsv，19 条）。
    5. 可选 hook: 主界面硬编码英文靠运行时词典替换 hook（chrome_elf.dll
       代理 + translations\dia_zh.tsv，1995 条）。hook 无源码、是二进制，
       因此不随仓库分发；自备 hook 时用 -HookDll 指定，脚本负责安装与回滚。
       不提供 hook 时其余四层照常生效，但菜单/侧边栏等硬编码文案仍为英文。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action audit
  powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action apply            # Official，需管理员
  powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action apply -Mode SideBySide
  powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action status
  powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action restore          # Official，需管理员
#>
param(
    [ValidateSet('audit','apply','status','restore')]
    [string]$Action = 'audit',
    [ValidateSet('Official','SideBySide')]
    [string]$Mode = 'Official',
    [string]$TargetDir = (Join-Path $env:LOCALAPPDATA 'Dia-ZH'),
    [string]$HookDll = '',
    [string]$BackupRoot = (Join-Path $env:LOCALAPPDATA 'dia-zh--windows\backups')
)
$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path $PSScriptRoot -Parent
$TransDir = Join-Path $RepoRoot 'translations'
$TestedVersion = '1.12.1.3'
$LprojDirs = @('Base','en-GB','en-us','en','zh-CN','zh-Hans')

function Fail([string]$msg) { Write-Host "[失败] $msg" -ForegroundColor Red; exit 1 }
function Info([string]$msg) { Write-Host $msg }
function Warn([string]$msg) { Write-Host "[警告] $msg" -ForegroundColor Yellow }
function HashOf([string]$p) { (Get-FileHash $p -Algorithm SHA256).Hash }
function Test-Admin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Get-OfficialDia {
    $pkg = Get-AppxPackage -Name 'TheBrowserCompany.Dia' | Select-Object -First 1
    if (-not $pkg) { Fail '没找到官方 Dia 包（TheBrowserCompany.Dia），先从 diabrowser.com/windows 安装官方版。' }
    $pkg
}
function Assert-DiaNotRunning {
    if (Get-Process -Name 'Dia' -ErrorAction SilentlyContinue) {
        Fail 'Dia 正在运行，请完全退出（官方版和 Dia ZH 都退）后再跑。'
    }
}
function Invoke-Native([string]$Name, [scriptblock]$Cmd) {
    & $Cmd | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "$Name 失败，exit=$LASTEXITCODE" }
}

# ---------- Chromium .pak 读写（v5: u32 version, u32 encoding,
#            u16 num_resources, u16 num_aliases, 条目 u16 id + u32 offset） ----------
function Read-Pak([string]$Path) {
    $d = [IO.File]::ReadAllBytes($Path)
    $ver = [BitConverter]::ToUInt32($d, 0)
    $enc = [BitConverter]::ToUInt32($d, 4)
    $nres = [BitConverter]::ToUInt16($d, 8)
    $nalias = [BitConverter]::ToUInt16($d, 10)
    if ($ver -ne 5) { throw "不支持的 pak 版本 $ver（$Path）" }
    $entries = @()
    for ($i = 0; $i -le $nres; $i++) {
        $entries += ,@([BitConverter]::ToUInt16($d, 12 + $i * 6),
                       [BitConverter]::ToUInt32($d, 14 + $i * 6))
    }
    $aoff = 12 + ($nres + 1) * 6
    $aliases = @()
    for ($i = 0; $i -lt $nalias; $i++) {
        $aliases += ,@([BitConverter]::ToUInt16($d, $aoff + $i * 4),
                       [BitConverter]::ToUInt16($d, $aoff + $i * 4 + 2))
    }
    $res = [ordered]@{}
    for ($i = 0; $i -lt $nres; $i++) {
        $start = $entries[$i][1]; $len = $entries[$i + 1][1] - $start
        $buf = New-Object byte[] $len
        [Array]::Copy($d, $start, $buf, 0, $len)
        $res[[int]$entries[$i][0]] = $buf
    }
    @{ Version = $ver; Encoding = $enc; Resources = $res; Aliases = $aliases }
}
function Write-Pak($Pak, [string]$Path) {
    $res = $Pak.Resources
    $hdr = 12 + ($res.Count + 1) * 6 + $Pak.Aliases.Count * 4
    $ms = New-Object IO.MemoryStream
    $bw = New-Object IO.BinaryWriter($ms)
    $bw.Write([uint32]$Pak.Version); $bw.Write([uint32]$Pak.Encoding)
    $bw.Write([uint16]$res.Count);  $bw.Write([uint16]$Pak.Aliases.Count)
    $off = $hdr
    foreach ($id in $res.Keys) { $bw.Write([uint16]$id); $bw.Write([uint32]$off); $off += $res[$id].Length }
    $bw.Write([uint16]0); $bw.Write([uint32]$off)
    foreach ($a in $Pak.Aliases) { $bw.Write([uint16]$a[0]); $bw.Write([uint16]$a[1]) }
    foreach ($id in $res.Keys) { $bw.Write([byte[]]$res[$id]) }
    $bw.Flush()
    [IO.File]::WriteAllBytes($Path, $ms.ToArray())
    $bw.Dispose(); $ms.Dispose()
}
function Get-PakPatch {
    $json = Get-Content (Join-Path $TransDir 'pak-zh.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $json.resources
}
function Get-PakState([string]$PakPath) {
    # 返回 782 条补丁在当前 pak 中的状态计数
    $pak = Read-Pak $PakPath
    $zh = 0; $en = 0; $other = 0; $missing = 0
    foreach ($r in Get-PakPatch) {
        if (-not $pak.Resources.Contains([int]$r.id)) { $missing++; continue }
        $cur = [Text.Encoding]::UTF8.GetString($pak.Resources[[int]$r.id])
        if ($cur -eq $r.zh) { $zh++ } elseif ($cur -eq $r.en) { $en++ } else { $other++ }
    }
    @{ Zh = $zh; En = $en; Other = $other; Missing = $missing }
}
function Build-PatchedPak([string]$SourcePak, [string]$OutPak) {
    $pak = Read-Pak $SourcePak
    $applied = 0; $skipped = 0
    foreach ($r in Get-PakPatch) {
        $id = [int]$r.id
        if (-not $pak.Resources.Contains($id)) { $skipped++; continue }
        $cur = [Text.Encoding]::UTF8.GetString($pak.Resources[$id])
        if ($cur -eq $r.en -or $cur -eq $r.zh) {
            $pak.Resources[$id] = [Text.Encoding]::UTF8.GetBytes($r.zh); $applied++
        } else { $skipped++ }   # 新版文案已变，不盲替
    }
    Write-Pak $pak $OutPak
    @{ Applied = $applied; Skipped = $skipped }
}

# ---------- 各覆盖层生成 ----------
function Build-Lproj([string]$StageRoot) {
    $body = [IO.File]::ReadAllText((Join-Path $TransDir 'Localizable.strings.utf8'),
                                   [Text.Encoding]::UTF8)
    $utf16 = [Text.Encoding]::Unicode.GetBytes("/* Dia ZH */`n" + $body)
    $bom = [byte[]](0xFF, 0xFE)
    foreach ($d in $LprojDirs) {
        $dir = Join-Path $StageRoot "$d.lproj"
        New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $dir 'Localizable.strings'), $bom + $utf16)
        [IO.File]::WriteAllText((Join-Path $dir 'Localizable.strings.utf8'), $body,
                               (New-Object Text.UTF8Encoding($false)))
    }
}
function Patch-Xbf([string]$Root) {
    $map = @{ 'Share' = '分享'; 'Search tabs' = '搜索标签页' }
    foreach ($k in @($map.Keys)) { $map[$k] = $map[$k].PadRight($k.Length) }
    foreach ($rel in @('NavigationBar\NavigationBar.xbf',
                       'TabListMenu\TabOverflowMenuWinView.xbf')) {
        $p = Join-Path $Root $rel
        if (-not (Test-Path $p)) { Warn "XBF 不存在，跳过: $rel"; continue }
        $bytes = [IO.File]::ReadAllBytes($p)
        foreach ($k in $map.Keys) {
            # 只动长度前缀的显示字符串（\0<len>\0<文本>\0），不碰元素名里的同名词
            $needle = [Text.Encoding]::Unicode.GetBytes([char]0 + [char]$k.Length + [char]0 + $k + [char]0)
            $repl   = [Text.Encoding]::Unicode.GetBytes([char]0 + [char]$k.Length + [char]0 + $map[$k] + [char]0)
            for ($i = 0; $i -le $bytes.Length - $needle.Length; $i++) {
                $hit = $true
                for ($j = 0; $j -lt $needle.Length; $j++) {
                    if ($bytes[$i + $j] -ne $needle[$j]) { $hit = $false; break }
                }
                if ($hit) { [Array]::Copy($repl, 0, $bytes, $i, $repl.Length); $i += $needle.Length - 1 }
            }
        }
        [IO.File]::WriteAllBytes($p, $bytes)
    }
}
function Patch-WebChat([string]$Root) {
    $nodes = Join-Path $Root 'web-chat-resources\dist\app\immutable\nodes'
    if (-not (Test-Path $nodes)) { Warn 'web-chat 目录不存在，跳过聊天界面汉化'; return 0 }
    $pairs = Get-Content (Join-Path $TransDir 'web-chat.tsv') -Encoding UTF8 |
        Where-Object { $_ -match "`t" } | ForEach-Object { ,($_ -split "`t", 2) }
    $patched = 0
    foreach ($f in Get-ChildItem $nodes -Filter '*.js' -File) {
        $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        $orig = $text
        foreach ($p in $pairs) { $text = $text.Replace($p[0], $p[1]) }
        if ($text -ne $orig) {
            [IO.File]::WriteAllText($f.FullName, $text, (New-Object Text.UTF8Encoding($false)))
            $patched++
        }
    }
    if ($patched -eq 0) { Warn '没找到含反馈按钮文案的聊天 JS，新版结构可能已变' }
    $patched
}
function Get-RelativeFiles([string]$Root) {
    # 本补丁会写入/修改的目标相对路径清单（用于备份与回滚）
    $list = @('Locales\en-US.pak', 'Locales\zh-CN.pak',
              'NavigationBar\NavigationBar.xbf',
              'TabListMenu\TabOverflowMenuWinView.xbf',
              'chrome_elf.dll', 'chrome_elf_orig.dll', 'dia_zh.tsv')
    foreach ($d in $LprojDirs) {
        $list += "$d.lproj\Localizable.strings"
        $list += "$d.lproj\Localizable.strings.utf8"
    }
    $nodes = Join-Path $Root 'web-chat-resources\dist\app\immutable\nodes'
    if (Test-Path $nodes) {
        foreach ($f in Get-ChildItem $nodes -Filter '*.js' -File) {
            $list += "web-chat-resources\dist\app\immutable\nodes\$($f.Name)"
        }
    }
    $list
}
function Apply-Layers([string]$Root, [string]$SourcePak) {
    # 在 $Root（官方包目录或暂存副本）上就地应用全部覆盖层
    $tmpPak = Join-Path $env:TEMP "dia-zh-patched-$([Guid]::NewGuid().ToString('N')).pak"
    try {
        $r = Build-PatchedPak $SourcePak $tmpPak
        Info "语言包: 应用 $($r.Applied) 条，跳过 $($r.Skipped) 条（新版文案已变或资源缺失）"
        Copy-Item $tmpPak (Join-Path $Root 'Locales\zh-CN.pak') -Force
        Copy-Item $tmpPak (Join-Path $Root 'Locales\en-US.pak') -Force
    } finally { Remove-Item $tmpPak -Force -ErrorAction SilentlyContinue }
    Build-Lproj $Root
    Patch-Xbf $Root
    $n = Patch-WebChat $Root
    Info "聊天界面 JS: 已处理 $n 个文件"
    if ($HookDll) {
        if (-not (Test-Path $HookDll)) { Fail "指定的 hook 不存在: $HookDll" }
        $elf = Join-Path $Root 'chrome_elf.dll'
        $orig = Join-Path $Root 'chrome_elf_orig.dll'
        if (-not (Test-Path $orig)) { Copy-Item $elf $orig -Force }
        Copy-Item $HookDll $elf -Force
        Copy-Item (Join-Path $TransDir 'dia_zh.tsv') (Join-Path $Root 'dia_zh.tsv') -Force
        Info 'hook 已安装（原 chrome_elf.dll 留作 chrome_elf_orig.dll）'
    } elseif (Test-Path (Join-Path $Root 'dia_zh.tsv')) {
        # 之前已装过 hook：即使这次没给 -HookDll，也要把词典更新到仓库版，
        # 否则新补的翻译不会生效，输出还会误报成「菜单仍为英文」。
        Copy-Item (Join-Path $TransDir 'dia_zh.tsv') (Join-Path $Root 'dia_zh.tsv') -Force
        Info '未提供 -HookDll，但检测到已安装的 hook: 已把 dia_zh.tsv 更新到仓库版词典'
    } else {
        Info '未提供 -HookDll: 跳过主界面硬编码词典层（菜单/侧边栏等仍为英文，见 README）'
    }
}

# ---------- audit / status ----------
function Show-Audit {
    $pkg = Get-OfficialDia
    $loc = $pkg.InstallLocation
    Info "官方包: $($pkg.Name) $($pkg.Version) @ $loc"
    if ("$($pkg.Version)" -ne $TestedVersion) {
        Warn "官方版本与实测版本 $TestedVersion 不同，补丁按文案逐条匹配、匹配不上自动跳过，应用后请点验。"
    }
    $dict = (Get-Content (Join-Path $TransDir 'dia_zh.tsv') -Encoding UTF8).Count
    $locLines = (Get-Content (Join-Path $TransDir 'Localizable.strings.utf8') -Encoding UTF8).Count
    Info "仓库翻译: 词典 $dict 条 / Localizable $locLines 条 / pak 补丁 $((Get-PakPatch).Count) 条"
    $sums = Join-Path $RepoRoot 'SHA256SUMS.txt'
    if (Test-Path $sums) {
        $bad = 0
        foreach ($line in Get-Content $sums) {
            if ($line -match '^([0-9a-f]{64})  (.+)$') {
                $p = Join-Path $RepoRoot ($Matches[2] -replace '/', '\')
                if (-not (Test-Path $p) -or (HashOf $p).ToLower() -ne $Matches[1]) { $bad++; Warn "哈希不符: $($Matches[2])" }
            }
        }
        Info "仓库文件哈希校验: $(if ($bad -eq 0) { '全部一致' } else { "$bad 个不符" })"
    }
    Show-Status $pkg
}
function Show-Status($pkg) {
    if (-not $pkg) { $pkg = Get-OfficialDia }
    $loc = $pkg.InstallLocation
    $st = Get-PakState (Join-Path $loc 'Locales\zh-CN.pak')
    Info "官方包语言包: 已汉化 $($st.Zh)/782，未汉化 $($st.En)，文案已变 $($st.Other)，资源缺失 $($st.Missing)"
    Info "官方包 lproj: $(if (Test-Path (Join-Path $loc 'zh-Hans.lproj\Localizable.strings')) { '已安装' } else { '未安装' })"
    Info "官方包 hook 词典: $(if (Test-Path (Join-Path $loc 'dia_zh.tsv')) { '已安装' } else { '未安装' })"
    $zh = Get-AppxPackage -Name 'TheBrowserCompany.Dia.ZHTest' | Select-Object -First 1
    Info "Dia ZH（并排版）: $(if ($zh) { "$($zh.Version) @ $($zh.InstallLocation)" } else { '未注册' })"
    if (Test-Path $BackupRoot) {
        $last = Get-ChildItem $BackupRoot -Directory | Sort-Object Name | Select-Object -Last 1
        if ($last) { Info "最近备份: $($last.FullName)" }
    }
}

# ---------- Official 模式 ----------
function Invoke-OfficialApply {
    if (-not (Test-Admin)) { Fail 'Official 模式需管理员 PowerShell（右键 -> 以管理员身份运行）。不想提权可用 -Mode SideBySide。' }
    Assert-DiaNotRunning
    $pkg = Get-OfficialDia
    $loc = $pkg.InstallLocation
    Info "官方包: $($pkg.Name) $($pkg.Version) @ $loc"
    if ("$($pkg.Version)" -ne $TestedVersion) { Warn "版本与实测 $TestedVersion 不同，应用后请点验，异常用 restore 回滚。" }

    # 备份: 复用同版本最早的真原版备份，避免把已汉化文件当原版备份
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = $null
    if (Test-Path $BackupRoot) {
        foreach ($d in Get-ChildItem $BackupRoot -Directory -Filter 'official-*' | Sort-Object Name) {
            $vf = Join-Path $d.FullName 'version.txt'
            if ((Test-Path $vf) -and ((Get-Content $vf -Raw).Trim() -eq "$($pkg.Version)") -and
                (Test-Path (Join-Path $d.FullName 'acl.txt'))) { $backup = $d.FullName; break }
        }
    }
    if ($backup) {
        Info "复用同版本真原版备份: $backup"
    } else {
        if (Test-Path (Join-Path $loc 'dia_zh.tsv')) {
            Warn '当前包似乎已汉化且没找到同版本真原版备份，本次备份可能包含已汉化文件，restore 将回到当前状态。'
        }
        $backup = Join-Path $BackupRoot "official-$stamp"
        New-Item -ItemType Directory -Force $backup | Out-Null
        icacls $loc /save (Join-Path $backup 'acl.txt') /t /c | Out-Null
        foreach ($rel in Get-RelativeFiles $loc) {
            $src = Join-Path $loc $rel
            if (Test-Path $src) {
                $dst = Join-Path $backup $rel
                New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
                Copy-Item $src $dst -Force
            }
        }
        "$($pkg.Version)" | Out-File (Join-Path $backup 'version.txt') -Encoding ascii
        Info "备份: $backup"
    }
    "$stamp backup=$backup" | Out-File (Join-Path $BackupRoot 'last-backup.txt') -Encoding ascii

    $sourcePak = Join-Path $backup 'Locales\zh-CN.pak'
    if (-not (Test-Path $sourcePak)) { $sourcePak = Join-Path $loc 'Locales\zh-CN.pak' }
    try {
        Invoke-Native 'takeown' { takeown /f $loc /r /d y }
        Invoke-Native 'icacls grant' { icacls $loc /grant 'Administrators:(OI)(CI)F' /t /c }
        foreach ($rel in Get-RelativeFiles $loc) {
            New-Item -ItemType Directory -Force (Split-Path (Join-Path $loc $rel)) | Out-Null
        }
        Invoke-Native 'icacls re-grant' { icacls $loc /grant 'Administrators:(OI)(CI)F' /t /c }
        Apply-Layers $loc $sourcePak
        $st = Get-PakState (Join-Path $loc 'Locales\zh-CN.pak')
        Info "校验: 语言包已汉化 $($st.Zh)/782"
        if ($st.Zh -eq 0) { throw '语言包一条都没应用上，已中止' }
    } catch {
        Warn "应用失败: $_，正在从备份恢复..."
        Restore-FromBackup $loc $backup
        throw
    } finally {
        icacls (Split-Path $loc) /restore (Join-Path $backup 'acl.txt') /c | Out-Null
        icacls $loc /setowner 'NT AUTHORITY\SYSTEM' /t /c | Out-Null
        Info 'ACL/所有者已恢复。'
    }
    Info '完成。打开官方 Dia 点验：设置页中文、聊天反馈按钮、右上角按钮可点、页面翻译正常。'
    Info '官方更新后汉化会被整包覆盖，重跑本命令即可。'
}
function Restore-FromBackup([string]$Loc, [string]$Backup) {
    Get-ChildItem $Backup -Recurse -File |
        Where-Object { $_.Name -notin @('acl.txt','version.txt') } | ForEach-Object {
            $rel = $_.FullName.Substring($Backup.Length + 1)
            $dst = Join-Path $Loc $rel
            New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
            Copy-Item $_.FullName $dst -Force
        }
    # 备份里本来就有 hook 文件时（备份取自已汉化的包）不能删：
    # 只剩 hook 的 chrome_elf.dll、没有 orig 和词典，Dia 很可能打不开。
    foreach ($rel in @('dia_zh.tsv', 'chrome_elf_orig.dll')) {
        if (-not (Test-Path (Join-Path $Backup $rel))) {
            Remove-Item (Join-Path $Loc $rel) -Force -ErrorAction SilentlyContinue
        }
    }
    foreach ($d in $LprojDirs) {
        if (-not (Test-Path (Join-Path $Backup "$d.lproj"))) {
            Remove-Item (Join-Path $Loc "$d.lproj") -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
function Invoke-OfficialRestore {
    if (-not (Test-Admin)) { Fail 'restore 需管理员 PowerShell。' }
    Assert-DiaNotRunning
    $pkg = Get-OfficialDia
    $loc = $pkg.InstallLocation
    $pointer = Join-Path $BackupRoot 'last-backup.txt'
    if (-not (Test-Path $pointer)) { Fail "没找到备份记录 $pointer，无法回滚（可重装官方 Dia 恢复原包，用户数据单独保留）。" }
    $backup = ((Get-Content $pointer -Tail 1) -split 'backup=')[1]
    if (-not (Test-Path $backup)) { Fail "备份目录不存在: $backup" }
    $vf = Join-Path $backup 'version.txt'
    if (Test-Path $vf) {
        $backupVersion = (Get-Content $vf -Raw).Trim()
        if ($backupVersion -ne "$($pkg.Version)") {
            Fail "备份是旧版本 $backupVersion，当前官方包是 $($pkg.Version)，不能把旧版文件恢复进新版包（版本错配可能打不开）。官方更新已整包覆盖汉化、无需回滚；想继续汉化新版，完全退出 Dia 后重跑 apply。"
        }
    } else {
        Warn '备份里没有 version.txt，无法核对版本，继续恢复。'
    }
    Info "从备份恢复: $backup"
    try {
        Invoke-Native 'takeown' { takeown /f $loc /r /d y }
        Invoke-Native 'icacls grant' { icacls $loc /grant 'Administrators:(OI)(CI)F' /t /c }
        Restore-FromBackup $loc $backup
    } finally {
        icacls (Split-Path $loc) /restore (Join-Path $backup 'acl.txt') /c | Out-Null
        icacls $loc /setowner 'NT AUTHORITY\SYSTEM' /t /c | Out-Null
        Info 'ACL/所有者已恢复。'
    }
    Info '回滚完成。'
}

# ---------- SideBySide 模式 ----------
function Invoke-SideBySideApply {
    $pkg = Get-OfficialDia
    $offDir = $pkg.InstallLocation
    Info "官方包: $($pkg.Name) $($pkg.Version) @ $offDir"
    if ("$($pkg.Version)" -ne $TestedVersion) { Warn "版本与实测 $TestedVersion 不同，生成后请点验。" }
    $running = Get-Process -Name 'Dia' -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -like "$TargetDir*" }
    if ($running) { Fail 'Dia ZH 正在运行，请完全退出后再跑。' }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $stage = "$TargetDir.new-$stamp"
    Info "复制官方包 -> $stage"
    robocopy $offDir $stage /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { Fail "robocopy 失败，exit=$LASTEXITCODE" }
    try {
        Apply-Layers $stage (Join-Path $stage 'Locales\zh-CN.pak')
        # 清单变换: 独立身份 Dia ZH；协议/文件关联/执行别名改名保留（可设默认浏览器）
        $manifestPath = Join-Path $stage 'AppxManifest.xml'
        Copy-Item $manifestPath (Join-Path $stage 'AppxManifest.xml.official.bak') -Force
        [xml]$xml = Get-Content $manifestPath -Encoding UTF8
        $xml.Package.Identity.Name = 'TheBrowserCompany.Dia.ZHTest'
        $v = [version]$xml.Package.Identity.Version
        $zhVersion = '{0}.{1}.{2}.{3}' -f $v.Major, $v.Minor, $v.Build, ($v.Revision + 1)
        $xml.Package.Identity.Version = $zhVersion
        $xml.Package.Properties.DisplayName = 'Dia ZH'
        foreach ($ve in $xml.SelectNodes('//*[local-name()="VisualElements"]')) {
            $ve.SetAttribute('DisplayName', 'Dia ZH'); $ve.SetAttribute('Description', 'Dia ZH')
        }
        foreach ($st in $xml.SelectNodes('//*[local-name()="StartupTask"]')) {
            $st.SetAttribute('TaskId', 'DiaZHStartupTask'); $st.SetAttribute('DisplayName', 'Dia ZH')
        }
        foreach ($ea in $xml.SelectNodes('//*[local-name()="ExecutionAlias"]')) { $ea.SetAttribute('Alias', 'DiaZH.exe') }
        foreach ($pr in $xml.SelectNodes('//*[local-name()="Protocol"]')) {
            foreach ($dn in $pr.SelectNodes('./*[local-name()="DisplayName"]')) { $dn.InnerText = 'Dia ZH' }
        }
        foreach ($fta in $xml.SelectNodes('//*[local-name()="FileTypeAssociation"]')) {
            $fta.SetAttribute('Name', 'diazh' + $fta.GetAttribute('Name'))
        }
        $xml.Save($manifestPath)
        $st2 = Get-PakState (Join-Path $stage 'Locales\zh-CN.pak')
        Info "校验: 语言包已汉化 $($st2.Zh)/782，清单版本 $zhVersion"
        if ($st2.Zh -eq 0) { throw '语言包一条都没应用上，已中止' }
    } catch {
        Warn "生成失败: $_，暂存目录保留在 $stage，现有 Dia ZH 未动。"
        exit 1
    }
    $backupDir = "$TargetDir.bak-$stamp"
    if (Test-Path $TargetDir) { Rename-Item $TargetDir $backupDir; Info "旧版备份: $backupDir" }
    try {
        Rename-Item $stage $TargetDir
        Add-AppxPackage -Register (Join-Path $TargetDir 'AppxManifest.xml') -ForceApplicationShutdown
        $zh = Get-AppxPackage -Name 'TheBrowserCompany.Dia.ZHTest' | Select-Object -First 1
        Info "已注册: $($zh.Name) $($zh.Version) Status=$($zh.Status)"
        if ($zh.Status -ne 'Ok') { throw "包状态异常: $($zh.Status)" }
    } catch {
        Warn "注册失败: $_，正在回滚..."
        if (Test-Path $TargetDir) { Rename-Item $TargetDir "$TargetDir.failed-$stamp" }
        if (Test-Path $backupDir) {
            Rename-Item $backupDir $TargetDir
            Add-AppxPackage -Register (Join-Path $TargetDir 'AppxManifest.xml') -ForceApplicationShutdown
            Info '已回滚到旧版并重新注册。'
        }
        exit 1
    }
    Info '完成。从开始菜单打开「Dia ZH」点验。不要从 Windows 设置卸载 Dia ZH（会连 profile 一起删）。'
}
function Invoke-SideBySideRestore {
    $backups = Get-ChildItem (Split-Path $TargetDir) -Directory `
        -Filter "$(Split-Path $TargetDir -Leaf).bak-*" -ErrorAction SilentlyContinue |
        Sort-Object Name
    if (-not $backups) { Fail "没找到 Dia ZH 旧版备份（$TargetDir.bak-*）。" }
    $last = $backups | Select-Object -Last 1
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    if (Test-Path $TargetDir) { Rename-Item $TargetDir "$TargetDir.failed-$stamp" }
    Rename-Item $last.FullName $TargetDir
    Add-AppxPackage -Register (Join-Path $TargetDir 'AppxManifest.xml') -ForceApplicationShutdown
    Info "已恢复 Dia ZH 旧版: $($last.Name)"
}

switch ($Action) {
    'audit'   { Show-Audit }
    'status'  { Show-Status $null }
    'apply'   { if ($Mode -eq 'Official') { Invoke-OfficialApply } else { Invoke-SideBySideApply } }
    'restore' { if ($Mode -eq 'Official') { Invoke-OfficialRestore } else { Invoke-SideBySideRestore } }
}
