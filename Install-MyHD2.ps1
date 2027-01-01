<#
.SYNOPSIS
    MyHD2 三端自动安装、专用 MySQL 数据库初始化、源码构建、更新、校验与回退脚本（Windows PowerShell 5.1+）。
.EXAMPLE
    .\Install-MyHD2.ps1 -Mode server -TargetDir C:\MyHD2-Server -DbMode auto -AcceptEula -NoPrompt
    .\Install-MyHD2.ps1 -Mode client -TargetDir C:\MyHD2-Client -LocalDepsDir D:\my-deps -NoPrompt
    .\Install-MyHD2.ps1 -Mode bedrock
#>
# MYHD2_INSTALLER_REV: 20270101-r1
[CmdletBinding()]
param(
    [ValidateSet('', 'server', 'client', 'bedrock')]
    [string]$Mode = '',
    [ValidateSet('install', 'update', 'verify', 'rollback')]
    [string]$Action = 'install',
    [ValidateSet('', 'existing', 'auto')]
    [string]$ClientMode = '',
    [switch]$InstallNeoForge,
    [string]$TargetDir = '',
    [string]$ReleaseVersion = 'v0.1.0-rc1',
    [string]$ManifestPath = '',
    [ValidateSet('all', 'proxy', 'destroyer', 'worker')]
    [string]$ServerNodes = 'all',
    [switch]$EnableBedrock,
    [switch]$BuildFromSource,
    [switch]$OfflineGradle,
    [string]$LocalDepsDir = '',
    [string]$GunpackPath = '',
    [string]$GitOwner = 'Littleduan01',
    [string]$JavaHome = '',
    [switch]$UseProxy,
    [int]$HttpProxyPort = 0,
    [int]$ProxyPort = 25565,
    [int]$DestroyerPort = 25566,
    [int]$WorkerPort = 25567,
    [int]$ControlProxyPort = 25600,
    [int]$ControlGamePort = 25601,
    [ValidateSet('', 'auto', 'existing', 'none')]
    [string]$DbMode = '',
    [string]$DbHost = '127.0.0.1',
    [int]$DbPort = 33307,
    [string]$DbName = 'myhd2',
    [string]$DbUser = 'myhd2',
    [string]$DbPassword = '',
    [string]$MysqlBaseDir = '',
    [switch]$OnlineMode,
    [switch]$AcceptEula,
    [switch]$DryRun,
    [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Proto = 'https:' + '//'
$LocalHttp = 'http:' + '//127.0.0.1'
$HostGitHub = 'github.com'
$HostGhApi = 'api.github.com'
$HostGhRaw = 'raw.githubusercontent.com'
$HostModrinth = 'api.modrinth.com'
$HostPaper = 'fill.papermc.io'
$HostGeyser = 'download.geysermc.org'
$HostNeoForge = 'maven.neoforged.net'
$HostCurseForge = 'www.curseforge.com'
$HostMysqlCdn = 'cdn.mysql.com'
$MysqlVersion = '8.0.42'
$MysqlArchiveName = "mysql-$MysqlVersion-winx64.zip"
$NeoForgeVersion = '21.1.249'
$SharedCacheRoot = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'MyHD2\cache' } else { Join-Path $env:TEMP 'MyHD2-cache' }
$SharedDepsCache = Join-Path $SharedCacheRoot 'deps'
$SharedBuiltCache = Join-Path $SharedCacheRoot "built\$ReleaseVersion"
$script:SessionDepsDirs = @()
$script:SessionBuiltDirs = @()
$script:ProxyUri = $null
$script:ActiveProxyPort = 0

function Write-Info([string]$msg) { Write-Host "[MyHD2] $msg" -ForegroundColor Cyan }
function Write-Warn([string]$msg) { Write-Host "[MyHD2][WARN] $msg" -ForegroundColor Yellow }
function Write-Ok([string]$msg)   { Write-Host "[MyHD2][OK] $msg" -ForegroundColor Green }
function Write-Err([string]$msg)  { Write-Host "[MyHD2][ERROR] $msg" -ForegroundColor Red }

function Show-Credits {
    Write-Host ""
    Write-Host "=== 创作者与许可 (MyHD2 Credits) ===" -ForegroundColor Magenta
    Write-Host "  星图辉光: create-xiaoyu (MIT)"
    Write-Host "  粒子效果: Superkat32 / ENC_Euphony (MIT)"
    Write-Host "  GeckoMesh 网格渲染: Bay4lly (MIT)"
    Write-Host "  增援图标: Dogo314"
    Write-Host "  绝地潜兵枪包: zeta2002 / Alumite / Rhodes_koei / RABasya (CC BY-NC-ND 4.0，CurseForge 自行下载)"
    Write-Host "  战备球与原创配乐音效: MyHD2 项目自制"
    Write-Host "====================================" -ForegroundColor Magenta
    Write-Host ""
}

function Assert-InsideDir([string]$BaseDir, [string]$CandidatePath) {
    $fullBase = [IO.Path]::GetFullPath($BaseDir).TrimEnd('\') + '\'
    $fullCand = [IO.Path]::GetFullPath($CandidatePath)
    if (-not $fullCand.StartsWith($fullBase, [StringComparison]::OrdinalIgnoreCase)) {
        throw "拒绝越界路径写入: $CandidatePath 不在 $BaseDir 内"
    }
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-IsValidZipFile([string]$Path) {
    if (-not (Test-Path $Path -PathType Leaf)) { return $false }
    $len = (Get-Item $Path).Length
    if ($len -lt 22) { return $false }
    $fs = $null
    try {
        $fs = [IO.File]::OpenRead($Path)
        $sig = New-Object byte[] 2
        $n = $fs.Read($sig, 0, 2)
        return ($n -eq 2 -and $sig[0] -eq 0x50 -and $sig[1] -eq 0x4B)
    } catch {
        return $false
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

function New-RandomSecret([int]$Length = 24) {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $Length; $i++) {
        [void]$sb.Append($chars[$bytes[$i] % $chars.Length])
    }
    return $sb.ToString()
}

function Write-Utf8NoBom([string]$Path, [string]$Content, [switch]$CrLf) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $norm = $Content -replace "`r`n", "`n"
    if ($CrLf) { $norm = $norm -replace "`n", "`r`n" }
    $enc = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $norm, $enc)
}

# Sable 的 UDP 通道会向「玩家连接的地址:端口」发 UDP 认证；经 Velocity 代理 + 仅转发 TCP 的 NAT 时
# 该 UDP 端口没人监听，客户端报 PortUnreachableException，驱逐舰等子层移动会一顿一顿。
# 默认关闭 UDP 通道、让 Sable 走 TCP 回退（子层移动延迟略高但不卡）。
$script:SableCommonTomlDefault = @'
#Whether sub-levels can split when parts are separated
sub_level_splitting = true
#Sub-level splitting heatmap steps that take place per tick
# Default: 200
# Range: > 1
sub_level_splitting_heatmap_steps = 200
#The distance to network sub-levels to players at
# Default: 320.0
# Range: 1.0 ~ 1.7976931348623157E308
sub_level_tracking_range = 320.0
#Keeps sub-levels with intersecting players from unloading at all
sub_levels_with_players_cannot_unload = true
#The minimum y coordinate sub-levels can exist at
# Default: -10000.0
# Range: -Infinity ~ Infinity
sub_level_remove_min = -10000.0
#The maximum y coordinate sub-levels can exist at
# Default: 100000.0
# Range: -Infinity ~ Infinity
sub_level_remove_max = 100000.0
#The fraction of velocity that is retained when a sub-level is loaded in. A value of 0.0 will indicate that no velocity should be carried over, while a value of 1.0 would carry over 100% of velocity on load.
# Default: 0.9
# Range: 0.0 ~ 1.0
sub_level_velocity_retained_on_load = 0.9
#The strength multiplier applied to sub-level punching impulses
# Default: 2.1
# Range: 0.0 ~ Infinity
sub_level_punch_strength_multiplier = 2.1
#The strength multiplier applied to the vertical component of downward sub-level punching impulses (to prevent jumping by punching the ground while standing on something light)
# Default: 0.175
# Range: 0.0 ~ Infinity
sub_level_punch_downward_strength_multiplier = 0.175
#The cooldown in ticks between sub-level punches
# Default: 3
# Range: > 0
sub_level_punch_cooldown_ticks = 3
#If the entire Sable UDP Networking pipeline should be disabled. This can improve compatibility with certain mods like Replay mod and certain networking setups, but will have worse performance and latency for networking sub-levels.
disable_udp_pipeline = true
#If Sable should attempt to authenticate with clients and send them sub-level movement data over UDP
attempt_udp_networking = false
#If Sable should log when saving sub-levels for a dimension.
sub_level_saving_log_message = true
#If Sable should use verbose logging for its serialization system and the holding chunk-map. Not recommended- for debugging purposes only.
verbose_serialization_logging = false
'@
function Set-SableUdpDisabled([string]$ConfigPath) {
    if (-not (Test-Path $ConfigPath)) {
        Write-Utf8NoBom $ConfigPath $script:SableCommonTomlDefault
        return
    }
    $txt = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    if ($null -eq $txt) { $txt = '' }
    if ($txt -match '(?m)^disable_udp_pipeline\s*=') {
        $txt = [regex]::Replace($txt, '(?m)^disable_udp_pipeline\s*=.*$', 'disable_udp_pipeline = true')
    } else {
        $txt = $txt.TrimEnd() + "`ndisable_udp_pipeline = true"
    }
    if ($txt -match '(?m)^attempt_udp_networking\s*=') {
        $txt = [regex]::Replace($txt, '(?m)^attempt_udp_networking\s*=.*$', 'attempt_udp_networking = false')
    } else {
        $txt = $txt.TrimEnd() + "`nattempt_udp_networking = false"
    }
    Write-Utf8NoBom $ConfigPath ($txt + "`n")
}

function Write-AnsiFile([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $norm = ($Content -replace "`r`n", "`n") -replace "`n", "`r`n"
    [IO.File]::WriteAllText($Path, $norm, [System.Text.Encoding]::Default)
}

function Set-ActiveProxy([int]$Port) {
    if ($Port -le 0 -or $Port -gt 65535) { throw "无效的代理端口号: $Port（需在 1-65535 之间）" }
    $script:ActiveProxyPort = $Port
    $script:ProxyUri = "${LocalHttp}:$Port"
    $env:HTTP_PROXY = $script:ProxyUri
    $env:HTTPS_PROXY = $script:ProxyUri
    $env:http_proxy = $script:ProxyUri
    $env:https_proxy = $script:ProxyUri
    Write-Info "已启用本地代理: $($script:ProxyUri)"
}

function Invoke-JsonGet([string]$Url, [int]$MaxRetries = 3) {
    $headers = @{ 'User-Agent' = 'MyHD2-Installer/0.1' }
    $lastErr = $null
    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        try {
            $params = @{ Uri = $Url; Headers = $headers; TimeoutSec = 30 }
            if ($script:ProxyUri) { $params['Proxy'] = $script:ProxyUri }
            return Invoke-RestMethod @params
        } catch {
            $lastErr = $_
            if ($attempt -lt $MaxRetries) {
                $waitSec = $attempt * 2
                Write-Warn "接口请求失败（第 $attempt/$MaxRetries 次），${waitSec}s 后重试: $($_.Exception.Message)"
                Start-Sleep -Seconds $waitSec
            }
        }
    }
    throw $lastErr
}

function Download-ToStaging(
    [string]$Url,
    [string]$DestFile,
    [string]$ExpectedSha256 = '',
    [switch]$ExpectZip,
    [int]$MaxRetries = 3,
    [int]$TimeoutSec = 600
) {
    $dir = Split-Path -Parent $DestFile
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $leaf = Split-Path -Leaf $DestFile
    $partFile = "$DestFile.part"
    $headers = @{ 'User-Agent' = 'MyHD2-Installer/0.1' }
    $lastErr = $null

    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        if (Test-Path $partFile) { Remove-Item -Path $partFile -Force -ErrorAction SilentlyContinue }
        if ($attempt -eq 1) {
            Write-Info "下载: $leaf"
        } else {
            Write-Info "重新下载 ($attempt/$MaxRetries): $leaf"
        }
        try {
            $params = @{ Uri = $Url; OutFile = $partFile; Headers = $headers; UseBasicParsing = $true; TimeoutSec = $TimeoutSec }
            if ($script:ProxyUri) { $params['Proxy'] = $script:ProxyUri }
            Invoke-WebRequest @params

            if (-not (Test-Path $partFile) -or (Get-Item $partFile).Length -le 0) {
                throw "下载结果为空文件: $leaf"
            }
            if ($ExpectZip -and -not (Test-IsValidZipFile $partFile)) {
                throw "下载文件不是有效的 ZIP/JAR 归档（可能被拦截或未下完）: $leaf"
            }
            if ($ExpectedSha256) {
                $actual = Get-Sha256 $partFile
                if ($actual -ne $ExpectedSha256.ToLowerInvariant()) {
                    throw "SHA-256 校验失败: $leaf (期望 $ExpectedSha256, 实际 $actual)"
                }
            }
            if (Test-Path $DestFile) { Remove-Item -Path $DestFile -Force -ErrorAction SilentlyContinue }
            Move-Item -Path $partFile -Destination $DestFile -Force
            $mb = [Math]::Round(((Get-Item $DestFile).Length / 1MB), 2)
            Write-Ok "已就绪: $leaf ($mb MB)"
            return
        } catch {
            $lastErr = $_
            if (Test-Path $partFile) { Remove-Item -Path $partFile -Force -ErrorAction SilentlyContinue }
            if ($attempt -lt $MaxRetries) {
                $waitSec = $attempt * 3
                Write-Warn "下载失败 [$leaf]（第 $attempt/$MaxRetries 次）: $($_.Exception.Message) —— ${waitSec}s 后重试..."
                Start-Sleep -Seconds $waitSec
            }
        }
    }
    throw "下载失败（已重试 $MaxRetries 次）[$leaf]: $($lastErr.Exception.Message)"
}

function Test-ValidCachedArtifact([string]$Path, [string]$ExpectedSha256 = '', [switch]$ExpectZip) {
    if (-not (Test-Path $Path -PathType Leaf)) { return $false }
    if ((Get-Item $Path).Length -le 0) { return $false }
    if ($ExpectZip -and -not (Test-IsValidZipFile $Path)) { return $false }
    if ($ExpectedSha256) {
        $curHash = Get-Sha256 $Path
        if ($curHash -ne $ExpectedSha256.ToLowerInvariant()) { return $false }
    }
    return $true
}

function Save-ToSharedCache([string]$SrcFile, [string]$CacheDir, [string]$FileName) {
    if (-not $CacheDir -or -not (Test-Path $SrcFile -PathType Leaf)) { return }
    try {
        if (-not (Test-Path $CacheDir)) { New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null }
        $cacheDst = Join-Path $CacheDir $FileName
        if ([IO.Path]::GetFullPath($SrcFile) -ieq [IO.Path]::GetFullPath($cacheDst)) { return }
        $cachePart = "$cacheDst.part"
        Copy-Item -Path $SrcFile -Destination $cachePart -Force
        if (Test-Path $cacheDst) { Remove-Item -Path $cacheDst -Force -ErrorAction SilentlyContinue }
        Move-Item -Path $cachePart -Destination $cacheDst -Force
    } catch {
        # 共享缓存尽力而为；缓存目录被占用时不让安装失败
    }
}

function Try-ReuseFromCache(
    [string]$FileName,
    [string]$DestFile,
    [string[]]$CandidateDirs,
    [string]$ExpectedSha256 = '',
    [switch]$ExpectZip
) {
    $destFull = [IO.Path]::GetFullPath($DestFile)
    foreach ($dir in $CandidateDirs) {
        if (-not $dir -or -not (Test-Path $dir)) { continue }
        $cand = Join-Path $dir $FileName
        if (-not (Test-Path $cand -PathType Leaf)) { continue }
        if ([IO.Path]::GetFullPath($cand) -ieq $destFull) { continue }
        if (Test-ValidCachedArtifact -Path $cand -ExpectedSha256 $ExpectedSha256 -ExpectZip:$ExpectZip) {
            $parent = Split-Path -Parent $DestFile
            if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Copy-Item -Path $cand -Destination $DestFile -Force
            Write-Info "复用已下载缓存: $FileName"
            return $true
        }
    }
    return $false
}

function Resolve-ExternalDep($Dep, [string]$StagingDir, [string]$LocalDeps) {
    $fname = $Dep.artifact
    $staged = Join-Path $StagingDir $fname
    $isArchive = ($fname -match '\.(jar|zip)$')
    $isFloatingLatest = ($Dep.sourceType -eq 'mohistmc' -or $Dep.sourceType -eq 'papermc' -or $Dep.sourceType -eq 'geysermc')
    $expSha = if (-not $isFloatingLatest -and $Dep.sha256) { [string]$Dep.sha256 } else { '' }

    if (Test-Path $staged) {
        if (Test-ValidCachedArtifact -Path $staged -ExpectedSha256 $expSha -ExpectZip:$isArchive) {
            Save-ToSharedCache -SrcFile $staged -CacheDir $SharedDepsCache -FileName $fname
            return $staged
        }
        Write-Warn "检测到损坏或不完整的缓存文件，已清理并重新获取: $fname"
        Remove-Item -Path $staged -Force -ErrorAction SilentlyContinue
    }

    $reuseDirs = @($SharedDepsCache) + @($script:SessionDepsDirs)
    if (Try-ReuseFromCache -FileName $fname -DestFile $staged -CandidateDirs $reuseDirs -ExpectedSha256 $expSha -ExpectZip:$isArchive) {
        Save-ToSharedCache -SrcFile $staged -CacheDir $SharedDepsCache -FileName $fname
        return $staged
    }

    if ($LocalDeps -and (Test-Path $LocalDeps)) {
        $found = Get-ChildItem -Path $LocalDeps -Recurse -Filter $fname -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) {
            Copy-Item -Path $found.FullName -Destination $staged -Force
            Write-Info "从本地依赖目录获取: $fname"
            Save-ToSharedCache -SrcFile $staged -CacheDir $SharedDepsCache -FileName $fname
            return $staged
        }
    }

    if ($Dep.sourceType -eq 'manual-only' -or $Dep.sourceType -eq 'manual-or-local') {
        Write-Warn "需手动获取 [$($Dep.id)] ($fname): $($Dep.note)"
        if ($Dep.officialPage) { Write-Warn "官方页面: $($Dep.officialPage)" }
        return $null
    }

    $dlUrl = $null
    try {
        switch ($Dep.sourceType) {
            'modrinth' {
                $slug = $Dep.modrinthSlug
                $apiUrl = "${Proto}${HostModrinth}/v2/project/$slug/version"
                $versions = Invoke-JsonGet $apiUrl
                foreach ($v in $versions) {
                    foreach ($f in $v.files) {
                        if ($f.filename -like "*$($Dep.filenameMatch)*") {
                            $dlUrl = $f.url
                            break
                        }
                    }
                    if ($dlUrl) { break }
                }
            }
            'papermc' {
                $proj = Invoke-JsonGet "${Proto}${HostPaper}/v3/projects/$($Dep.project)"
                $allVers = @()
                foreach ($prop in $proj.versions.PSObject.Properties) {
                    $allVers += @($prop.Value)
                }
                $ver = ($allVers | Where-Object { $_ -like '3.5*' } | Select-Object -First 1)
                if (-not $ver) { $ver = $allVers[0] }
                $latestBuild = Invoke-JsonGet "${Proto}${HostPaper}/v3/projects/$($Dep.project)/versions/$ver/builds/latest"
                $dlUrl = $latestBuild.downloads.'server:default'.url
            }
            'geysermc' {
                $fg = Invoke-JsonGet "${Proto}${HostGeyser}/v2/projects/$($Dep.project)/versions/latest/builds/latest"
                $dlUrl = "${Proto}${HostGeyser}/v2/projects/$($Dep.project)/versions/$($fg.version)/builds/$($fg.build)/downloads/$($Dep.platform)"
            }
            'github-release' {
                # 直接走 release 下载地址，避免共享代理下匿名 api.github.com 60 次/小时的限流
                $dlUrl = "${Proto}${HostGitHub}/$($Dep.repo)/releases/download/$($Dep.tag)/$fname"
            }
            'mohistmc' {
                $dlUrl = $Dep.downloadUrl
            }
        }
    } catch {
        throw "解析官方下载地址失败 [$($Dep.id)] ($fname): $($_.Exception.Message)"
    }

    if (-not $dlUrl) {
        throw "未找到官方下载地址 [$($Dep.id)] ($fname)"
    }
    Download-ToStaging -Url $dlUrl -DestFile $staged -ExpectedSha256 $expSha -ExpectZip:$isArchive
    Save-ToSharedCache -SrcFile $staged -CacheDir $SharedDepsCache -FileName $fname
    return $staged
}

