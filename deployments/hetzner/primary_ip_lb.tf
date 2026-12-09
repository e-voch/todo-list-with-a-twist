# load-balancer-1's public IPv4 (65.109.175.138). The website's DNS points at it,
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
