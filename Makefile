.PHONY: help fmt vet lint build run test test-e2e coverage cover up down reset kafka migrate-status migrate-up migrate-down \
	nomad-agent nomad-volumes nomad-up nomad-down nomad-reset nomad-status nomad-url test-e2e-nomad \
	nomad-logs-up nomad-logs-down nomad-dashboards-url nomad-metrics-up nomad-metrics-down nomad-prometheus-url \
	nomad-grafana-url nomad-traefik-url cluster-plan cluster-up

DATABASE_URL = postgres://todo:todo@localhost:5432/todo?sslmode=disable
UNIT_PKGS = $$(go list ./... | grep -v /test/e2e)

NOMAD_DIR = deployments/nomad
# Backing services first: the todo job reads their addresses when it starts.
NOMAD_INFRA = postgres postgres-replica redis kafka
# OpenSearch first: Dashboards and Fluent Bit read its address when they start.
NOMAD_LOGS = opensearch opensearch-dashboards fluent-bit
# Prometheus first: Grafana reads its address when it starts. node-exporter
# is a system job, so it runs on every node.
NOMAD_METRICS = prometheus grafana node-exporter
# Everything production runs, in start order. Backing services first: the app
# looks them up when it starts. Metrics and logging use the lists above.
CLUSTER_JOBS = postgres-ha redis kafka app traefik
# Volumes a fresh cluster needs. The old pgdata and pgdata-replica are left
# out: their jobs were replaced by postgres-ha.
CLUSTER_VOLUMES = kafkadata osdata promdata pgha-1 pgha-2 pgha-3
# Host volume folders for the Nomad jobs, the Nomad version of compose's named volumes.
NOMAD_DATA = $(CURDIR)/.nomad-data

help:
	@echo "Available targets:"
	@echo "  fmt             format code"
	@echo "  vet             vet code"
	@echo "  lint            run golangci-lint in docker"
	@echo "  build           build the binary into bin/todo"
	@echo "  run             run the server, with readable text logs (LOG_LEVEL=debug for more)"
	@echo "  test            run unit and integration tests, skips e2e (bypasses cache)"
	@echo "  test-e2e        run e2e tests against the running app (make up && make run first)"
	@echo "  coverage        generate coverage.out (skips e2e)"
	@echo "  cover           generate coverage and open the HTML report"
	@echo "  up              start the stack, apply migrations and create the kafka topic"
	@echo "  down            stop and remove the containers (keeps data)"
	@echo "  reset           stop everything and DELETE all postgres and kafka data"
	@echo "  kafka           show every message on the tasks topic (Ctrl+C to stop)"
	@echo "  migrate-status  show which database migrations have been applied"
	@echo "  migrate-up      apply all pending database migrations"
	@echo "  migrate-down    undo the last applied database migration"
	@echo "  nomad-agent     start a local Nomad dev agent (blocks, run it in its own terminal)"
	@echo "  nomad-volumes   create the pgdata, pgdata-replica, kafkadata, osdata, promdata and pgha host volumes on a real cluster (once)"
	@echo "  nomad-up        deploy postgres, its replica, redis, kafka, the todo app, then traefik to Nomad"
	@echo "  nomad-logs-up   deploy opensearch, opensearch-dashboards and fluent-bit to Nomad"
	@echo "  nomad-logs-down stop and remove the opensearch, opensearch-dashboards and fluent-bit jobs (keeps data)"
	@echo "  nomad-metrics-up   deploy prometheus, grafana and node-exporter to Nomad"
	@echo "  nomad-metrics-down stop and remove the prometheus, grafana and node-exporter jobs"
	@echo "  nomad-down      stop and remove every Nomad job, logging included (keeps data)"
	@echo "  nomad-reset     stop every Nomad job and DELETE all postgres and kafka data"
	@echo "  nomad-status    show the status of every Nomad job"
	@echo "  nomad-url       print the address the todo app is listening on"
	@echo "  nomad-dashboards-url print the address OpenSearch Dashboards is listening on"
	@echo "  nomad-prometheus-url print the address Prometheus is listening on"
	@echo "  nomad-grafana-url print the address Grafana is listening on (login admin/admin)"
	@echo "  nomad-traefik-url print the Traefik dashboard address on every node"
	@echo "  test-e2e-nomad  run e2e tests against the app running on Nomad"
	@echo "  cluster-plan    compare every production job file with what runs on the cluster (changes nothing)"
	@echo "  cluster-up      bring a real cluster up to what production runs: node pool, volumes, every job"

