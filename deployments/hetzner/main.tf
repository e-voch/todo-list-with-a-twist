terraform {
  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "1.71.0"
    }
  }
}

provider "hcloud" {
  token = var.hcloud_token
}

variable "hcloud_token" {
  type      = string
  sensitive = true
}

resource "hcloud_server" "public_gateway" {
  name        = "Public-Gateway"
  image       = "ubuntu-26.04"
  server_type = "cx23"
  location    = "hel1"

  lifecycle {
    prevent_destroy = true
  }
}