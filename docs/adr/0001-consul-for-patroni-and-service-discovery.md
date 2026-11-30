# 1. Use Consul for Patroni and for service discovery

- Status: Accepted
- Date: 2026-11-27

## Context

What we have today:

- **One Postgres primary** (`postgres` job) on Private-Nomad-3, tied to that
  server by its host volume (`pgdata`).
- **One streaming replica** (`postgres-replica` job) on Private-Nomad-2. The
  app reads List and Count from it once it has caught up (v1.10.0); every
  write goes to the primary.
- **No automatic failover.** If Private-Nomad-3 dies, writes stop until
  someone promotes the replica by hand and points the app at it.
- **Nomad's built-in service discovery** (`provider = "nomad"`) for every
  service: 16 service blocks in 14 jobs, 17 `nomadService` template lookups,
  Traefik (`--providers.nomad`) and Prometheus (`nomad_sd_configs`). The app
  finds Postgres through a `nomadService` lookup.

We want a dead primary to be replaced automatically, and plan to run
Postgres under Patroni for that. Two things follow:

- **Patroni needs a distributed store for its leader key**: a key that only
  one member can hold, and that expires when the holder stops renewing it.
  etcd and Consul both provide that, and Patroni supports both.
- **The app needs to find the current leader** after a failover. A plain
  service lookup lists every member, not which one is the primary, so
  something has to ask Patroni (its REST API answers `/primary` and
  `/replica`) or read the role Patroni publishes.

## Options considered

### 1. etcd for Patroni, Nomad discovery for everything else

etcd ×3 on the core servers holds only Patroni's leader key. A proxy next to
the app (HAProxy) asks each member's Patroni API for its role, and gets the
list of members from a Nomad template.

- Good: the smallest setup that does the job. etcd is a single-purpose
  store, it runs as an ordinary Nomad job, and it is the most common store
  for Patroni, so most examples and fixes assume it.
- Good: no changes to any other job.
- Bad: a whole cluster with only one user, and no help with discovery.
- Bad: two systems that know about services (etcd for the leader, Nomad for
  addresses), and Patroni's config lists the etcd servers by address.

### 2. Consul for Patroni only, Nomad discovery for everything else

Consul servers on the core servers hold Patroni's leader key; every other
job stays on Nomad discovery.

- Good: Patroni can register itself in Consul with a `primary` or `replica`
  tag.
- Bad: we would run Consul and use almost none of it, much like option 1
  but heavier.
- Bad: services would still live in two catalogs.

### 3. Consul for Patroni and for all service discovery

Consul servers on the core servers and a Consul agent on every node. Patroni
keeps its leader key there, and every job registers and looks up services in
Consul.

- Good: one system for the leader key, the service catalog, health checks
  and DNS.
- Good: built to work with Nomad, with a service mesh possible later.
- Bad: the most to set up and run, and nearly every job has to change.

## Decision

Option 3, set up before Patroni takes over from the current Postgres.

- Consul servers run on the 3 core servers, and a Consul agent runs on every
  node, including autoscaled ones. They run under systemd, outside Nomad,
  because Nomad depends on them for discovery.
- Patroni keeps its leader key in Consul and registers each member with a
  `primary` or `replica` tag.
- Every job's services move to `provider = "consul"`; templates, Traefik and
  Prometheus read from Consul.
- The app reaches the leader through HAProxy sidecars. HAProxy decides the
  leader with Patroni's `/primary` and `/replica` health checks and closes
  connections to a server that goes down; its list of members comes from
  Consul.

Why:

- One system for the leader key, the service catalog, health checks and DNS,
  instead of a separate store next to Nomad's discovery.
- Consul is built to work with Nomad: automatic service registration,
  templates, and Consul Connect if we want a service mesh later.
- HAProxy can follow Consul DNS directly (`server-template`), so a moved
  Patroni member doesn't require a config rewrite and reload.
- Patroni talks to the Consul agent on its own server, so its config lists no
  server addresses.
- Choosing Patroni's store before Patroni holds production data is cheap.
  Changing it later would mean moving a live database cluster.

## Consequences

Good:

- One place to look up any service, by DNS name or API.
- The way is open to a service mesh (mTLS between services) and other
  HashiCorp tools.

Bad:

- More to run: Consul servers plus an agent on every node, each with its own
  upgrades and monitoring.
- New nodes must start and join Consul before their services can be found,
  so the autoscaled node setup (`app-node.cloud-init.yaml`) gets more complex.
- The move touches nearly every job and needs one coordinated cutover.
- The Postgres switchover is delayed until the move is done.
- Consul is under the Business Source License since 2023: free for us to use,
  but not open source in the strict sense.

Still to decide during the work:

- Gossip encryption and ACLs: set up now, or deferred like Nomad ACLs.
  Decided in ADR 2: neither, for now.
- Whether HAProxy reads Consul through DNS (`server-template`) or a template.
- How containers resolve `.consul` names, if anything other than HAProxy
  needs them.
