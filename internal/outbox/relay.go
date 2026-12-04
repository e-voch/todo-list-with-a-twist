// Package outbox sends the events that writes left in the outbox table to
// Kafka. Every app copy runs one Relay; the table makes it safe for them to
// run at once (see storage.PostgresStore.SendOutbox).
package outbox

import (
	"context"
	"fmt"
	"log/slog"
	"math"
	"time"

	"github.com/prometheus/client_golang/prometheus"

	"todo/internal/task"
)

// batchSize is the most events one round takes. A full batch means more are
// probably waiting, so the next round starts at once instead of after interval.
const batchSize = 100

// interval is how long the relay waits after a round that emptied the outbox
// or failed. It is also roughly how late an event reaches the worker.
const interval = time.Second

// Store is the outbox side of storage.PostgresStore.
type Store interface {
	SendOutbox(ctx context.Context, limit int, send func([]task.EventMessage) error) (int, error)
	OutboxPending(ctx context.Context) (int, error)
}

// Publisher sends one event and waits until Kafka has stored it.
// *queue.Producer satisfies it.
type Publisher interface {
	Publish(e task.EventMessage) error
}

type Relay struct {
	store  Store
	pub    Publisher
	logger *slog.Logger
	sent   prometheus.Counter
	errors prometheus.Counter
}

// NewRelay returns a relay from store to pub and registers its metrics with reg.
func NewRelay(store Store, pub Publisher, logger *slog.Logger, reg prometheus.Registerer) *Relay {
	r := &Relay{
		store:  store,
		pub:    pub,
		logger: logger,
		sent: prometheus.NewCounter(prometheus.CounterOpts{
			Name: "outbox_sent_total",
			Help: "Events this copy sent from the outbox to Kafka.",
		}),
		errors: prometheus.NewCounter(prometheus.CounterOpts{
			Name: "outbox_send_errors_total",
			Help: "Relay rounds that failed (Kafka or Postgres down); their events stay in the outbox.",
		}),
	}
	// Counted when Prometheus scrapes, so it is the whole table, not this copy's
	// share. It climbs while Kafka is down and falls back to 0 once it's up.
	pending := prometheus.NewGaugeFunc(prometheus.GaugeOpts{
		Name: "outbox_pending",
		Help: "Events in the outbox waiting to be sent to Kafka.",
	}, func() float64 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		n, err := store.OutboxPending(ctx)
		if err != nil {
			return math.NaN() // unknown, rather than a misleading 0
		}
		return float64(n)
	})
	reg.MustRegister(r.sent, r.errors, pending)
	return r
}

// Run sends events until ctx is cancelled.
func (r *Relay) Run(ctx context.Context) {
	r.logger.Info("outbox relay started")
	for {
		n, err := r.store.SendOutbox(ctx, batchSize, r.send)
		if err != nil {
			r.errors.Inc()
			r.logger.Error("outbox send failed, will retry", "err", err)
		}
		r.sent.Add(float64(n))

		if err == nil && n == batchSize {
			if ctx.Err() != nil {
				return
			}
			continue // a full batch: more are probably waiting
		}
		select {
		case <-ctx.Done():
			r.logger.Info("outbox relay stopped")
			return
		case <-time.After(interval):
		}
	}
}

// send publishes events in order and stops at the first failure. The whole
// batch then stays in the outbox, so the ones already sent go again next
// round: duplicates, which the worker handles, rather than gaps.
func (r *Relay) send(events []task.EventMessage) error {
	for _, e := range events {
		if err := r.pub.Publish(e); err != nil {
			return fmt.Errorf("publish %s event for task %s: %w", e.Type, e.Task.ID, err)
		}
	}
	return nil
}