function Test-IsJava21([string]$Dir) {
    if (-not $Dir) { return $false }
    $javaExe = Join-Path $Dir 'bin\java.exe'
    if (-not (Test-Path $javaExe)) { return $false }
    $relFile = Join-Path $Dir 'release'
    if (Test-Path $relFile) {
        $relText = Get-Content -Path $relFile -Raw -ErrorAction SilentlyContinue
        if ($relText -match 'JAVA_VERSION="21\.') { return $true }
        return $false
    }
    $prev = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $verOut = (& $javaExe -version 2>&1) -join "`n"
        return ($verOut -match 'version "21\.')
    } catch {
        return $false
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Resolve-JavaExe {
    if ($JavaHome -and (Test-Path (Join-Path $JavaHome 'bin\java.exe'))) {
        return (Join-Path $JavaHome 'bin\java.exe')
    }
    if (Test-IsJava21 $env:JAVA_HOME) {
        return (Join-Path $env:JAVA_HOME 'bin\java.exe')
    }
    foreach ($root in @('C:\Program Files\Java', 'C:\Program Files\Eclipse Adoptium', 'C:\Program Files\Microsoft', 'C:\Program Files\Zulu', 'C:\devel\java')) {
        if (Test-Path $root) {
            $picked = Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | Where-Object { Test-IsJava21 $_.FullName } | Select-Object -First 1
            if ($picked) { return (Join-Path $picked.FullName 'bin\java.exe') }
        }
    }
    $cmd = Get-Command java -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "未找到可用的 Java（需要 Java 21），请安装 JDK 21 或通过 -JavaHome 指定。"
}

function Install-NeoForgeClient([string]$InputDir) {
    $fullIn = [IO.Path]::GetFullPath($InputDir).TrimEnd('\')
    $leaf = Split-Path -Leaf $fullIn
    $mcRoot = if ($leaf -ieq 'versions') { Split-Path -Parent $fullIn } else { $fullIn }
    $versionsDir = Join-Path $mcRoot 'versions'
    $versionName = "neoforge-$NeoForgeVersion"
    $versionDir = Join-Path $versionsDir $versionName
    $versionJson = Join-Path $versionDir "$versionName.json"

    if ($DryRun) {
        Write-Info "[DRY-RUN] 自动安装 NeoForge $NeoForgeVersion 到 $mcRoot -> $versionDir"
        return $versionDir
    }

    New-Item -ItemType Directory -Path $versionsDir -Force | Out-Null
    $profilesFile = Join-Path $mcRoot 'launcher_profiles.json'
    if (-not (Test-Path $profilesFile)) {
        Write-Utf8NoBom $profilesFile '{"profiles":{}}'
    }

    if (Test-Path $versionJson) {
        Write-Info "已检测到 NeoForge $NeoForgeVersion ($versionDir)，跳过重复安装。"
        return $versionDir
    }

    $javaExe = Resolve-JavaExe
    $installerName = "neoforge-$NeoForgeVersion-installer.jar"
    $installerJar = Join-Path $SharedDepsCache $installerName
    if (-not (Test-ValidCachedArtifact -Path $installerJar -ExpectZip)) {
        if (Test-Path $installerJar) { Remove-Item -Path $installerJar -Force -ErrorAction SilentlyContinue }
        $legacyTmp = Join-Path $env:TEMP $installerName
        if (Test-ValidCachedArtifact -Path $legacyTmp -ExpectZip) {
            Save-ToSharedCache -SrcFile $legacyTmp -CacheDir $SharedDepsCache -FileName $installerName
        } else {
            $nfUrl = "${Proto}${HostNeoForge}/releases/net/neoforged/neoforge/$NeoForgeVersion/$installerName"
            Download-ToStaging -Url $nfUrl -DestFile $installerJar -ExpectZip
        }
    }

    $jvmArgs = @()
    if ($script:ActiveProxyPort -gt 0) {
        $jvmArgs += "-Dhttp.proxyHost=127.0.0.1"
        $jvmArgs += "-Dhttp.proxyPort=$($script:ActiveProxyPort)"
        $jvmArgs += "-Dhttps.proxyHost=127.0.0.1"
        $jvmArgs += "-Dhttps.proxyPort=$($script:ActiveProxyPort)"
    }
    Write-Info "正在运行 NeoForge $NeoForgeVersion 客户端安装器（目标: $mcRoot）..."
    & $javaExe @jvmArgs -jar $installerJar --installClient $mcRoot | Out-Host
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $versionJson)) {
        throw "NeoForge $NeoForgeVersion 客户端安装失败（退出码 $LASTEXITCODE），请检查网络/代理或 Java 21 环境。"
    }
    Write-Ok "NeoForge $NeoForgeVersion 客户端已安装: $versionDir"
    return $versionDir
}

