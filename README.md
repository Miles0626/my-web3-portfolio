# Miles0626 的 Web3 后端作品集

这个作品集包含两个 Go 后端项目，分别面向 ERC-20 充值入账和 DEX 报价路由。

**已完成工程初始化。** 两个项目都能独立编译、测试和运行。演示只打印 `Hello World`，无需钱包、RPC 地址或数据库。

## 项目导航

| 项目 | 计划实现的功能 | 入口 |
| --- | --- | --- |
| [deposit-watcher](deposit-watcher/README.md) | 监听 ERC-20 充值事件，处理链重组，避免重复入账 | [演示](deposit-watcher/README.md#3-快速开始) · [安全清单](deposit-watcher/docs/security.md) |
| [dex-aggregator](dex-aggregator/README.md) | 比较多跳和拆单路径，按扣除 Gas 成本后的净输出排序 | [演示](dex-aggregator/README.md#3-快速开始) · [安全清单](dex-aggregator/docs/security.md) |

[portfolio.json](portfolio.json) 记录项目状态和演示命令。当前没有业务压测数据，指标留空。

## 本地演示

准备 Go 1.26.5 或更高版本和 Make。在仓库根目录执行以下命令，每条命令都会打印一行 `Hello World` 后退出。

```sh
make -C deposit-watcher demo
make -C dex-aggregator demo
```

## 开发与验证

两个项目使用相同的 Makefile 命令。进入任一项目目录后执行即可。

| 命令 | 用途 |
| --- | --- |
| `make dev` / `make demo` | 运行当前程序 |
| `make lint` | 用 go vet 检查代码 |
| `make test` | 验证终端输出并报告语句覆盖率 |
| `make build` / `make clean` | 生成或清理项目 bin 目录下的可执行文件 |

本地通过 [go.work](go.work) 管理两个模块。在仓库根目录可一次运行全部测试：

```sh
go test ./deposit-watcher/... ./dex-aggregator/...
```

[GitHub Actions 工作流](.github/workflows/ci.yml) 在推送或创建、更新拉取请求时触发。它设置 `GOWORK=off`，分别检查、测试和编译两个模块，验证各自的依赖是否完整。
