# todo-prod-net: the private network every server and the load balancer use.

resource "hcloud_network" "private" {
  delete_protection        = false
  expose_routes_to_vswitch = false
  ip_range                 = "10.0.0.0/16"
  labels                   = {}
  name                     = "todo-prod-net"

  # Holiday teardown 2026-12-11: protection off so a targeted destroy can
  # delete it. Put prevent_destroy and the protections back after the rebuild.
}

resource "hcloud_network_subnet" "private" {
  ip_range     = "10.0.0.0/24"
  network_id   = hcloud_network.private.id
  network_zone = "eu-central"
  type         = "cloud"
  vswitch_id   = null
}

# The private servers have no public IP: their internet traffic goes through
# Public-Gateway (10.0.0.2), which passes it on.
resource "hcloud_network_route" "internet_via_gateway" {
  destination = "0.0.0.0/0"
  gateway     = "10.0.0.2"
  network_id  = hcloud_network.private.id
}