function Build-ComponentsFromSource($Manifest, [string]$WorkDir, [string]$BuiltDir, [string]$StagingDir, [string]$YouerSeedDir) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw "源码构建需要安装 Git。" }
    if ($JavaHome) {
        $env:JAVA_HOME = $JavaHome
    } elseif (-not (Test-IsJava21 $env:JAVA_HOME)) {
        $candidates = @()
        foreach ($root in @('C:\Program Files\Java', 'C:\Program Files\Eclipse Adoptium', 'C:\Program Files\Microsoft', 'C:\Program Files\Zulu', 'C:\devel\java')) {
            if (Test-Path $root) {
                $candidates += Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '21' }
            }
        }
        $picked = $candidates | Where-Object { Test-IsJava21 $_.FullName } | Select-Object -First 1
        if ($picked) { $env:JAVA_HOME = $picked.FullName }
    }
    if (-not (Test-IsJava21 $env:JAVA_HOME)) { throw "未找到 JDK 21（Gradle 8.10 不兼容 JDK 25+），请安装 JDK 21 或通过 -JavaHome 指定。" }
    $env:PATH = "$(Join-Path $env:JAVA_HOME 'bin');$env:PATH"
    Write-Info "使用 JAVA_HOME = $env:JAVA_HOME"

    if (-not $env:HTTPS_PROXY -and -not $env:HTTP_PROXY) {
        try {
            $inet = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
            if ($inet -and $inet.ProxyEnable -eq 1 -and $inet.ProxyServer) {
                $px = [string]$inet.ProxyServer
                if ($px -match 'https=([^;]+)') { $px = $Matches[1] }
                elseif ($px -match 'http=([^;]+)') { $px = $Matches[1] }
                if ($px -notmatch '^(http|https|socks)') { $px = "http://$px" }
                $env:HTTP_PROXY = $px
                $env:HTTPS_PROXY = $px
                Write-Info "已继承 Windows 系统代理用于 git: $px"
            }
        } catch {}
    }

    $srcRoot = Join-Path $WorkDir 'src'
    New-Item -ItemType Directory -Path $srcRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $BuiltDir -Force | Out-Null

    $taczJar = Join-Path $StagingDir 'tacz-neoforge-1.21.1-1.1.8-hotfix-r6.jar'
    $geckoJar = Join-Path $StagingDir 'geckolib-neoforge-1.21.1-4.9.2.jar'
    if (-not (Test-Path $taczJar)) { throw "源码构建需要 TaCZ jar ($taczJar)，请通过 -LocalDepsDir 提供。" }
    if (-not (Test-Path $geckoJar)) { throw "源码构建需要 GeckoLib jar ($geckoJar)。" }

    $gradleRepos = @(
        @{ id='hd2core';       repo='HD2Core';       jar='hd2core-0.1.0.jar';       props=@() },
        @{ id='hd2weapons';    repo='HD2Weapons';    jar='hd2weapons-0.3.0.jar';    props=@("-Ptacz_jar_path=$taczJar", "-Phd2core_jar_dir=$BuiltDir") },
        @{ id='hd2enemies';    repo='HD2Enemies';    jar='hd2enemies-0.6.5.jar';    props=@("-Ptacz_jar_path=$taczJar", "-Pgeckolib_jar_path=$geckoJar", "-Phd2core_jar_dir=$BuiltDir", "-Phd2weapons_jar_dir=$BuiltDir") },
        @{ id='hd2objectives'; repo='HD2Objectives'; jar='hd2objectives-0.1.0.jar'; props=@("-Ptacz_jar_path=$taczJar", "-Pgeckolib_jar_path=$geckoJar", "-Phd2core_jar_dir=$BuiltDir", "-Phd2weapons_jar_dir=$BuiltDir", "-Phd2enemies_jar_dir=$BuiltDir") },
        @{ id='hd2mission';    repo='HD2Mission';    jar='hd2mission-0.1.0.jar';    props=@("-Ptacz_jar_path=$taczJar", "-Pgeckolib_jar_path=$geckoJar", "-Phd2core_jar_dir=$BuiltDir", "-Phd2weapons_jar_dir=$BuiltDir", "-Phd2objectives_jar_dir=$BuiltDir") },
        @{ id='hd2game';       repo='HD2Game';       jar='hd2game-0.2.2.jar';       props=@() },
        @{ id='hd2deck';       repo='HD2Deck';       jar='hd2deck-0.1.0.jar';       props=@() },
        @{ id='hd2proxy';      repo='HD2Proxy';      jar='hd2proxy-0.2.0.jar';      props=@() }
    )

    $offlineArgs = @()
    if ($OfflineGradle) { $offlineArgs = @('--offline') }

    foreach ($item in $gradleRepos) {
        $repoDir = Join-Path $srcRoot $item.repo
        $repoUrl = "${Proto}${HostGitHub}/$GitOwner/$($item.repo).git"
        if (-not (Test-Path $repoDir)) {
            Write-Info "拉取源码仓: $repoUrl (tag: $ReleaseVersion)"
            & git clone -c core.autocrlf=false --depth 1 --branch $ReleaseVersion $repoUrl $repoDir
            if ($LASTEXITCODE -ne 0) { throw "git clone 失败: $repoUrl" }
        }
        Write-Info "编译模块: $($item.repo)"
        Push-Location $repoDir
        try {
            & .\gradlew.bat clean build @offlineArgs --console=plain @($item.props)
            if ($LASTEXITCODE -ne 0) { throw "Gradle 构建失败: $($item.repo)" }
        } finally {
            Pop-Location
        }
        Copy-Item -Path (Join-Path $repoDir "build\libs\$($item.jar)") -Destination (Join-Path $BuiltDir $item.jar) -Force
        if ($item.repo -eq 'HD2Deck') {
            $rp = Join-Path $repoDir 'build\client\HD2Deck-R3.1.zip'
            if (Test-Path $rp) { Copy-Item -Path $rp -Destination (Join-Path $BuiltDir 'HD2Deck-R3.1.zip') -Force }
        }
        Write-Ok "$($item.repo) -> $($item.jar)"
    }

    if ($YouerSeedDir -and (Test-Path (Join-Path $YouerSeedDir 'libraries\net\neoforged\neoforge\21.1.249\neoforge-21.1.249-server.jar'))) {
        $bbDir = Join-Path $srcRoot 'HD2BedrockBridge'
        $bbUrl = "${Proto}${HostGitHub}/$GitOwner/HD2BedrockBridge.git"
        if (-not (Test-Path $bbDir)) {
            & git clone -c core.autocrlf=false --depth 1 --branch $ReleaseVersion $bbUrl $bbDir
            if ($LASTEXITCODE -ne 0) { throw "git clone 失败: $bbUrl" }
        }
        $bridgeMods = Join-Path $WorkDir 'bridge-mods'
        New-Item -ItemType Directory -Path $bridgeMods -Force | Out-Null
        Get-ChildItem $BuiltDir -Filter '*.jar' | ForEach-Object { Copy-Item $_.FullName $bridgeMods -Force }
        Get-ChildItem $StagingDir -Filter '*.jar' | ForEach-Object { Copy-Item $_.FullName $bridgeMods -Force }
        Write-Info "编译模块: HD2BedrockBridge"
        & python -B (Join-Path $bbDir 'build_bedrock_bridge.py') --youer-dir $YouerSeedDir --mods-dir $bridgeMods --out (Join-Path $bbDir 'build')
        if ($LASTEXITCODE -ne 0) { throw "HD2BedrockBridge 构建失败" }
        Copy-Item (Join-Path $bbDir 'build\hd2bedrocklab.jar') (Join-Path $BuiltDir 'hd2bedrocklab.jar') -Force
        Write-Ok "HD2BedrockBridge -> hd2bedrocklab.jar"
    }
}

