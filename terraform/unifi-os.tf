# UniFi OS Server on alt (VMID 230, 192.168.0.30). Manages the U7 Long-Range AP
# and the USW-Lite-8-PoE switch; console at https://uos.homelab.krymancer.dev
# (k8s/apps/ingress/unifi-os.yaml). Device inform/discovery ports stay on .30.
#
# Created by hand on 2026-12-12 (qm clone of template 9000), then imported.
# UniFi OS Server itself is installed inside the guest with Ubiquiti's installer
# (podman, systemd unit `uosserver`); that is not managed here.
#
# Ubiquiti warns against cloning a UniFi OS install (shared remote-access
# tokens). A fresh clone of the template is fine; never clone this VM.

import {
  to = proxmox_virtual_environment_vm.unifi_os
  id = "${var.proxmox_node}/${var.unifi_os_vm.vmid}"
}

resource "proxmox_virtual_environment_vm" "unifi_os" {
  name        = var.unifi_os_vm.name
  node_name   = var.proxmox_node
  vm_id       = var.unifi_os_vm.vmid
  description = "UniFi OS Server (podman)"

  started = true
  on_boot = true

  clone {
    vm_id        = var.unifi_os_vm.template
    node_name    = var.proxmox_node
    full         = true
    datastore_id = var.unifi_os_vm.storage
  }

  agent {
    enabled = true
  }

  cpu {
    cores   = var.unifi_os_vm.cores
    sockets = 1
    type    = "host"
  }

  memory {
    dedicated = var.unifi_os_vm.memory
  }

  disk {
    interface    = "scsi0"
    size         = tonumber(replace(var.unifi_os_vm.disk, "G", ""))
    datastore_id = var.unifi_os_vm.storage
    discard      = "on"
    iothread     = true
    ssd          = true
  }

  network_device {
    model  = "virtio"
    bridge = "vmbr0"
  }

  operating_system {
    type = "l26"
  }

  # The Ubuntu cloud image console is on serial0 (vga = serial0).
  serial_device {
    device = "socket"
  }

  initialization {
    datastore_id = var.unifi_os_vm.storage

    dns {
      servers = ["192.168.0.1"]
    }

    ip_config {
      ipv4 {
        address = var.unifi_os_vm.ip
        gateway = var.unifi_os_vm.gateway
      }
    }

    user_account {
      username = var.ci_user
      keys     = [trimspace(var.ssh_public_key)]
    }
  }

  lifecycle {
    ignore_changes = [
      # Clone settings only matter at create time; imported VMs carry none.
      clone,
      network_device,
      # Cloud-init already ran; never replace the guest over it.
      initialization,
    ]
  }
}
