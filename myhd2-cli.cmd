@echo off
setlocal EnableExtensions
chcp 65001 >nul

set "RELEASE_VER=v0.1.0-rc1"
set "INSTALLER_REV=20270101-r1"
set "GIT_OWNER=Littleduan01"
set "SCRIPT_DIR=%~dp0"
set "LOCAL_PS=%SCRIPT_DIR%Install-MyHD2.ps1"
set "TEMP_PS=%TEMP%\Install-MyHD2-%RELEASE_VER%-%INSTALLER_REV%.ps1"
set "PS_SCRIPT="
set "RAW_HOST=raw.githubusercontent.com"
set "GH_HOST=github.com"

if /I "%~1"=="help" goto :usage
if /I "%~1"=="-h" goto :usage
if /I "%~1"=="--help" goto :usage

if not exist "%LOCAL_PS%" goto :check_temp_ps
findstr /C:"MYHD2_INSTALLER_REV: %INSTALLER_REV%" "%LOCAL_PS%" >nul 2>&1
if not errorlevel 1 goto :use_local_ps
echo [MyHD2 CLI] 检测到当前目录存在旧版 Install-MyHD2.ps1，将自动获取最新版 %RELEASE_VER% / %INSTALLER_REV%...
goto :check_temp_ps

:use_local_ps
set "PS_SCRIPT=%LOCAL_PS%"
goto :run_ps

:check_temp_ps
if not exist "%TEMP_PS%" goto :need_download
findstr /C:"MYHD2_INSTALLER_REV: %INSTALLER_REV%" "%TEMP_PS%" >nul 2>&1
if errorlevel 1 goto :need_download
set "PS_SCRIPT=%TEMP_PS%"
goto :run_ps

:need_download
echo [MyHD2 CLI] 正在从 GitHub 获取最新安装脚本 Install-MyHD2.ps1 (%RELEASE_VER%)...
set "ASK_PX="
set "PX_PORT="
set "MYHD2_CLI_PROXY_PORT="
set /p "ASK_PX=下载安装脚本前是否需要启用本地代理? [y/N]: "
if /I "%ASK_PX%"=="y" goto :ask_proxy_port
if /I "%ASK_PX%"=="yes" goto :ask_proxy_port
goto :download_ps

:ask_proxy_port
set /p "PX_PORT=请输入代理端口号 (默认 7897): "
if "%PX_PORT%"=="" set "PX_PORT=7897"
set "MYHD2_CLI_PROXY_PORT=%PX_PORT%"

:download_ps
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; $dst=$env:TEMP_PS; $part=$dst+'.part'; $urls=@(('https:'+'//'+$env:GH_HOST+'/'+$env:GIT_OWNER+'/MyHD2/releases/download/'+$env:RELEASE_VER+'/Install-MyHD2.ps1'),('https:'+'//'+$env:RAW_HOST+'/'+$env:GIT_OWNER+'/MyHD2/'+$env:RELEASE_VER+'/Install-MyHD2.ps1')); $px=$null; if($env:MYHD2_CLI_PROXY_PORT){ $px=('http:'+'//127.0.0.1:'+$env:MYHD2_CLI_PROXY_PORT) }; $ok=$false; foreach($u in $urls){ for($i=1;$i -le 3;$i++){ try{ if(Test-Path $part){ Remove-Item $part -Force -ErrorAction SilentlyContinue }; $p=@{Uri=$u; OutFile=$part; UseBasicParsing=$true; TimeoutSec=60}; if($px){ $p['Proxy']=$px }; Invoke-WebRequest @p; if((Test-Path $part) -and ((Get-Item $part).Length -gt 1024)){ Move-Item $part $dst -Force; $ok=$true; break } } catch { if($i -lt 3){ Start-Sleep -Seconds 2 } } }; if($ok){ break } }; if(-not $ok){ exit 1 }"
if errorlevel 1 goto :download_failed
if not exist "%TEMP_PS%" goto :download_failed
set "PS_SCRIPT=%TEMP_PS%"
goto :run_ps

:download_failed
echo.
echo [MyHD2 CLI] 下载 Install-MyHD2.ps1 失败，请检查网络或代理端口后重试。
if "%~1"=="" pause
exit /b 1

:run_ps
if "%~1"=="" goto :run_interactive
if /I "%~1"=="server" goto :cmd_server
if /I "%~1"=="client" goto :cmd_client
if /I "%~1"=="bedrock" goto :cmd_bedrock
if /I "%~1"=="update" goto :cmd_update
if /I "%~1"=="verify" goto :cmd_verify
if /I "%~1"=="rollback" goto :cmd_rollback

powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
exit /b %ERRORLEVEL%

:run_interactive
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%"
set "RC=%ERRORLEVEL%"
if "%RC%"=="0" exit /b 0
echo.
echo [MyHD2 CLI] 执行过程中出现错误，退出码 %RC%，请查看上方提示信息。
pause
exit /b %RC%

:cmd_server
set "PS_PREFIX=-Mode server"
shift
goto :collect_and_exec

:cmd_client
set "PS_PREFIX=-Mode client"
shift
goto :collect_and_exec

:cmd_bedrock
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Mode bedrock
exit /b %ERRORLEVEL%

:cmd_update
set "ACT=update"
goto :cmd_action

:cmd_verify
set "ACT=verify"
goto :cmd_action

:cmd_rollback
set "ACT=rollback"
goto :cmd_action

:cmd_action
shift
set "SUB=%~1"
if "%SUB%"=="" set "SUB=server"
if /I "%SUB%"=="server" goto :cmd_action_shift
if /I "%SUB%"=="client" goto :cmd_action_shift
set "SUB=server"
goto :cmd_action_build

:cmd_action_shift
shift

:cmd_action_build
set "PS_PREFIX=-Mode %SUB% -Action %ACT%"
goto :collect_and_exec

:collect_and_exec
set "PS_EXTRA="
:collect_loop
if "%~1"=="" goto :exec_collected
set "PS_EXTRA=%PS_EXTRA% %1"
shift
goto :collect_loop

:exec_collected
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %PS_PREFIX% %PS_EXTRA%
exit /b %ERRORLEVEL%

:usage
echo MyHD2 轻量级 CLI 安装器 (%RELEASE_VER% / %INSTALLER_REV%)
echo 用法:
echo   myhd2-cli.cmd                  交互式安装向导（模式、安装路径、代理、数据库）
echo   myhd2-cli.cmd server [args]    搭建 MyHD2 服务端三节点 + MySQL 8.0 数据库
echo   myhd2-cli.cmd client [args]    安装 MyHD2 Java 客户端实例
echo   myhd2-cli.cmd bedrock          查看基岩版加入指引
echo   myhd2-cli.cmd update ^<server^|client^> [args]
echo   myhd2-cli.cmd verify ^<server^|client^> [args]
echo   myhd2-cli.cmd rollback ^<server^|client^> [args]
exit /b 0
