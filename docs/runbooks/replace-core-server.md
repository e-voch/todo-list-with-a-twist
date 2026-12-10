# Replacing a lost core server

For when one of Private-Nomad-1/2/3 is gone for good (deleted, or its disk is
lost) and a new one has to take its place. The new server gets the **same name
and private IP**, so the rest of the cluster, Traefik and the load balancer
find it without changes.

**Never replace two core servers at once.** Consul and Nomad each need 2 of 3
servers to keep working. While one is missing the cluster still runs; with two
missing it stops.

Run the `consul` and `nomad` commands below on a healthy core server (SSH over
WireGuard). `N` is the lost server's number, its IP is `10.0.0.(N+2)`.

> **Not yet tested end to end.** Steps marked *(check on first use)* have not
> been tried on this cluster. Hold the whole procedure until HashiCorp confirms
> its signing key is rotated (breach reported 2026-12-05): the new server
> installs Nomad and Consul from HashiCorp's apt repository.

## 1. Check the cluster is healthy without it

```
consul operator raft list-peers    # 2 servers left, one of them leader
nomad server members               # 2 alive, the lost one failed/left
```

Postgres needs nothing yet: Patroni has already promoted the other member if
needed, and Nomad starts the lost member on the spare `pgha` volume.

## 2. Remove the old server from Consul and Nomad

The new server has the same name but a new identity, so the old entries must go
first, or Consul refuses the newcomer.

```
consul force-leave -prune Private-Nomad-N
nomad server force-leave Private-Nomad-N.global
```

Check again with the two commands from step 1: the old server is no longer
listed.

## 3. Create the new server with Terraform

In `deployments/hetzner/`:

1. If cx23 is still sold out, change that server's `server_type` to `cpx22`
   in `nomad_servers.tf` (x86 like cx23, so everything runs unchanged).
2. Make a temporary **Read & Write** token and set it:
   `read -s TF_VAR_hcloud_token && export TF_VAR_hcloud_token`.
3. `terraform plan`. Expect **2 to add, 0 to destroy**: the server and its
   network link. If it wants to destroy anything, stop.
4. `terraform apply`, then delete the Read & Write token.

The new server boots with `core.cloud-init.yaml.tftpl`: network, Docker, Nomad
and Consul with the configs from `deployments/core/`, and your SSH key.

## 4. Check the new server joined

The server has a new SSH host key, so first remove the old one from your
laptop: `ssh-keygen -R 10.0.0.(N+2)`.

```
ssh root@10.0.0.(N+2) cloud-init status --wait   # "status: done"
consul members                                    # 3 servers alive
nomad server members                              # 3 alive, one leader
nomad node status                                 # new node ready; old one down
```

## 5. Recreate its host volumes

Host volumes belong to one Nomad node, and the old node is gone. List them:

```
nomad volume status -type host
```

For the lost server's `pgha` volume, delete the old record and create it again
on the new node *(check on first use: deleting a volume whose node is gone may
need extra steps)*:

```
nomad volume delete -type host <old pgha volume ID>
nomad volume create deployments/nomad/volumes/pgha-N.volume.hcl
```

The new volume is empty. That is fine: it becomes the spare, and Patroni
clones data into it from the leader if a member ever moves there.

Other volumes that lived on the lost server (check the list: `osdata`,
`kafkadata`, `promdata`) lost their data with it. Recreate each from
`deployments/nomad/volumes/` the same way. `osdata` and `promdata` are pinned
to a server by name, so they land on the new server by themselves.

## 6. Final checks

- `terraform plan`: **No changes.**
- Private-Nomad-1 or -2: the load balancer shows the server healthy again
  (Traefik runs there, placed by name).
- `nomad job status`: all jobs running, none pending.
- `make cluster-plan` (from the repo root): every job says "no changes".
- Patroni: `curl http://10.0.0.(N+2):8008/health` answers once a member runs
  there.
