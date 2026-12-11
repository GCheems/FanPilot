# 贡献指南

欢迎反馈可复现的问题，也欢迎提交修复。涉及风扇控制时，请注明在哪些机型和 macOS 构建上验证过。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `Sources/FanPilot` | SwiftUI 界面、菜单栏、监控与校准流程 |
| `Sources/FanPilotCore` | 温度采样、控制曲线、硬件适配和 XPC 协议 |
| `Sources/FanPilotHelper` | 后台风扇控制、硬件回读、接管与恢复 |
| `Sources/CSMC` | AppleSMC 的底层读写接口 |
| `Tests` | 核心策略、应用状态与 Helper 回归测试 |
| `Packaging`、`docs` | 本机打包脚本、应用配置与验收记录 |

## 验证改动

提交前请运行 `./Packaging/swiftpm.sh test`。修改 SMC 写入、控制权或恢复逻辑时，优先用模拟硬件验证异常路径，并说明覆盖了哪些场景。若有匹配的硬件要做实机验证，请记录退出测试时确认风扇恢复系统自动的结果。支持范围和签名步骤见 [README](README.md)。

## 报告问题

请提供以下信息。

- FanPilot 版本、Mac 机型、macOS 版本与构建号，可用 `sw_vers` 查看系统信息。
- 复现步骤、期望和实际行为，以及当时的控制模式与曲线档位。
- 相关时间段的读数或日志，说明是否同时运行其他风扇工具。

```sh
./Packaging/swiftpm.sh run FanPilot --inspect
log show --last 10m --info --style compact --predicate 'subsystem == "com.fanpilot.local"'
```

公开粘贴前，请去掉本机用户名、个人路径、邮箱和证书身份。提交的文件应限于源码、文档和可共享的测试数据，应用包、构建日志及签名材料留在本机。 [GitHub Issues](https://github.com/GCheems/FanPilot/issues)
