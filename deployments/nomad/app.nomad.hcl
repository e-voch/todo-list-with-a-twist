# HAProxy config for the sidecar in the app and worker groups. It sends
# connections on :5000 to the Patroni leader and on :5001 to the replicas, or
# to the leader if no replica is healthy (postgres-ha.nomad.hcl).
#
# HAProxy finds the members itself through Consul DNS (service postgres-ha,
# which Patroni registers), so a member that moves needs no config change or
# reload. Every 2 s it asks each member's Patroni API (static port 8008) which
# role it has, so after a failover :5000 follows the new leader.
#
# It does the same for Redis (:6379) and Kafka (:9092). The app connects to
# this sidecar, whose address Nomad always knows, instead of reading Redis's and
# Kafka's addresses from Consul in its env template. When those lookups lived
# in the template, Kafka moving re-rendered it, which restarted every app copy
# at once, and while Kafka was gone the template rendered no KAFKA_BROKERS at
# all, so the copies failed to start (seen in the 2026-12-01 server-loss test).
locals {
  haproxy_cfg = <<EOF
global
  maxconn 200
  # No "log" line: HAProxy already writes server up/down and DNS changes to
  # stderr as warnings (with startup errors), and per-connection logs aren't
  # wanted. A "log stdout" line would print each of those events a second time.

# Consul DNS on this node's agent.
resolvers consul
  nameserver consul {{ env "attr.unique.network.ip-address" }}:8600
  accepted_payload_size 8192 # room for several SRV answers in one reply
  timeout resolve 1s         # ask again every second
  timeout retry 1s
  hold valid 10s             # trust a good answer this long if Consul stops answering
  hold obsolete 30s          # keep a vanished member 30 s before emptying its slot

defaults
  mode tcp # pass the Postgres bytes through, don't parse them
  timeout connect 3s
  timeout client 30m
  timeout server 30m
  timeout check 2s
  # check every 2 s; 2 failures = down, 2 successes = up. When a server goes
  # down, close its open connections so the app's pools don't keep using it.
  default-server inter 2s fall 2 rise 2 on-marked-down shutdown-sessions

# :5000, writes: always the leader.
frontend writes
  bind :5000
  default_backend primary

# :5001, reads: the replicas, or the leader if no replica is healthy.
frontend reads
  bind :5001
  use_backend replicas if { nbsrv(replicas) gt 0 }
  default_backend primary

# Both backends get the same members from DNS. Each one's health check picks
# which of them may take connections. 3 slots, one per pgha volume.
# init-addr none: start even if DNS has no answer yet; slots fill in later.
backend primary
  option httpchk
  http-check send meth GET uri /primary # 200 only on the leader
  http-check expect status 200
  server-template pg 3 _postgres-ha._tcp.service.consul resolvers consul resolve-prefer ipv4 init-addr none check port 8008

backend replicas
  balance roundrobin
  option httpchk
  http-check send meth GET uri /replica # 200 only on a healthy, streaming replica
  http-check expect status 200
  server-template pg 3 _postgres-ha._tcp.service.consul resolvers consul resolve-prefer ipv4 init-addr none check port 8008

# :6379, Redis, and :9092, Kafka: one copy of each, so one slot each. The
# check is a plain TCP connect. For Kafka, only the first connection comes
# through here: Kafka then tells the client its real address, and the client
# connects to that directly. When Kafka comes back on a new port, the client
# asks again through here and learns the new address. "listen" is a frontend
# and backend in one, enough when there is a single place to send to.
listen redis
  bind :6379
  server-template redis 1 _redis._tcp.service.consul resolvers consul resolve-prefer ipv4 init-addr none check

listen kafka
  bind :9092
  server-template kafka 1 _kafka._tcp.service.consul resolvers consul resolve-prefer ipv4 init-addr none check
EOF
}

