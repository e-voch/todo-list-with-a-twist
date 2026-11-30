# HAProxy config for the sidecar in the app and worker groups. It sends
# connections on :5000 to the Patroni leader and on :5001 to the replicas, or
# to the leader if no replica is healthy (postgres-ha.nomad.hcl).
#
# HAProxy finds the members itself through Consul DNS (service postgres-ha,
# which Patroni registers), so a member that moves needs no config change or
# reload. Every 2 s it asks each member's Patroni API (static port 8008) which
# role it has, so after a failover :5000 follows the new leader.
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
    }

    service {
      name     = "todo-app"
      port     = "http"
      provider = "nomad"
      # Opt in to Traefik, which sends every path to these instances.
      tags = [
        "traefik.enable=true",
        "traefik.http.routers.todo.rule=PathPrefix(`/`)",
        "traefik.http.routers.todo.entrypoints=web",
      ]
      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "2s"
      }
    }

    # A separate service, so Prometheus finds the metrics port, not the app's.
    service {
      name     = "todo-app-metrics"
      port     = "metrics"
      provider = "nomad"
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
        image      = "ghcr.io/e-voch/todo-list-with-a-twist:1.10.0"
        entrypoint = ["./migrate"]
        args       = ["up"]
      }

      template {
        destination = "local/env"
        env         = true
        data        = <<EOF
{{ range service "postgres" }}DATABASE_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ else }}{{ range nomadService "postgres" }}DATABASE_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ end }}{{ end }}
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
        ports = ["pg_rw", "pg_ro"]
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
        image = "ghcr.io/e-voch/todo-list-with-a-twist:1.10.0"
        ports = ["http", "metrics"]
        cpu_hard_limit = true
        args = ["-brokers", "${KAFKA_BROKERS}"]
      }

      template {
        destination = "local/env"
        env         = true
        data        = <<EOF
{{ range service "postgres" }}DATABASE_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ else }}{{ range nomadService "postgres" }}DATABASE_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ end }}{{ end }}
{{ range service "postgres-replica" }}DATABASE_READ_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ else }}{{ range nomadService "postgres-replica" }}DATABASE_READ_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ end }}{{ end }}
{{ range service "redis" }}REDIS_ADDR={{ .Address }}:{{ .Port }}{{ else }}{{ range nomadService "redis" }}REDIS_ADDR={{ .Address }}:{{ .Port }}{{ end }}{{ end }}
{{ range service "kafka" }}KAFKA_BROKERS={{ .Address }}:{{ .Port }}{{ else }}{{ range nomadService "kafka" }}KAFKA_BROKERS={{ .Address }}:{{ .Port }}{{ end }}{{ end }}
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
    }

    # The worker serves no web pages, only /metrics for Prometheus.
    service {
      name     = "worker-metrics"
      port     = "metrics"
      provider = "nomad"
      tags     = ["metrics"] # Prometheus scrapes services with this tag
      check {
        type     = "http"
        path     = "/metrics"
        interval = "10s"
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
        ports = ["pg_rw", "pg_ro"]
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
        image      = "ghcr.io/e-voch/todo-list-with-a-twist:1.10.0"
        entrypoint = ["./worker"]
        args       = ["-brokers", "${KAFKA_BROKERS}"]
        ports      = ["metrics"]
      }

      template {
        destination = "local/env"
        env         = true
        data        = <<EOF
{{ range service "postgres" }}DATABASE_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ else }}{{ range nomadService "postgres" }}DATABASE_URL=postgres://todo:todo@{{ .Address }}:{{ .Port }}/todo?sslmode=disable{{ end }}{{ end }}
{{ range service "redis" }}REDIS_ADDR={{ .Address }}:{{ .Port }}{{ else }}{{ range nomadService "redis" }}REDIS_ADDR={{ .Address }}:{{ .Port }}{{ end }}{{ end }}
{{ range service "kafka" }}KAFKA_BROKERS={{ .Address }}:{{ .Port }}{{ else }}{{ range nomadService "kafka" }}KAFKA_BROKERS={{ .Address }}:{{ .Port }}{{ end }}{{ end }}
EOF
      }

      resources {
        cpu    = 200
        memory = 128
      }
    }
  }
}
