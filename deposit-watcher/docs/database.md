# Deposit Watcher 数据库设计

[系统概要](design.md) · [模块详细设计](design.md#61-模块详细设计) · **数据库** · [接口](api.md) · [安全设计](security.md)

## 1. 设计原则

- **资产身份**：内部用 `tokens.id` 标识资产。ERC-20 按链与合约地址识别，原生资产按链识别。允许同名资产，`symbol` 仅供展示。
- **金额与精度**：以最小单位整数存入 `NUMERIC(78,0)`，展示时按 `decimals` 换算。链、合约和精度一经用于记账就不得改写。更换合约时新增资产记录，保留旧记录供对账。
- **链上数据**：地址和哈希以 `BYTEA` 保存，分别校验 20 和 32 字节长度。时间用 `TIMESTAMPTZ`，统一以 UTC 交换。
- **审计**：保留失效充值。已入账的金额通过追加反向流水冲正，不覆盖原流水。

## 2. 数据表总览

| 分类 | 表名 | 职责 |
| --- | --- | --- |
| 基础配置 | `deposit_addresses` | 绑定充值地址与用户 |
| 基础配置 | `tokens` | 配置资产身份、精度及确认规则 |
| 区块扫描 | `blocks` | 保存主链区块历史，供回溯共同祖先 |
| 区块扫描 | `cursors` | 保存任务检查点，供断点续扫和链连续性校验 |
| 核心业务 | `deposits` | 跟踪一笔充值从发现到入账或失效的过程 |
| 核心业务 | `ledger_entries` | 记录入账与冲正流水 |
| 事件通知 | `outbox` | 保存业务事件及 Kafka 发送结果 |

## 3. 数据库 ER 图

![充值服务的七张表及资产、充值、账本之间的复合外键](diagrams/database.svg)

[Excalidraw 源文件](diagrams/database.excalidraw)

实线表示数据库外键，虚线表示业务关联。同一张表中的多个 FK 标记可能共同组成一条复合外键，具体字段见下文。

## 4. 数据表结构设计

图中列出全部字段及类型。完整建表语句见 [000001_init_schema.up.sql](../migrations/000001_init_schema.up.sql)。[000001_init_schema.down.sql](../migrations/000001_init_schema.down.sql) 按依赖逆序删除七张表，**回滚会清空全部业务数据**，仅在允许丢弃数据的环境中执行。

### 4.1 充值地址池（deposit_addresses）

`id` 为主键。同链内 `address` 和 `derive_index` 分别唯一。仅保存地址和派生序号，不存私钥。绑定时同时写入 `user_id` 和 `assigned_at`，两列必须同时为空或同时有值。已绑定的地址不再分配给其他用户。

| 索引 | 键列 | 条件与用途 |
| --- | --- | --- |
| `uq_addr_binding` | `(chain_id, address, user_id)` | 作为充值记录复合外键的引用目标，校验链、收款地址与用户归属 |
| `uq_addr_user` | `(chain_id, user_id)` | 仅索引已绑定地址，保证同一用户每条链最多一个地址 |
| `idx_addr_free` | `(chain_id, id)` | 仅索引 `user_id IS NULL` 的空闲地址，按 ID 顺序领取 |

### 4.2 资产配置表（tokens）

使用 `id BIGSERIAL PRIMARY KEY`。例如两个合约都声明符号为 USDT，扫描器只匹配当前链上已启用的白名单合约。解析转账时按配置检查最低金额，并显式写入最低确认数和最终确定要求。规则缺项时停止登记并告警，不能把缺失的布尔值解释为 `false`。历史补扫按区块当时适用的规则核验，无法还原时暂停复核。

`uq_token_contract` 保证同链合约唯一，`uq_token_native` 保证每条链最多有一种原生资产（`contract IS NULL`）。`uq_token_chain_id` 为充值记录提供复合外键的引用目标。新资产默认停用，最低充值金额默认为 0，必须显式提供确认规则。

停用资产只需设置 `enabled = false`。唯一索引仍覆盖停用记录，重新启用时沿用原 ID。

### 4.3 区块记录表（blocks）

主键 `(chain_id, number)` 方便按高度回溯，`UNIQUE (chain_id, hash)` 防止同一哈希出现在多个高度。表中仅保留当前主链区块。充值记录独立保存原始区块高度和哈希，不对可被回滚删除的区块行建立外键。

### 4.4 扫描游标表（cursors）

主键 `(chain_id, name)` 为每个任务保存一个检查点。推进或回退游标时，应用需同步更新 `updated_at`。Scanner 读取下一块时，将父哈希与游标中的 `block_hash` 比较。若不一致，先核验节点数据，再用 `blocks` 回溯共同祖先。

历史补扫沿用现有字段，`name` 采用 `rescan:{from_block}:{to_block}:{idempotency_key}`，其中 `idempotency_key` 取自请求头 `Idempotency-Key`。`job_id` 的格式为 `{chain_id}:{from_block}:{to_block}:{idempotency_key}`，同一次补扫重试时保持不变。

| chain_id | name | height | 含义 |
| --- | --- | --- | --- |
| 1 | `scanner` | 120 | 主扫描已处理到 120 |
| 1 | `reconciler` | 99 | 已核对到 99，差异明细单独保留 |
| 1 | `rescan:100:102:69ea6d6a-bdba-414d-93d2-52fc65b6e794` | 101 | 补扫已提交 100、101，下一块为 102 |

补扫游标保存从起点连续提交的最高高度及其真实 `block_hash`，不记录并发读取的最大高度。只有首块成功后才创建游标。游标只表示已提交进度，不能据此区分正在执行、进程中断或执行失败。

### 4.5 充值记录表（deposits）

`id` 标识一条充值记录。原生 ETH 直接转账的 `log_index` 约定为 -1，ERC-20 使用日志索引。金额必须大于零。

`required_conf` 和 `require_finalized` 保存登记时的确认条件，后续配置变更不改写已有记录。前者为正整数，后者为非空布尔值且无默认值。要求最终确定时，即使确认数达标，也须验证原区块属于已最终确定的主链。

| 约束或索引 | 用途 |
| --- | --- |
| `fk_deposit_binding` | `(chain_id, to_addr, user_id)` 引用 `deposit_addresses (chain_id, address, user_id)`，归属不符时整笔写入回滚 |
| `fk_deposit_asset` | 用 `(chain_id, token_id)` 引用 `tokens (chain_id, id)`，防止跨链误配 |
| `uq_deposit_owner` | 唯一键 `(id, token_id, user_id)` 供账本校验充值归属 |
| `uq_deposit_live` | 仅对 `pending` 和 `credited` 的 `(chain_id, tx_hash, log_index)` 去重，失效后可重新登记 |
| `idx_deposit_tx` | 按 `(chain_id, tx_hash)` 查询全部状态，包含已失效的旧分支记录 |
| `idx_deposit_block` | 按 `(chain_id, block_hash)` 定位失效区块上的充值 |
| `idx_deposit_pending` | 按链和区块高度查询待确认充值 |
| `idx_deposit_user` | 按用户、发现时间和 ID 查询充值历史 |

默认状态为 `pending`。只有 `credited` 和 `reverted` 必须保留原入账时间 `credited_at`，其余状态该字段为空。

用户充值历史按发现时间倒序，同一时间用 `id` 决定顺序。首页省略游标条件，下一页传入上一页最后一条记录的完整时间戳和 ID。

```sql
SELECT id, chain_id, token_id, amount, status, detected_at
FROM deposits
WHERE user_id = $1 AND (detected_at, id) < ($2, $3)
ORDER BY detected_at DESC, id DESC
LIMIT $4;
```

### 4.6 账本流水表（ledger_entries）

保留 `token_id` 和 `user_id` 以便直接按资产、用户对账。用一条复合外键同时核对充值、资产和用户，避免一笔有效充值被记到其他资产或其他用户。

`fk_ledger_deposit` 将 `(deposit_id, token_id, user_id)` 关联到 `deposits (id, token_id, user_id)`。`uq_ledger_kind` 保证每笔充值每种流水最多一条。`ck_ledger_direction` 要求入账（`credit`）为正、冲正（`reverse`）为负。

方向约束只校验正负。冲正事务必须读取原入账流水，取其金额的相反数，不能由调用方指定金额。

### 4.7 事务性发件箱（outbox）

`id` 为事件主键。事件载荷包含 `deposit_id`、`event_type`、`user_id`、`chain_id`、`token_id` 和以十进制字符串表示的最小单位金额。消费者按资产 ID 记账，按充值 ID 和事件类型去重。索引 `idx_outbox_unsent` 仅收录 `sent_at IS NULL` 的记录，供单个活动 Relay 按 `id` 升序批量读取、逐条发送。发送或标记失败时停止本批次，从最早未标记的事件重试。

同一交易的事件由 Scanner 串行写入，旧记录的冲正事务提交后才允许新记录入账。顺序依赖这一写入约束，`BIGSERIAL` 本身不保证并发事务的提交顺序。

## 5. 事务边界

| 操作 | 同一数据库事务内完成的写入 |
| --- | --- |
| 分配地址 | 锁定空闲行，绑定用户并记录分配时间 |
| T1 扫描 | 保存区块、登记待确认充值及确认条件、推进主游标 |
| 历史补扫 | 逐高度用 `FOR SHARE` 锁定对应的 `blocks` 行，复核哈希，新增缺失的待确认记录并推进独立游标 |
| T2 入账 | 更新为 `credited` 并写入 `credited_at`、追加入账流水、写入已入账事件 |
| 重组回滚 | 按高度升序用 `FOR UPDATE` 锁定失效区块，再按链和旧区块哈希查询充值，执行孤立或撤销，必要时追加冲正流水和撤销事件，删除失效区块并回退游标 |
| T3 投递标记 | 收到 Kafka ACK 后更新当前事件的 `sent_at`，提交成功后才能发送下一条 |

RPC 查询和 Kafka 发送均在数据库事务外执行。补扫预取时校验区块在可信最终确定链上的归属，持锁后核对本地 `blocks.hash`、预取区块哈希及充值的 `block_hash`。区块缺失或哈希不一致时回滚，不推进检查点。

补扫和重组使用 `READ COMMITTED`。回滚事务取得区块锁后，再用**下一条 SQL** 查询受影响充值，确保能看到等待锁期间补扫已提交的记录。若回滚先取得锁，补扫须在等待结束后重新核验区块。
