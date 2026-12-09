# __generated__ by Terraform
# Please review these resources and move them into your main configuration files.

# __generated__ by Terraform
resource "hcloud_network_subnet" "private" {
  ip_range     = "10.0.0.0/24"
  network_id   = 12807342
  network_zone = "eu-central"
  type         = "cloud"
  vswitch_id   = null
}
