# __generated__ by Terraform
# Please review these resources and move them into your main configuration files.

# __generated__ by Terraform
resource "hcloud_network" "private" {
  delete_protection        = false
  expose_routes_to_vswitch = false
  ip_range                 = "10.0.0.0/16"
  labels                   = {}
  name                     = "todo-prod-net"

  lifecycle {
    prevent_destroy = true
  }
}
