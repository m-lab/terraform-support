# Desired boot-disk images, exposed so scripts/tf_apply.sh can read the intended
# image from Terraform itself (via `terraform console`) rather than parsing
# config text. Used to detect which VMs still need a rolling -replace.
output "platform_disk_image" {
  description = "Desired boot-disk image for the standalone platform VMs."
  value       = var.instances.attributes.disk_image
}

output "api_disk_image" {
  description = "Desired boot-disk image for the API cluster instances."
  value       = var.api_instances.machine_attributes.disk_image
}

# Desired machine types, exposed so scripts/tf_apply.sh can probe a zone for
# capacity with the machine type a VM is about to be recreated with, before it
# deletes the existing VM.
output "platform_machine_types" {
  description = "Desired machine type of each standalone platform VM, by VM name."
  value = {
    for name, vm in var.instances.vms :
    name => lookup(vm, "machine_type", var.instances.attributes.machine_type)
  }
}

output "api_machine_type" {
  description = "Desired machine type for the API cluster instances."
  value       = var.api_instances.machine_attributes.machine_type
}

# How many standalone VMs this module runs per zone and machine type, keyed by
# "<zone>/<machine_type>". scripts/tf_apply.sh keeps one zonal reservation per
# key, sized to the count, so that deleting a VM during a roll does not give
# its capacity back to the zone. MIG instances are not included.
output "vm_reservation_counts" {
  description = "Number of standalone VMs per \"<zone>/<machine_type>\"."
  value = {
    for key, group in {
      for shape in concat(
        [for name, vm in var.instances.vms : "${vm["zone"]}/${lookup(vm, "machine_type", var.instances.attributes.machine_type)}"],
        [for zone, _ in var.api_instances.zones : "${zone}/${var.api_instances.machine_attributes.machine_type}"],
        ["${var.prometheus_instance.zone}/${var.prometheus_instance.machine_type}"],
      ) : shape => shape...
    } : key => length(group)
  }
}
