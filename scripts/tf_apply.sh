#!/bin/bash
#
# tf_apply.sh rolls out google_compute_instance changes ONE VM AT A TIME, to
# avoid Terraform destroying and recreating a large swath of the virtual fleet
# simultaneously (which would disrupt the platform). It should be run from the
# repository root.
#
# How it works (see m-lab/terraform-support#61 for the history):
#
# The boot-disk resources declare `lifecycle { ignore_changes = [image] }` (and
# platform_instances ignore machine_type), so a plain `terraform apply` is
# structurally incapable of mass-recreating VMs when the image or machine type
# changes. That makes a normal apply safe, but it also means Terraform's own
# plan can no longer tell us which VMs still need the new image. So this script
# discovers stale VMs itself, entirely from Terraform's own data:
#
#   desired image = the disk_image variable (via `terraform console`)
#   actual image  = each boot disk's recorded image (via `terraform show -json`)
#
# For every boot disk whose recorded image does not match the desired image, we
# force just that one instance to be recreated with `terraform apply -replace`
# (a FULL, untargeted plan that additionally replaces the named resources — not
# `-target`, which Terraform warns against because it applies a partial plan).
# After each VM we wait for it to become healthy before moving to the next.
#
# Because the trigger is a state-vs-config comparison, a partial run is
# resumable for free: re-running only re-replaces disks that are still stale.
#
# Capacity note: a single transient "zone does not have enough resources"
# failure is retried for that one VM (see apply_with_capacity_retry). ANY other
# failure aborts the whole run, on purpose: we cannot know why an unexpected
# failure happened, and must not risk churning the rest of the fleet.
#
# Capacity preflight: retrying does not help when a zone stays out of capacity,
# and by then the old VM is already deleted. So before replacing a VM we create
# and delete a throwaway VM of the same shape in the same zone (see
# probe_capacity). If the zone cannot fit it, that VM is left running on its old
# image and skipped; the roll carries on with the rest and the script exits
# non-zero at the end, listing what was skipped. Re-running picks those up.
#
# Reservations: every standalone VM runs 24x7, so a zonal reservation that the
# VM consumes costs nothing extra, and it keeps the VM's capacity ours while the
# VM is deleted and recreated. ensure_reservations keeps one reservation per
# zone and machine type, sized to the number of VMs. It lives here rather than
# in Terraform because creating a reservation needs spare capacity at that
# moment: in a zone that is out of capacity the create fails, and as a Terraform
# resource that failure would abort every apply. Here it is best effort. Where
# a reservation is in place the preflight only probes for the boot disk, which
# reservations do not cover; elsewhere it probes for the whole VM.

set -euxo pipefail

PROJECT=${1:? Please provide a project name}

# Number of times to retry a single VM whose create fails purely because its
# zone is temporarily out of capacity.
CAPACITY_RETRY_MAX=5

CAPACITY_ERROR_RE='ZONE_RESOURCE_POOL_EXHAUSTED|does not have enough resources'

# Zonal reservations are named <prefix>-<machine type>-<zone>. Anything with
# this prefix that the config no longer calls for is deleted.
RESERVATION_PREFIX="platform-cluster"

# "<zone>/<machine_type>" keys that have a reservation in place at the desired
# size, and reservations that could not be created, resized or deleted.
declare -A RESERVED=()
RESERVATION_PROBLEMS=()

# VMs left on their old image because their zone had no capacity for a
# replacement. Reported, and turned into a non-zero exit, at the end of main.
SKIPPED=()

# apply_with_capacity_retry runs `terraform apply <args>` and, ONLY when it
# fails with a zone-capacity-exhaustion error, retries the same apply a few
# times with escalating backoff. Every other failure returns non-zero and, with
# `set -e`, aborts the script — preserving the fail-fast safety property.
function apply_with_capacity_retry() {
  local attempt=1
  local out
  local delay
  while true; do
    # `if out=$(...)` keeps `set -e` from aborting on a captured failure so we
    # can inspect the error text ourselves.
    if out=$(terraform apply -auto-approve -compact-warnings -no-color "$@" 2>&1); then
      echo "${out}"
      return 0
    fi
    echo "${out}"
    if grep -qE "${CAPACITY_ERROR_RE}" <<<"${out}" \
        && (( attempt < CAPACITY_RETRY_MAX )); then
      delay=$(( attempt * 60 ))
      echo "### Zone capacity exhausted; retry ${attempt}/${CAPACITY_RETRY_MAX} in ${delay}s ..."
      sleep "${delay}"
      attempt=$(( attempt + 1 ))
      continue
    fi
    # Non-capacity error, or capacity retries exhausted: abort.
    return 1
  done
}

