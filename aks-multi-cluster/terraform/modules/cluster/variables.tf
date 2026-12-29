variable "name_prefix" {
  type        = string
  description = "Short prefix used in resource names (e.g. mc-dev -> vnet-mc-dev, aks-mc-dev)."
}

variable "location" {
  type = string
}

variable "rg_name" {
  type        = string
  description = "Pre-existing resource group (created by the bootstrap stack)."
}

variable "tags" {
  type = map(string)
}

variable "vnet_cidr" {
  type        = string
  description = "VNet address space. Must sit outside on-prem ranges (10.0.0.0/8, 192.168.0.0/16)."
}

variable "node_subnet_cidr" {
  type = string
}

variable "pod_cidr" {
  type        = string
  description = "Azure CNI Overlay pod range — cluster-internal, only needs to avoid the VNet and service CIDR."
}

variable "private_cluster" {
  type        = bool
  default     = false
  description = "true = private API server (dev); false = public API server (prod)."
}

variable "vm_size" {
  type    = string
  default = "Standard_D2s_v5"
}

variable "node_count" {
  type    = number
  default = 1
}
