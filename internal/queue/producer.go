package queue

import (
	"encoding/json"
	"fmt"

	"github.com/confluentinc/confluent-kafka-go/v2/kafka"

	"todo/internal/task"
)

type Producer struct {
	p     *kafka.Producer
	topic string
}

// NewProducer returns a fire-and-forget producer. Delivery reports are off,
// so nobody has to read them: Publish never learns whether Kafka stored an
// event. librdkafka keeps unsent events in memory and retries them for
// message.timeout.ms (default 5 minutes), so a short Kafka outage loses
// nothing; a longer one, or a restart during it, loses those events.
func NewProducer(brokers, topic string) (*Producer, error) {
	kp, err := kafka.NewProducer(&kafka.ConfigMap{
		"bootstrap.servers":   brokers,
		"go.delivery.reports": false,
	})
	if err != nil {
		return nil, fmt.Errorf("create producer: %w", err)
	}
	return &Producer{p: kp, topic: topic}, nil
}

// Publish queues e for sending and returns at once, without waiting for
// Kafka. It only fails if e can't be queued, e.g. the local queue is full.
func (p *Producer) Publish(e task.EventMessage) error {
	b, err := json.Marshal(e)
	if err != nil {
		return fmt.Errorf("marshal event: %w", err)
	}

	msg := &kafka.Message{
		TopicPartition: kafka.TopicPartition{Topic: &p.topic, Partition: kafka.PartitionAny},
		Value:          b,
	}
	if err := p.p.Produce(msg, nil); err != nil {
		return fmt.Errorf("produce event: %w", err)
	}
	return nil
}

// Close sends what is still queued, waiting at most 5 seconds, then closes.
func (p *Producer) Close() {
	p.p.Flush(5000)
	p.p.Close()
}