# ensure_reservations makes the project's zonal reservations match the config:
# one per zone and machine type, sized to the number of standalone VMs there
# (the module's vm_reservation_counts output). Running VMs consume a matching
# reservation as soon as it exists, so nothing is billed twice.
#
# All of it is best effort. A reservation that cannot be created or resized,
# typically because the zone has no spare capacity right now, is recorded in
# RESERVATION_PROBLEMS and reported at the end, and never fails the run.
function ensure_reservations() {
  local desired existing key want zone machine_type name have out
  local -A wanted=()

  desired=$(
    echo 'jsonencode(module.platform-cluster.vm_reservation_counts)' \
      | terraform console \
      | jq -r 'fromjson | to_entries[] | "\(.key) \(.value)"'
  )
  existing=$(
    gcloud compute reservations list --project "${PROJECT}" \
      --filter="name~^${RESERVATION_PREFIX}-" \
      --format='value(name,zone.basename(),specificReservation.count)'
  )

  while read -r key want; do
    [[ -n ${key} ]] || continue
    zone=${key%%/*}
    machine_type=${key##*/}
    name="${RESERVATION_PREFIX}-${machine_type}-${zone}"
    wanted["${name}/${zone}"]=1
    have=$(awk -v n="${name}" -v z="${zone}" '$1 == n && $2 == z { print $3 }' <<<"${existing}")

    if [[ -z ${have} ]]; then
      if ! out=$(gcloud compute reservations create "${name}" \
          --project "${PROJECT}" --zone "${zone}" \
          --machine-type "${machine_type}" --vm-count "${want}" 2>&1); then
        echo "${out}"
        echo "### Could not create reservation ${name} in ${zone}; continuing without it."
        RESERVATION_PROBLEMS+=("${name}")
        continue
      fi
    elif (( have != want )); then
      if ! out=$(gcloud compute reservations update "${name}" \
          --project "${PROJECT}" --zone "${zone}" --vm-count "${want}" 2>&1); then
        echo "${out}"
        echo "### Could not resize reservation ${name} in ${zone} from ${have} to ${want}."
        RESERVATION_PROBLEMS+=("${name}")
        # A reservation that is too small does not cover every VM in the zone.
        (( have > want )) && RESERVED["${key}"]=1
        continue
      fi
    fi
    RESERVED["${key}"]=1
  done <<<"${desired}"

  # Delete reservations for zones or machine types we no longer use, so we do
  # not pay for capacity nothing runs on. VMs still consuming one keep running.
  while read -r name zone _; do
    [[ -n ${name} ]] || continue
    [[ -n ${wanted["${name}/${zone}"]:-} ]] && continue
    if ! out=$(gcloud compute reservations delete "${name}" \
        --project "${PROJECT}" --zone "${zone}" --quiet 2>&1); then
      echo "${out}"
      echo "### Could not delete stale reservation ${name} in ${zone}."
      RESERVATION_PROBLEMS+=("${name}")
    fi
  done <<<"${existing}"
}

