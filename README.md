# MyHD2

> **创作者与致谢**：星图辉光 `create-xiaoyu` ｜ 粒子效果 `Superkat32`、`ENC_Euphony` ｜ 增援图标 `Dogo314` ｜ 绝地潜兵枪包 `zeta2002`、`Alumite`、`Rhodes_koei`、`RABasya` ｜ 战备球与原创配乐音效 `MyHD2`（完整声明见 [`CREDITS.md`](CREDITS.md)）

**MyHD2** 将《Helldivers 2》的武器穿透手感、虫族精确部位破坏、超级驱逐舰舰桥与任务撤离闭环带入 **Minecraft 1.21.1（NeoForge 21.1.249 / Youer / Velocity）**。

本仓库是 MyHD2 的官方发布主页，提供开箱即用的**轻量级 CLI 工具**与**自动安装脚本**，同时支持直接下载预构建产物或从源码一键编译。

## 快速开始（玩家与服主）

从本仓库的 [Releases 页面](https://github.com/Littleduan01/MyHD2/releases) 下载 `myhd2-cli.cmd`（或 `Install-MyHD2.ps1` / `install.sh`）后直接运行。脚本会依次引导你选择：
1. **安装模式**（搭建服务端 / 安装 Java 客户端 / 基岩版加入指引）
2. **安装路径**
3. **是否启用本地代理**（如启用，输入本地代理端口号即可，例如 `7897`）
4. **服务端专用数据库**（默认自动安装/初始化独立 MySQL 8.0，仅监听 `127.0.0.1:33307`，不影响系统 `3306`；也支持复用已有 MySQL 或暂不启用）

### 方式一：轻量级 CLI 工具（推荐）

| 场景 | Windows (`myhd2-cli.cmd`) | Linux / macOS (`./myhd2-cli`) |
|---|---|---|
| **交互式安装向导** | 双击或运行 `myhd2-cli.cmd` | `./myhd2-cli` |
| **搭建服务端** | `myhd2-cli.cmd server` | `./myhd2-cli server` |
| **增量校验** | `myhd2-cli.cmd verify server` | `./myhd2-cli verify [目标目录]` |
| **版本回退** | `myhd2-cli.cmd rollback server` | `./myhd2-cli rollback [目标目录]` |
| **安装 Java 客户端** | `myhd2-cli.cmd client` | — |
| **查看基岩版加入方式** | `myhd2-cli.cmd bedrock` | — |

### 方式二：直接运行自动安装脚本

```powershell
# 交互式引导（依次询问模式、安装路径、代理端口、枪包与 MySQL 数据库）
.\Install-MyHD2.ps1

# 非交互式示例：服务端（自动配置专用 MySQL 33307，支持代理端口与源码构建）
.\Install-MyHD2.ps1 -Mode server -TargetDir C:\MyHD2-Server -DbMode auto -DbPort 33307 -UseProxy -HttpProxyPort 7897 -AcceptEula -NoPrompt

# 非交互式示例：客户端方式 A（已有 1.21.1 NeoForge 版本目录，仅补齐 MyHD2 Mod 与资源包）
.\Install-MyHD2.ps1 -Mode client -ClientMode existing -TargetDir D:\.minecraft\versions\MyHD2 -UseProxy -HttpProxyPort 7897 -NoPrompt

# 非交互式示例：客户端方式 B（提供启动器 versions 目录或 .minecraft，自动下载安装 NeoForge 21.1.249 + MyHD2 Mod）
.\Install-MyHD2.ps1 -Mode client -InstallNeoForge -TargetDir D:\.minecraft\versions -UseProxy -HttpProxyPort 7897 -NoPrompt
```

Linux / macOS 服务端示例：

```bash
# 交互式引导（安装路径、代理、数据库模式、EULA、枪包）
./install.sh server

# 非交互式：全默认参数安装到 ~/myhd2-server
MYHD2_DB_MODE=auto MYHD2_ACCEPT_EULA=1 MYHD2_NO_PROMPT=1 ./install.sh server

# 增量校验 / 版本回退
./install.sh verify ~/myhd2-server
./install.sh rollback ~/myhd2-server
```

常用环境变量：`MYHD2_VERSION`（发布版本）、`MYHD2_PROXY_PORT` / `MYHD2_DESTROYER_PORT` / `MYHD2_WORKER_PORT`（节点端口）、`MYHD2_DB_MODE` / `MYHD2_DB_PORT`（数据库）、`MYHD2_JAVA_HOME`（Java 21 路径）、`MYHD2_ENABLE_BEDROCK=1`（启用基岩网关）。

> 如需从各模块源码仓库拉取锁定标签 `v0.1.0-rc1` 并现场编译全套 JAR，可追加 `-BuildFromSource`（需 JDK 21 与 Git）。

## 外部依赖与枪包说明

- **脚本自动下载**：MyHD2 修改版 TaCZ（`Littleduan01/TACZ-1.21.1` 分支 `myhd2/exp-0004-e3-mesh-hit`）、GeckoLib 4.9.2、GeckoMesh 1.1-patched（原作者 `Bay4lly`，MIT 协议，已随 Release 自动下发，避免下载到 MC 26.1 不兼容版本）、Yes Steve Model 2.6.5（[Modrinth](https://modrinth.com/mod/yes-steve-model/version/2.6.5-neoforge+mc1.21.1)）、Sable 2.0.6、Sable: Ragdolls 0.8.1、NeoVelocity 1.2.6、Spark 1.10.124、Velocity 3.5.1、Youer 1.21.1、Floodgate、ViaProxy 3.5.1、以及服务端专用 **MySQL 8.0.42**（优先复用本机已安装的 MySQL 8.x 程序目录并创建独立数据目录，若未安装则自动从 Oracle 官方 CDN 下载便携版 ZIP）。
- **客户端优化模组（仅客户端，自动下载）**：Sodium 0.8.13（注意：Sable 内置 Veil 要求 Sodium ≥ 0.8.12-alpha.2 且本包锁定 NeoForge 21.1.249，0.8.14+ 需要 NeoForge 21.1.262+，因此固定 0.8.13）、EntityCulling 1.12.3、ImmediatelyFast 1.6.16、FerriteCore 7.0.3、ModernFix 5.29.2。
- **默认性能配置（安装时写入，已有文件则就地修正对应项）**：
  - `config/sable-common.toml`：`disable_udp_pipeline = true`、`attempt_udp_networking = false`。Sable 的 UDP 通道要求入口端口同时放通 UDP；经 Velocity 代理或仅转发 TCP 的 NAT 时认证包被 ICMP 拒绝（客户端日志 `PortUnreachableException`），驱逐舰等子层移动会一顿一顿，关掉后走 TCP 回退。
  - `worker-01/server.properties`：`view-distance=10`（原 24 会在进任务/探图时造成大片区块加载卡顿）。
  - 节点启动脚本（`start-destroyer.bat` / `start-worker-01.bat` / `start-destroyer.sh` / `start-worker-01.sh`）：堆上限 `-Xmx4G`（原 3G，GC 停顿 30~50 ms 偶发）。
- **枪包自动安装**：
  - **绝地潜兵枪包**（`zeta_helldivers`，作者：`zeta2002` / CurseForge `zeta1918`、`Alumite`、`Rhodes_koei`、`RABasya`）：前往 CurseForge 下载 [`[TaCZ] Helldivers: Escalation of Freedom`](https://www.curseforge.com/minecraft/customization/tacz-helldivers-escalation-of-freedom) 后，安装脚本支持直接提供**已解压的枪包文件夹**或 `.zip` 文件自动安装（也可通过 `-GunpackPath <路径>` 指定；本项目不打包、不二次分发）。

## 开发者模块索引（锁定标签 `v0.1.0-rc1`）

| 分组 | 仓库 | 职责 | 许可协议 |
|---|---|---|---|
| 核心 Mod | `Littleduan01/HD2Core` | 共享协议、Payload 通道、统一 VFX 管线与 JVM 服务桥 | MIT |
| 武器与战备 | `Littleduan01/HD2Weapons` | 武器数值、护甲穿透、爆炸特效与战备呼叫 | MIT（代码） / ARR（自制资产） |
| 虫族敌人 | `Littleduan01/HD2Enemies` | 5 物种实体、精确网格、部位破坏、攀爬与群体 AI | MIT（代码） / ARR（自制资产） |
| 任务目标 | `Littleduan01/HD2Objectives` | 终端、雷达、虫巢、支线设施与目标守卫 | MIT |
| 任务流程 | `Littleduan01/HD2Mission` | 玩家状态、星图、军械库、地狱空投、增援与撤离 | MIT（代码） / ARR（自制资产） |
| 服务端插件 | `Littleduan01/HD2Proxy` / `Littleduan01/HD2Game` / `Littleduan01/HD2Deck` | Velocity 调度与结算、任务控制面、R3.1 驱逐舰分舰 | MIT / MIT / GPL-3.0（代码）+ ARR（地图） |
| 基岩互通 | `Littleduan01/HD2BedrockBridge` / `Littleduan01/MyHD2-BedrockPack` | 基岩后端桥接扩展与标准/低配资源包构建源 | LGPL-3.0 / MIT（脚本）+ ARR（资产） |

## 许可协议

本主发布仓库脚本与清单采用 **Apache-2.0** 协议开源（详见 [`LICENSE`](LICENSE)）。
