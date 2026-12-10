# Public-Gateway: the only way into the cluster (WireGuard) and the way out to
# the internet for the private servers (see the route in network.tf).

resource "hcloud_server" "public_gateway" {
  name               = "Public-Gateway"
  image              = "ubuntu-26.04"
  server_type        = "cx23"
  location           = "hel1"
  delete_protection  = true
  rebuild_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

# Its public IPv4 (95.216.144.210). WireGuard clients connect to it,
# so it must survive even if the server is replaced.
resource "hcloud_primary_ip" "gateway_ipv4" {
  name              = "primary_ip-160425806"
  type              = "ipv4"
  assignee_type     = "server"
  assignee_id       = 174599950
  auto_delete       = false
  delete_protection = true
  labels            = {}

  lifecycle {
    prevent_destroy = true
  }
}

# Its public IPv6 (2a01:4f9:c014:61b::/64).
resource "hcloud_primary_ip" "gateway_ipv6" {
  name              = "primary_ip-160425809"
  type              = "ipv6"
  assignee_type     = "server"
  assignee_id       = 174599950
  auto_delete       = false
  delete_protection = true
  labels            = {}

  lifecycle {
    prevent_destroy = true
  }
}

# Only ping and WireGuard may come in. SSH is reachable only through WireGuard.
resource "hcloud_firewall" "gateway" {
  labels = {
    role = "Bastion"
  }
  name = "Bastion-Firewall"
  apply_to {
    server = 174599950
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

# Its place on the private network.
resource "hcloud_server_network" "gateway" {
  alias_ips  = []
  ip         = "10.0.0.2"
  network_id = 12807342
  server_id  = 174599950
  subnet_id  = null
}