# probe_capacity checks that a zone can currently fit a replacement VM by
# creating, then deleting, a throwaway resource of the same shape. It returns 0
# when the create worked and 1 when it failed for lack of zone capacity. Any
# other failure aborts the script, for the same fail-fast reason as above.
#
# What it creates depends on the last argument. Without a reservation it is a
# whole VM with the given machine type and boot disk; it boots a stock Debian
# image with no external IP and no service account, so it never joins the
# cluster, and the image does not affect capacity. With a reservation in place
# ("reserved") the VM's capacity is already held, and a probe VM would need
# capacity beyond the reservation, so it creates only a disk of the same type
# and size.
function probe_capacity() {
  local name=$1 zone=$2 machine_type=$3 disk_type=$4 disk_size=$5 subnet=$6
  local reserved=${7:-}
  local kind="instances"
  local out
  local -a create_args=(
    --machine-type "${machine_type}"
    --boot-disk-type "${disk_type}"
    --boot-disk-size "${disk_size}GB"
    --image-family debian-12
    --image-project debian-cloud
    --subnet "${subnet}"
    --no-address
    --no-service-account
    --no-scopes
  )
  if [[ ${reserved} == "reserved" ]]; then
    kind="disks"
    create_args=(--type "${disk_type}" --size "${disk_size}GB")
  fi

  # Clear out a probe leaked by an earlier, interrupted run.
  gcloud compute "${kind}" delete "${name}" --project "${PROJECT}" \
    --zone "${zone}" --quiet >/dev/null 2>&1 || true

  if out=$(gcloud compute "${kind}" create "${name}" \
      --project "${PROJECT}" \
      --zone "${zone}" \
      "${create_args[@]}" 2>&1); then
    # Checked explicitly: `set -e` is off inside a function called from `if`.
    if ! gcloud compute "${kind}" delete "${name}" --project "${PROJECT}" \
        --zone "${zone}" --quiet; then
      echo "### Could not delete capacity probe ${name} in ${zone}; aborting."
      exit 1
    fi
    return 0
  fi
  echo "${out}"
  if grep -qE "${CAPACITY_ERROR_RE}" <<<"${out}"; then
    return 1
  fi
  echo "### Capacity probe ${name} failed for a reason other than capacity; aborting."
  exit 1
}

