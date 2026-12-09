# __generated__ by Terraform
# Please review these resources and move them into your main configuration files.

# __generated__ by Terraform
resource "hcloud_load_balancer_target" "web_servers" {
  ip               = null
  label_selector   = "lb=web"
  load_balancer_id = 8210013
  server_id        = null
  type             = "label_selector"
  use_private_ip   = true
}
