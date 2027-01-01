-- 回滚初始化版本会删除全部业务数据。禁止在需要保留数据的环境中执行。
BEGIN;

DROP TABLE outbox;
DROP TABLE ledger_entries;
DROP TABLE deposits;
DROP TABLE cursors;
DROP TABLE blocks;
DROP TABLE tokens;
DROP TABLE deposit_addresses;

COMMIT;
