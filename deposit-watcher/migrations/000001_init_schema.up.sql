BEGIN;

CREATE TABLE deposit_addresses (
    id           BIGSERIAL PRIMARY KEY,
    chain_id     BIGINT NOT NULL CHECK (chain_id > 0),
    address      BYTEA NOT NULL CHECK (octet_length(address) = 20),
    derive_index BIGINT NOT NULL CHECK (derive_index >= 0),
    user_id      BIGINT,
    assigned_at  TIMESTAMPTZ,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (chain_id, address),
    UNIQUE (chain_id, derive_index),
    CONSTRAINT uq_addr_binding UNIQUE (chain_id, address, user_id),
    CHECK ((user_id IS NULL) = (assigned_at IS NULL))
);

CREATE UNIQUE INDEX uq_addr_user ON deposit_addresses (chain_id, user_id)
    WHERE user_id IS NOT NULL;
CREATE INDEX idx_addr_free ON deposit_addresses (chain_id, id)
    WHERE user_id IS NULL;

COMMENT ON TABLE deposit_addresses IS '充值地址池，同一用户在每条链上绑定一个固定地址';

CREATE TABLE tokens (
    id            BIGSERIAL PRIMARY KEY,
    chain_id      BIGINT NOT NULL CHECK (chain_id > 0),
    symbol        TEXT NOT NULL CHECK (btrim(symbol) <> ''),
    contract      BYTEA CHECK (octet_length(contract) = 20),
    decimals      INT NOT NULL CHECK (decimals BETWEEN 0 AND 255),
    min_deposit   NUMERIC(78,0) NOT NULL DEFAULT 0 CHECK (min_deposit >= 0 AND min_deposit <> 'NaN'),
    confirm_rules JSONB NOT NULL CHECK (confirm_rules <> 'null'::jsonb),
    enabled       BOOLEAN NOT NULL DEFAULT false,
    CONSTRAINT uq_token_chain_id UNIQUE (chain_id, id)
);

CREATE UNIQUE INDEX uq_token_contract ON tokens (chain_id, contract)
    WHERE contract IS NOT NULL;
CREATE UNIQUE INDEX uq_token_native ON tokens (chain_id)
    WHERE contract IS NULL;

COMMENT ON TABLE tokens IS '按链配置的充值资产白名单';
COMMENT ON COLUMN tokens.contract IS '原生资产为 NULL，代币按链与合约地址识别';
COMMENT ON COLUMN tokens.min_deposit IS '最低充值金额，以资产最小单位计';

CREATE TABLE blocks (
    chain_id    BIGINT NOT NULL CHECK (chain_id > 0),
    number      BIGINT NOT NULL CHECK (number >= 0),
    hash        BYTEA NOT NULL CHECK (octet_length(hash) = 32),
    parent_hash BYTEA NOT NULL CHECK (octet_length(parent_hash) = 32),
    block_time  TIMESTAMPTZ NOT NULL,
    scanned_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (chain_id, number),
    UNIQUE (chain_id, hash)
);

COMMENT ON TABLE blocks IS '当前主链区块，供重组时回溯共同祖先';

CREATE TABLE cursors (
    chain_id   BIGINT NOT NULL CHECK (chain_id > 0),
    name       TEXT NOT NULL CHECK (btrim(name) <> ''),
    height     BIGINT NOT NULL CHECK (height >= 0),
    block_hash BYTEA NOT NULL CHECK (octet_length(block_hash) = 32),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (chain_id, name)
);

COMMENT ON TABLE cursors IS '扫描、补扫和对账各自的连续提交检查点';
COMMENT ON COLUMN cursors.name IS 'scanner、reconciler 或 rescan:{from_block}:{to_block}:{idempotency_key}';

