# deposit-watcher

## 1. 项目目标

计划识别 Ethereum 上的 ETH 直接转账和 ERC-20 充值事件，处理链重组并防止重复入账。当前用 Hello World 验证本地开发与测试流程。

## 2. 架构图

`main.go` → `fmt.Println` → 终端输出

目标架构见[系统概要](docs/design.md)，开发进度见[里程碑计划](docs/roadmap.md)。各模块的职责与实施顺序见[模块清单](docs/design.md#61-模块详细设计)。另见[数据库](docs/database.md)、[接口](docs/api.md)和[安全设计](docs/security.md)。

## 3. 快速开始

在本目录运行 `make dev` 或 `make demo`，程序打印一行 `Hello World` 后退出。
运行 `make build` 生成 `bin/deposit-watcher`，使用 `make clean` 删除该文件。

## 4. 设计取舍

目前只有一个入口，直接放在模块根目录，仅使用 Go 标准库。

## 5. 测试

`make test` 通过 Go 示例测试检查输出，`make lint` 运行静态检查。

## 6. 压测结果

尚未进行压测。

## 7. 已知限制

尚未连接区块链，也不处理真实充值。
