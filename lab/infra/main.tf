resource "hcloud_ssh_key" "lab" {
  name       = var.name
  public_key = file(pathexpand(var.ssh_public_key_path))
}

resource "hcloud_firewall" "lab" {
  name = var.name

  rule {
    description = "ssh"
    direction   = "in"
    protocol    = "tcp"
    port        = "22"
    source_ips  = ["0.0.0.0/0", "::/0"]
  }

  rule {
    description = "icmp"
    direction   = "in"
    protocol    = "icmp"
    source_ips  = ["0.0.0.0/0", "::/0"]
  }

  dynamic "rule" {
    for_each = { kube-api = "6443", http = "80", https = "443" }
    content {
      description = rule.key
      direction   = "in"
      protocol    = "tcp"
      port        = rule.value
      source_ips  = var.allowed_cidrs
    }
  }
}

# Kept across `make down`/`make reset` so the Lab keeps its address
# (WARP split-tunnel exclusions, bookmarks). `make destroy-all` removes it.
resource "hcloud_primary_ip" "lab" {
  name        = var.name
  type        = "ipv4"
  location    = var.location
  auto_delete = false
}

resource "hcloud_server" "lab" {
  name         = var.name
  location     = var.location
  server_type  = var.server_type
  image        = var.image
  ssh_keys     = [hcloud_ssh_key.lab.id]
  firewall_ids = [hcloud_firewall.lab.id]

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    ssh_public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
  })

  public_net {
    ipv4_enabled = true
    ipv4         = hcloud_primary_ip.lab.id
    ipv6_enabled = true
  }

  labels = {
    purpose = "cloudday-lab"
  }

  # cloud-init only runs on first boot; changing it means a new server.
  lifecycle {
    ignore_changes = [image]
  }
}

resource "local_file" "ssh_config" {
  filename        = "${path.root}/../ssh_config"
  file_permission = "0600"
  content         = <<-EOT
    Host ${var.name}
      HostName ${hcloud_server.lab.ipv4_address}
      User lab
      IdentityFile ${pathexpand(var.ssh_private_key_path)}
      IdentitiesOnly yes
      UserKnownHostsFile ${abspath("${path.root}/../known_hosts")}
      StrictHostKeyChecking accept-new
  EOT
}

resource "local_file" "inventory" {
  filename        = "${path.root}/../ansible/inventory.ini"
  file_permission = "0644"
  content         = <<-EOT
    [lab]
    ${var.name} lab_public_ip=${hcloud_server.lab.ipv4_address}
  EOT
}
