module "autojoin" {
  source = "../modules/autojoin"

  providers = {
    google = google.autojoin
  }

  autonode_machine_type = "e2-standard-2"
  autonode_zone         = "us-central1-a"

  # Canary VM for the released mlab-node Debian package (byos-debian): tracks
  # this project's APT repository, where only tagged releases are published.
  # pd-standard, like the autonode VM: this project's SSD quota in us-central1
  # (500 GB) is fully used by the GKE node pools and the monitoring volume.
  deploy_autonode_deb    = true
  autonode_deb_disk_type = "pd-standard"
  autonode_deb_zone      = "us-central1-a"

  mlab_node_repo_public = true

  # Workload identity federation: the token-exchange instance whose storage
  # tokens the pool trusts.
  # In production token-exchange runs in mlab-oti, not in this project.
  wif_issuer = "https://auth.mlab-oti.measurementlab.net"
}