-- 区块回滚后仍需保留失效充值，因此不引用 blocks。
CREATE TABLE deposits (
    id            BIGSERIAL PRIMARY KEY,
    chain_id      BIGINT NOT NULL,
    tx_hash       BYTEA NOT NULL CHECK (octet_length(tx_hash) = 32),
    log_index     INT NOT NULL CHECK (log_index >= -1),
    block_number  BIGINT NOT NULL CHECK (block_number >= 0),
    block_hash    BYTEA NOT NULL CHECK (octet_length(block_hash) = 32),
    token_id      BIGINT NOT NULL,
    from_addr     BYTEA NOT NULL CHECK (octet_length(from_addr) = 20),
    to_addr       BYTEA NOT NULL CHECK (octet_length(to_addr) = 20),
    amount        NUMERIC(78,0) NOT NULL CHECK (amount > 0 AND amount <> 'NaN'),
    user_id       BIGINT NOT NULL,
    required_conf INT NOT NULL CHECK (required_conf > 0),
    require_finalized BOOLEAN NOT NULL,
    status        TEXT NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending', 'credited', 'orphaned', 'reverted')),
    detected_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    credited_at   TIMESTAMPTZ,
    CHECK ((status IN ('credited', 'reverted')) = (credited_at IS NOT NULL)),
    CONSTRAINT fk_deposit_binding FOREIGN KEY (chain_id, to_addr, user_id)
        REFERENCES deposit_addresses (chain_id, address, user_id),
    CONSTRAINT fk_deposit_asset FOREIGN KEY (chain_id, token_id)
        REFERENCES tokens (chain_id, id),
    CONSTRAINT uq_deposit_owner UNIQUE (id, token_id, user_id)
);

CREATE UNIQUE INDEX uq_deposit_live ON deposits (chain_id, tx_hash, log_index)
    WHERE status IN ('pending', 'credited');
CREATE INDEX idx_deposit_tx ON deposits (chain_id, tx_hash);
CREATE INDEX idx_deposit_block ON deposits (chain_id, block_hash);
CREATE INDEX idx_deposit_pending ON deposits (chain_id, block_number)
    WHERE status = 'pending';
CREATE INDEX idx_deposit_user ON deposits (user_id, detected_at DESC, id DESC);

COMMENT ON TABLE deposits IS '充值记录，保留因链重组失效的历史记录';
COMMENT ON COLUMN deposits.log_index IS '原生 ETH 直接转账为 -1，ERC-20 使用链上日志索引';
COMMENT ON COLUMN deposits.required_conf IS '发现充值时确定的最低确认数';
COMMENT ON COLUMN deposits.require_finalized IS '登记时确定的确认条件，为真时须等待充值所在区块最终确定';
COMMENT ON COLUMN deposits.credited_at IS '首次入账时间，冲正后保留';

CREATE TABLE ledger_entries (
    id         BIGSERIAL PRIMARY KEY,
    deposit_id BIGINT NOT NULL,
    user_id    BIGINT NOT NULL,
    token_id   BIGINT NOT NULL,
    amount     NUMERIC(78,0) NOT NULL CHECK (amount <> 'NaN'),
    kind       TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_ledger_deposit FOREIGN KEY (deposit_id, token_id, user_id)
        REFERENCES deposits (id, token_id, user_id),
    CONSTRAINT uq_ledger_kind UNIQUE (deposit_id, kind),
    CONSTRAINT ck_ledger_direction CHECK (
        (kind = 'credit' AND amount > 0) OR
        (kind = 'reverse' AND amount < 0)
    )
);

COMMENT ON TABLE ledger_entries IS '充值入账及冲正流水，按最小单位记录有符号金额';

CREATE TABLE outbox (
    id         BIGSERIAL PRIMARY KEY,
    topic      TEXT NOT NULL CHECK (btrim(topic) <> ''),
    msg_key    TEXT NOT NULL CHECK (btrim(msg_key) <> ''),
    payload    JSONB NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    sent_at    TIMESTAMPTZ
);

CREATE INDEX idx_outbox_unsent ON outbox (id) WHERE sent_at IS NULL;

COMMENT ON TABLE outbox IS '与充值状态及账本流水一起提交的业务事件';
COMMENT ON COLUMN outbox.sent_at IS '收到 Kafka 确认的时间';

COMMIT;