job "app" {
  type = "service"

  node_pool = "all"

  affinity {
    attribute = "${node.pool}"
    value     = "default"
    weight    = 100
  }

  group "app" {
    count = 3 # the starting count; the autoscaler adjusts it from here

    constraint {
      operator  = "distinct_property"
      attribute = "${node.unique.id}"
      value     = "2"
    }

    shutdown_delay = "5s"

    scaling {
      enabled = true
      min     = 3
      max     = 8

      policy {
        evaluation_interval = "30s" # run the loop every 30sd
        cooldown            = "2m"  # after a change, wait before changing again

        check "cpu" {
          source = "prometheus"
          # max, not avg: Traefik gives every copy the same share, so one copy at
          # its CPU limit queues requests (seen at 10 s p95) while the average
          # still looks fine.
          # 0.3 = the copy's CPU limit in cores: 600 MHz on nodes that count
          # 2000 MHz per core. Change both together.
          query  = "100 * max(rate(process_cpu_seconds_total{job=\"todo\"}[1m])) / 0.3"

          strategy "target-value" {
            # 80% of 600 MHz is 0.24 cores, roughly 180 req/s per instance,
            # leaving 20% headroom before the hard limit throttles it.
            target = 80
          }
        }
      }
    }

    network {
      port "http" {
        to = 8080
      }
      port "metrics" {
        to = 9091
      }
      # HAProxy (task "haproxy"): leader and replicas. Each group gets its own
      # dynamic ports on the server's IP; the default network mode gives every
      # task its own network, so tasks can't share 127.0.0.1.
      port "pg_rw" {
        to = 5000
      }
      port "pg_ro" {
        to = 5001
      }
      # HAProxy again: Redis and Kafka.
      port "redis" {
        to = 6379
      }
      port "kafka" {
        to = 9092
      }
    }

    service {
      name     = "todo-app"
      port     = "http"
      provider = "consul"
      # Opt in to Traefik, which sends every path to these instances.
      tags = [
        "traefik.enable=true",
        "traefik.http.routers.todo.rule=PathPrefix(`/`)",
        "traefik.http.routers.todo.entrypoints=web",
        # If a copy can't be reached (e.g. its server just died and Consul
        # hasn't noticed yet), send the request to another copy once.
        # Traefik retries only when the copy doesn't answer at all; the rare
        # catch is a copy that dies mid-request, where a write could run twice.
        "traefik.http.middlewares.todo-retry.retry.attempts=2",
        "traefik.http.routers.todo.middlewares=todo-retry",
      ]
      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "2s"
      }
      # This copy's HAProxy sidecar. Without it the app reaches no database,
      # cache or queue, yet its own port stays open, so Traefik would keep
      # sending it users. With both checks the copy is healthy only when both
      # pass. It checks the sidecar, not the database behind it: during a
      # failover every copy would fail a database check at once, leaving
      # Traefik no copy to send anyone to.
      check {
        name     = "haproxy"
        type     = "tcp"
        port     = "pg_rw"
        interval = "5s"
        timeout  = "2s"
      }
    }

    # A separate service, so Prometheus finds the metrics port, not the app's.
    service {
      name     = "todo-app-metrics"
      port     = "metrics"
      provider = "consul"
      tags     = ["metrics"] # Prometheus scrapes services with this tag
      check {
        type     = "http"
        path     = "/metrics"
        interval = "10s"
        timeout  = "2s"
      }
    }

    # Runs to completion before "app" starts, like depends_on: service_completed_successfully
    task "migrate" {
      lifecycle {
        hook    = "prestart"
        sidecar = false        # false = run once and exit, rather than staying up next to the app
      }

      driver = "docker"
      config {
        image      = "ghcr.io/e-voch/todo-list-with-a-twist:1.11.9"
        entrypoint = ["./migrate"]
        args       = ["up"]
      }

      template {
        destination = "local/env"
        env         = true
        data        = <<EOF
DATABASE_URL=postgres://todo:todo@{{ env "NOMAD_ADDR_pg_rw" }}/todo?sslmode=disable
EOF
      }

      resources {
        cpu    = 100
        memory = 64
      }
    }

    task "haproxy" {
      lifecycle {
        hook    = "prestart"
        sidecar = true # start before the app and keep running next to it
      }

      driver = "docker"
      config {
        image = "haproxy:3.2.27"
        ports = ["pg_rw", "pg_ro", "redis", "kafka"]
        # The image's entrypoint adds -W (master-worker), which makes SIGUSR2
        # reload the config without dropping open connections.
        args = ["-f", "/local/haproxy.cfg"]
      }

      template {
        destination   = "local/haproxy.cfg"
        data          = local.haproxy_cfg
        change_mode   = "signal"
        change_signal = "SIGUSR2"
      }

      resources {
        cpu    = 50
        memory = 32
      }
    }

    task "app" {
      driver = "docker"
      config {
        image = "ghcr.io/e-voch/todo-list-with-a-twist:1.11.9"
        ports = ["http", "metrics"]
        cpu_hard_limit = true
        # Kafka through the HAProxy sidecar. Nomad always sets NOMAD_ADDR_kafka,
        # so this can never be empty.
        args = ["-brokers", "${NOMAD_ADDR_kafka}"]
      }

      # Every address here is this group's own HAProxy, so nothing in it
      # changes when a backing service moves, and the app is never restarted
      # for it.
      template {
        destination = "local/env"
        env         = true
        data        = <<EOF
DATABASE_URL=postgres://todo:todo@{{ env "NOMAD_ADDR_pg_rw" }}/todo?sslmode=disable
DATABASE_READ_URL=postgres://todo:todo@{{ env "NOMAD_ADDR_pg_ro" }}/todo?sslmode=disable
REDIS_ADDR={{ env "NOMAD_ADDR_redis" }}
EOF
      }

      resources {
        # Hard limit (cpu_hard_limit above). Was 300: nodes sat at ~40% CPU
        # while copies hit their limit. The query's 0.3 must match this.
        cpu    = 600
        memory = 128
      }
    }
  }

  # A separate group, so Nomad can place and scale the worker independently of the app.
  group "worker" {
    shutdown_delay = "5s"

    network {
      port "metrics" {
        to = 9091
      }
      # HAProxy, as in the app group.
      port "pg_rw" {
        to = 5000
      }
      port "pg_ro" {
        to = 5001
      }
      port "redis" {
        to = 6379
      }
      port "kafka" {
        to = 9092
      }
    }

    # The worker serves no web pages, only /metrics for Prometheus.
    service {
      name     = "worker-metrics"
      port     = "metrics"
      provider = "consul"
      tags     = ["metrics"] # Prometheus scrapes services with this tag
      check {
        type     = "http"
        path     = "/metrics"
        interval = "10s"
        timeout  = "2s"
      }
      # This copy's HAProxy sidecar, as in the app group.
      check {
        name     = "haproxy"
        type     = "tcp"
        port     = "pg_rw"
        interval = "5s"
        timeout  = "2s"
      }
    }

    # Same as the app group's haproxy task.
    task "haproxy" {
      lifecycle {
        hook    = "prestart"
        sidecar = true
      }

      driver = "docker"
      config {
        image = "haproxy:3.2.27"
        ports = ["pg_rw", "pg_ro", "redis", "kafka"]
        args  = ["-f", "/local/haproxy.cfg"]
      }

      template {
        destination   = "local/haproxy.cfg"
        data          = local.haproxy_cfg
        change_mode   = "signal"
        change_signal = "SIGUSR2"
      }

      resources {
        cpu    = 50
        memory = 32
      }
    }

    task "worker" {
      driver = "docker"
      config {
        image      = "ghcr.io/e-voch/todo-list-with-a-twist:1.11.9"
        entrypoint = ["./worker"]
        args       = ["-brokers", "${NOMAD_ADDR_kafka}"] # through HAProxy, as in the app
        ports      = ["metrics"]
      }

      # Only this group's own HAProxy, as in the app's template.
      template {
        destination = "local/env"
        env         = true
        data        = <<EOF
DATABASE_URL=postgres://todo:todo@{{ env "NOMAD_ADDR_pg_rw" }}/todo?sslmode=disable
REDIS_ADDR={{ env "NOMAD_ADDR_redis" }}
EOF
      }

      resources {
        cpu    = 200
        memory = 128
      }
    }
  }
}
