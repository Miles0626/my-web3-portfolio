# Deposit Watcher 接口设计

[系统概要](design.md) · [模块详细设计](design.md#61-模块详细设计) · [数据库](database.md) · **接口** · [安全设计](security.md)

## 1. 通用约定

### 1.1 基础规范

| 项目 | 约定 | 示例 |
| --- | --- | --- |
| 通信协议 | HTTPS | — |
| 接口风格 | RESTful | `GET /v1/deposits` |
| 接口版本 | URL 路径版本控制 | `/v1/` |
| 数据格式 | JSON，UTF-8 | `application/json` |
| 字段命名 | snake_case | `block_number` |
| 时间格式 | RFC 3339，UTC | `2026-12-30T10:00:00Z` |
| 链标识 | Chain ID | `"1"` |
| 地址 | `0x` 前缀，20 字节 | 40 位十六进制数 |
| 交易哈希 | `0x` 前缀，32 字节 | 64 位十六进制数 |

### 1.2 数据类型与精度

REST API 请求、响应及 Kafka 事件遵循统一的字段序列化规范。

| 数据类型 | JSON 类型 | 适用字段 | 示例 |
| --- | --- | --- | --- |
| 64 位整数 | string | `user_id`、`chain_id`、`token_id`、`block_number` | `"21000000"` |
| 32 位整数 | number | `decimals`、`required_conf`、`confirmations` | `12` |
| 高精度整数 | string | `amount`、`min_deposit` | `"100000000"` |
| 布尔值 | boolean | `completed` | `true` |
| 枚举 | string | `status` | `"pending"` |
| 时间戳 | string | `detected_at`、`credited_at` | `"2026-12-30T10:00:00Z"` |

- 所有 64 位整数统一使用十进制字符串传输，避免精度丢失。
- 金额统一使用资产最小单位的十进制整数字符串，禁止使用浮点数和科学计数法。
- 资产通过 `token_id` 唯一标识，`symbol` 仅用于展示。
- 可空字段无值时返回 `null`。

**金额示例**

| 资产 | 实际金额 | `amount` | `decimals` |
| --- | ---: | --- | ---: |
| ETH | 1 | `"1000000000000000000"` | 18 |
| USDT | 100 | `"100000000"` | 6 |
| USDC | 0.5 | `"500000"` | 6 |

### 1.3 统一响应结构

REST API 统一使用 HTTP 状态码和业务状态码表达请求结果。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `code` | number | 业务状态码，0 表示成功，非 0 表示失败 |
| `message` | string | 请求结果描述 |
| `data` | object / null | 业务数据，失败时返回 `null` |
| `request_id` | string | 请求追踪标识，用于日志关联与问题排查 |

**成功响应（HTTP 200）**

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "user_id": "42",
    "chain_id": "1",
    "address": "0x1234567890abcdef1234567890abcdef12345678",
    "assigned_at": "2026-12-30T10:00:00Z"
  },
  "request_id": "req_001"
}
```

**失败响应（HTTP 503，当前无可分配地址）**

```json
{
  "code": 10001,
  "message": "当前无可分配地址",
  "data": null,
  "request_id": "req_002"
}
```

- `2xx` 表示请求成功或已接受。
- `4xx` 表示请求参数、权限或业务状态存在问题。
- `5xx` 表示服务端异常或依赖服务不可用。
- 调用方根据 HTTP 状态码和 `code` 判断处理结果，避免依赖 `message` 内容。详见[第 4 节错误码](#4-错误码)。

### 1.4 幂等性

同一业务请求重复执行时，确保不会产生重复的业务结果。

| 接口 | 幂等依据 | 处理策略 |
| --- | --- | --- |
| 申请充值地址 | `chain_id + user_id` | 重复申请返回已绑定地址 |
| 发起历史补扫 | 链 ID、区块范围、`Idempotency-Key` | 复用已有补扫检查点，避免并发重复执行 |
| 查询类接口 | GET 请求语义 | 仅读取数据，无业务写入 |

历史补扫接口通过请求头传递幂等标识。

```http
Idempotency-Key: 69ea6d6a-bdba-414d-93d2-52fc65b6e794
```

- 幂等标识由调用方生成，采用 UUID。
- 请求超时或执行中断后，使用相同标识和原始参数重试。
- 同一区间需要从头重新补扫时，生成新的幂等标识。
- 响应中的 `request_id` 用于追踪单次请求，`Idempotency-Key` 用于跨请求识别同一次业务操作。

### 1.5 游标分页

列表查询统一采用游标分页（Cursor Pagination），减少深分页开销，避免头部新增记录导致的分页偏移。

| 参数 | 类型 | 说明 |
| --- | --- | --- |
| `limit` | number | 每页记录数，默认 20，取值范围 1～100 |
| `cursor` | string | 分页游标，首次请求省略 |
| `items` | array | 当前页数据，无记录时返回空数组 |
| `next_cursor` | string / null | 下一页游标，末页返回 `null` |

**请求示例**

```http
GET /v1/deposits?user_id=42&limit=20
```

**响应示例**

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "items": [
      {
        "id": "10086",
        "chain_id": "1",
        "token_id": "2",
        "symbol": "USDT",
        "amount": "100000000",
        "decimals": 6,
        "status": "pending",
        "confirmations": 3,
        "required_conf": 12,
        "detected_at": "2026-12-30T10:00:00Z",
        "user_id": "42",
        "tx_hash": "0xabababababababababababababababababababababababababababababababab"
      }
    ],
    "next_cursor": null
  },
  "request_id": "req_003"
}
```

