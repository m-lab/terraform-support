module "packages" {
  source = "../modules/packages"

  providers = {
    google = google.foundations
  }

  hostnames = {
    "packages.measurementlab.net"          = "measurementlab-net"
    "packages.mlab-oti.measurementlab.net" = "mlab-oti-measurementlab-net"
  }
  repo_project = "mlab-autojoin"
}
