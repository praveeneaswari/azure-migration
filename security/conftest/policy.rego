# policy.rego — OPA/Conftest gate on `terraform plan -json` (docs/05 §1)
# Gate: any deny → PR blocked (fail-closed).
# Denies: public IPs on NICs, storage blob public access, missing required
# tags, disabled logging, Key Vault without purge protection.
package main

import rego.v1

# ---- required tags ---------------------------------------------------------

required_tags := {"environment", "costcenter", "owner"}

# Collect tags from planned resources that support them
planned_tags[address] := tags if {
 some resource in input.resource_changes
	resource.change.actions[_] != "delete"
	tags := resource.change.after.tags
	is_object(tags)
}

deny contains msg if {
	some address, tags in planned_tags
	some tag in required_tags
	not tags[tag]
	msg := sprintf("%v: missing required tag %q", [address, tag])
}

# ---- public IP on workload NICs -------------------------------------------

deny contains msg if {
	some resource in input.resource_changes
	resource.type == "azurerm_network_interface"
	resource.change.actions[_] != "delete"
	some ipconfig in resource.change.after.ip_configuration
	ipconfig.public_ip_address_id
	msg := sprintf("%v: public IP on NIC denied — egress must go via Azure Firewall (docs/02 §1)", [resource.address])
}

# ---- storage account public blob access ------------------------------------

deny contains msg if {
	some resource in input.resource_changes
	resource.type == "azurerm_storage_account"
	resource.change.actions[_] != "delete"
	resource.change.after.allow_blob_public_access == true
	msg := sprintf("%v: allow_blob_public_access must be false (docs/05 §1)", [resource.address])
}

# ---- logging must not be disabled on Key Vault ------------------------------

deny contains msg if {
	some resource in input.resource_changes
	resource.type == "azurerm_key_vault"
	resource.change.actions[_] != "delete"
	resource.change.after.enable_soft_delete == false
	msg := sprintf("%v: soft delete / purge protection required on Key Vault (docs/05 §1)", [resource.address])
}

deny contains msg if {
	some resource in input.resource_changes
	resource.type == "azurerm_key_vault"
	resource.change.actions[_] != "delete"
	resource.change.after.purge_protection_enabled == false
	msg := sprintf("%v: purge_protection_enabled must be true", [resource.address])
}

# ---- AKS: local accounts must stay disabled -------------------------------

deny contains msg if {
	some resource in input.resource_changes
	resource.type == "azurerm_kubernetes_cluster"
	resource.change.actions[_] != "delete"
	resource.change.after.local_account_disabled == false
	msg := sprintf("%v: AKS local accounts must be disabled (Entra-only auth — docs/05 §1)", [resource.address])
}

# ---- Diagnostic settings on monitored resources ----------------------------

deny contains msg if {
	some resource in input.resource_changes
	resource.type == "azurerm_monitor_diagnostic_setting"
	resource.change.actions[_] == "create"
	count(object.get(resource.change.after, "enabled_log", [])) == 0
	msg := sprintf("%v: diagnostic setting created with no enabled logs", [resource.address])
}
