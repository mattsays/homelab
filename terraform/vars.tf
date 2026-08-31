#Provide the url of the host you would like the API to communicate on.
#It is safe to default to setting this as the URL for what you used
#as your `proxmox_host`, although they can be different
variable "api_url" {
  default = "https://10.0.46.1:8006/api2/json"
}
#Blank var for use by terraform.tfvars
variable "token_secret" {
}
#Blank var for use by terraform.tfvars
variable "token_id" {
}

variable "proxmox_ansible_host" {
  description = "IP del nodo Proxmox raggiungibile da Ansible per le regole NAT degli LXC"
  type        = string
  default     = "10.0.46.1"
}

variable "ansible_ssh_private_key" {
  description = "Chiave SSH usata da Ansible per configurare il nodo Proxmox"
  type        = string
  default     = "~/.ssh/puccia.key"
}
