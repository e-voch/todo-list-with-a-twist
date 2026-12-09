# __generated__ by Terraform
# Please review these resources and move them into your main configuration files.

# __generated__ by Terraform
resource "hcloud_firewall" "gateway" {
  labels = {
    role = "Bastion"
  }
  name = "Bastion-Firewall"
  apply_to {
    server = 174599950
  }
  rule {
    description     = "Ping from anywhere"
    destination_ips = []
    direction       = "in"
    port            = null
    protocol        = "icmp"
    source_ips      = ["0.0.0.0/0", "::/0"]
  }
  rule {
    description     = "WireGuard VPN"
    destination_ips = []
    direction       = "in"
    port            = "51820"
    protocol        = "udp"
    source_ips      = ["0.0.0.0/0", "::/0"]
  }
}
