# Public-Gateway: the only way into the cluster (WireGuard) and the way out to
# the internet for the private servers (see the route in network.tf).

# The gateway's WireGuard private key, kept in a file on this laptop (outside
# git), like the Terraform state. A rebuilt gateway must reuse it, or every
# laptop's VPN config stops matching. Keep a second copy in a password manager.
variable "wireguard_key_file" {
  type    = string
  default = "~/.config/todo-infra/wg-gateway.key"
}

resource "hcloud_server" "public_gateway" {
  name               = "Public-Gateway"
  image              = "ubuntu-26.04"
  server_type        = "cx23"
  location           = "hel1"
  delete_protection  = true
  rebuild_protection = true
  ssh_keys           = [hcloud_ssh_key.laptop.id]

  # Reuse the protected public IPs, so a rebuilt gateway keeps its addresses
  # (laptops' WireGuard configs point at the IPv4).
  public_net {
    ipv4_enabled = true
    ipv4         = hcloud_primary_ip.gateway_ipv4.id
    ipv6_enabled = true
    ipv6         = hcloud_primary_ip.gateway_ipv6.id
  }
  # On the private network from the first boot.
  network {
    network_id = hcloud_network.private.id
    ip         = "10.0.0.2"
  }
  depends_on = [hcloud_network_subnet.private]

  # First-boot setup: WireGuard and NAT. sensitive() keeps the key out of
  # terraform plan output.
  user_data = templatefile("${path.module}/gateway.cloud-init.yaml.tftpl", {
    wg_private_key = sensitive(trimspace(file(pathexpand(var.wireguard_key_file))))
  })

  lifecycle {
    prevent_destroy = true
    # Changing these would replace the server; they only matter at creation.
    ignore_changes = [user_data, ssh_keys, public_net, network]
  }
}

# Its public IPv4 (95.216.144.210). WireGuard clients connect to it,
# so it must survive even if the server is replaced.
resource "hcloud_primary_ip" "gateway_ipv4" {
  name              = "primary_ip-160425806"
  type              = "ipv4"
  location          = "hel1"
  auto_delete       = false
  delete_protection = true
  labels            = {}

  lifecycle {
    prevent_destroy = true
    # Which server or load balancer holds the IP is left to Hetzner: a
    # reference here would loop (the load balancer already points at its IPs).
    ignore_changes = [assignee_id, assignee_type]
  }
}

# Its public IPv6 (2a01:4f9:c014:61b::/64).
resource "hcloud_primary_ip" "gateway_ipv6" {
  name              = "primary_ip-160425809"
  type              = "ipv6"
  location          = "hel1"
  auto_delete       = false
  delete_protection = true
  labels            = {}

  lifecycle {
    prevent_destroy = true
    # Which server or load balancer holds the IP is left to Hetzner: a
    # reference here would loop (the load balancer already points at its IPs).
    ignore_changes = [assignee_id, assignee_type]
  }
}

# Only ping and WireGuard may come in. SSH is reachable only through WireGuard.
resource "hcloud_firewall" "gateway" {
  labels = {
    role = "Bastion"
  }
  name = "Bastion-Firewall"
  apply_to {
    server = hcloud_server.public_gateway.id
  }
  rule {
    description     = "Ping from anywhere"
    destination_ips = []
    direction       = "in"
    port            = null
    protocol        = "icmp"
    source_ips      = ["0.0.0.0/0", "::/0"]
  }
  rule {
    description     = "WireGuard VPN"
    destination_ips = []
    direction       = "in"
    port            = "51820"
    protocol        = "udp"
    source_ips      = ["0.0.0.0/0", "::/0"]
  }
}