**分页规则**

- 充值记录按 `detected_at DESC, id DESC` 排序。
- 游标由最后一条返回记录的完整 `detected_at` 和 `id` 组成，使用 Base64URL 编码。
- 服务端查询 `limit + 1` 条记录，最多返回 `limit` 条，多出的一条仅用于判断是否存在下一页。
- 客户端将 `next_cursor` 原样作为下次请求的 `cursor`，保持查询条件不变。
- 不提供总记录数、总页数及随机跳页。
- 非法游标返回 HTTP 400（`20001`）。

## 2. REST API

| 章节 | 方法与路径 | 用途 | 调用方 |
| --- | --- | --- | --- |
| [2.1](#21-申请充值地址) | `POST /v1/deposit-addresses` | 申请充值地址 | 业务后端 |
| [2.2](#22-查询充值记录) | `GET /v1/deposits` | 分页查询充值记录 | 业务后端、授权客服 |
| [2.3](#23-查询充值详情) | `GET /v1/deposits/{id}` | 查询充值详情 | 业务后端、授权客服 |
| [2.4](#24-发起或继续补扫) | `POST /v1/admin/rescan` | 发起或继续历史补扫 | 授权运维 |
| [2.5](#25-查询补扫进度) | `GET /v1/admin/rescan/{job_id}` | 查询补扫进度 | 授权运维 |

以下接口均适用[通用错误码](#41-通用错误码)。

### 2.1 申请充值地址

业务后端调用 `POST /v1/deposit-addresses`，为指定用户分配或获取该链上的固定充值地址。服务端须校验调用方是否有权为该用户申请地址。

**请求参数**

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `user_id` | string | 是 | 用户 ID |
| `chain_id` | string | 是 | 链 ID |

```http
POST /v1/deposit-addresses
Content-Type: application/json

{
  "user_id": "42",
  "chain_id": "1"
}
```

**响应参数**

首次分配和重复申请均返回 HTTP 200。`data` 包含以下字段。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `user_id` | string | 地址绑定的用户 ID |
| `chain_id` | string | 地址所属链 ID |
| `address` | string | 固定充值地址 |
| `assigned_at` | string | 地址首次分配时间，重复申请时保持不变 |

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "user_id": "42",
    "chain_id": "1",
    "address": "0x1234567890abcdef1234567890abcdef12345678",
    "assigned_at": "2026-12-30T10:00:00Z"
  },
  "request_id": "req_001"
}
```

**业务规则**

- 以 `chain_id + user_id` 保证幂等，无需传入 `Idempotency-Key`。重复申请直接返回原地址，无需单独调用查询接口。
- 同一用户在 Ethereum 上的 ETH、USDT、USDC 共用一个充值地址，无需传入 `token_id`。
- 仅在用户尚未绑定地址时从地址池领取空闲地址。并发申请也只能绑定一个地址，已绑定地址不得转给其他用户。
- 当前无可分配地址时，新申请返回 HTTP 503，已绑定用户仍可获取原地址。地址池余量为零时触发告警。
- 响应不包含派生序号 `derive_index` 等内部字段。

**异常处理**

不支持指定链返回 HTTP 422（`10002`）。当前无可分配地址且用户尚未绑定地址时返回 HTTP 503（`10001`）。

### 2.2 查询充值记录

业务后端和授权客服调用 `GET /v1/deposits`，在授权范围内分页查询充值记录。服务端每次请求都要检查数据访问权限，游标仅用于定位下一页。

**查询参数**

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `user_id` | string | 业务后端必填 | 用户 ID |
| `chain_id` | string | 按条件 | 按充值地址或交易哈希查询时必填 |
| `address` | string | 否 | 精确匹配收款地址 `to_addr` |
| `tx_hash` | string | 否 | 精确匹配交易哈希 |
| `token_id` | string | 否 | 资产 ID |
| `status` | string | 否 | 单个充值状态，省略时包含全部状态 |
| `limit` | number | 否 | 每页 1～100 条，默认 20 |
| `cursor` | string | 否 | 上一页返回的 `next_cursor` |

客服至少提供用户 ID、充值地址或交易哈希之一。多个条件同时生效。同一交易可以包含多笔充值，发生重组后还可能保留旧分支记录，因此按交易哈希查询也返回列表。

```http
GET /v1/deposits?user_id=42&chain_id=1&status=pending&limit=20
```

**成功响应（HTTP 200）**

`data.items` 按[游标分页规则](#15-游标分页)排序。无匹配记录时返回 `items: []` 和 `next_cursor: null`。

| 单条记录字段 | 类型 | 说明 |
| --- | --- | --- |
| `id`、`user_id` | string | 充值记录 ID、所属用户 ID |
| `chain_id`、`tx_hash` | string | 链 ID、交易哈希 |
| `token_id`、`symbol` | string | 资产 ID、展示符号 |
| `amount`、`decimals` | string、number | 最小单位金额、资产精度 |
| `status` | string | [充值状态](design.md#43-充值记录状态机)，取值为 `pending`、`credited`、`orphaned`、`reverted` |
| `confirmations` | number / null | 当前主链确认数，无法可靠计算或原区块已失效时为 `null` |
| `required_conf` | number | 发现充值时保存的确认数要求 |
| `detected_at` | string | 服务发现该笔充值的时间 |

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "items": [
      {
        "id": "10086",
        "chain_id": "1",
        "token_id": "2",
        "symbol": "USDT",
        "amount": "100000000",
        "decimals": 6,
        "status": "pending",
        "confirmations": 3,
        "required_conf": 12,
        "detected_at": "2026-12-30T10:00:00Z",
        "user_id": "42",
        "tx_hash": "0xabababababababababababababababababababababababababababababababab"
      }
    ],
    "next_cursor": null
  },
  "request_id": "req_006"
}
```

按充值确认规则计算确认数。达到确认数后可能仍需等待最终确定，`credited` 表示充值服务已提交入账事务，账户服务消费事件后才更新可用余额。

**异常处理**

缺少必要筛选条件、状态非法或 `limit` 越界返回 HTTP 400（`1001`）。游标无效返回 HTTP 400（`20001`）。超出授权范围返回 HTTP 403（`1003`）。

### 2.3 查询充值详情

业务后端和授权客服调用 `GET /v1/deposits/{id}`。路径参数 `id` 为列表返回的充值记录 ID，使用十进制字符串。服务端按调用方的授权范围查找该条记录。

```http
GET /v1/deposits/10086
```

**成功响应（HTTP 200）**

`data` 包含[列表单条记录](#22-查询充值记录)的全部字段，并补充以下明细。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `block_number`、`block_hash` | string | 该记录对应的原始区块高度和哈希，重组后保留 |
| `log_index` | number | ERC-20 日志索引，ETH 直接转账固定为 -1 |
| `from_addr`、`to_addr` | string | 转出地址、充值收款地址 |
| `credited_at` | string / null | 首次入账时间，未入账时为 `null`，冲正后保留 |

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "id": "10086",
    "chain_id": "1",
    "token_id": "2",
    "symbol": "USDT",
    "amount": "100000000",
    "decimals": 6,
    "status": "pending",
    "confirmations": 3,
    "required_conf": 12,
    "detected_at": "2026-12-30T10:00:00Z",
    "user_id": "42",
    "tx_hash": "0xabababababababababababababababababababababababababababababababab",
    "block_number": "21000000",
    "block_hash": "0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd",
    "log_index": 7,
    "from_addr": "0xefefefefefefefefefefefefefefefefefefefef",
    "to_addr": "0x1234567890abcdef1234567890abcdef12345678",
    "credited_at": null
  },
  "request_id": "req_007"
}
```

交易重新打包后，原 ID 仍指向失效记录。可使用 `chain_id` 和 `tx_hash` 在列表中查找新记录。

**异常处理**

ID 格式错误返回 HTTP 400（`1001`），无接口权限返回 HTTP 403（`1003`）。记录不存在或不可见时统一返回 HTTP 404（`20002`）。

### 2.4 发起或继续补扫

授权运维调用 `POST /v1/admin/rescan`，补齐已扫描且已最终确定区间内漏掉的充值。只新增缺失的 `pending` 记录，后续由 Scanner 统一确认入账。补扫不推进主扫描游标，不修改已有账本流水。

**请求参数**

| 位置 | 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- | --- |
| 请求头 | `Idempotency-Key` | string | 是 | 调用方生成的 UUID，重试沿用原值 |
| 请求体 | `chain_id` | string | 是 | 目标链 ID |
| 请求体 | `from_block` | string | 是 | 起始高度，包含该块 |
| 请求体 | `to_block` | string | 是 | 结束高度，包含该块 |
| 请求体 | `reason` | string | 是 | 非空补扫原因，用于审计 |

```http
POST /v1/admin/rescan
Content-Type: application/json
Idempotency-Key: 69ea6d6a-bdba-414d-93d2-52fc65b6e794

{"chain_id":"1","from_block":"100","to_block":"102","reason":"对账发现区块 101 疑似漏单"}
```

**成功响应**

首次接受、恢复或重复提交正在执行的补扫时返回 HTTP 202。`data.job_id` 为字符串，调用方原样保存，用于[查询补扫进度](#25-查询补扫进度)。

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "job_id": "1:100:102:69ea6d6a-bdba-414d-93d2-52fc65b6e794"
  },
  "request_id": "req_004"
}
```

**业务规则**

- 每次发起或恢复前按区间与数据来源校验。要求 `0 ≤ from_block ≤ to_block ≤ min(scanner_height, finalized_height)`，本地主链区块必须完整覆盖请求范围。
- 链、区间和幂等标识共同确定 `job_id`。同一补扫正在运行时返回原标识，不启动第二个 Worker。若已完成，返回 HTTP 200，`data` 包含原 `job_id` 及 2.5 的进度字段，`completed` 为 `true`。
- 普通中断后由运维重发原请求。核对已提交检查点的哈希与本地主链、可信 RPC 一致后，从下一高度继续。首块尚未提交时从起点开始。
- 逐块验证最终确定链归属，提交前锁定本地区块并复核哈希。区块缺失、哈希冲突或归属不明时停止补扫，不推进失败高度。检查点哈希变化或最终确定链出现分歧时禁止自动续扫，人工核实后用新幂等标识从受影响区间起点复查。
- 同链同时只执行一次补扫。审计日志记录操作人、原因、链、区间、补扫标识、最后提交高度及实际新增笔数。

**异常处理**

参数缺失、幂等标识格式错误或原因空白返回 HTTP 400（`1001`）。受理前发现异常时按[历史补扫错误码](#423-历史补扫)返回。返回 HTTP 202 后发生异常时记录审计日志并告警，进度查询只反映已提交的检查点。

### 2.5 查询补扫进度

授权运维调用 `GET /v1/admin/rescan/{job_id}`。必填路径参数 `job_id` 为 2.4 返回的字符串。服务端解析链、区间及幂等标识，校验目标链权限后读取[补扫检查点](database.md#44-扫描游标表cursors)。

```http
GET /v1/admin/rescan/1:100:102:69ea6d6a-bdba-414d-93d2-52fc65b6e794
```

**成功响应（HTTP 200）**

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `chain_id` | string | 目标链 ID |
| `from_block`、`to_block` | string | 请求区间，包含两端 |
| `last_scanned_block` | string | 已连续提交的最高区块，不计入预取结果 |
| `completed` | boolean | 连续提交高度是否已到达终点 |

以下示例中，区块 100 和 101 已提交，区块 102 尚未提交。

```json
{
  "code": 0,
  "message": "success",
  "data": {
    "chain_id": "1",
    "from_block": "100",
    "to_block": "102",
    "last_scanned_block": "101",
    "completed": false
  },
  "request_id": "req_005"
}
```

`completed=true` 仅表示区间补扫结束，充值是否入账以充值记录为准。`completed=false` 时，仅凭检查点无法判断执行中、已中断或执行失败。运维可结合审计日志排查。

**异常处理**

`job_id` 格式错误或无法解析返回 HTTP 400（`1001`）。无检查点时返回 HTTP 404（`30007`）。收到 202 后立即查询可能尚未提交首块，应核对标识并稍后查询，避免重复发起补扫。

## 3. Kafka 事件

### 3.1 消息规范

充值服务向账户服务发布入账和撤销事件。`pending` 和 `orphaned` 状态通过 [REST API](#22-查询充值记录) 查询，不发布事件。

| 项目 | 约定 |
| --- | --- |
| Topic | `deposit.events` |
| 生产者 | Outbox Relay |
| 消费者组 | `account-service` |
| 消息 Key | `tx_hash`，使用与消息体一致的 UTF-8 字符串 |
| 消息 Value | UTF-8 编码的 JSON 对象，直接包含事件字段，不使用 REST 响应包装 |
| 投递语义 | 至少一次（At Least Once） |
| 生产者确认 | `acks=all` |
| 消费幂等键 | `deposit_id + event_type` |

**事件类型**

| 事件 | 充值状态变化 | 账户服务操作 |
| --- | --- | --- |
| [`deposit.credited`](#32-充值入账事件) | `pending` → `credited` | 增加用户资产余额 |
| [`deposit.reverted`](#33-充值撤销事件) | `credited` → `reverted` | 冲正原入账金额，触发风控复核 |

**公共字段**

以下字段均为必填，序列化遵循[数据类型与精度约定](#12-数据类型与精度)。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `event_id` | string | 事件唯一标识，对应 `outbox.id`，重试时保持不变 |
| `event_type` | string | 事件类型 |
| `version` | number | 事件结构版本，当前为 `1` |
| `deposit_id` | string | 充值记录 ID，对应 `deposits.id` |
| `user_id` | string | 用户 ID |
| `chain_id` | string | 链 ID |
| `token_id` | string | 资产唯一标识 |
| `symbol` | string | 资产符号，仅用于展示 |
| `amount` | string | 以资产最小单位表示的正整数字符串，变动方向由 `event_type` 决定 |
| `decimals` | number | 资产精度 |
| `tx_hash` | string | 交易哈希 |
| `log_index` | number | ERC-20 日志索引，原生 ETH 直接转账为 `-1` |
| `block_number` | string | 原充值区块高度 |
| `block_hash` | string | 原充值区块哈希 |
| `occurred_at` | string | 本次业务事件发生时间（UTC），重试时保持不变 |

### 3.2 充值入账事件

充值满足确认策略且入账事务提交成功后，发布 `deposit.credited`。必填扩展字段 `confirmations`（number）记录入账时的实际确认数。

**消息示例**

```json
{
  "event_id": "20001",
  "event_type": "deposit.credited",
  "version": 1,
  "deposit_id": "10086",
  "user_id": "42",
  "chain_id": "1",
  "token_id": "2",
  "symbol": "USDT",
  "amount": "100000000",
  "decimals": 6,
  "tx_hash": "0xabababababababababababababababababababababababababababababababab",
  "log_index": 7,
  "block_number": "21000000",
  "block_hash": "0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd",
  "confirmations": 12,
  "occurred_at": "2026-12-30T10:03:00Z"
}
```

**消费规则**

账户服务按[消费幂等约定](#34-消息投递与消费约定)去重，通过 `user_id + token_id` 定位资产账户，按 `amount` 增加余额。同一充值记录只能增加一次余额。

### 3.3 充值撤销事件

链重组导致已入账充值失效，冲正事务提交成功后，发布 `deposit.reverted`。必填扩展字段 `reason`（string）表示撤销原因，当前取值为 `CHAIN_REORG`。

**消息示例**

```json
{
  "event_id": "20002",
  "event_type": "deposit.reverted",
  "version": 1,
  "deposit_id": "10086",
  "user_id": "42",
  "chain_id": "1",
  "token_id": "2",
  "symbol": "USDT",
  "amount": "100000000",
  "decimals": 6,
  "tx_hash": "0xabababababababababababababababababababababababababababababababab",
  "log_index": 7,
  "block_number": "21000000",
  "block_hash": "0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd",
  "reason": "CHAIN_REORG",
  "occurred_at": "2026-12-30T10:05:00Z"
}
```

**消费规则**

- 按 `deposit_id` 查找原入账记录，核对用户、资产及金额。原入账尚未处理或数据不一致时，暂停该笔冲正并告警。
- 按原入账金额冲正并触发风控复核。余额不足时冻结相关账户，转人工处理。
- 同一交易重新打包后，新充值使用新的 `deposit_id`。撤销事件只冲正对应的原记录。

### 3.4 消息投递与消费约定

**顺序与投递**

- 充值状态、账本流水和 [Outbox 事件](database.md#47-事务性发件箱outbox)在同一数据库事务中提交。事务回滚时不得发布事件。
- 生产者按 `tx_hash` 哈希分区，保持同一交易的分区映射稳定。扩分区前须处理完存量消息并验证切换顺序。
- 已入账交易重组后再次入账时，同一交易的事件依次为旧记录入账、旧记录撤销、新记录入账。生产者按此顺序提交 Outbox，消费者按分区顺序使余额变更生效。不同交易之间不要求全局有序。
- 单 Relay 按 `outbox.id` 升序发送，收到 Kafka ACK 并提交 `sent_at` 后才发送下一条。发送失败、结果不确定或标记失败时停止当前批次，从最早未标记事件重试，保留原 `event_id`、Key、内容和 `occurred_at`。`sent_at` 不代表账户余额已更新。

**消费幂等**

- 账户服务以 `deposit_id + event_type` 去重，已成功处理的事件重复投递时不得再次变更余额。
- 去重记录与余额变更在同一本地事务中提交。事务成功后才能提交消费进度，不得越过同分区内尚未处理成功的消息。
- 重试耗尽、事件顺序异常或数据不一致时，暂停受影响的处理并告警，转人工排查。

**版本兼容**

- 新增可选字段时保持版本不变，消费者忽略未知字段。
- 删除字段、修改字段类型或改变字段语义时升级 `version`。
- 遇到不支持的版本或事件类型时，停止处理该消息并告警，不得跳过该消息提交消费进度。

## 4. 错误码

本节适用于 REST API。请求成功或已接受时 `code` 为 `0`。失败时按[统一响应结构](#13-统一响应结构)返回非零整数 `code`、可读的 `message`、`data: null` 和 `request_id`。遇到未知错误码时，调用方按 HTTP 状态码处理并保留 `request_id` 供排查。

### 4.1 通用错误码

| code | HTTP | 触发条件 | 调用方处理 |
| --- | --- | --- | --- |
| `1001` | 400 | 必填参数缺失、格式错误或取值非法 | 修正请求参数 |
| `1002` | 401 | 未提供有效认证凭据 | 重新认证 |
| `1003` | 403 | 已认证但无接口权限或超出授权范围 | 核对调用身份和授权范围 |
| `1004` | 500 | 服务内部异常 | 按幂等约定有限次退避重试，持续失败时联系运维 |

### 4.2 业务错误码

#### 4.2.1 地址分配

| code | HTTP | 触发条件 | 调用方处理 |
| --- | --- | --- | --- |
| `10001` | 503 | 当前无可分配地址 | 稍后使用原用户和链再次申请 |
| `10002` | 422 | 不支持指定链 | 核对 `chain_id` 后重新申请 |

#### 4.2.2 充值查询

| code | HTTP | 触发条件 | 调用方处理 |
| --- | --- | --- | --- |
| `20001` | 400 | 分页游标无效 | 移除 `cursor`，从首页重新查询 |
| `20002` | 404 | 充值记录不存在或不可见，统一提示“未找到充值记录” | 核对充值 ID 和授权范围 |

列表查询无匹配记录时仍返回 HTTP 200 和空列表。

#### 4.2.3 历史补扫

| code | HTTP | 触发条件 | 调用方处理 |
| --- | --- | --- | --- |
| `30001` | 400 | 起止高度倒置或跨度超出配置上限 | 修正范围或拆分区间 |
| `30002` | 409 | 主扫描尚未覆盖整个请求区间 | 等待主扫描推进至终点 |
| `30003` | 409 | 区间终点尚未最终确定 | 等待最终确定高度达到区间终点 |
| `30004` | 409 | 本地区块缺失或与可信主链哈希不一致 | 暂停补扫，核查区块和检查点 |
| `30005` | 409 | 同链正在执行其他补扫 | 等待当前补扫结束。同一请求重复提交按[幂等规则](#24-发起或继续补扫)处理 |
| `30006` | 503 | 无法取得可信的最终确定高度 | 等待 RPC 恢复后重试，禁止以 `latest` 替代 |
| `30007` | 404 | 尚无已提交的补扫检查点或标识不存在 | 核对 `job_id` 后稍后查询，持续无进度时检查审计日志 |

补扫超时或中断后，使用原参数和原 `Idempotency-Key` 重试。只有发起新的补扫时才生成新标识。每次 HTTP 请求独立记录 `request_id`。
