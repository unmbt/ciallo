---
name: ciallo-queue-outbox
description: ORM Transactional Outbox relay (atomic claiming, exponential backoff, DLQ) for unmbt/ciallo-queue.
---

# unmbt/ciallo-queue-outbox

- Provision `_ciallo_outbox` using `outbox_table_ddl(dialect)`.
- Enqueue inside business transactions via `OutboxQueue::enqueue_in_tx(tx, queue~, payload~)` and relay via `poll_and_dispatch(db, dispatch)`.
- Keeps `unmbt/ciallo-queue` free of ORM dependencies unless transactional outbox persistence is needed.
