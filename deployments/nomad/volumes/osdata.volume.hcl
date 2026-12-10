name      = "osdata"
type      = "host"
plugin_id = "mkdir"

# Pinned by server name, not node ID, so it still works on a rebuilt cluster.
constraint {
  attribute = "${node.unique.name}"
  value     = "Private-Nomad-1"
}

capability {
  access_mode     = "single-node-single-writer"
  attachment_mode = "file-system"
}

parameters {
  mode = "0700"
  uid  = 1000
  gid  = 1000
}