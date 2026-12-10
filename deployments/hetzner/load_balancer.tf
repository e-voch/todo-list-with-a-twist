# load-balancer-1: the website's entry point.

resource "hcloud_load_balancer" "web" {
  name               = "load-balancer-1"
  load_balancer_type = "lb11"
  location           = "hel1"
  ipv4_id            = 161741577
  ipv6_id            = 161741578
  delete_protection  = true
  labels             = {}

  algorithm {
    type = "round_robin"
  }

  lifecycle {
    prevent_destroy = true
  }
}

# Its public IPv4 (65.109.175.138). The website's DNS points at it,
# so it must survive even if the load balancer is replaced.
resource "hcloud_primary_ip" "lb_ipv4" {
  name              = "primary_ip-161741577"
  type              = "ipv4"
  assignee_type     = "load_balancer"
  assignee_id       = 8210013
  auto_delete       = false
  delete_protection = true
  labels            = {}

  lifecycle {
    prevent_destroy = true
  }
}

# Its public IPv6 (2a01:4f9:c013:6d18::/64).
resource "hcloud_primary_ip" "lb_ipv6" {
  name              = "primary_ip-161741578"
  type              = "ipv6"
  assignee_type     = "load_balancer"
  assignee_id       = 8210013
  auto_delete       = false
  delete_protection = true
  labels            = {}

  lifecycle {
    prevent_destroy = true
  }
}

# Port 80 goes to Traefik on port 8000.
resource "hcloud_load_balancer_service" "web_http" {
  destination_port = 8000
  listen_port      = 80
  load_balancer_id = "8210013"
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
  load_balancer_id = 8210013
  server_id        = null
  type             = "label_selector"
  use_private_ip   = true
}

# Its place on the private network.
resource "hcloud_load_balancer_network" "web" {
  enable_public_interface = true
  ip                      = "10.0.0.6"
  load_balancer_id        = 8210013
  network_id              = 12807342
  subnet_id               = null
}
