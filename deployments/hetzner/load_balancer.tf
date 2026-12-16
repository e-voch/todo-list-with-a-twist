# load-balancer-1: the website's entry point.

resource "hcloud_load_balancer" "web" {
  name               = "load-balancer-1"
  load_balancer_type = "lb11"
  location           = "hel1"
  ipv4_id            = hcloud_primary_ip.lb_ipv4.id
  ipv6_id            = hcloud_primary_ip.lb_ipv6.id
  delete_protection  = false
  labels             = {}

  algorithm {
    type = "round_robin"
  }

  # Holiday teardown 2026-12-11: protection off so a targeted destroy can
  # delete it. Put prevent_destroy and the protections back after the rebuild.
}

# Its public IPv4 (65.109.175.138). The website's DNS points at it,
# so it must survive even if the load balancer is replaced.
resource "hcloud_primary_ip" "lb_ipv4" {
  name              = "primary_ip-161741577"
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

# Its public IPv6 (2a01:4f9:c013:6d18::/64).
resource "hcloud_primary_ip" "lb_ipv6" {
  name              = "primary_ip-161741578"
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

# Port 80 goes to Traefik on port 8000.
resource "hcloud_load_balancer_service" "web_http" {
  destination_port = 8000
  listen_port      = 80
  load_balancer_id = hcloud_load_balancer.web.id
  protocol         = "http"
  proxyprotocol    = false
  health_check {
    interval = 15
    port     = 8000
    protocol = "http"
    retries  = 3
    timeout  = 10
    http {
      domain       = null
      path         = "/"
      response     = null
      status_codes = ["2??", "3??"]
      tls          = false
    }
  }
  http {
    certificates    = []
    cookie_lifetime = 300
    cookie_name     = "HCLBSTICKY"
    redirect_http   = false
    sticky_sessions = false
    timeout_idle    = 50
  }
}

# Every server labelled lb=web gets traffic, over the private network.
resource "hcloud_load_balancer_target" "web_servers" {
  ip               = null
  label_selector   = "lb=web"
  load_balancer_id = hcloud_load_balancer.web.id
  server_id        = null
  type             = "label_selector"
  use_private_ip   = true
  depends_on = [hcloud_load_balancer_network.web]
}

# Its place on the private network.
resource "hcloud_load_balancer_network" "web" {
  enable_public_interface = true
  ip                      = "10.0.0.6"
  load_balancer_id        = hcloud_load_balancer.web.id
  network_id              = hcloud_network.private.id
  subnet_id               = null
}
