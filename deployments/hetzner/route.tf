# __generated__ by Terraform
# Please review these resources and move them into your main configuration files.

# __generated__ by Terraform
resource "hcloud_network_route" "internet_via_gateway" {
  destination = "0.0.0.0/0"
  gateway     = "10.0.0.2"
  network_id  = 12807342
}
