# Stable hostnames for the mlab-node APT repositories. A global external
# Application Load Balancer with no backend answers every request with a 302
# to the same path under the Artifact Registry repository project, keeping the
# query string. HTTPS only: there is no port 80 listener.
locals {
  repo_host   = "${var.repo_location}-apt.pkg.dev"
  repo_prefix = "/projects/${var.repo_project}/"
}

resource "google_compute_global_address" "packages" {
  name = "packages"
}

resource "google_dns_record_set" "packages" {
  for_each = var.hostnames

  managed_zone = each.value
  name         = "${each.key}."
  rrdatas      = [google_compute_global_address.packages.address]
  ttl          = 300
  type         = "A"
}

# A managed certificate cannot change while a proxy uses it, so a new
# hostname list creates a new certificate (new name) before the old one goes.
resource "google_compute_managed_ssl_certificate" "packages" {
  lifecycle {
    create_before_destroy = true
  }

  managed {
    domains = sort(keys(var.hostnames))
  }

  name = "packages-${substr(sha256(join(",", sort(keys(var.hostnames)))), 0, 8)}"
}

# The route rule replaces the matched prefix "/" with repo_prefix and keeps
# the rest of the path. Every path starts with "/", so the two defaults are
# never reached; they redirect the same way regardless.
resource "google_compute_url_map" "packages" {
  default_url_redirect {
    host_redirect          = local.repo_host
    prefix_redirect        = local.repo_prefix
    redirect_response_code = "FOUND"
    strip_query            = false
  }

  host_rule {
    hosts        = ["*"]
    path_matcher = "packages"
  }

  name = "packages"

  path_matcher {
    default_url_redirect {
      host_redirect          = local.repo_host
      prefix_redirect        = local.repo_prefix
      redirect_response_code = "FOUND"
      strip_query            = false
    }

    name = "packages"

    route_rules {
      match_rules {
        prefix_match = "/"
      }

      priority = 1

      url_redirect {
        host_redirect          = local.repo_host
        prefix_redirect        = local.repo_prefix
        redirect_response_code = "FOUND"
        strip_query            = false
      }
    }
  }
}

resource "google_compute_target_https_proxy" "packages" {
  name             = "packages"
  ssl_certificates = [google_compute_managed_ssl_certificate.packages.id]
  url_map          = google_compute_url_map.packages.id
}

resource "google_compute_global_forwarding_rule" "packages" {
  ip_address            = google_compute_global_address.packages.id
  ip_protocol           = "TCP"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  name                  = "packages"
  port_range            = "443"
  target                = google_compute_target_https_proxy.packages.id
}
