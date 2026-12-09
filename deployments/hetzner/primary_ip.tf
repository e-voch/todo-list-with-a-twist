# The gateway's public IPv4 (95.216.144.210). WireGuard clients connect to it,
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
