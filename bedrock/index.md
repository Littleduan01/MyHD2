# MyHD2 · 基岩版加入指南（Windows / Android）

> **创作者与许可**：星图辉光 `create-xiaoyu` ｜ 粒子效果 `Superkat32`、`ENC_Euphony` ｜ 增援图标 `Dogo314` ｜ 绝地潜兵枪包 `zeta2002`、`Alumite`、`Rhodes_koei`、`RABasya` ｜ 战备球与原创配乐音效 `MyHD2`

基岩版玩家无需安装 Java、NeoForge 或客户端 Mod，直接连接已启用基岩互通的 MyHD2 服务器即可。

## 加入步骤

1. 打开 Minecraft 基岩版（Windows 10/11 或 Android）。
2. 进入「服务器」→「添加服务器」，填写服主提供的 **服务器地址** 与 **基岩端口**（默认 `19132`）。
3. 首次连接时，游戏会提示下载服务器资源包，请选择 **「下载并加入」**。
4. 跨服（驱逐舰 ↔ 任务服）会沿用同一套资源版本，无需重复下载。

## 排障与手动导入

- 若进服时误点拒绝资源包，请清理游戏缓存后重新连接。
- 如需离线预览或手动导入 `.mcpack`，在 Windows 桌面可运行：
  ```powershell
  .\Install-MyHD2.ps1 -Mode bedrock
  ```
