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
