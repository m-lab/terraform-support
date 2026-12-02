# Stable hostnames for the mlab-node APT repositories. A global external
# Application Load Balancer with no backend answers requests under /ar/ with a
# 302 to the same path under the Artifact Registry repository project, keeping
# the query string. The prefix names the backend, and with it the signing key a
# client must trust, so another backend can later be served next to it under
# its own prefix. Anything else goes to a path Artifact Registry has no
# repository for, so a client with a wrong source line (e.g. missing the
# prefix) gets a 404. HTTPS only: there is no port 80 listener.
locals {
  repo_host   = "${var.repo_location}-apt.pkg.dev"
  repo_prefix = "/projects/${var.repo_project}/"
  # Not under /projects/, so Artifact Registry always answers 404.
  not_found_path = "/misconfigured"
}

resource "google_compute_global_address" "packages" {
  name = "packages"
}

resource "google_compute_global_address" "packages_ipv6" {
  ip_version = "IPV6"
  name       = "packages-ipv6"
}

resource "google_dns_record_set" "packages" {
  for_each = var.hostnames

  managed_zone = each.value
  name         = "${each.key}."
  rrdatas      = [google_compute_global_address.packages.address]
  ttl          = 300
  type         = "A"
}

resource "google_dns_record_set" "packages_ipv6" {
  for_each = var.hostnames

  managed_zone = each.value
  name         = "${each.key}."
  rrdatas      = [google_compute_global_address.packages_ipv6.address]
  ttl          = 300
  type         = "AAAA"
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

# The route rule replaces the matched prefix "/ar/" with repo_prefix and keeps
# the rest of the path. The two defaults send every other request to
# not_found_path.
resource "google_compute_url_map" "packages" {
  default_url_redirect {
    host_redirect          = local.repo_host
    path_redirect          = local.not_found_path
    redirect_response_code = "FOUND"
    strip_query            = true
  }

  host_rule {
    hosts        = ["*"]
    path_matcher = "packages"
  }

  name = "packages"

  path_matcher {
    default_url_redirect {
      host_redirect          = local.repo_host
      path_redirect          = local.not_found_path
      redirect_response_code = "FOUND"
      strip_query            = true
    }

    name = "packages"

    route_rules {
      match_rules {
        prefix_match = "/ar/"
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

resource "google_compute_global_forwarding_rule" "packages_ipv6" {
  ip_address            = google_compute_global_address.packages_ipv6.id
  ip_protocol           = "TCP"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  name                  = "packages-ipv6"
  port_range            = "443"
  target                = google_compute_target_https_proxy.packages.id
}
