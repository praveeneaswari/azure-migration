// policy-baseline.bicep — Azure Policy assignments for the spoke RG.
// Definitions live at subscription scope in main.bicep (BCP135: they cannot
// be declared from an RG-scoped file); the assignments must be declared here
// because Bicep requires a resource's scope to match its file's scope
// (BCP139). Mirrors the azurerm_resource_group_policy_assignment wiring in
// infra/terraform/modules/security (spoke RG, wired from root).

targetScope = 'resourceGroup'

param namePrefix string

param denyPublicNicPolicyDefinitionId string
param denyPublicBlobPolicyDefinitionId string
param requireTagsPolicyDefinitionId string

resource baselineNic 'Microsoft.Authorization/policyAssignments@2022-06-01' = {
  name: 'baseline-nic-${namePrefix}'
  properties: {
    displayName: 'Baseline: deny public NIC IP'
    policyDefinitionId: denyPublicNicPolicyDefinitionId
  }
}

resource baselineBlob 'Microsoft.Authorization/policyAssignments@2022-06-01' = {
  name: 'baseline-blob-${namePrefix}'
  properties: {
    displayName: 'Baseline: deny public blob access'
    policyDefinitionId: denyPublicBlobPolicyDefinitionId
  }
}

resource baselineTags 'Microsoft.Authorization/policyAssignments@2022-06-01' = {
  name: 'baseline-tags-${namePrefix}'
  properties: {
    displayName: 'Baseline: require environment tag'
    policyDefinitionId: requireTagsPolicyDefinitionId
  }
}
