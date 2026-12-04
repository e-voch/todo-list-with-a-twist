-- +goose Up
-- Transactional outbox. Create, Update and Delete insert their event here in
-- the same transaction as the task change, so a saved task always has its
-- event, and a request never waits on Kafka. Each app copy's relay
-- (internal/outbox) sends the rows to Kafka and deletes them once Kafka has
-- confirmed them.
CREATE TABLE outbox (
    id         bigserial   PRIMARY KEY, -- send order
    event      jsonb       NOT NULL,    -- a task.EventMessage, as sent to Kafka
    created_at timestamptz NOT NULL DEFAULT now()
);

-- +goose Down
DROP TABLE IF EXISTS outbox;
