# 更新日志

## v0.1.0-rc1 (2026-12-31)

- 首次公开预发布：三平台安装器（`Install-MyHD2.ps1` / `install.sh`）、轻量级 CLI（`myhd2-cli.cmd` / `myhd2-cli`）、交互式安装路径与代理询问，以及完整的致谢与第三方许可声明。
- 2027-01-01（安装器 20270101-r1）：默认安装 5 个客户端优化模组（Sodium 0.8.13 / EntityCulling / ImmediatelyFast / FerriteCore / ModernFix）；默认关闭 Sable UDP 通道、走 TCP 回退（修复经 Velocity + 仅 TCP 转发 NAT 时驱逐舰/子层移动一顿一顿）；worker-01 视距 24→10；两节点堆上限 -Xmx3G→-Xmx4G。
