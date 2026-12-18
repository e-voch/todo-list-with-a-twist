-- +goose Up
-- The outbox (005) is gone: handlers publish to Kafka directly, without
-- waiting. Any event still waiting here is dropped with the table.
DROP TABLE IF EXISTS outbox;

-- +goose Down
CREATE TABLE outbox (
    id         bigserial   PRIMARY KEY,
    event      jsonb       NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);
