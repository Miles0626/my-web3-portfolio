# dex-aggregator

## 1. 项目目标

计划聚合多个 DEX 的报价，比较多跳路径和拆单方案。当前用 Hello World 验证本地开发与测试流程。

## 2. 架构图

`main.go` → `fmt.Println` → 终端输出

## 3. 快速开始

在本目录运行 `make dev` 或 `make demo`，程序打印一行 `Hello World` 后退出。
运行 `make build` 生成 `bin/dex-aggregator`，使用 `make clean` 删除该文件。

## 4. 设计取舍

目前只有一个入口，直接放在模块根目录，仅使用 Go 标准库。

## 5. 测试

`make test` 通过 Go 示例测试检查输出，`make lint` 运行静态检查。

## 6. 压测结果

尚未进行压测。

## 7. 已知限制

尚未读取流动性池数据，也不提供交易报价。
