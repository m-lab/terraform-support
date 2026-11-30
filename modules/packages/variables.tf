variable "hostnames" {
  description = "Hostnames (no trailing dot) to the name of the Cloud DNS zone, in this project, that holds each of them"
  type        = map(string)
}

variable "repo_project" {
  description = "Project whose Artifact Registry APT repositories the hostnames redirect to"
  type        = string
}

variable "repo_location" {
  default     = "us-central1"
  description = "Artifact Registry location. The redirect host is <repo_location>-apt.pkg.dev"
  type        = string
}
