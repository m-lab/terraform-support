variable "node_pools" {
  default = {
    "processor" = {
      initial_node_count = 1
      machine_type       = "n2-standard-4"
      max_node_count     = 3
      max_surge          = 1
    },
    "monitoring" = {
      initial_node_count = 1
      machine_type       = "n2-standard-4"
      max_node_count     = 3
      max_surge          = 1
    }
  }
  description = "Cluster node pools"
  type = map(
    object({
      initial_node_count = number
      machine_type       = string
      max_node_count     = number
      max_surge          = number
    })
  )
}

variable "appengine_region" {
  default     = "us-central1"
  description = "GAE subnet region"
  type        = string
}

variable "deploy_autonode_deb" {
  default     = false
  description = "Whether to deploy the autonode-deb VM, used to test the mlab-node Debian package"
  type        = bool
}

variable "autonode_zone" {
  default     = null
  description = "Zone for the autonode VM, overriding the provider default. Must stay in us-central1 (the deploy pipeline assumes the OMA IATA)."
  type        = string
}

variable "autonode_machine_type" {
  default     = "n2-standard-2"
  description = "Machine type for the autonode VM. Override when a zone is out of capacity."
  type        = string
}

variable "autonode_deb_zone" {
  default     = null
  description = "Zone for the autonode-deb VM, overriding the provider default. Must stay in us-central1 (the deploy pipeline assumes the OMA IATA)."
  type        = string
}

variable "autonode_deb_disk_type" {
  default     = "pd-ssd"
  description = "Boot disk type for the autonode-deb VM. Override where the project's regional SSD quota has no room (pd-ssd and pd-balanced both count toward it)."
  type        = string
}

variable "autonode_deb_machine_type" {
  default     = "n2-standard-2"
  description = "Machine type for the autonode-deb VM. Defaults to the autonode VM's type; override when a zone is out of capacity."
  type        = string
}

variable "mlab_node_repo_public" {
  default     = false
  description = "Whether the mlab-node APT repository is readable without credentials"
  type        = bool
}

variable "wif_issuer" {
  description = "Issuer URL of the token-exchange instance trusted by the workload identity pool. It must serve /.well-known/openid-configuration and equal the iss claim of its storage tokens"
  type        = string
}
