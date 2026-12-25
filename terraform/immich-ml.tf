# Immich machine learning on the host GPU (RTX 2060 12G), as an unprivileged LXC.
#
# Why an LXC and not PCI passthrough: alt already runs the NVIDIA driver on the
# host, and passing the card to VM 220 would need a vfio rebind, a host reboot,
# a stop of the production k3s VM and pinned (non-balloon) guest memory. The
# container just gets the /dev/nvidia* nodes; the Immich server in k3s talks to
# it over http://192.168.0.21:3003 (k8s/apps/immich/server.yaml).
#
# scripts/immich-ml-provision.sh (run as root on alt after the first apply) adds
# the /dev/nvidia* passthrough entries, then installs inside the guest the NVIDIA
# userspace libraries matching the host driver, podman + nvidia-container-toolkit,
# and a quadlet unit for ghcr.io/immich-app/immich-machine-learning:<ver>-cuda.
#
# Host prerequisites (not managed here): nvidia + nvidia_uvm modules loaded and
# /dev/nvidia0, /dev/nvidiactl, /dev/nvidia-uvm, /dev/nvidia-uvm-tools present.

resource "proxmox_virtual_environment_container" "immich_ml" {
  count = var.enable_immich_ml ? 1 : 0

  node_name   = var.proxmox_node
  vm_id       = var.immich_ml_lxc.vmid
  description = "Immich machine learning (CUDA) for k8s/apps/immich. Provisioned by terraform/scripts/immich-ml-provision.sh."
  tags        = ["immich", "gpu"]

  unprivileged  = true
  started       = true
  start_on_boot = true

  # nesting is required for podman inside the container. keyctl/fuse would need
  # root@pam, which the API token is not, so they stay off (rootful podman does
  # not need them).
  features {
    nesting = true
  }

  cpu {
    cores = var.immich_ml_lxc.cores
  }

  memory {
    dedicated = var.immich_ml_lxc.memory
    swap      = var.immich_ml_lxc.swap
  }

  disk {
    datastore_id = var.immich_ml_lxc.storage
    size         = var.immich_ml_lxc.disk
  }

  operating_system {
    template_file_id = var.immich_ml_lxc.template
    type             = "debian"
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
  }

  initialization {
    hostname = var.immich_ml_lxc.name

    dns {
      servers = ["192.168.0.20", "1.1.1.1"]
    }

    ip_config {
      ipv4 {
        address = var.immich_ml_lxc.ip
        gateway = var.immich_ml_lxc.gateway
      }
    }

    user_account {
      keys     = [trimspace(var.ssh_public_key)]
      password = var.ci_password
    }
  }

  # NVIDIA device nodes (dev0..dev5) are NOT set here: Proxmox only lets
  # root@pam configure device passthrough, and this provider runs with an API
  # token. scripts/immich-ml-provision.sh adds them with `pct set` on alt, and
  # lifecycle.ignore_changes below keeps Terraform from trying to remove them.

  startup {
    order    = "2"
    up_delay = "10"
  }

  lifecycle {
    ignore_changes = [
      # Written by the provisioning script as root@pam (see above).
      device_passthrough,
      # Debian's template id changes when the file on `local` is refreshed;
      # it only matters at create time.
      operating_system,
      # Password/key rotation is done inside the guest, never by recreating it.
      initialization[0].user_account,
    ]
  }
}