fmt:
	go fmt ./...

vet: fmt
	go vet ./...

lint:
	docker compose run --rm lint

build: vet
	go build -o bin/todo ./cmd/todo

run:
	LOG_FORMAT=text DATABASE_URL="$(DATABASE_URL)" go run ./cmd/todo

test:
	go test -race -count=1 $(UNIT_PKGS)

test-e2e:
	go test -count=1 ./test/e2e/

coverage:
	go test -coverprofile=coverage.out $(UNIT_PKGS)

cover: coverage
	go tool cover -html=coverage.out

up:
	docker compose up -d --build

down:
	docker compose down --remove-orphans

reset:
	docker compose down -v --remove-orphans

kafka:
	docker compose exec broker /opt/kafka/bin/kafka-console-consumer.sh \
		--bootstrap-server localhost:9092 --topic tasks --from-beginning \
		--property print.key=true --property print.timestamp=true

migrate-status:
	DATABASE_URL="$(DATABASE_URL)" go run ./cmd/migrate status

migrate-up:
	DATABASE_URL="$(DATABASE_URL)" go run ./cmd/migrate up

migrate-down:
	DATABASE_URL="$(DATABASE_URL)" go run ./cmd/migrate down

# Services register with the address of the network interface given here.
# The default, 127.0.0.1, would point a container back at itself, so use
# Docker's bridge: containers can reach it, other machines can't. The Nomad API
# itself stays on 127.0.0.1, since the dev agent has no authentication.
#
# The host volume folders must exist before the agent starts. Kafka runs as
# uid 1000, not as you, so its folder has to be writable by everyone. Postgres
# starts as root and takes ownership of its folder itself.
nomad-agent:
	mkdir -p "$(NOMAD_DATA)/pgdata" "$(NOMAD_DATA)/pgdata-replica" "$(NOMAD_DATA)/kafkadata"
	chmod 777 "$(NOMAD_DATA)/kafkadata"
	sed 's|@DATA_DIR@|$(NOMAD_DATA)|g' $(NOMAD_DIR)/agent.hcl.tpl > "$(NOMAD_DATA)/agent.hcl"
	nomad agent -dev -network-interface=docker0 -config="$(NOMAD_DATA)/agent.hcl"

# On a real cluster there is no agent config to edit, so create the volumes
# through the API instead. Run once; a second run fails because they exist.
nomad-volumes:
	nomad volume create $(NOMAD_DIR)/volumes/pgdata.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/pgdata-replica.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/kafkadata.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/osdata.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/promdata.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/pgha-1.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/pgha-2.volume.hcl
	nomad volume create $(NOMAD_DIR)/volumes/pgha-3.volume.hcl

# job run waits until each deployment is healthy, so the todo job starts
# only after the services it looks up are registered
nomad-up:
	nomad job run deployments/nomad/postgres.nomad.hcl
	nomad job run deployments/nomad/postgres-replica.nomad.hcl
	nomad job run deployments/nomad/redis.nomad.hcl
	nomad job run deployments/nomad/kafka.nomad.hcl
	nomad job run deployments/nomad/app.nomad.hcl
	nomad job run deployments/nomad/traefik.nomad.hcl

# Kept out of nomad-up: opensearch alone reserves 2 GB of memory. Fluent Bit
# is a system job, so it runs on every node and ships every allocation's logs.
nomad-logs-up:
	@for job in $(NOMAD_LOGS); do nomad job run $(NOMAD_DIR)/$$job.nomad.hcl || exit 1; done

nomad-logs-down:
	-@for job in $(NOMAD_LOGS); do nomad job stop -purge $$job; done

nomad-down: nomad-logs-down nomad-metrics-down
	-nomad job stop -purge traefik
	-nomad job stop -purge app
	-@for job in $(NOMAD_INFRA); do nomad job stop -purge $$job; done

# The files belong to the containers' users, not to you, so delete them from
# inside a container. Keeps the folders, which the running agent expects.
nomad-reset: nomad-down
	docker run --rm -v "$(NOMAD_DATA):/data" --entrypoint sh postgres:18 \
		-c 'find /data/pgdata /data/pgdata-replica /data/kafkadata -mindepth 1 -delete'

# Separate from nomad-up, like the logging jobs: the app runs without it.
nomad-metrics-up:
	@for job in $(NOMAD_METRICS); do nomad job run $(NOMAD_DIR)/$$job.nomad.hcl || exit 1; done

