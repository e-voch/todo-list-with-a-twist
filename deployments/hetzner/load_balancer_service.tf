# __generated__ by Terraform
# Please review these resources and move them into your main configuration files.

# __generated__ by Terraform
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
