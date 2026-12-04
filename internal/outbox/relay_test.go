package outbox

import (
	"context"
	"errors"
	"log/slog"
	"math"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/testutil"

	"todo/internal/task"
)

var discard = slog.New(slog.DiscardHandler)

// fakeStore is an in-memory outbox. Like the real one, a failed send keeps
// the whole batch.
type fakeStore struct {
	mu      sync.Mutex
	pending []task.EventMessage
	err     error // returned by OutboxPending
}

func (s *fakeStore) SendOutbox(_ context.Context, limit int, send func([]task.EventMessage) error) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	batch := s.pending[:min(limit, len(s.pending))]
	if len(batch) == 0 {
		return 0, nil
	}
	if err := send(batch); err != nil {
		return 0, err
	}
	s.pending = s.pending[len(batch):]
	return len(batch), nil
}

func (s *fakeStore) OutboxPending(context.Context) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.pending), s.err
}

func (s *fakeStore) left() int {
	n, _ := s.OutboxPending(context.Background())
	return n
}

// fakePublisher records events. While down is true, every Publish fails.
type fakePublisher struct {
	mu   sync.Mutex
	sent []task.EventMessage
	down bool
}

var errKafkaDown = errors.New("kafka down")

func (p *fakePublisher) Publish(e task.EventMessage) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.down {
		return errKafkaDown
	}
	p.sent = append(p.sent, e)
	return nil
}

func (p *fakePublisher) setDown(down bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.down = down
}

func (p *fakePublisher) count() int {
	p.mu.Lock()
	defer p.mu.Unlock()
	return len(p.sent)
}

func events(n int) []task.EventMessage {
	out := make([]task.EventMessage, n)
	for i := range out {
		out[i] = task.EventMessage{Type: task.EventCreated, Task: task.Task{ID: uuid.New()}}
	}
	return out
}

// waitFor polls cond until it holds, or fails the test after a few seconds.
func waitFor(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// More than one batch is waiting: the relay sends them all without waiting
// interval between full batches.
func Test_Relay_SendsEverything(t *testing.T) {
	store := &fakeStore{pending: events(2*batchSize + 5)}
	pub := &fakePublisher{}
	reg := prometheus.NewRegistry()
	r := NewRelay(store, pub, discard, reg)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go r.Run(ctx)

	// Within one interval: the two full batches go back to back, and the
	// last 5 go in the round right after them.
	start := time.Now()
	waitFor(t, "every event to be sent", func() bool { return pub.count() == 2*batchSize+5 })
	if took := time.Since(start); took > interval/2 {
		t.Errorf("sending 3 batches took %v, want well under one interval (%v)", took, interval)
	}
	if store.left() != 0 {
		t.Errorf("outbox has %d events left, want 0", store.left())
	}
	if got := testutil.ToFloat64(r.sent); got != 2*batchSize+5 {
		t.Errorf("outbox_sent_total = %v, want %d", got, 2*batchSize+5)
	}
}

// While Kafka is down nothing is lost; once it's back everything goes out.
func Test_Relay_KafkaDown(t *testing.T) {
	store := &fakeStore{pending: events(3)}
	pub := &fakePublisher{down: true}
	r := NewRelay(store, pub, discard, prometheus.NewRegistry())

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go r.Run(ctx)

	waitFor(t, "a failed round", func() bool { return testutil.ToFloat64(r.errors) >= 1 })
	if store.left() != 3 {
		t.Fatalf("outbox has %d events while Kafka is down, want 3", store.left())
	}

	pub.setDown(false)
	waitFor(t, "the events to be sent after Kafka is back", func() bool { return pub.count() == 3 })
	if store.left() != 0 {
		t.Errorf("outbox has %d events left, want 0", store.left())
	}
}

// send stops at the first failure, so the batch stays in the outbox whole.
func Test_Relay_send_StopsAtFirstFailure(t *testing.T) {
	pub := &failAfter{n: 1}
	r := NewRelay(&fakeStore{}, pub, discard, prometheus.NewRegistry())

	err := r.send(events(3))
	if !errors.Is(err, errKafkaDown) {
		t.Fatalf("send error = %v, want %v", err, errKafkaDown)
	}
	if pub.calls != 2 {
		t.Errorf("Publish called %d times, want 2 (one success, then the failure)", pub.calls)
	}
}

// failAfter succeeds n times, then fails.
type failAfter struct {
	n, calls int
}

func (p *failAfter) Publish(task.EventMessage) error {
	p.calls++
	if p.calls > p.n {
		return errKafkaDown
	}
	return nil
}

func Test_Relay_Run_StopsOnCancel(t *testing.T) {
	r := NewRelay(&fakeStore{}, &fakePublisher{}, discard, prometheus.NewRegistry())
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { r.Run(ctx); close(done) }()

	cancel()
	select {
	case <-done:
	case <-time.After(2 * interval):
		t.Fatal("Run did not return after its context was cancelled")
	}
}

func Test_Relay_PendingMetric(t *testing.T) {
	store := &fakeStore{pending: events(4)}
	reg := prometheus.NewRegistry()
	NewRelay(store, &fakePublisher{}, discard, reg)

	if got := gauge(t, reg); got != 4 {
		t.Errorf("outbox_pending = %v, want 4", got)
	}

	// If the count fails, the gauge says "unknown", not 0.
	store.err = errors.New("postgres down")
	if got := gauge(t, reg); !math.IsNaN(got) {
		t.Errorf("outbox_pending with a failing count = %v, want NaN", got)
	}
}

func gauge(t *testing.T, reg *prometheus.Registry) float64 {
	t.Helper()
	families, err := reg.Gather()
	if err != nil {
		t.Fatalf("gather: %v", err)
	}
	for _, f := range families {
		if f.GetName() == "outbox_pending" {
			return f.GetMetric()[0].GetGauge().GetValue()
		}
	}
	t.Fatal("outbox_pending not registered")
	return 0
}
