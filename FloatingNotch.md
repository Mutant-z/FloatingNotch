# FloatingNotch｜开发入口

**阶段：M0–M5 已有实现与本地测试，未通过发布验收。** 先读 [开发与验收记录](docs/08-开发与验收记录.md)。无刘海屏使用悬浮胶囊与智能避让，物理刘海屏默认沿用上游。

## 阅读顺序

1. [背景与边界](docs/01-背景与范围.md) — 为什么不按设备型号判断。
2. [交互规格](docs/02-交互规格.md) — 什么情况下出现、避让、展开。
3. [开发计划](docs/03-开发计划.md) — 里程碑、依赖、回退。
4. [分步实现](docs/04-计划实现.md) — 上游改动点与建议新增模块。
5. [关键实现](docs/05-重点实现.md) — 尺寸、状态、事件与竞态。
6. [验收清单](docs/06-验收标准.md) — 可复测的通过条件。
7. [构建与维护](docs/07-构建与维护.md) — 本地启动、隔离与同步。
8. [消息通知](docs/09-消息通知.md) — 应用白名单、权限、预览与验证。

## 基线

- [TheBoredTeam/boring.notch](https://github.com/TheBoredTeam/boring.notch) · 默认分支 main · [b7611bb](https://github.com/TheBoredTeam/boring.notch/commit/b7611bbf32c627a3427408fc142486900d71a23f)。
- 直接在项目根目录检出，保留 Git、上游 [README](README.md)、[LICENSE](LICENSE) 和原工程名。不是从旧版 2.7.3 的临时文件拼装。
- 完整历史，工作树完整。origin 是自有 fork（Mutant-z/FloatingNotch），不要直接向上游推送。FloatingNotch.md 与 docs/ 已提交。

**从哪里开始：** 在本目录运行 `bash Tests/verify.sh` 与 `bash Tests/acceptance.sh`；运行 `bash Tests/build-macos.sh Debug`（或 `Release`）完成整包构建。按第 6 篇在 Mac mini、无刘海屏和混合双屏上复测。
