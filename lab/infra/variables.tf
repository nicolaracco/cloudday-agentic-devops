variable "name" {
  type    = string
  default = "cloudday-lab"
}

variable "location" {
  type    = string
  default = "fsn1"
}

variable "server_type" {
  type    = string
  default = "cax31"
}

variable "image" {
  type    = string
  default = "ubuntu-24.04"
}

variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

variable "ssh_private_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519"
}

# CIDRs allowed to reach the kube API and the ingress (set by `make allow-me`).
variable "allowed_cidrs" {
  type = list(string)
}
