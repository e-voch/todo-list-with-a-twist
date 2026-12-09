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
  sensitive = true
}

resource "hcloud_server" "public-gateway" {
  name        = "public-gateway"
  image       = "ubuntu-26.04"
  server_type = "cx23"
  location = "hel1"
  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
  }
}