variable "location" {
  type    = string
  default = "malaysiawest"
}

variable "resource_group_name" {
  type        = string
  default     = "rg-mcprod"
  description = "Pre-created by the bootstrap stack — the pipeline only gets RG-scoped grants."
}

variable "tags" {
  type    = map(string)
  default = {}
}
