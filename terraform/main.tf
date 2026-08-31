# LXCs
##############################

module "pocketid" {
  source = "./lxc"

  name          = "pocketid"
  vmid          = 104
  cores         = 2
  memory        = 2048
  start_on_boot = true
}

module "media" {
  source = "./lxc"

  name          = "media"
  vmid          = 105
  cores         = 4
  memory        = 8192
  rootfs        = "16G"
  start_on_boot = true
  unprivileged  = false

  mountpoints = [
    {
      key     = 0
      mp      = "/mnt/data"
      storage = "big_data"
      size    = "1024G"
    }
  ]
}

module "vaultwarden" {
  source = "./lxc"

  name          = "vaultwarden"
  vmid          = 117
  cores         = 1
  memory        = 512
  rootfs        = "8G"
  start_on_boot = true
}

module "immich" {
  source = "./lxc"

  name          = "immich"
  vmid          = 119
  cores         = 2
  memory        = 4096
  rootfs        = "16G"
  start_on_boot = true

  mountpoints = [
    {
      key     = 0
      mp      = "/mnt/cloud"
      storage = "big_data"
      size    = "250G"
    }
  ]
}



module "caddy" {
  source = "./lxc"

  name          = "caddy"
  vmid          = 121
  cores         = 1
  memory        = 1024
  rootfs        = "8G"
  start_on_boot = true
}


module "nextcloud" {
  source = "./lxc"

  name          = "nextcloud"
  vmid          = 124
  cores         = 2
  memory        = 4096
  rootfs        = "32G"
  start_on_boot = true
}

module "music" {
  source = "./lxc"

  name          = "music"
  vmid          = 126
  cores         = 2
  memory        = 2048
  start_on_boot = true
}

module "romm" {
  source = "./lxc"

  name          = "romm"
  vmid          = 127
  cores         = 2
  memory        = 2048
  start_on_boot = true

  mountpoints = [
    {
      key     = 0
      storage = "data_1tb"
      mp      = "/mnt/roms"
      size    = "50G"
    }
  ]
}

module "reactive-resume" {
  source = "./lxc"

  name          = "reactive-resume"
  vmid          = 131
  cores         = 2
  memory        = 3072
  start_on_boot = true
}

module "homebox" {
  source = "./lxc"

  name          = "homebox"
  vmid          = 133
  cores         = 1
  memory        = 1024
  rootfs        = "16G"
  start_on_boot = true

}

module "spoolman" {
  source = "./lxc"

  name          = "spoolman"
  vmid          = 134
  cores         = 1
  memory        = 1024
  rootfs        = "4G"
  start_on_boot = true

}


module "plantit" {
  source        = "./lxc"
  name          = "plantit"
  vmid          = 102
  cores         = 4
  memory        = 2048
  rootfs        = "8G"
  start_on_boot = true
}


module "peanut" {
  source = "./lxc"

  name          = "peanut"
  vmid          = 135
  cores         = 2
  memory        = 4096
  start_on_boot = true
  unprivileged  = false
}

module "reality" {
  source = "./lxc"

  name          = "reality"
  vmid          = 136
  cores         = 1
  memory        = 512
  rootfs        = "4G"
  start_on_boot = true
}

# Il FRITZ!Box inoltra la 443 al nodo Proxmox; questa regola la inoltra
# ulteriormente al container REALITY sulla rete privata degli LXC.
resource "terraform_data" "reality_forwarding" {
  triggers_replace = [
    filesha256("../ansible/proxmox/reality-forwarding.ansible.yml"),
    "10.0.46.136:443",
  ]

  depends_on = [module.reality]

  provisioner "local-exec" {
    working_dir = "../ansible"
    command     = "ansible-playbook -u root --key-file ${var.ansible_ssh_private_key} -i ${var.proxmox_ansible_host}, proxmox/reality-forwarding.ansible.yml"
  }
}

################################
