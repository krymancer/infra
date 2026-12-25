output "k3s_ip" {
  description = "IP address of the k3s VM"
  value       = var.k3s_vm.ip
}

output "k3s_vmid" {
  description = "VMID of the k3s VM"
  value       = proxmox_virtual_environment_vm.k3s.vm_id
}

output "k3s_ssh" {
  description = "SSH command to connect to the k3s VM"
  value       = "ssh ${var.ci_user}@${local.k3s_ip}"
}

output "k3s_kubeconfig" {
  description = "Path to the fetched kubeconfig (gitignored). Null until a bootstrap apply fetched it."
  value       = local.k3s_kubeconfig_ready ? local.k3s_kubeconfig_path : null
}

output "argocd_bootstrapped" {
  description = "Whether this plan includes Helm Argo CD + root Application"
  value       = local.k3s_bootstrap_argocd
}

output "gpu_vm_enabled" {
  description = "Whether the alt GPU passthrough VM is managed by Terraform"
  value       = var.enable_gpu_vm
}

output "gpu_vm_id" {
  description = "VMID of the GPU passthrough VM (null while enable_gpu_vm is false)"
  value       = var.enable_gpu_vm ? proxmox_virtual_environment_vm.gpu[0].vm_id : null
}

output "immich_ml_ip" {
  description = "Address of the immich-ml GPU LXC (null while enable_immich_ml is false)"
  value       = var.enable_immich_ml ? split("/", var.immich_ml_lxc.ip)[0] : null
}
