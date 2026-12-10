# The 3 Nomad/Consul servers on the private network (10.0.0.3/.4/.5).
# cx23 is sold out, so a deleted server could not be replaced with the same type.
# Only servers labelled lb=web get load balancer traffic (Traefik runs there).

resource "hcloud_server" "nomad_1" {
  name               = "Private-Nomad-1"
  image              = "ubuntu-26.04"
  server_type        = "cx23"
  location           = "hel1"
  delete_protection  = true
  rebuild_protection = true
  labels = {
    lb = "web"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "hcloud_server" "nomad_2" {
  name               = "Private-Nomad-2"
  image              = "ubuntu-26.04"
  server_type        = "cx23"
  location           = "hel1"
  delete_protection  = true
  rebuild_protection = true
  labels = {
    lb = "web"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "hcloud_server" "nomad_3" {
  name               = "Private-Nomad-3"
  image              = "ubuntu-26.04"
  server_type        = "cx23"
  location           = "hel1"
  delete_protection  = true
  rebuild_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

# Their places on the private network.
resource "hcloud_server_network" "nomad_1" {
  alias_ips  = []
  ip         = "10.0.0.3"
  network_id = 12807342
  server_id  = 174599951
}

resource "hcloud_server_network" "nomad_2" {
  alias_ips  = []
  ip         = "10.0.0.4"
  network_id = 12807342
  server_id  = 174599952
}

resource "hcloud_server_network" "nomad_3" {
  alias_ips  = []
  ip         = "10.0.0.5"
  network_id = 12807342
  server_id  = 174599953
}