function Copy-ManagedFile([string]$Src, [string]$Dst, [string]$TargetRoot, [string]$BackupDir, [hashtable]$StateFiles) {
    Assert-InsideDir -BaseDir $TargetRoot -CandidatePath $Dst
    if ($DryRun) {
        Write-Info "[DRY-RUN] 写入 $Dst"
        return
    }
    $parent = Split-Path -Parent $Dst
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $rel = $Dst.Substring([IO.Path]::GetFullPath($TargetRoot).TrimEnd('\').Length + 1)
    if (Test-Path $Dst) {
        $bakDst = Join-Path $BackupDir $rel
        $bakParent = Split-Path -Parent $bakDst
        if (-not (Test-Path $bakParent)) { New-Item -ItemType Directory -Path $bakParent -Force | Out-Null }
        Copy-Item -Path $Dst -Destination $bakDst -Force
    }
    Copy-Item -Path $Src -Destination $Dst -Force
    $StateFiles[$rel] = Get-Sha256 $Dst
}

function Test-IsExtractedGunpack([string]$DirPath) {
    if (-not (Test-Path $DirPath -PathType Container)) { return $false }
    if (Test-Path (Join-Path $DirPath 'gunpack.meta.json')) { return $true }
    if ((Test-Path (Join-Path $DirPath 'assets')) -and (Test-Path (Join-Path $DirPath 'data'))) { return $true }
    return $false
}

function Install-Gunpack([string]$SourcePath, [string[]]$TaczDirs) {
    if (-not $SourcePath) { return 0 }
    $clean = $SourcePath.Trim('"', "'", ' ')
    if (-not $clean -or -not (Test-Path $clean)) {
        Write-Warn "未找到指定的枪包路径: $clean"
        return 0
    }
    $fullSrc = [IO.Path]::GetFullPath($clean).TrimEnd('\')
    $itemsToInstall = @()

    if (Test-Path $fullSrc -PathType Leaf) {
        if ($fullSrc -match '\.zip$') {
            $itemsToInstall += @{ kind='file'; path=$fullSrc; name=(Split-Path -Leaf $fullSrc) }
        } else {
            Write-Warn "不支持的枪包文件格式（需 .zip 或已解压的枪包文件夹）: $fullSrc"
            return 0
        }
    } elseif (Test-IsExtractedGunpack $fullSrc) {
        $itemsToInstall += @{ kind='dir'; path=$fullSrc; name=(Split-Path -Leaf $fullSrc) }
    } else {
        Get-ChildItem -Path $fullSrc -File -Filter '*.zip' -ErrorAction SilentlyContinue | ForEach-Object {
            $itemsToInstall += @{ kind='file'; path=$_.FullName; name=$_.Name }
        }
        Get-ChildItem -Path $fullSrc -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            if (Test-IsExtractedGunpack $_.FullName) {
                $itemsToInstall += @{ kind='dir'; path=$_.FullName; name=$_.Name }
            }
        }
    }

    if ($itemsToInstall.Count -eq 0) {
        Write-Warn "在 $fullSrc 中未检测到有效枪包（需包含 gunpack.meta.json / assets+data 文件夹或 .zip 枪包）。"
        return 0
    }

    $count = 0
    foreach ($tDir in $TaczDirs) {
        if (-not $DryRun) { New-Item -ItemType Directory -Path $tDir -Force | Out-Null }
        foreach ($it in $itemsToInstall) {
            $dst = Join-Path $tDir $it.name
            if ($DryRun) {
                Write-Info "[DRY-RUN] 安装枪包 $($it.name) -> $dst"
                $count++
                continue
            }
            if ($it.kind -eq 'dir') {
                if (Test-Path $dst) { Remove-Item -Path $dst -Recurse -Force }
                Copy-Item -Path $it.path -Destination $dst -Recurse -Force
            } else {
                Copy-Item -Path $it.path -Destination $dst -Force
            }
            Write-Ok "已安装枪包 [$($it.name)] -> $tDir"
            $count++
        }
    }
    return $count
}

function New-NodeStartBat([string]$JavaHint, [string]$JvmFlags, [string]$JarName, [string]$ExtraArgs) {
    $lines = @(
        '@echo off',
        'chcp 65001 >nul',
        'cd /d "%~dp0"',
        'set "JAVA_EXE=java"',
        'if defined JAVA_HOME if exist "%JAVA_HOME%\bin\java.exe" set "JAVA_EXE=%JAVA_HOME%\bin\java.exe"'
    )
    if ($JavaHint) {
        $lines += "if exist `"$JavaHint`" set `"JAVA_EXE=$JavaHint`""
    }
    $cmd = "`"%JAVA_EXE%`" $JvmFlags -jar $JarName"
    if ($ExtraArgs) { $cmd = "$cmd $ExtraArgs" }
    $lines += $cmd
    $lines += 'echo.'
    $lines += 'echo [MyHD2] 节点已停止，按任意键关闭窗口...'
    $lines += 'pause >nul'
    return ($lines -join "`r`n") + "`r`n"
}

function Resolve-LocalMysqlBaseDir {
    if ($MysqlBaseDir -and (Test-Path (Join-Path $MysqlBaseDir 'bin\mysqld.exe'))) {
        return ([IO.Path]::GetFullPath($MysqlBaseDir).TrimEnd('\'))
    }
    $candidates = @(
        'C:\Program Files\MySQL\MySQL Server 8.0',
        'C:\Program Files\MySQL\MySQL Server 8.4',
        'C:\Program Files\MySQL\MySQL Server 8.1',
        'C:\Program Files\MySQL\MySQL Server 8.2',
        'C:\Program Files\MySQL\MySQL Server 8.3'
    )
    foreach ($cand in $candidates) {
        if (Test-Path (Join-Path $cand 'bin\mysqld.exe')) {
            return $cand
        }
    }
    $cmd = Get-Command mysqld -ErrorAction SilentlyContinue
    if ($cmd) {
        $binDir = Split-Path -Parent $cmd.Source
        $base = Split-Path -Parent $binDir
        if (Test-Path (Join-Path $base 'share')) { return $base }
    }
    return ''
}

function Expand-MysqlPortableZip([string]$ZipPath, [string]$DestMysqlDir) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $tmpExtract = Join-Path (Split-Path -Parent $ZipPath) ("mysql-extract-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    if (Test-Path $tmpExtract) { Remove-Item -Path $tmpExtract -Recurse -Force }
    Write-Info "正在解压 MySQL $MysqlVersion 便携版（约需 15-45 秒）..."
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $tmpExtract)
        $inner = Get-ChildItem -Path $tmpExtract -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'bin\mysqld.exe') } | Select-Object -First 1
        $srcRoot = if ($inner) { $inner.FullName } else { $tmpExtract }
        New-Item -ItemType Directory -Path $DestMysqlDir -Force | Out-Null
        foreach ($sub in @('bin', 'lib', 'share')) {
            $s = Join-Path $srcRoot $sub
            $d = Join-Path $DestMysqlDir $sub
            if (Test-Path $s) {
                if (Test-Path $d) { Remove-Item -Path $d -Recurse -Force }
                Move-Item -Path $s -Destination $d -Force
            }
        }
        if (-not (Test-Path (Join-Path $DestMysqlDir 'bin\mysqld.exe'))) {
            throw "MySQL 压缩包解压后未找到 bin\mysqld.exe"
        }
    } finally {
        if (Test-Path $tmpExtract) { Remove-Item -Path $tmpExtract -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Install-DedicatedMySQL(
    [string]$TargetRoot,
    [string]$StagingDepsDir,
    [string]$LocalDeps,
    [int]$Port,
    [string]$DatabaseName,
    [string]$UserName,
    [string]$Password
) {
    $mysqlRoot = Join-Path $TargetRoot 'mysql'
    $mysqlDataDir = Join-Path $mysqlRoot 'data'
    $myIni = Join-Path $mysqlRoot 'my.ini'
    $result = @{
        enabled = $true
        managed = $true
        host = '127.0.0.1'
        port = $Port
        database = $DatabaseName
        username = $UserName
        password = $Password
        initializedNew = $false
        mysqlRoot = $mysqlRoot
        baseDir = ''
    }

    if ($DryRun) {
        Write-Info "[DRY-RUN] 初始化专用 MySQL $MysqlVersion 到 $mysqlRoot (127.0.0.1:$Port, db=$DatabaseName, user=$UserName)"
        return $result
    }

    New-Item -ItemType Directory -Path $mysqlRoot -Force | Out-Null
    $baseDir = ''

    if (Test-Path (Join-Path $mysqlRoot 'bin\mysqld.exe')) {
        $baseDir = $mysqlRoot
        Write-Info "复用目标目录内已有便携版 MySQL: $baseDir"
    } else {
        $localDetected = Resolve-LocalMysqlBaseDir
        if ($localDetected) {
            $baseDir = $localDetected
            Write-Info "检测到本机 MySQL ($baseDir)，将创建完全独立的数据目录与端口 $Port（不影响系统 3306）"
        } else {
            $zipStaged = Join-Path $StagingDepsDir $MysqlArchiveName
            if (-not (Test-ValidCachedArtifact -Path $zipStaged -ExpectZip)) {
                if (Test-Path $zipStaged) { Remove-Item -Path $zipStaged -Force -ErrorAction SilentlyContinue }
                $reuseMysqlDirs = @($SharedDepsCache) + @($script:SessionDepsDirs)
                $reusedMysql = Try-ReuseFromCache -FileName $MysqlArchiveName -DestFile $zipStaged -CandidateDirs $reuseMysqlDirs -ExpectZip
                if (-not $reusedMysql) {
                    $localZip = $null
                    if ($LocalDeps -and (Test-Path $LocalDeps)) {
                        $localZip = Get-ChildItem -Path $LocalDeps -Recurse -Filter 'mysql-8.*-winx64.zip' -ErrorAction SilentlyContinue | Select-Object -First 1
                    }
                    if ($localZip) {
                        Copy-Item -Path $localZip.FullName -Destination $zipStaged -Force
                        Write-Info "从本地依赖目录获取 MySQL 便携版: $($localZip.Name)"
                        Save-ToSharedCache -SrcFile $zipStaged -CacheDir $SharedDepsCache -FileName $MysqlArchiveName
                    } else {
                        $mysqlUrl = "${Proto}${HostMysqlCdn}/archives/mysql-8.0/$MysqlArchiveName"
                        Write-Info "本机未检测到 MySQL 8.x，正在从 Oracle 官方镜像下载便携版 MySQL $MysqlVersion（约 233 MB）..."
                        Download-ToStaging -Url $mysqlUrl -DestFile $zipStaged -ExpectZip -TimeoutSec 900
                        Save-ToSharedCache -SrcFile $zipStaged -CacheDir $SharedDepsCache -FileName $MysqlArchiveName
                    }
                }
            }
            Expand-MysqlPortableZip -ZipPath $zipStaged -DestMysqlDir $mysqlRoot
            $baseDir = $mysqlRoot
        }
    }

    $result.baseDir = $baseDir
    $mysqldExe = Join-Path $baseDir 'bin\mysqld.exe'
    $mysqlAdminExe = Join-Path $baseDir 'bin\mysqladmin.exe'
    if (-not (Test-Path $mysqldExe)) {
        throw "未找到 mysqld.exe: $mysqldExe"
    }

    $baseSlash = ($baseDir -replace '\\', '/')
    $dataSlash = ($mysqlDataDir -replace '\\', '/')
    $iniContent = @"
[mysqld]
basedir=$baseSlash
datadir=$dataSlash
port=$Port
bind-address=127.0.0.1
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
mysqlx=0
"@
    # Windows 上的 mysqld.exe 以 ANSI 代码页读取 my.ini 路径；ANSI 对 ASCII 与中文路径均可用。
    Write-AnsiFile -Path $myIni -Content $iniContent

    $alreadyInit = (Test-Path (Join-Path $mysqlDataDir 'mysql')) -or (Test-Path (Join-Path $mysqlDataDir 'auto.cnf'))
    if ($alreadyInit) {
        Write-Info "检测到已有 MySQL 数据目录 ($mysqlDataDir)，保留现有数据并跳过初始化。"
    } else {
        if (-not $result.password) { $result.password = New-RandomSecret -Length 24 }
        $safeDb = $DatabaseName -replace '[^A-Za-z0-9_]', ''
        $safeUser = $UserName -replace '[^A-Za-z0-9_]', ''
        if (-not $safeDb) { $safeDb = 'myhd2' }
        if (-not $safeUser) { $safeUser = 'myhd2' }
        $safePass = $result.password -replace "'", "''"
        $result.database = $safeDb
        $result.username = $safeUser

        $initSql = Join-Path $mysqlRoot 'init-myhd2.sql'
        $initErr = Join-Path $mysqlRoot 'init-mysql.log'
        $sqlText = @"
CREATE DATABASE IF NOT EXISTS ``$safeDb`` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$safeUser'@'127.0.0.1' IDENTIFIED BY '$safePass';
ALTER USER '$safeUser'@'127.0.0.1' IDENTIFIED BY '$safePass';
GRANT ALL PRIVILEGES ON ``$safeDb``.* TO '$safeUser'@'127.0.0.1';
CREATE USER IF NOT EXISTS '$safeUser'@'localhost' IDENTIFIED BY '$safePass';
ALTER USER '$safeUser'@'localhost' IDENTIFIED BY '$safePass';
GRANT ALL PRIVILEGES ON ``$safeDb``.* TO '$safeUser'@'localhost';
FLUSH PRIVILEGES;
"@
        Write-Utf8NoBom -Path $initSql -Content $sqlText
        $initSlash = ($initSql -replace '\\', '/')

        if (Test-Path $mysqlDataDir) { Remove-Item -Path $mysqlDataDir -Recurse -Force -ErrorAction SilentlyContinue }
        Write-Info "正在初始化 MySQL 专用数据目录与 $safeDb 库（端口 $Port）..."
        try {
            $pInit = Start-Process -FilePath $mysqldExe `
                -ArgumentList "`"--defaults-file=$myIni`"", "--initialize-insecure", "`"--init-file=$initSlash`"", "--console" `
                -NoNewWindow -Wait -PassThru -RedirectStandardError $initErr
            if ($pInit.ExitCode -ne 0) {
                $tail = if (Test-Path $initErr) { (Get-Content $initErr -Tail 20) -join "`n" } else { '' }
                if (Test-Path $mysqlDataDir) { Remove-Item -Path $mysqlDataDir -Recurse -Force -ErrorAction SilentlyContinue }
                throw "MySQL 初始化失败（退出码 $($pInit.ExitCode)）:`n$tail"
            }
            $result.initializedNew = $true
            Write-Ok "专用 MySQL 数据目录初始化成功（库=$safeDb, 用户=$safeUser, 端口=$Port）"
        } finally {
            if (Test-Path $initSql) { Remove-Item -Path $initSql -Force -ErrorAction SilentlyContinue }
        }
    }

    $startMysqlBat = @(
        '@echo off',
        'chcp 65001 >nul',
        'cd /d "%~dp0"',
        "echo [MyHD2] 启动专用 MySQL 数据库 (127.0.0.1:$Port)...",
        "`"$mysqldExe`" --defaults-file=`"%~dp0my.ini`" --console",
        'echo.',
        'echo [MyHD2] MySQL 数据库已停止，按任意键关闭窗口...',
        'pause >nul'
    ) -join "`r`n"
    Write-Utf8NoBom -Path (Join-Path $mysqlRoot 'start-mysql.bat') -Content ($startMysqlBat + "`r`n") -CrLf

    if (Test-Path $mysqlAdminExe) {
        $stopMysqlBat = @(
            '@echo off',
            'chcp 65001 >nul',
            'cd /d "%~dp0"',
            "echo [MyHD2] 正在优雅关闭专用 MySQL 数据库 (127.0.0.1:$Port)...",
            "`"$mysqlAdminExe`" -h 127.0.0.1 -P $Port -u root shutdown",
            'pause'
        ) -join "`r`n"
        Write-Utf8NoBom -Path (Join-Path $mysqlRoot 'stop-mysql.bat') -Content ($stopMysqlBat + "`r`n") -CrLf
    }

    return $result
}

function Format-OptionsJsonStringArray([string[]]$Items) {
    $escaped = @()
    foreach ($it in $Items) {
        if ($null -eq $it) { continue }
        $s = ([string]$it).Replace('\', '\\').Replace('"', '\"')
        $escaped += ('"' + $s + '"')
    }
    return '[' + ($escaped -join ',') + ']'
}

function Get-DefaultClientKeybinds {
    return [ordered]@{
        'key_key.attack' = 'key.mouse.left'
        'key_key.use' = 'key.mouse.right'
        'key_key.forward' = 'key.keyboard.w'
        'key_key.left' = 'key.keyboard.a'
        'key_key.back' = 'key.keyboard.s'
        'key_key.right' = 'key.keyboard.d'
        'key_key.jump' = 'key.keyboard.space'
        'key_key.sneak' = 'key.keyboard.apostrophe'
        'key_key.sprint' = 'key.keyboard.left.shift'
        'key_key.drop' = 'key.keyboard.q'
        'key_key.inventory' = 'key.keyboard.e'
        'key_key.chat' = 'key.keyboard.t'
        'key_key.playerlist' = 'key.keyboard.tab'
        'key_key.pickItem' = 'key.mouse.middle'
        'key_key.command' = 'key.keyboard.slash'
        'key_key.socialInteractions' = 'key.keyboard.p'
        'key_key.screenshot' = 'key.keyboard.f2'
        'key_key.togglePerspective' = 'key.keyboard.f5'
        'key_key.smoothCamera' = 'key.keyboard.unknown'
        'key_key.fullscreen' = 'key.keyboard.f11'
        'key_key.spectatorOutlines' = 'key.keyboard.unknown'
        'key_key.swapOffhand' = 'key.keyboard.i'
        'key_key.saveToolbarActivator' = 'key.keyboard.c'
        'key_key.loadToolbarActivator' = 'key.keyboard.x'
        'key_key.advancements' = 'key.keyboard.l'
        'key_key.hotbar.1' = 'key.keyboard.1'
        'key_key.hotbar.2' = 'key.keyboard.2'
        'key_key.hotbar.3' = 'key.keyboard.3'
        'key_key.hotbar.4' = 'key.keyboard.4'
        'key_key.hotbar.5' = 'key.keyboard.5'
        'key_key.hotbar.6' = 'key.keyboard.6'
        'key_key.hotbar.7' = 'key.keyboard.7'
        'key_key.hotbar.8' = 'key.keyboard.8'
        'key_key.hotbar.9' = 'key.keyboard.9'
        'key_key.sable_player_ragdoll.ragdoll' = 'key.keyboard.h'
        'key_key.tacz.inspect.desc' = 'key.keyboard.h'
        'key_key.tacz.reload.desc' = 'key.keyboard.r'
        'key_key.tacz.shoot.desc' = 'key.mouse.left'
        'key_key.tacz.interact.desc' = 'key.keyboard.o'
        'key_key.tacz.fire_select.desc' = 'key.keyboard.j'
        'key_key.tacz.aim.desc' = 'key.mouse.right'
        'key_key.tacz.crawl.desc' = 'key.keyboard.c'
        'key_key.tacz.refit.desc' = 'key.keyboard.z'
        'key_key.tacz.zoom.desc' = 'key.keyboard.k'
        'key_key.tacz.melee.desc' = 'key.keyboard.f'
        'key_key.tacz.open_config.desc' = 'key.keyboard.t:ALT'
        'key_key.yes_steve_model.player_model.desc' = 'key.keyboard.y:ALT'
        'key_key.yes_steve_model.animation_roulette.desc' = 'key.keyboard.z'
        'key_key.yes_steve_model.lock_roulette.desc' = 'key.keyboard.l:ALT'
        'key_key.yes_steve_model.debug_animation.desc' = 'key.keyboard.b:ALT'
        'key_key.yes_steve_model.open_extra_player_render.desc' = 'key.keyboard.p:ALT'
        'key_key.yes_steve_model.extra_animation.0.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.1.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.2.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.3.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.4.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.5.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.6.desc' = 'key.keyboard.unknown'
        'key_key.yes_steve_model.extra_animation.7.desc' = 'key.keyboard.unknown'
        'key_key.hd2weapons.stratagem' = 'key.keyboard.left.control'
        'key_key.hd2weapons.stratagem_panel_mode' = 'key.keyboard.unknown'
        'key_key.hd2weapons.stratagem_up' = 'key.keyboard.w'
        'key_key.hd2weapons.stratagem_right' = 'key.keyboard.d'
        'key_key.hd2weapons.stratagem_down' = 'key.keyboard.s'
        'key_key.hd2weapons.stratagem_left' = 'key.keyboard.a'
        'key_key.hd2weapons.toggle_ammo' = 'key.keyboard.b'
        'key_key.hd2objectives.azimuth_left' = 'key.keyboard.unknown'
        'key_key.hd2objectives.azimuth_right' = 'key.keyboard.unknown'
        'key_key.hd2objectives.elevation_up' = 'key.keyboard.unknown'
        'key_key.hd2objectives.elevation_down' = 'key.keyboard.unknown'
        'key_key.hd2objectives.interact' = 'key.keyboard.e'
        'key_key.hd2objectives.abort' = 'key.keyboard.right.bracket'
        'key_key.hd2mission.tactical_map' = 'key.keyboard.tab'
        'key_key.hd2mission.tactical_hud' = 'key.keyboard.unknown'
        'key_key.hd2mission.supply_take' = 'key.keyboard.e'
        'key_key.hd2mission.stim' = 'key.keyboard.v'
        'key_key.hd2mission.dive' = 'key.keyboard.left.alt'
        'key_key.hd2mission.crouch' = 'key.keyboard.c'
        'key_key.hd2mission.throw_grenade' = 'key.keyboard.g'
        'key_key.hd2mission.mark_enemy' = 'key.keyboard.q'
        'key_key.hd2mission.drop_wheel' = 'key.keyboard.x'
    }
}

function Configure-ClientOptions([string]$GameDir, [string]$PackEntry, [string]$BackupDir, [bool]$ApplyKeybindPreset = $true) {
    if ($DryRun) {
        Write-Info "[DRY-RUN] 自动在客户端 options.txt 启用资源包 ($PackEntry) 并配置默认键位"
        return @{ resourcePackEnabled = $true; keybindsApplied = $true }
    }
    $defaultKeys = Get-DefaultClientKeybinds
    $optPath = Join-Path $GameDir 'options.txt'
    if (-not (Test-Path $optPath -PathType Leaf)) {
        $freshLines = [System.Collections.Generic.List[string]]::new()
        $freshLines.Add('version:3955')
        $freshLines.Add('resourcePacks:' + (Format-OptionsJsonStringArray @('vanilla', 'mod_resources', $PackEntry)))
        $freshLines.Add('incompatibleResourcePacks:[]')
        foreach ($kv in $defaultKeys.GetEnumerator()) {
            $freshLines.Add("$($kv.Key):$($kv.Value)")
        }
        Write-Utf8NoBom -Path $optPath -Content (($freshLines -join "`r`n") + "`r`n") -CrLf
        Write-Ok "已创建客户端 options.txt：自动启用资源包 $PackEntry 并写入默认键位（共 $($defaultKeys.Count) 项）"
        return @{ resourcePackEnabled = $true; keybindsApplied = $true }
    }

    $raw = [IO.File]::ReadAllText($optPath, [System.Text.Encoding]::UTF8)
    $useCrLf = ($raw -match "`r`n")
    $nl = if ($useCrLf) { "`r`n" } else { "`n" }
    $trimmed = $raw -replace "(`r?`n)+$", ''
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($trimmed.Length -gt 0) {
        foreach ($ln in ($trimmed -split "`r?`n")) { $lines.Add($ln) }
    }

    $foundRp = $false
    $seenKeys = @{}
    $rpChanged = $false
    $keysUpdated = 0
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -match '^resourcePacks:(.*)$') {
            $foundRp = $true
            $val = $Matches[1].Trim()
            $cur = @()
            try {
                $parsed = $val | ConvertFrom-Json
                foreach ($item in @($parsed)) {
                    if ($null -ne $item -and ([string]$item).Length -gt 0) {
                        $cur += [string]$item
                    }
                }
            } catch {
                $cur = @('vanilla', 'mod_resources')
            }
            if ($cur.Count -eq 0) {
                $cur = @('vanilla', 'mod_resources', $PackEntry)
                $rpChanged = $true
            } elseif ($cur -notcontains $PackEntry) {
                $cur += $PackEntry
                $rpChanged = $true
            }
            if ($rpChanged) {
                $lines[$i] = 'resourcePacks:' + (Format-OptionsJsonStringArray $cur)
            }
        } elseif ($line -match '^incompatibleResourcePacks:(.*)$') {
            $val = $Matches[1].Trim()
            try {
                $parsedInc = $val | ConvertFrom-Json
                $inc = @()
                $removedInc = $false
                foreach ($item in @($parsedInc)) {
                    if ($null -ne $item -and ([string]$item) -eq $PackEntry) {
                        $removedInc = $true
                    } elseif ($null -ne $item -and ([string]$item).Length -gt 0) {
                        $inc += [string]$item
                    }
                }
                if ($removedInc) {
                    $lines[$i] = 'incompatibleResourcePacks:' + (Format-OptionsJsonStringArray $inc)
                    $rpChanged = $true
                }
            } catch {}
        } elseif ($line -match '^(key_[^:]+):(.*)$') {
            $kName = $Matches[1]
            $kVal = $Matches[2]
            $seenKeys[$kName] = $true
            if ($ApplyKeybindPreset -and $defaultKeys.Contains($kName)) {
                $want = [string]$defaultKeys[$kName]
                if ($kVal -ne $want) {
                    $lines[$i] = "${kName}:${want}"
                    $keysUpdated++
                }
            }
        }
    }

    if (-not $foundRp) {
        $lines.Add('resourcePacks:' + (Format-OptionsJsonStringArray @('vanilla', 'mod_resources', $PackEntry)))
        $rpChanged = $true
    }
    foreach ($kv in $defaultKeys.GetEnumerator()) {
        if (-not $seenKeys.ContainsKey($kv.Key)) {
            $lines.Add("$($kv.Key):$($kv.Value)")
            $keysUpdated++
        }
    }

    if (-not $rpChanged -and $keysUpdated -eq 0) {
        Write-Info "客户端 options.txt 已启用资源包 $PackEntry 且键位已对齐默认预设"
        return @{ resourcePackEnabled = $true; keybindsApplied = $true }
    }

    if ($BackupDir) {
        $bakDst = Join-Path $BackupDir 'options.txt'
        $bakP = Split-Path -Parent $bakDst
        if (-not (Test-Path $bakP)) { New-Item -ItemType Directory -Path $bakP -Force | Out-Null }
        Copy-Item -Path $optPath -Destination $bakDst -Force
    }
    $outText = ($lines -join $nl) + $nl
    Write-Utf8NoBom -Path $optPath -Content $outText
    Write-Ok "已更新客户端 options.txt：自动启用资源包 $PackEntry，写入/对齐键位 $keysUpdated 项（原文件已备份）"
    return @{ resourcePackEnabled = $true; keybindsApplied = $true }
}