# update_instances rolls every stale VM of a given target ("api" or "platform")
# to the desired image, one at a time, waiting for health between each.
function update_instances() {
  local target=$1
  local desired_expr disk_res inst_res addr_res health_path
  local desired_image state_json idx ip status
  local machine_expr machine_type zone disk_type disk_size subnet reserved

  if [[ ${target} == "api" ]]; then
    desired_expr='module.platform-cluster.api_disk_image'
    disk_res='module.platform-cluster.google_compute_disk.api_boot_disks'
    inst_res='module.platform-cluster.google_compute_instance.api_instances'
    addr_res='module.platform-cluster.google_compute_address.api_external_addresses'
    health_path="6443/readyz"
  else
    desired_expr='module.platform-cluster.platform_disk_image'
    disk_res='module.platform-cluster.google_compute_disk.platform_boot_disks'
    inst_res='module.platform-cluster.google_compute_instance.platform_instances'
    addr_res='module.platform-cluster.google_compute_address.platform_addresses'
    health_path="443"
  fi

  # Desired image (short name), straight from Terraform's variables.
  desired_image=$(echo "${desired_expr}" | terraform console | tr -d '"')

  # Snapshot current state once.
  state_json=$(terraform show -json)

  # Indexes of boot disks whose recorded image does not end with the desired
  # short name (state stores a full projects/.../images/<name> URL). These are
  # the VMs still needing the new image. Collect into an array so the health
  # loop below does not run in a pipe subshell.
  local stale=()
  while IFS= read -r idx; do
    [[ -n ${idx} ]] && stale+=("${idx}")
  done < <(
    jq -r --arg res "${disk_res}" --arg want "${desired_image}" '
      [ .. | objects
        | select(.type? == "google_compute_disk")
        | select(.address? // "" | startswith($res)) ]
      | .[]
      | select((.values.image // "") | endswith($want) | not)
      | .index
    ' <<<"${state_json}"
  )

  if (( ${#stale[@]} == 0 )); then
    echo "### ${target}: all boot disks already on ${desired_image}; nothing to roll."
    return 0
  fi
  echo "### ${target}: ${#stale[@]} VM(s) to roll to ${desired_image}: ${stale[*]}"

  for idx in "${stale[@]}"; do
    # Stable reserved external IP for the health check (survives VM replacement).
    ip=$(jq -r --arg res "${addr_res}" --arg i "${idx}" '
      [ .. | objects
        | select(.type? == "google_compute_address")
        | select(.address? // "" | startswith($res))
        | select(.index? == $i) ]
      | .[0].values.address // ""
    ' <<<"${state_json}")

    # Make sure the zone can fit the replacement before deleting anything. The
    # zone, disk and subnetwork come from state; the machine type comes from
    # config, since a roll is also how a machine type change gets applied.
    if [[ ${target} == "api" ]]; then
      machine_expr='module.platform-cluster.api_machine_type'
    else
      machine_expr="module.platform-cluster.platform_machine_types[\"${idx}\"]"
    fi
    machine_type=$(echo "${machine_expr}" | terraform console | tr -d '"')
    read -r zone disk_type disk_size < <(
      jq -r --arg res "${disk_res}" --arg i "${idx}" '
        [ .. | objects
          | select(.type? == "google_compute_disk")
          | select(.address? // "" | startswith($res))
          | select(.index? == $i) ]
        | .[0].values
        | [(.zone | split("/") | last), (.type | split("/") | last), .size]
        | @tsv
      ' <<<"${state_json}"
    )
    subnet=$(jq -r --arg res "${inst_res}" --arg i "${idx}" '
      [ .. | objects
        | select(.type? == "google_compute_instance")
        | select(.address? // "" | startswith($res))
        | select(.index? == $i) ]
      | .[0].values.network_interface[0].subnetwork
    ' <<<"${state_json}")

    reserved=""
    if [[ -n ${RESERVED["${zone}/${machine_type}"]:-} ]]; then
      reserved="reserved"
    fi
    if ! probe_capacity "capacity-probe-${idx}" "${zone}" "${machine_type}" \
        "${disk_type}" "${disk_size}" "${subnet}" "${reserved}"; then
      echo "### No capacity in ${zone} for ${target} VM ${idx}; leaving it as is and skipping."
      SKIPPED+=("${idx}")
      continue
    fi

    echo "### Rolling ${target} VM ${idx} (${ip}) to ${desired_image}"
    # Replace both the boot disk and the instance. Replacing the disk alone
    # would cascade to the instance anyway (boot_disk.source is force-new), but
    # naming both is self-documenting and robust.
    apply_with_capacity_retry \
      -replace="${disk_res}[\"${idx}\"]" \
      -replace="${inst_res}[\"${idx}\"]"

    # Wait until the VM is serving before moving on. API: /readyz on 6443;
    # platform: ndt-server on 443.
    status=""
    until [[ ${status} == "200" ]]; do
      sleep 5
      status=$(
        curl --insecure --output /dev/null --silent --write-out "%{http_code}" \
          "https://${ip}:${health_path}" \
          || true
      )
    done
  done
}

function main() {
  cd "${PROJECT}"

  # The environment is clean on every build in Cloud Build, so we need to run
  # this to download the required providers.
  terraform init

  # We only want to iterate over instances in the M-Lab Platform clusters, which
  # only exist on our main three sandbox->staging->prod GCP projects. API
  # instances go first, since everything else depends on the control plane.
  case "${PROJECT}" in
    mlab-sandbox | mlab-staging | mlab-oti)
      # Before the roll, so capacity is held before any VM is deleted.
      ensure_reservations
      for target in api platform; do
        update_instances "${target}"
      done
      ;;
    *)
      # Do nothing.
      ;;
  esac

  # Apply everything else. With ignore_changes on the boot-disk image (and
  # platform machine_type), this can no longer mass-recreate the VM fleet, so it
  # is safe to run untargeted. It does still replace the prometheus VM by itself
  # on an image bump (prometheus_boot_disk is intentionally not ignored), and it
  # recreates any instance that is missing from the cloud (e.g. a VM left down
  # by a prior aborted roll) — both single-VM changes. Wrap it in the same
  # capacity retry so a transient zone shortage during those creates does not
  # fail the whole run; every other error still aborts.
  apply_with_capacity_retry

  if (( ${#RESERVATION_PROBLEMS[@]} > 0 )); then
    echo "### Reservations not in the desired state (not fatal): ${RESERVATION_PROBLEMS[*]}"
  fi
  if (( ${#SKIPPED[@]} > 0 )); then
    echo "### Roll incomplete: no zone capacity to replace: ${SKIPPED[*]}"
    exit 1
  fi
}

main
