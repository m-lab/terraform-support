resource "google_compute_instance" "monitoring" {
  allow_stopping_for_update = true
  description               = "VM for external network monitoring probes (managed by Terraform)"
  machine_type              = "e2-micro"
  name                      = "ipv6-monitoring"
  zone                      = var.zone

  # The blackbox_exporter and node_exporter containers, and their config, are
  # deployed onto the boot disk by builds of prometheus-support, not by
  # Terraform. The disk is a separate resource, so keep it when the instance
  # is replaced, otherwise the VM comes back with nothing running on it.
  boot_disk {
    auto_delete = false
    source      = google_compute_disk.monitoring_boot_disk.id
  }

  # Use the metadata key rather than metadata_startup_script, since a change to
  # the latter forces the instance to be replaced. The script is shared with
  # other VMs, and edits to it should not replace this one.
  metadata = {
    startup-script = file("${path.root}/../scripts/install-docker.sh")
  }

  network_interface {
    access_config {
      nat_ip = google_compute_address.monitoring_ipv4.address
    }
    ipv6_access_config {
      network_tier = "PREMIUM"
    }
    network    = "mlab-platform-network"
    stack_type = "IPV4_IPV6"
    subnetwork = google_compute_subnetwork.monitoring.name
  }

  tags = ["monitoring"]
}

locals {
  # To rebuild the VM on a different image, change this value. The image is
  # part of the boot disk's name, so a new value replaces both the disk and
  # the instance. The exporters must then be redeployed by a build of
  # prometheus-support (deploy_bbe_config.sh).
  boot_image = "ubuntu-minimal-2404-lts-amd64"
}

resource "google_compute_disk" "monitoring_boot_disk" {
  image = local.boot_image
  name  = "ipv6-monitoring-${local.boot_image}"
  size  = 20
  type  = "pd-standard"
  zone  = var.zone

  # The image above is a family, which resolves to a newer image over time.
  # Ignore that drift, so the disk, and the exporters deployed on it, are only
  # ever recreated by a deliberate change to local.boot_image.
  lifecycle {
    ignore_changes = [image]
  }
}
