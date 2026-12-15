# Rebuilding the whole cluster

For bringing the cluster back from nothing: after a teardown (see the end of
this page), or if every server is lost. Done for real on 2026-12-15, in about
an hour. The steps below are the ones that worked, plus the fixes found on the
way.

**What comes back:** servers, network, load balancer, every Nomad job, the
same public IPs (they are kept, protected, through a teardown).
**What does not:** data. Postgres, Kafka, OpenSearch and Prometheus start
empty. The app's `migrate` task creates the database schema, so the site works,
with no users or todos. There are no backups (by choice).

To replace **one** lost core server instead, see
[replace-core-server.md](replace-core-server.md).

## 0. Before you start

You need:

- **WireGuard key** at `~/.config/todo-infra/wg-gateway.key`. Terraform
  writes it into the new gateway, so your laptop's `wg0` keeps working
  unchanged. If the laptop lost it, restore it from the password manager
  ("todo-infra – WireGuard gateway private key").
- **Autoscaler token** from the password manager ("todo-infra – Hetzner token
  (Nomad autoscaler)"). Hetzner tokens belong to the project, so it survives a
  teardown.
- `terraform`, `nomad` and `jq` on the laptop. Run everything from `main`.

Check first:

- **Server type.** Everything uses `cx23`. If the Hetzner console shows it sold
  out in hel1, change `server_type` to `cpx22` in `gateway.tf` and
  `nomad_servers.tf`, and `hcloud_server_type` in
  `deployments/nomad/app-autoscaler.nomad.hcl`. On another type the gateway's
  private interface may not be `enp7s0`: check the comment at the top of
  `gateway.cloud-init.yaml.tftpl`.
- **HashiCorp.** The servers install Nomad and Consul from HashiCorp's apt
  repository. On 2026-12-15 it was rebuilt despite the signing-key breach
  hold; re-check its status before a rebuild.

## 1. Infrastructure (Terraform)

In `deployments/hetzner/`, with a temporary **Read & Write** token:

```
read -s TF_VAR_hcloud_token && export TF_VAR_hcloud_token
terraform plan     # expect 12 to add, 0 to change, 0 to destroy
terraform apply
```

The 12 are: 4 servers, network, subnet, route, firewall, load balancer, its
service, target and network link. The 4 public IPs and the SSH key are not in
the list: they were never deleted. If it wants to destroy anything, stop.

All 4 servers can be created at once. The core servers have no public IP, but
their cloud-init waits until the gateway's NAT gives them internet before it
installs anything.

Errors you may see:

- `service temporarily unavailable (unavailable)`, on random resources: the
  503 comes from Hetzner's API gateway being overloaded
  (`X-Envoy-Overloaded: true` in `TF_LOG=DEBUG`). Wait and run again.
- `load_balancer_not_attached_to_network` on the LB target: fixed with
  `depends_on` in `load_balancer.tf`. If it comes back, run `terraform apply`
  again: the network link exists by then.

## 2. SSH host keys

The new servers have new host keys, so SSH refuses them at first ("REMOTE
HOST IDENTIFICATION HAS CHANGED"). Remove the old ones:

```
for h in 10.8.0.1 10.0.0.2 10.0.0.3 10.0.0.4 10.0.0.5 Bastion Private-Nomad-1 Private-Nomad-2 Private-Nomad-3; do ssh-keygen -R "$h"; done
```

Then `ssh Bastion` and answer `yes`. If it hangs, WireGuard is not up yet: wait
a few minutes for the gateway's cloud-init.

## 3. Check the servers

On one core server (`ssh Private-Nomad-1`):

```
cloud-init status --long       # status: done, errors: []
nomad version; consul version  # the versions pinned in core.cloud-init.yaml.tftpl
nomad server members           # 3 alive, one leader
nomad node status              # 3 ready
consul members                 # 3 alive
```

"Failed to wait for network" under `recoverable_errors` is harmless: the core
servers have no public interface, and cloud-init carries on.

## 4. Nomad jobs

From the repo root, on the laptop:

```
export NOMAD_ADDR=http://10.0.0.3:4646
make cluster-up
```

It applies the node pool, creates the host volumes (only when none exist at
all), then runs every job in order and waits for each to be healthy. It skips
the autoscaler, whose secrets are not set yet (step 5).

Check the host volumes landed where their files pin them:

```
nomad volume status -type host
```

- `osdata` on Private-Nomad-1, `kafkadata` on Private-Nomad-3, `promdata` on
  Private-Nomad-2, one `pgha` on each.
- If OpenSearch stays at **Placed 0** with "Dimension memory exhausted",
  something else took Private-Nomad-1's memory: on 2026-12-15 it was Kafka,
  before `kafkadata` was pinned. Move the culprit, and run one command at a
  time: `nomad job stop` returns before the allocation has stopped.

Then check:

```
nomad job status   # every job running
make nomad-url     # the 3 app copies, from Consul
```

and that the site answers on the load balancer's public IP. In the Hetzner
console the load balancer turns healthy once Traefik and the app run.

## 5. Autoscaler

Put its secrets back, without leaving the token in your shell history:

```
read -s -p "Token: " TOK; echo
nomad var put nomad/jobs/autoscaler hcloud_token="$TOK" ssh_key=emanuel-laptop
unset TOK
make cluster-up
```

`hcloud_networks` in the autoscaler job names the network by name
(`todo-prod-net`), so it survives the rebuild. Not yet proven by a real
scale-out: if the autoscaler ever fails to create a server with "network …
not found", put the network's new ID there instead.

## 6. Final checks

- `terraform plan` (in `deployments/hetzner/`): **No changes.**
- `make cluster-plan`: every job says "no changes".
- Delete the Read & Write token in the Hetzner console. Keep the autoscaler's.

Protections need no step: `main` has them on, so Terraform creates everything
already protected.

---

## Teardown (for reference)

How the cluster was taken down on 2026-12-15. It deletes every server and all
data on them.

1. Save the two secrets from step 0 in the password manager.
2. `nomad job stop autoscaler`, so it cannot create servers Terraform does not
   know about. Check the console shows exactly 4 servers.
3. On a branch, turn protection off on the servers, network and LB: remove
   `prevent_destroy` and set `delete_protection` / `rebuild_protection` to
   `false`. Leave the public IPs and the SSH key protected. `terraform apply`
   (6 to change).
4. Preview, then delete:

   ```
   terraform plan -destroy -target=hcloud_network.private -target=hcloud_load_balancer.web -target=hcloud_load_balancer_service.web_http
   terraform destroy -target=hcloud_network.private -target=hcloud_load_balancer.web -target=hcloud_load_balancer_service.web_http
   ```

   Expect **12 to destroy**, and no `hcloud_primary_ip` or `hcloud_ssh_key`.
   The service is named on purpose: for a destroy Terraform reads
   dependencies from the state, which may not link it to the LB.
5. `terraform state list` shows 5 resources: 4 IPs and the SSH key.
   **Do not run `terraform apply` afterwards**: that is the rebuild.
6. Before the rebuild, `git revert` the protection-off commit, so the new
   resources come up protected.
