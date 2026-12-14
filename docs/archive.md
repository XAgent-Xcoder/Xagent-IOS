# 设计与验证记录索引

历史全文固定到整理前的提交。离线克隆可执行 `git show ce8812137267c341a3fd4cac32bab3d30ac08186:相对路径`。以下记录保留原始假设与当时证据，当前验收统一查 [TODO](../TODO.md)。

开源前置与账号卡片两组原稿仍有本地交接内容，暂留原路径。新增状态只更新 TODO。

| 原始资料 | 处理方式 |
| --- | --- |
| [iOS 远程客户端 — 实施记录](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-11-13-ios-实施记录.md) | 已提取现行内容，历史按提交查询 |
| [AgentPort iOS 远程客户端 — 设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-11-13-ios-远程客户端-design.md) | 已提取现行内容，历史按提交查询 |
| [iOS 本地模式完整隐藏 — 设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-11-15-ios-本地模式隐藏-design.md) | 已提取现行内容，历史按提交查询 |
| [iOS 本地 DSH 模式隐藏可行性评估](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-11-15-ios-本地模式隐藏可行性评估.md) | 已提取现行内容，历史按提交查询 |
| [Orca 移动端接入设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-11-18-ios-orca-移动端接入-design.md) | 已提取现行内容，历史按提交查询 |
| [iOS 移动端连接生命周期与同步增强设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-11-23-ios-移动端连接与同步增强-design.md) | 已提取现行内容，历史按提交查询 |
| [锁屏恢复 — 真机验收操作清单](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-01-acceptance-checklist.md) | 已提取现行内容，历史按提交查询 |
| [iOS 锁屏后恢复远程原会话的性能优化](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-01-ios-remote-session-recovery.md) | 已提取现行内容，历史按提交查询 |
| [iOS 回前台/切网 ~1 秒极速重连收口方案（消除剩余串行等待）](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-03-ios-subsecond-resume-reconnect.md) | 已提取现行内容，历史按提交查询 |
| [iOS 客户端 CPU 高占用与发热诊断及优化方案](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-08-ios-cpu-perf-diagnosis.md) | 已提取现行内容，历史按提交查询 |
| [iOS 真机 Release 第二阶段性能与发热优化方案（Phase 2）](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-08-ios-cpu-perf-phase2-plan.md) | 已提取现行内容，历史按提交查询 |
| [iOS 会话同步中断与同步期发烫诊断及修复方案](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-09-ios-sync-interrupt-and-heat-plan.md) | 已提取现行内容，历史按提交查询 |
| [iOS 版本管理统一与侧边栏连接期历史缓存修复](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/2026-12-09-ios-version-and-sidebar-cache.md) | 已提取现行内容，历史按提交查询 |
| [Xagent Host 与服务端交接：iPhone 后台任务状态](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/xagent-ios-live-activity-handoff.md) | 已提取现行内容，历史按提交查询 |
| [iOS 灵动岛 / 通知卡片问题总台账（2026-12-07 汇总）](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/fork/xagent-ios-live-activity-issues.md) | 已提取现行内容，历史按提交查询 |
| [iOS 托管 Agent 会话](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/managed-agent-mobile.md) | 已提取现行内容，历史按提交查询 |
| [AgentPort iOS 远程客户端 Implementation Plan](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-11-13-ios-remote-client.md) | 已提取现行内容，历史按提交查询 |
| [iOS 本地模式完整隐藏 Implementation Plan](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-11-15-ios-hide-local-mode.md) | 已提取现行内容，历史按提交查询 |
| [AgentPort iOS 开源前置 · 实施计划](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-11-16-ios-开源前置.md) | 保留本地原稿 |
| [RelayAccountCard（设置概览卡改 xcodex）Implementation Plan](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-11-19-relay-account-card.md) | 保留本地原稿 |
| [Xagent 品牌清理与改名 — 实现计划](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-11-23-xagent-branding-cleanup.md) | 已提取现行内容，历史按提交查询 |
| [iOS Live Activity（灵动岛）实施计划](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-11-24-ios-live-activity.md) | 已提取现行内容，历史按提交查询 |
| [iOS 锁屏后恢复远程原会话 Implementation Plan](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/plans/2026-12-01-ios-remote-session-recovery.md) | 已提取现行内容，历史按提交查询 |
| [AgentPort iOS — 开源前置工作 · 设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/specs/2026-11-16-ios-开源前置-design.md) | 保留本地原稿 |
| [设置页概览卡改造成 xcodex 中继卡（第一步）](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/specs/2026-11-19-relay-account-card-design.md) | 保留本地原稿 |
| [Xagent 品牌清理与 App Store 准备 — 设计文档](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/specs/2026-11-23-xagent-branding-cleanup-design.md) | 已提取现行内容，历史按提交查询 |
| [iOS App Store 更新机制设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/specs/2026-11-24-ios-appstore-update-design.md) | 已提取现行内容，历史按提交查询 |
| [iOS Live Activity（灵动岛）适配设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/specs/2026-11-24-ios-live-activity-design.md) | 已提取现行内容，历史按提交查询 |
| [Xagent iOS 灵动岛与锁屏卡片视觉设计](https://github.com/XAgent-Xcoder/Xagent/blob/ce8812137267c341a3fd4cac32bab3d30ac08186/docs/superpowers/specs/2026-11-30-ios-live-activity-visual-design.md) | 已提取现行内容，历史按提交查询 |