# --- Main ---
try {
Show-Credits
$script:InstalledModes = @()
$script:ProxyAsked = $false
$script:SessionGunpackPath = $GunpackPath
$script:SessionDbMode = $DbMode
$script:SessionAcceptEula = [bool]$AcceptEula

if ($HttpProxyPort -le 0 -and -not $UseProxy -and $env:MYHD2_CLI_PROXY_PORT) {
    $parsedPort = 0
    if ([int]::TryParse($env:MYHD2_CLI_PROXY_PORT, [ref]$parsedPort) -and $parsedPort -gt 0 -and $parsedPort -le 65535) {
        $HttpProxyPort = $parsedPort
    }
}

while ($true) {

if (-not $Mode) {
    if ($NoPrompt) { throw "非交互模式必须指定 -Mode (server|client|bedrock)" }
    Write-Host "请选择安装模式: [1] server (搭建服务端)  [2] client (安装 Java 客户端)  [3] bedrock (基岩版加入)"
    $pick = Read-Host "输入选项 (1/2/3)"
    switch ($pick) {
        '1' { $Mode = 'server' }
        '2' { $Mode = 'client' }
        '3' { $Mode = 'bedrock' }
        default { throw "无效选项: $pick" }
    }
}

if ($Mode -eq 'bedrock') {
    Write-Info "基岩版玩家加入指引："
    Write-Host "  1. 在 Windows / Android 基岩版添加服主提供的地址与端口（默认 19132）。"
    Write-Host "  2. 首次连接时请选择「下载并加入」以接收服务器资源包。"
    Write-Host "  3. 无需安装 Java、NeoForge 或客户端 Mod。"
    Show-Credits
    if (-not $NoPrompt) { Read-Host "按回车键退出" | Out-Null }
    break
}

if ($Mode -eq 'client') {
    if ($InstallNeoForge) { $ClientMode = 'auto' }
    if (-not $ClientMode) {
        if ($NoPrompt -or $Action -eq 'verify' -or $Action -eq 'rollback') {
            $ClientMode = 'existing'
        } else {
            Write-Host "请选择 Java 客户端安装方式:"
            Write-Host "  [1] 已有 1.21.1 NeoForge 版本目录（仅补齐 MyHD2 Mod 与资源包）"
            Write-Host "  [2] 提供启动器版本目录（如 .minecraft\versions 或 .minecraft），自动下载安装 NeoForge $NeoForgeVersion + MyHD2 Mod"
            $cpick = Read-Host "输入选项 (1/2，默认 1)"
            switch ($cpick) {
                '2' { $ClientMode = 'auto' }
                default { $ClientMode = 'existing' }
            }
        }
    }
}

if (-not $TargetDir) {
    if ($NoPrompt) { throw "非交互模式必须指定 -TargetDir" }
    if ($Mode -eq 'server') {
        $defaultDir = 'C:\MyHD2-Server'
        $promptText = "请输入服务端安装路径 (默认: $defaultDir)"
    } elseif ($ClientMode -eq 'auto') {
        $defaultDir = 'C:\MyHD2-Client\.minecraft\versions'
        $promptText = "请输入启动器版本目录（如 .minecraft\versions 或 .minecraft，默认: $defaultDir）"
    } else {
        $defaultDir = 'C:\MyHD2-Client'
        $promptText = "请输入已有的 1.21.1 NeoForge 版本目录路径 (默认: $defaultDir)"
    }
    $inDir = Read-Host $promptText
    $TargetDir = if ($inDir) { $inDir.Trim('"', "'") } else { $defaultDir }
}
$TargetDir = [IO.Path]::GetFullPath($TargetDir)

if (-not $script:ProxyAsked) {
    $script:ProxyAsked = $true
    if ($HttpProxyPort -gt 0) {
        Set-ActiveProxy -Port $HttpProxyPort
    } elseif ($UseProxy) {
        if ($NoPrompt) {
            Set-ActiveProxy -Port 7897
        } else {
            $inPort = Read-Host "请输入代理端口号 (默认: 7897)"
            $pNum = if ($inPort) { [int]$inPort } else { 7897 }
            Set-ActiveProxy -Port $pNum
        }
    } elseif (-not $NoPrompt -and $Action -ne 'verify' -and $Action -ne 'rollback') {
        $askProxy = Read-Host "是否启用代理? [y/N]"
        if ($askProxy -match '^(y|yes|是)$') {
            $inPort = Read-Host "请输入代理端口号 (默认: 7897)"
            $pNum = if ($inPort) { [int]$inPort } else { 7897 }
            Set-ActiveProxy -Port $pNum
        }
    }
}

if (-not $NoPrompt -and -not $script:SessionGunpackPath -and $Action -ne 'verify' -and $Action -ne 'rollback') {
    $inGun = Read-Host "是否自动安装 TaCZ 枪包？（可拖入/输入已解压的枪包文件夹或 .zip 文件；直接回车跳过）"
    if ($inGun) { $script:SessionGunpackPath = $inGun.Trim('"', "'", ' ') }
}

if ($Mode -eq 'server' -and $Action -ne 'verify' -and $Action -ne 'rollback') {
    if (-not $script:SessionDbMode) {
        if ($NoPrompt) {
            $script:SessionDbMode = 'auto'
        } else {
            Write-Host ""
            Write-Host "请选择 MyHD2 数据库配置方式（用于任务结算、钱包、军械库与好友数据持久化）:"
            Write-Host "  [1] 自动安装并初始化专用 MySQL $MysqlVersion（推荐：仅监听 127.0.0.1:$DbPort，不影响系统 3306）"
            Write-Host "  [2] 复用已有 MySQL 数据库（手动输入地址、端口、库名与账号密码）"
            Write-Host "  [3] 暂不配置数据库（Proxy 将以 database disabled 降级模式运行）"
            $dbPick = Read-Host "输入选项 (1/2/3，默认 1)"
            switch ($dbPick) {
                '2' {
                    $script:SessionDbMode = 'existing'
                    $inHost = Read-Host "MySQL 主机地址 (默认: $DbHost)"
                    if ($inHost) { $DbHost = $inHost.Trim() }
                    $inDbPort = Read-Host "MySQL 端口 (默认: $DbPort)"
                    if ($inDbPort) { $DbPort = [int]$inDbPort }
                    $inDbName = Read-Host "数据库名 (默认: $DbName)"
                    if ($inDbName) { $DbName = $inDbName.Trim() }
                    $inDbUser = Read-Host "数据库用户名 (默认: $DbUser)"
                    if ($inDbUser) { $DbUser = $inDbUser.Trim() }
                    $inDbPass = Read-Host "数据库密码"
                    $DbPassword = $inDbPass
                }
                '3' { $script:SessionDbMode = 'none' }
                default { $script:SessionDbMode = 'auto' }
            }
        }
    }
    if (-not $NoPrompt -and -not $script:SessionAcceptEula) {
        $eulaPick = Read-Host "是否同意 Minecraft EULA (${Proto}aka.ms/MinecraftEULA) 并自动写入 eula.txt? [Y/n]"
        if ($eulaPick -notmatch '^(n|no|否)$') { $script:SessionAcceptEula = $true }
    }
}

if ($Mode -eq 'client' -and $ClientMode -eq 'auto' -and $Action -ne 'verify' -and $Action -ne 'rollback') {
    $TargetDir = Install-NeoForgeClient -InputDir $TargetDir
}
$statePath = Join-Path $TargetDir 'myhd2-install-state.json'

if (-not $ManifestPath) {
    $localMan = Join-Path $PSScriptRoot "releases\$ReleaseVersion\manifest.json"
    if (Test-Path $localMan) {
        $ManifestPath = $localMan
    } else {
        $tmpMan = Join-Path $env:TEMP "myhd2-manifest-$ReleaseVersion.json"
        Download-ToStaging -Url "${Proto}${HostGhRaw}/$GitOwner/MyHD2/$ReleaseVersion/releases/$ReleaseVersion/manifest.json" -DestFile $tmpMan
        $ManifestPath = $tmpMan
    }
}
$manifest = Get-Content -Path $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

if ($Action -eq 'rollback') {
    if (-not (Test-Path $statePath)) { throw "未找到安装记录: $statePath" }
    $st = Get-Content $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $bak = $st.lastBackupDir
    if (-not $bak -or -not (Test-Path $bak)) { throw "未找到可回退的备份目录。" }
    Get-ChildItem -Path $bak -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($bak.TrimEnd('\').Length + 1)
        $dst = Join-Path $TargetDir $rel
        Assert-InsideDir -BaseDir $TargetDir -CandidatePath $dst
        Copy-Item $_.FullName $dst -Force
    }
    Write-Ok "已从 $bak 恢复受管文件（未改动数据库、存档与用户配置）。"
    exit 0
}

if ($Action -eq 'verify') {
    if (-not (Test-Path $statePath)) { throw "未找到安装记录: $statePath" }
    $st = Get-Content $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $ok = 0; $bad = 0
    foreach ($p in $st.managedFiles.PSObject.Properties) {
        $fp = Join-Path $TargetDir $p.Name
        if (-not (Test-Path $fp)) { Write-Warn "缺失: $($p.Name)"; $bad++; continue }
        $h = Get-Sha256 $fp
        if ($h -ne $p.Value) { Write-Warn "校验不匹配: $($p.Name)"; $bad++ } else { $ok++ }
    }
    Write-Info "校验完成: 通过=$ok, 异常=$bad"
    if ($bad -gt 0) { exit 1 }
    exit 0
}

New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
$workDir = Join-Path $TargetDir '.myhd2-staging'
$stagingDeps = Join-Path $workDir 'deps'
$builtDir = Join-Path $workDir 'built'
$backupDir = Join-Path $TargetDir (".myhd2-backups\" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $stagingDeps -Force | Out-Null
New-Item -ItemType Directory -Path $builtDir -Force | Out-Null

$resolvedExt = @{}
foreach ($dep in $manifest.externalDependencies) {
    if ($dep.bedrockOnly -and -not $EnableBedrock) { continue }
    $needed = $false
    if ($Mode -eq 'client' -and ($dep.targets -contains 'client')) { $needed = $true }
    if ($Mode -eq 'server' -and (($dep.targets -contains 'proxy') -or ($dep.targets -contains 'destroyer') -or ($dep.targets -contains 'worker-01') -or ($dep.targets -contains 'bedrock-gateway'))) { $needed = $true }
    if (-not $needed) { continue }
    $p = Resolve-ExternalDep -Dep $dep -StagingDir $stagingDeps -LocalDeps $LocalDepsDir
    if ($p) { $resolvedExt[$dep.id] = $p }
}

if ($BuildFromSource) {
    $youerSeed = if ($LocalDepsDir -and (Test-Path (Join-Path $LocalDepsDir 'worker-01\libraries'))) { Join-Path $LocalDepsDir 'worker-01' } else { '' }
    Build-ComponentsFromSource -Manifest $manifest -WorkDir $workDir -BuiltDir $builtDir -StagingDir $stagingDeps -YouerSeedDir $youerSeed
    foreach ($c in $manifest.components) {
        $bf = Join-Path $builtDir $c.artifact
        if (Test-Path $bf) { Save-ToSharedCache -SrcFile $bf -CacheDir $SharedBuiltCache -FileName $c.artifact }
    }
} else {
    $activeTargets = @()
    if ($Mode -eq 'client') {
        $activeTargets = @('client')
    } elseif ($Mode -eq 'server') {
        if ($ServerNodes -eq 'all') { $activeTargets = @('proxy', 'destroyer', 'worker-01') }
        elseif ($ServerNodes -eq 'worker') { $activeTargets = @('worker-01') }
        else { $activeTargets = @($ServerNodes) }
        if ($EnableBedrock) { $activeTargets += 'bedrock-gateway' }
    }
    $reuseBuiltDirs = @($SharedBuiltCache) + @($script:SessionBuiltDirs)
    foreach ($c in $manifest.components) {
        $neededComp = $false
        foreach ($t in $activeTargets) {
            if ($c.targets -contains $t) { $neededComp = $true; break }
        }
        if (-not $neededComp) { continue }
        $dst = Join-Path $builtDir $c.artifact
        $expSha = if ($c.sha256) { [string]$c.sha256 } else { '' }
        $isZipComp = ($c.artifact -match '\.(jar|zip)$')
        $needDl = $true
        if (Test-Path $dst) {
            if (Test-ValidCachedArtifact -Path $dst -ExpectedSha256 $expSha -ExpectZip:$isZipComp) {
                $needDl = $false
                Save-ToSharedCache -SrcFile $dst -CacheDir $SharedBuiltCache -FileName $c.artifact
            } else {
                Write-Warn "检测到损坏或不完整的组件缓存，将重新下载: $($c.artifact)"
                Remove-Item -Path $dst -Force -ErrorAction SilentlyContinue
            }
        }
        if ($needDl) {
            if (Try-ReuseFromCache -FileName $c.artifact -DestFile $dst -CandidateDirs $reuseBuiltDirs -ExpectedSha256 $expSha -ExpectZip:$isZipComp) {
                $needDl = $false
                Save-ToSharedCache -SrcFile $dst -CacheDir $SharedBuiltCache -FileName $c.artifact
            }
        }
        if ($needDl) {
            $relUrl = "${Proto}${HostGitHub}/$GitOwner/MyHD2/releases/download/$ReleaseVersion/$($c.artifact)"
            Download-ToStaging -Url $relUrl -DestFile $dst -ExpectedSha256 $expSha -ExpectZip:$isZipComp
            Save-ToSharedCache -SrcFile $dst -CacheDir $SharedBuiltCache -FileName $c.artifact
        }
    }
}
if ($script:SessionDepsDirs -notcontains $stagingDeps) { $script:SessionDepsDirs += $stagingDeps }
if ($script:SessionBuiltDirs -notcontains $builtDir) { $script:SessionBuiltDirs += $builtDir }

$managedFiles = @{}

if ($Mode -eq 'server') {
    $nodes = @()
    if ($ServerNodes -eq 'all') { $nodes = @('proxy', 'destroyer', 'worker-01') }
    elseif ($ServerNodes -eq 'worker') { $nodes = @('worker-01') }
    else { $nodes = @($ServerNodes) }
    if ($EnableBedrock) { $nodes += 'bedrock-gateway' }

    foreach ($n in $nodes) {
        $ndir = Join-Path $TargetDir $n
        New-Item -ItemType Directory -Path $ndir -Force | Out-Null
        foreach ($c in $manifest.components) {
            if ($c.targets -contains $n) {
                $src = Join-Path $builtDir $c.artifact
                if (Test-Path $src) {
                    Copy-ManagedFile -Src $src -Dst (Join-Path $ndir $c.relativePath) -TargetRoot $TargetDir -BackupDir $backupDir -StateFiles $managedFiles
                }
            }
        }
        foreach ($dep in $manifest.externalDependencies) {
            if (($dep.targets -contains $n) -and $resolvedExt.ContainsKey($dep.id)) {
                Copy-ManagedFile -Src $resolvedExt[$dep.id] -Dst (Join-Path $ndir $dep.relativePath) -TargetRoot $TargetDir -BackupDir $backupDir -StateFiles $managedFiles
            }
        }
    }

    $fwdSecret = [guid]::NewGuid().ToString('N')
    $ctlSecret = [guid]::NewGuid().ToString('N')
    $dbInfo = @{
        enabled = $false
        managed = $false
        host = $DbHost
        port = $DbPort
        database = $DbName
        username = $DbUser
        password = $DbPassword
        initializedNew = $false
    }

    if ($nodes -contains 'proxy') {
        if ($script:SessionDbMode -eq 'auto') {
            $dbInfo = Install-DedicatedMySQL -TargetRoot $TargetDir -StagingDepsDir $stagingDeps -LocalDeps $LocalDepsDir -Port $DbPort -DatabaseName $DbName -UserName $DbUser -Password $DbPassword
        } elseif ($script:SessionDbMode -eq 'existing') {
            $dbInfo.enabled = $true
            $dbInfo.managed = $false
        }
    }

    $onlineModeEnabled = [bool]$OnlineMode
    if ($nodes -contains 'proxy') {
        $pDir = Join-Path $TargetDir 'proxy'
        if (-not (Test-Path (Join-Path $pDir 'forwarding.secret'))) {
            Write-Utf8NoBom (Join-Path $pDir 'forwarding.secret') $fwdSecret
        } else {
            $fwdSecret = (Get-Content (Join-Path $pDir 'forwarding.secret') -Raw).Trim()
        }
        $vToml = Join-Path $pDir 'velocity.toml'
        $shouldWriteVToml = (-not (Test-Path $vToml))
        if (-not $shouldWriteVToml) {
            $oldVText = Get-Content -Path $vToml -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if (($oldVText -match 'config-version\s*=\s*"2\.7"') -and ($oldVText -notmatch 'announce-forge')) {
                $bakVT = Join-Path $backupDir 'proxy\velocity.toml'
                $bakVTP = Split-Path -Parent $bakVT
                if (-not (Test-Path $bakVTP)) { New-Item -ItemType Directory -Path $bakVTP -Force | Out-Null }
                Copy-Item -Path $vToml -Destination $bakVT -Force
                $shouldWriteVToml = $true
                Write-Info "检测到旧版 velocity.toml，已备份并升级至正式服配置模板（含 announce-forge 与 packet-limiter）。"
            } elseif ($oldVText -match '(?m)^online-mode\s*=\s*true\b') {
                $onlineModeEnabled = $true
            }
        }
        $onlineStr = if ($onlineModeEnabled) { 'true' } else { 'false' }
        if ($shouldWriteVToml) {
            Write-Utf8NoBom $vToml @"
# Config version. Do not change this
config-version = "2.8"

bind = "0.0.0.0:$ProxyPort"
motd = "<#ff8c00>MyHD2 Network"
show-max-players = 20
online-mode = $onlineStr
force-key-authentication = false
prevent-client-proxy-connections = false
player-info-forwarding-mode = "modern"
forwarding-secret-file = "forwarding.secret"
announce-forge = true
kick-existing-players = false
ping-passthrough = "DISABLED"
sample-players-in-ping = false
enable-player-address-logging = true

[packet-limiter]
interval = 7
packets-per-second = -1
bytes-per-second = -1
decompressed-bytes-per-second = 5242880

[servers]
destroyer = "127.0.0.1:$DestroyerPort"
worker-01 = "127.0.0.1:$WorkerPort"
try = [
    "destroyer"
]

[forced-hosts]

[advanced]
compression-threshold = 256
compression-level = -1
login-ratelimit = 3000
connection-timeout = 5000
read-timeout = 30000
haproxy-protocol = false
tcp-fast-open = false
bungee-plugin-message-channel = true
show-ping-requests = false
failover-on-unexpected-server-disconnect = true
announce-proxy-commands = true
log-command-executions = false
log-player-connections = true
accepts-transfers = false
enable-reuse-port = false
command-rate-limit = 50
forward-commands-if-rate-limited = true
kick-after-rate-limited-commands = 0
tab-complete-rate-limit = 10
kick-after-rate-limited-tab-completes = 0

[query]
enabled = false
port = $ProxyPort
map = "Velocity"
show-plugins = false
"@
        } elseif ($OnlineMode) {
            $curVText = Get-Content -Path $vToml -Raw -Encoding UTF8
            $newVText = [regex]::Replace($curVText, '(?m)^online-mode\s*=\s*(true|false)', 'online-mode = true')
            Write-Utf8NoBom $vToml $newVText
        }
        $proxyCfg = Join-Path $pDir 'plugins\hd2proxy\config.yml'
        $shouldWriteProxyCfg = (-not (Test-Path $proxyCfg))
        if (-not $shouldWriteProxyCfg) {
            $existingProxyText = Get-Content -Path $proxyCfg -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($existingProxyText -match 'secret:\s*"([^"]+)"') {
                $ctlSecret = $Matches[1]
            }
            $isOldStub = ($existingProxyText -notmatch 'proxyPort:') -and ($existingProxyText -match 'workerControlUrl:')
            $needsDbUpgrade = $dbInfo.enabled -and ($existingProxyText -notmatch 'jdbcUrl:') -and ($existingProxyText -match 'enabled:\s*false')
            if ($isOldStub -or $needsDbUpgrade) {
                $bakCfg = Join-Path $backupDir 'proxy\plugins\hd2proxy\config.yml'
                $bakParent = Split-Path -Parent $bakCfg
                if (-not (Test-Path $bakParent)) { New-Item -ItemType Directory -Path $bakParent -Force | Out-Null }
                Copy-Item -Path $proxyCfg -Destination $bakCfg -Force
                $shouldWriteProxyCfg = $true
                Write-Info "检测到旧版 hd2proxy/config.yml，已备份并自动更新为正式服配置模板。"
            }
        }
        if ($shouldWriteProxyCfg) {
            $dbYamlBlock = if ($dbInfo.enabled) {
                $jdbcUrl = "jdbc:mysql://$($dbInfo.host):$($dbInfo.port)/$($dbInfo.database)?useSSL=false&allowPublicKeyRetrieval=true&serverTimezone=UTC&characterEncoding=utf8"
@"
database:
  enabled: true
  jdbcUrl: "$jdbcUrl"
  username: "$($dbInfo.username)"
  password: "$($dbInfo.password)"
  minimumIdle: 1
  maximumPoolSize: 4
  connectionTimeoutMs: 5000
"@
            } else {
@"
database:
  enabled: false
"@
            }
            Write-Utf8NoBom $proxyCfg @"
# HD2Proxy configuration (MyHD2)
control:
  proxyPort: $ControlProxyPort
  workerPort: $ControlGamePort
  secret: "$ctlSecret"
workerIds: "worker-01"
workerCapacity: 5
destroyerName: "destroyer"
operations:
  batch: "full"
$dbYamlBlock
"@
        }
        $detectedJava = ''
        try { $detectedJava = Resolve-JavaExe } catch {}
        $allowOfflineFlag = if ($onlineModeEnabled) { 'false' } else { 'true' }
        $proxyJvmFlags = "-Xms512M -Xmx1G -Dfile.encoding=UTF-8 -Dvelocity.max-known-packs=512 -Dmyhd2.bedrock.production=true -Dmyhd2.bedrock.allowOfflineJava=$allowOfflineFlag"
        Write-Utf8NoBom (Join-Path $pDir 'start-proxy.bat') (New-NodeStartBat -JavaHint $detectedJava -JvmFlags $proxyJvmFlags -JarName 'velocity.jar' -ExtraArgs '') -CrLf
    }

    $detectedJava = ''
    try { $detectedJava = Resolve-JavaExe } catch {}
    $serverTaczDirs = @()
    foreach ($bn in @(
        @{name='destroyer'; port=$DestroyerPort; role='DESTROYER'; levelType='minecraft\:normal'; viewDist=10; genSettings='{}'},
        @{name='worker-01'; port=$WorkerPort; role='MISSION_WORKER'; levelType='minecraft\:flat'; viewDist=10; genSettings='{"layers"\:[{"block"\:"minecraft\:bedrock","height"\:1},{"block"\:"minecraft\:dirt","height"\:2},{"block"\:"minecraft\:grass_block","height"\:1}],"biome"\:"minecraft\:plains","features"\:false,"lakes"\:false}'}
    )) {
        if ($nodes -contains $bn.name) {
            $bDir = Join-Path $TargetDir $bn.name
            New-Item -ItemType Directory -Path (Join-Path $bDir 'tacz') -Force | Out-Null
            $serverTaczDirs += (Join-Path $bDir 'tacz')
            if ($script:SessionAcceptEula -and -not (Test-Path (Join-Path $bDir 'eula.txt'))) {
                Write-Utf8NoBom (Join-Path $bDir 'eula.txt') "eula=true`n"
            }
            $sp = Join-Path $bDir 'server.properties'
            if (-not (Test-Path $sp)) {
                Write-Utf8NoBom $sp @"
accepts-transfers=false
allow-flight=false
allow-nether=true
broadcast-console-to-ops=true
broadcast-rcon-to-ops=false
difficulty=easy
enable-command-block=false
enable-jmx-monitoring=false
enable-query=false
enable-rcon=false
enable-status=true
enforce-secure-profile=false
enforce-whitelist=false
entity-broadcast-range-percentage=100
force-gamemode=false
function-permission-level=2
gamemode=survival
generate-structures=true
generator-settings=$($bn.genSettings)
hardcore=false
hide-online-players=false
level-name=world
level-type=$($bn.levelType)
log-ips=true
max-chained-neighbor-updates=1000000
max-players=20
max-tick-time=60000
motd=MyHD2 $($bn.role)
network-compression-threshold=256
online-mode=false
op-permission-level=4
player-idle-timeout=0
prevent-proxy-connections=false
pvp=true
rate-limit=0
region-file-compression=deflate
require-resource-pack=false
server-ip=127.0.0.1
server-port=$($bn.port)
simulation-distance=10
spawn-animals=true
spawn-monsters=true
spawn-npcs=true
spawn-protection=16
sync-chunk-writes=true
use-native-transport=true
view-distance=$($bn.viewDist)
white-list=false
"@
            }
            $gCfg = Join-Path $bDir 'plugins\HD2Game\config.yml'
            $shouldWriteGameCfg = (-not (Test-Path $gCfg))
            if (-not $shouldWriteGameCfg) {
                $existingGameText = Get-Content -Path $gCfg -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
                if (($existingGameText -notmatch 'proxyPort:') -and ($existingGameText -match 'controlUrl:')) {
                    $bakGCfg = Join-Path $backupDir "$($bn.name)\plugins\HD2Game\config.yml"
                    $bakGParent = Split-Path -Parent $bakGCfg
                    if (-not (Test-Path $bakGParent)) { New-Item -ItemType Directory -Path $bakGParent -Force | Out-Null }
                    Copy-Item -Path $gCfg -Destination $bakGCfg -Force
                    $shouldWriteGameCfg = $true
                }
            }
            if ($shouldWriteGameCfg) {
                Write-Utf8NoBom $gCfg @"
# HD2Game configuration (MyHD2)
server:
  id: $($bn.name)
  role: $($bn.role)

control:
  secret: "$ctlSecret"
  proxyPort: $ControlProxyPort
  workerPort: $ControlGamePort

mission:
  platformY: 100
"@
            }
            $nvCfg = Join-Path $bDir 'config\neovelocity-common.toml'
            $shouldWriteNvCfg = (-not (Test-Path $nvCfg))
            if (-not $shouldWriteNvCfg) {
                $oldNvText = Get-Content -Path $nvCfg -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
                if ($oldNvText -notmatch '\[forwarding\]') {
                    $bakNv = Join-Path $backupDir "$($bn.name)\config\neovelocity-common.toml"
                    $bakNvP = Split-Path -Parent $bakNv
                    if (-not (Test-Path $bakNvP)) { New-Item -ItemType Directory -Path $bakNvP -Force | Out-Null }
                    Copy-Item -Path $nvCfg -Destination $bakNv -Force
                    $shouldWriteNvCfg = $true
                }
            }
            if ($shouldWriteNvCfg) {
                Write-Utf8NoBom $nvCfg @"
[forwarding]
	forwarding-secret = "$fwdSecret"
	forwarding-secret-type = "IN_LINE"

[compatibility]
	login-custom-packet-catchall = true
"@
            }
            $paperGlobal = Join-Path $bDir 'paper-config\paper-global.yml'
            if (-not (Test-Path $paperGlobal)) {
                Write-Utf8NoBom $paperGlobal @"
_version: 29
chunk-loading-advanced:
  auto-config-send-distance: true
  player-max-concurrent-chunk-generates: 0
  player-max-concurrent-chunk-loads: 0
chunk-loading-basic:
  player-max-chunk-generate-rate: -1.0
  player-max-chunk-load-rate: 100.0
  player-max-chunk-send-rate: 75.0
collisions:
  enable-player-collisions: true
  send-full-pos-for-hard-colliding-entities: true
misc:
  fix-entity-position-desync: true
  load-permissions-yml-before-plugins: true
  max-joins-per-tick: 5
packet-limiter:
  all-packets:
    action: KICK
    interval: 7.0
    max-packet-rate: 8192.0
  kick-message: <red><lang:disconnect.exceeded_packet_rate>
  overrides:
    ServerboundPlaceRecipePacket:
      action: DROP
      interval: 4.0
      max-packet-rate: 5.0
proxies:
  bungee-cord:
    online-mode: true
  proxy-protocol: false
  velocity:
    enabled: true
    online-mode: true
    secret: $fwdSecret
"@
            }
            $coreToml = Join-Path $bDir 'config\hd2core-common.toml'
            if (-not (Test-Path $coreToml)) {
                Write-Utf8NoBom $coreToml @"
[protocol]
	disconnectOnMismatch = true
	logSuccessfulHandshake = true
"@
            }
            $physToml = Join-Path $bDir 'config\hd2enemies-physics.toml'
            if (-not (Test-Path $physToml)) {
                Write-Utf8NoBom $physToml @"
backend = "articulated"
meshHitEnabled = true
ordinaryMeshEnabled = true
autoTakeover = true
"@
            }
            $missionToml = Join-Path $bDir 'config\hd2mission-common.toml'
            if (-not (Test-Path $missionToml)) {
                Write-Utf8NoBom $missionToml @"
enableDive = true

[life]
	enabled = true
	baseReinforcements = 5
	reinforcementsPerPlayer = 1
	emergencyAutoReinforce = true
	autoReinforceDelayTicks = 60
	maxPendingReinforces = 4
	spawnProtectionTicks = 60
	wipeConfirmDelayTicks = 40
	podTimeoutTicks = 600
	podSpawnAltitude = 60.0
	safeLandingAttempts = 24
	supplyReplenishDelayTicks = 1800

[fieldMedic]
	enabled = true
	capacity = 4
	windupTicks = 8
	effectTicks = 70
	recoveryTicks = 6
	cooldownTicks = 60
	reinforceCount = 4
	diveCancelsWindup = true

[orbit]
	nearbyThresholdKm = 50.0
	samePlanetMinMs = 4500
	samePlanetMaxMs = 11500
	warpDurationMs = 9000
	cameraShakeScale = 1.0
	useLegacyBoardingCopy = false
"@
            }
            $supplyToml = Join-Path $bDir 'config\hd2mission-supply.toml'
            if (-not (Test-Path $supplyToml)) {
                Write-Utf8NoBom $supplyToml @"
[supply]
	enabled = true
	refundFailedDelivery = true
	teamCooldownTicks = 1600
	stimChargesPerBox = 2
	podHealth = 300
	podArmor = 0.5
"@
            }
            $sableToml = Join-Path $bDir 'config\sable-common.toml'
            Set-SableUdpDisabled -ConfigPath $sableToml
            $nodeJvmFlags = "-Xms2G -Xmx4G -Dfile.encoding=UTF-8 -Dhd2enemies.combat=true -Dmyhd2.bedrock.production=true -Dmyhd2.bedrock.combat=true -Dmyhd2.bedrock.low=true -Dmyhd2.bedrock.node=$($bn.name)"
            Write-Utf8NoBom (Join-Path $bDir "start-$($bn.name).bat") (New-NodeStartBat -JavaHint $detectedJava -JvmFlags $nodeJvmFlags -JarName 'youer-1.21.1-9fc7b42a-server.jar' -ExtraArgs 'nogui') -CrLf
        }
    }

    if ($nodes -contains 'bedrock-gateway') {
        $bgDir = Join-Path $TargetDir 'bedrock-gateway'
        Write-Utf8NoBom (Join-Path $bgDir 'start-bedrock-gateway.bat') (New-NodeStartBat -JavaHint $detectedJava -JvmFlags '-Xms256M -Xmx512M -Dfile.encoding=UTF-8' -JarName 'ViaProxy-3.5.1.jar' -ExtraArgs 'cli') -CrLf
    }

    $allBatLines = @(
        '@echo off',
        'setlocal EnableExtensions',
        'chcp 65001 >nul',
        'title MyHD2 - Start All',
        'cd /d "%~dp0"',
        'echo ========================================',
        'echo   MyHD2 服务端一键启动器',
        'echo ========================================'
    )
    $effDbPort = if ($dbInfo.port -gt 0) { $dbInfo.port } else { $DbPort }
    $effDbHost = if ($dbInfo.host) { $dbInfo.host } else { '127.0.0.1' }
    if ($dbInfo.managed -or (Test-Path (Join-Path $TargetDir 'mysql\start-mysql.bat'))) {
        $allBatLines += "netstat -ano -p tcp | findstr /c:`":$effDbPort `" | findstr /c:`"LISTENING`" >nul 2>&1"
        $allBatLines += 'if not errorlevel 1 goto :mysql_up'
        $allBatLines += "echo [启动] 专用 MySQL 数据库 127.0.0.1:$effDbPort ..."
        $allBatLines += 'start "MyHD2-MySQL" /D "%~dp0mysql" cmd /k start-mysql.bat'
        $allBatLines += "echo [等待] 等待 MySQL 端口 $effDbPort 就绪，最多 60 秒..."
        $allBatLines += "powershell -NoProfile -Command `"`$ok=`$false; for(`$i=0;`$i -lt 60;`$i++){ try{ `$c=New-Object System.Net.Sockets.TcpClient('127.0.0.1',$effDbPort); `$c.Close(); `$ok=`$true; break } catch { Start-Sleep -Seconds 1 } }; if(-not `$ok){ exit 1 }`""
        $allBatLines += 'if errorlevel 1 goto :mysql_warn'
        $allBatLines += "echo [就绪] MySQL $effDbPort 已就绪。"
        $allBatLines += 'goto :step_destroyer'
        $allBatLines += ':mysql_up'
        $allBatLines += "echo [跳过] 专用 MySQL 数据库 $effDbPort 已在运行。"
        $allBatLines += 'goto :step_destroyer'
        $allBatLines += ':mysql_warn'
        $allBatLines += "echo [警告] 等待 MySQL $effDbPort 超时，请检查 MyHD2-MySQL 窗口日志！"
    } elseif ($dbInfo.enabled -and ($effDbHost -eq '127.0.0.1' -or $effDbHost -eq 'localhost')) {
        $allBatLines += "netstat -ano -p tcp | findstr /c:`":$effDbPort `" | findstr /c:`"LISTENING`" >nul 2>&1"
        $allBatLines += 'if errorlevel 1 goto :ext_mysql_warn'
        $allBatLines += "echo [就绪] 检测到本地 MySQL ${effDbHost}:${effDbPort} 已在运行。"
        $allBatLines += 'goto :step_destroyer'
        $allBatLines += ':ext_mysql_warn'
        $allBatLines += "echo [警告] 未检测到本地 MySQL ${effDbHost}:${effDbPort} 在运行，请先启动你的 MySQL 服务，否则 Proxy 将降级为 database disabled！"
    }
    $allBatLines += ':step_destroyer'
    if ($nodes -contains 'destroyer') {
        $allBatLines += "netstat -ano -p tcp | findstr /c:`":$DestroyerPort `" | findstr /c:`"LISTENING`" >nul 2>&1"
        $allBatLines += 'if not errorlevel 1 goto :destroyer_up'
        $allBatLines += 'echo [启动] Destroyer 舰桥节点...'
        $allBatLines += 'start "MyHD2-Destroyer" /D "%~dp0destroyer" cmd /k start-destroyer.bat'
        $allBatLines += 'goto :step_worker'
        $allBatLines += ':destroyer_up'
        $allBatLines += "echo [跳过] Destroyer $DestroyerPort 已在运行。"
    }
    $allBatLines += ':step_worker'
    if ($nodes -contains 'worker-01') {
        $allBatLines += "netstat -ano -p tcp | findstr /c:`":$WorkerPort `" | findstr /c:`"LISTENING`" >nul 2>&1"
        $allBatLines += 'if not errorlevel 1 goto :worker_up'
        $allBatLines += 'echo [启动] Worker-01 任务节点...'
        $allBatLines += 'start "MyHD2-Worker-01" /D "%~dp0worker-01" cmd /k start-worker-01.bat'
        $allBatLines += 'goto :step_proxy'
        $allBatLines += ':worker_up'
        $allBatLines += "echo [跳过] Worker-01 $WorkerPort 已在运行。"
    }
    $allBatLines += ':step_proxy'
    if ($nodes -contains 'proxy') {
        $allBatLines += 'timeout /t 3 /nobreak >nul'
        $allBatLines += "netstat -ano -p tcp | findstr /c:`":$ProxyPort `" | findstr /c:`"LISTENING`" >nul 2>&1"
        $allBatLines += 'if not errorlevel 1 goto :proxy_up'
        $allBatLines += 'echo [启动] Velocity 代理节点...'
        $allBatLines += 'start "MyHD2-Proxy" /D "%~dp0proxy" cmd /k start-proxy.bat'
        $allBatLines += 'goto :step_bedrock'
        $allBatLines += ':proxy_up'
        $allBatLines += "echo [跳过] Velocity $ProxyPort 已在运行。"
    }
    $allBatLines += ':step_bedrock'
    if ($nodes -contains 'bedrock-gateway') {
        $allBatLines += 'echo [启动] Bedrock Gateway 基岩网关...'
        $allBatLines += 'start "MyHD2-BedrockGateway" /D "%~dp0bedrock-gateway" cmd /k start-bedrock-gateway.bat'
    }
    $allBatLines += 'echo.'
    $allBatLines += "echo [就绪] Java 客户端连接地址: 127.0.0.1:$ProxyPort"
    if ($dbInfo.enabled) {
        $allBatLines += "echo [就绪] MySQL 数据库: ${effDbHost}:${effDbPort} / 库: $($dbInfo.database)"
    }
    if ($nodes -contains 'bedrock-gateway') {
        $allBatLines += 'echo [就绪] 基岩版连接端口: 19132 UDP'
    }
    $allBatLines += 'echo 提示：首次启动前请确认各节点目录下 eula.txt 中已设置 eula=true，且 Velocity 日志输出 database enabled=true。'
    $allBatLines += 'pause'
    Write-Utf8NoBom (Join-Path $TargetDir 'start-all.bat') (($allBatLines -join "`r`n") + "`r`n") -CrLf

    $installedGunCount = 0
    $gunSrc = $script:SessionGunpackPath
    if (-not $gunSrc -and $LocalDepsDir) {
        $candTacz = Join-Path $LocalDepsDir 'tacz'
        if (Test-Path $candTacz) { $gunSrc = $candTacz }
    }
    if ($gunSrc -and $serverTaczDirs.Count -gt 0) {
        $installedGunCount = Install-Gunpack -SourcePath $gunSrc -TaczDirs $serverTaczDirs
    }

    Write-Ok "服务端安装完成: $TargetDir"
    Write-Ok "已生成一键启动脚本: $(Join-Path $TargetDir 'start-all.bat')"

    if (-not $NoPrompt -and -not $DryRun -and ($nodes -contains 'proxy')) {
        Write-Host ""
        $askOnline = Read-Host "是否开启正版验证 (online-mode)？开启后仅允许 Mojang 正版账号登录 [y/N]"
        $vTomlPost = Join-Path $TargetDir 'proxy\velocity.toml'
        $pBatPost = Join-Path $TargetDir 'proxy\start-proxy.bat'
        if ($askOnline -match '^(y|yes|是)$') {
            $onlineModeEnabled = $true
            if (Test-Path $vTomlPost) {
                $vt = Get-Content -Path $vTomlPost -Raw -Encoding UTF8
                $vt = [regex]::Replace($vt, '(?m)^online-mode\s*=\s*(true|false)', 'online-mode = true')
                Write-Utf8NoBom $vTomlPost $vt
            }
            if (Test-Path $pBatPost) {
                $pb = Get-Content -Path $pBatPost -Raw -Encoding UTF8
                $pb = $pb -replace '-Dmyhd2\.bedrock\.allowOfflineJava=true', '-Dmyhd2.bedrock.allowOfflineJava=false'
                Write-Utf8NoBom $pBatPost $pb -CrLf
            }
            Write-Ok "已开启正版验证 (proxy\velocity.toml: online-mode = true；后端节点保持 modern 转发)。"
        } else {
            $onlineModeEnabled = $false
            if (Test-Path $vTomlPost) {
                $vt = Get-Content -Path $vTomlPost -Raw -Encoding UTF8
                $vt = [regex]::Replace($vt, '(?m)^online-mode\s*=\s*(true|false)', 'online-mode = false')
                Write-Utf8NoBom $vTomlPost $vt
            }
            if (Test-Path $pBatPost) {
                $pb = Get-Content -Path $pBatPost -Raw -Encoding UTF8
                $pb = $pb -replace '-Dmyhd2\.bedrock\.allowOfflineJava=false', '-Dmyhd2.bedrock.allowOfflineJava=true'
                Write-Utf8NoBom $pBatPost $pb -CrLf
            }
            Write-Info "正版验证已关闭 (online-mode = false)，如需开启可随时修改 proxy\velocity.toml。"
        }
    }
}

if ($Mode -eq 'client') {
    New-Item -ItemType Directory -Path (Join-Path $TargetDir 'mods') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $TargetDir 'resourcepacks') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $TargetDir 'tacz') -Force | Out-Null

    foreach ($c in $manifest.components) {
        if ($c.targets -contains 'client') {
            $src = Join-Path $builtDir $c.artifact
            if (Test-Path $src) {
                Copy-ManagedFile -Src $src -Dst (Join-Path $TargetDir $c.relativePath) -TargetRoot $TargetDir -BackupDir $backupDir -StateFiles $managedFiles
            }
        }
    }
    foreach ($dep in $manifest.externalDependencies) {
        if (($dep.targets -contains 'client') -and $resolvedExt.ContainsKey($dep.id)) {
            Copy-ManagedFile -Src $resolvedExt[$dep.id] -Dst (Join-Path $TargetDir $dep.relativePath) -TargetRoot $TargetDir -BackupDir $backupDir -StateFiles $managedFiles
        }
    }

    $installedGunCount = 0
    $gunSrc = $script:SessionGunpackPath
    if (-not $gunSrc -and $LocalDepsDir) {
        $candTacz = Join-Path $LocalDepsDir 'tacz'
        if (Test-Path $candTacz) { $gunSrc = $candTacz }
    }
    if ($gunSrc) {
        $installedGunCount = Install-Gunpack -SourcePath $gunSrc -TaczDirs @((Join-Path $TargetDir 'tacz'))
    }

    $cliCoreToml = Join-Path $TargetDir 'config\hd2core-common.toml'
    if (-not (Test-Path $cliCoreToml)) {
        Write-Utf8NoBom $cliCoreToml @"
[protocol]
	disconnectOnMismatch = true
	logSuccessfulHandshake = true
"@
    }
    $cliPhysToml = Join-Path $TargetDir 'config\hd2enemies-physics.toml'
    if (-not (Test-Path $cliPhysToml)) {
        Write-Utf8NoBom $cliPhysToml @"
backend = "articulated"
meshHitEnabled = true
ordinaryMeshEnabled = true
autoTakeover = true
"@
    }
    $cliMissionToml = Join-Path $TargetDir 'config\hd2mission-common.toml'
    if (-not (Test-Path $cliMissionToml)) {
        Write-Utf8NoBom $cliMissionToml @"
enableDive = true

[life]
	enabled = true
	baseReinforcements = 5
	reinforcementsPerPlayer = 1
	emergencyAutoReinforce = true
	autoReinforceDelayTicks = 60
	maxPendingReinforces = 4
	spawnProtectionTicks = 60
	wipeConfirmDelayTicks = 40
	podTimeoutTicks = 600
	podSpawnAltitude = 60.0
	safeLandingAttempts = 24
	supplyReplenishDelayTicks = 1800

[fieldMedic]
	enabled = true
	capacity = 4
	windupTicks = 8
	effectTicks = 70
	recoveryTicks = 6
	cooldownTicks = 60
	reinforceCount = 4
	diveCancelsWindup = true

[orbit]
	nearbyThresholdKm = 50.0
	samePlanetMinMs = 4500
	samePlanetMaxMs = 11500
	warpDurationMs = 9000
	cameraShakeScale = 1.0
	useLegacyBoardingCopy = false
"@
    }
    $cliSupplyToml = Join-Path $TargetDir 'config\hd2mission-supply.toml'
    if (-not (Test-Path $cliSupplyToml)) {
        Write-Utf8NoBom $cliSupplyToml @"
[supply]
	enabled = true
	refundFailedDelivery = true
	teamCooldownTicks = 1600
	stimChargesPerBox = 2
	podHealth = 300
	podArmor = 0.5
"@
    }
    $cliSableToml = Join-Path $TargetDir 'config\sable-common.toml'
    Set-SableUdpDisabled -ConfigPath $cliSableToml
    $priorKeybindsPreset = ''
    if (Test-Path $statePath -PathType Leaf) {
        try {
            $prevSt = Get-Content -Path $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($prevSt -and $prevSt.keybindsPreset) { $priorKeybindsPreset = [string]$prevSt.keybindsPreset }
        } catch {}
    }
    $applyKeyPreset = ($priorKeybindsPreset -ne 'myhd2-network-v1')
    $cliOptRes = Configure-ClientOptions -GameDir $TargetDir -PackEntry 'file/HD2Deck-R3.1.zip' -BackupDir $backupDir -ApplyKeybindPreset $applyKeyPreset

    $rpNote = if ($cliOptRes.resourcePackEnabled) {
        "资源包 HD2Deck-R3.1.zip 已自动写入 options.txt 并启用，启动游戏后自动加载（无需手动切换）。"
    } else {
        "进入游戏后请在资源包中启用 HD2Deck-R3.1.zip。"
    }
    $keyNote = "默认键位已自动对齐 MyHD2 预设（冲刺 Shift / 战术装备 Left Ctrl / 扑倒 Left Alt / 蹲伏 C / 治疗针 V / 手雷 G / 标记 Q / 近战 F / 开火模式 J / 切镜 K / 副手 I / 潜行 ' 等）。"
    $launchGuide = if ($ClientMode -eq 'auto') {
@"
MyHD2 Java 客户端自动安装完成 ($ReleaseVersion)
1. NeoForge $NeoForgeVersion 与 MyHD2 Mod 已安装至本版本目录：$TargetDir
2. 在启动器（PCL2 / HMCL / BakaXL / 官方启动器）中刷新版本列表，选择 neoforge-$NeoForgeVersion，开启「版本隔离」并选择 **Java 21**。
3. HD2Enemies 联机战斗同步通道已默认开启，无需再手动配置任何额外 JVM 参数。
4. $rpNote
5. $keyNote
6. 如需绝地潜兵枪包，可重新运行安装脚本并提供已解压的枪包文件夹或 .zip，或手动放入本目录的 tacz/ 文件夹。
"@
    } else {
@"
MyHD2 Java 客户端 Mod 补齐完成 ($ReleaseVersion)
1. 已向本目录安装 MyHD2 全部客户端 Mod 与资源包：$TargetDir
2. 请确认该版本为 Minecraft 1.21.1 + NeoForge $NeoForgeVersion（开启「版本隔离」并使用 **Java 21**）。
3. HD2Enemies 联机战斗同步通道已默认开启，无需再手动配置任何额外 JVM 参数。
4. $rpNote
5. $keyNote
6. 如需绝地潜兵枪包，可重新运行安装脚本并提供已解压的枪包文件夹或 .zip，或手动放入本目录的 tacz/ 文件夹。
"@
    }
    Write-Utf8NoBom (Join-Path $TargetDir 'README-LAUNCH.txt') $launchGuide
    Write-Ok "Java 客户端实例已就绪: $TargetDir"
}

if (-not $DryRun) {
    $stateObj = @{
        product = $manifest.product
        releaseVersion = $ReleaseVersion
        mode = $Mode
        installedUtc = (Get-Date).ToUniversalTime().ToString('o')
        lastBackupDir = $backupDir
        managedFiles = $managedFiles
    }
    if ($Mode -eq 'client') {
        $stateObj['keybindsPreset'] = 'myhd2-network-v1'
    }
    Write-Utf8NoBom $statePath ($stateObj | ConvertTo-Json -Depth 5)
}

$script:InstalledModes += $Mode
Show-Credits

$missingGunpack = ($installedGunCount -le 0)
$missingGeckoMesh = (-not $resolvedExt.ContainsKey('geckomesh'))
if ($missingGunpack -or $missingGeckoMesh) {
    Write-Host "------------------------------------" -ForegroundColor Yellow
    Write-Host "[提示] 以下第三方组件未自动安装，请前往官方页面手动下载：" -ForegroundColor Yellow
    if ($missingGunpack) {
        $zetaUrl = "${Proto}${HostCurseForge}/minecraft/customization/tacz-helldivers-escalation-of-freedom"
        Write-Host "  1. 绝地潜兵枪包 ([TaCZ] Helldivers: Escalation of Freedom，作者: zeta2002 / Alumite / Rhodes_koei / RABasya) —— 尚未安装" -ForegroundColor Yellow
        Write-Host "     官方下载: $zetaUrl"
        Write-Host "     安装方式: 放入 tacz/ 目录，或重新运行脚本拖入已解压的枪包文件夹 / .zip"
    }
    if ($missingGeckoMesh) {
        $gmUrl = "${Proto}${HostCurseForge}/minecraft/mc-mods/geckomesh"
        Write-Host "  2. 壁虎网 (GeckoMesh) —— 尚未安装" -ForegroundColor Yellow
        Write-Host "     官方下载: $gmUrl"
        Write-Host "     安装方式: 将 JAR 放入 mods/ 目录（如已有本地文件可通过 -LocalDepsDir 导入）"
    }
    Write-Host "------------------------------------" -ForegroundColor Yellow
    Write-Host ""
}

if ($NoPrompt) { break }

Write-Host "====================================" -ForegroundColor Green
if ($Mode -eq 'server') {
    Write-Host "  服务端已安装完毕！" -ForegroundColor Green
    Write-Host "  安装目录: $TargetDir"
    Write-Host "  一键启动: $(Join-Path $TargetDir 'start-all.bat')"
    $authTag = if ($onlineModeEnabled) { "已开启 (online-mode = true)" } else { "未开启 (online-mode = false)" }
    Write-Host "  正版验证: $authTag"
    if ($dbInfo -and $dbInfo.enabled) {
        $dbTag = if ($dbInfo.managed) { "专用 MySQL $($dbInfo.host):$($dbInfo.port) (库: $($dbInfo.database))" } else { "外部 MySQL $($dbInfo.host):$($dbInfo.port) (库: $($dbInfo.database))" }
        Write-Host "  数据库已配置: $dbTag"
    } else {
        Write-Host "  数据库状态: 未启用（降级模式，可在 proxy\plugins\hd2proxy\config.yml 中开启）" -ForegroundColor Yellow
    }
} else {
    Write-Host "  Java 客户端已安装完毕！" -ForegroundColor Green
    Write-Host "  版本目录: $TargetDir"
}
Write-Host "====================================" -ForegroundColor Green
Write-Host ""

if ($Mode -eq 'server' -and ($script:InstalledModes -notcontains 'client')) {
    Write-Host "是否继续安装剩余部分？"
    Write-Host "  [1] 继续安装 Java 客户端"
    Write-Host "  [2] 退出"
    $nextPick = Read-Host "输入选项 (1/2，默认 2)"
    if ($nextPick -match '^(1|y|yes|是)$') {
        $Mode = 'client'
        $TargetDir = ''
        $ClientMode = ''
        $InstallNeoForge = $false
        continue
    }
    break
} elseif ($Mode -eq 'client' -and ($script:InstalledModes -notcontains 'server')) {
    Write-Host "是否继续安装剩余部分？"
    Write-Host "  [1] 继续搭建服务端"
    Write-Host "  [2] 退出"
    $nextPick = Read-Host "输入选项 (1/2，默认 2)"
    if ($nextPick -match '^(1|y|yes|是)$') {
        $Mode = 'server'
        $TargetDir = ''
        continue
    }
    break
} else {
    Read-Host "服务端与客户端均已安装完毕，按回车键关闭窗口" | Out-Null
    break
}

}
} catch {
    Write-Host ""
    Write-Err "安装过程中发生错误: $($_.Exception.Message)"
    if ($_.InvocationInfo -and $_.InvocationInfo.ScriptLineNumber) {
        Write-Host "  位置: 第 $($_.InvocationInfo.ScriptLineNumber) 行" -ForegroundColor DarkGray
    }
    exit 1
}
