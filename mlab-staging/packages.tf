module "packages" {
  source = "../modules/packages"

  providers = {
    google = google.foundations
  }

  hostnames = {
    "packages.mlab-staging.measurementlab.net" = "mlab-staging-measurementlab-net"
  }
  repo_project = "mlab-staging"
}