nomad-metrics-down:
	-@for job in $(NOMAD_METRICS); do nomad job stop -purge $$job; done

nomad-status:
	nomad job status

# Services register in Consul, not Nomad (provider = "consul" since 686473a),
# so the *-url targets ask Consul's HTTP API for the healthy copies. Consul
# listens on port 8500 of the same server as NOMAD_ADDR; set CONSUL_HTTP_ADDR
# to use another address.
CONSUL_HTTP_ADDR ?= $(if $(NOMAD_ADDR),$(subst :4646,:8500,$(NOMAD_ADDR)),http://127.0.0.1:8500)

# $(call consul_urls,<service>,<path>): one http://address:port<path> line per
# healthy copy; prints nothing if there is none.
consul_urls = curl -sf "$(CONSUL_HTTP_ADDR)/v1/health/service/$(1)?passing" | jq -r '.[] | "http://\(.Service.Address):\(.Service.Port)$(2)"'

# Same, but fails with a message when no healthy copy is found.
print_urls = out="$$($(call consul_urls,$(1),$(2)))"; \
	if [ -z "$$out" ]; then echo "$(1): no healthy copy in Consul at $(CONSUL_HTTP_ADDR)" >&2; exit 1; fi; \
	echo "$$out"

NOMAD_URL = $(call consul_urls,todo-app)

nomad-url:
	@$(call print_urls,todo-app)

nomad-dashboards-url:
	@$(call print_urls,opensearch-dashboards)

nomad-prometheus-url:
	@$(call print_urls,prometheus)

nomad-grafana-url:
	@$(call print_urls,grafana)

nomad-traefik-url:
	@$(call print_urls,traefik,/dashboard/)

# The app's port on Nomad is dynamic, so look it up rather than hardcoding it.
test-e2e-nomad:
	@url="$$($(NOMAD_URL) 2>/dev/null | head -n1)"; \
	if [ -z "$$url" ]; then echo "todo-app has no healthy copy in Consul at $(CONSUL_HTTP_ADDR)"; exit 1; fi; \
	echo "testing $$url"; \
	E2E_BASE_URL="$$url" go test -count=1 ./test/e2e/

application-image-build:
	echo "to be done"

# The real cluster (NOMAD_ADDR over WireGuard). Run from the repo root: some
# jobs read files by path.

# Dry run: for each job, does the file match what is running? Exit codes of
# nomad job plan: 0 no changes, 1 changes, 255 error.
cluster-plan:
	@for job in $(CLUSTER_JOBS) $(NOMAD_METRICS) $(NOMAD_LOGS) app-autoscaler; do \
		nomad job plan $(NOMAD_DIR)/$$job.nomad.hcl > /dev/null 2>&1; rc=$$?; \
		case $$rc in \
			0) echo "$$job: no changes";; \
			1) echo "$$job: CHANGES (see nomad job plan $(NOMAD_DIR)/$$job.nomad.hcl)";; \
			*) echo "$$job: ERROR (see nomad job plan $(NOMAD_DIR)/$$job.nomad.hcl)"; exit 1;; \
		esac; \
	done

# Brings a cluster up to what production runs. Meant for an empty cluster after
# a rebuild. On a live one, jobs whose files have not changed stay as they are,
# and volumes are skipped.
cluster-up:
	nomad node pool apply $(NOMAD_DIR)/app.pool.hcl
	@if [ -z "$$(nomad volume status -type host -t '{{ range . }}{{ .Name }} {{ end }}')" ]; then \
		for vol in $(CLUSTER_VOLUMES); do nomad volume create $(NOMAD_DIR)/volumes/$$vol.volume.hcl || exit 1; done; \
	else \
		echo "Host volumes already exist, skipping them. Create a missing one by hand:"; \
		echo "  nomad volume create $(NOMAD_DIR)/volumes/<name>.volume.hcl"; \
	fi
	@for job in $(CLUSTER_JOBS) $(NOMAD_METRICS) $(NOMAD_LOGS); do \
		nomad job run $(NOMAD_DIR)/$$job.nomad.hcl || exit 1; \
	done
	@if nomad var get nomad/jobs/autoscaler > /dev/null 2>&1; then \
		nomad job run $(NOMAD_DIR)/app-autoscaler.nomad.hcl; \
	else \
		echo "Skipping the autoscaler: its secrets are missing. Set them, then run make cluster-up again:"; \
		echo "  nomad var put nomad/jobs/autoscaler hcloud_token=<Read & Write token> ssh_key=<SSH key name or ID>"; \
	fi