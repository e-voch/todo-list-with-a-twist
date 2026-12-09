# load-balancer-1: the website's entry point. Its public IPv4 is protected
# separately in primary_ip_lb.tf.
resource "hcloud_load_balancer" "web" {
  name               = "load-balancer-1"
  load_balancer_type = "lb11"
  location           = "hel1"
  ipv4_id            = 161741577
  ipv6_id            = 161741578
  delete_protection  = false
  labels             = {}

  algorithm {
    type = "round_robin"
  }

  lifecycle {
    prevent_destroy = true
  }
}
