# SSH keys Hetzner puts on new servers when they are created.

resource "hcloud_ssh_key" "laptop" {
  name       = "emanuel-laptop"
  public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDxS6v/A9LTDO/aCsw13jdF3Q5I4ZTlvqCdb8DEG4Y12"
  labels     = {}
}
