module "packages" {
  source = "../modules/packages"

  providers = {
    google = google.foundations
  }

  hostnames = {
    "packages.mlab-sandbox.measurementlab.net" = "mlab-sandbox-measurementlab-net"
  }
  repo_project = "mlab-sandbox"
}
