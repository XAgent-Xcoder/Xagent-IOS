# IOS-ADR-002 · iOS 本地 SQLite 持久化与客户端增量落盘

已采纳 · iOS · 2026-12-20

用系统自带 `libsqlite3`（经 `dart:ffi` 直接调用）按账号分库持久化会话事件与会话列表，替代原有的整文件 JSON 快照缓存。在线新事件与翻页旧历史按 `(host_id, session_id, seq)` 增量写入本地表，权威窗口快照合入而不擦除已存旧历史；侧边栏 `$events` 变更按行增量更新。

## 取舍与边界

- **选择系统 `libsqlite3` + `dart:ffi`**：iOS 与 macOS 测试环境均内置 `/usr/lib/libsqlite3.dylib`，无需引入新的三方 pub 包或修改 CocoaPods / Xcode 工程，零额外二进制体积，且与 `app/lib/companion/companion_elapsed_clock.dart` 的 `dart:ffi` 惯例一致。
- **按账号分库（`<root>/<account>.db`）**：账号隔离由文件系统边界保证，登出或切账号时关闭句柄并整库删除（含 WAL/SHM 及遗留 JSON 目录）。
- **单仓先行边界**：既有 Host 协议 `session/follow` 与 `session/list` 暂不支持 `afterSeq` / 列表增量游标，本决策先在本仓完成客户端持久化与增量落盘；跨端真增量同步留待 Xagent 主仓扩展协议后复评并按能力协商接入。
- **损坏自愈与升级兼容**：本地库仅为 Host 的持久化副本；升级后直接由新库重建，库损坏或 schema 变更时清库重同步，不丢电脑端原始数据。

依据：[连接和会话恢复](../connection.md) · [IOS-FEAT-008](../tasks.md#ios-feat-008) · [IOS-TASK-002](../tasks.md#ios-task-002)。

[返回决策索引](README.md)
