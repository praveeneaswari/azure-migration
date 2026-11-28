// firewall.bicep — Azure Firewall + Firewall Policy (network/application/dnat
// rule collection groups). Mirrors infra/terraform/modules/firewall (docs/02 §4).

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param firewallSubnetId string

@allowed(['Standard', 'Premium'])
param sku string = 'Standard'

param logAnalyticsId string
param spokeAddressSpaces array
param hubAddressSpace string
param onpremCidrs array

// --- Public IP + Firewall ---------------------------------------------------

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-${namePrefix}-firewall'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource firewall 'Microsoft.Network/azureFirewalls@2024-05-01' = {
  name: 'afw-${namePrefix}-hub'
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'AZFW'
      tier: sku
    }
    ipConfigurations: [
      {
        name: 'fw-ipconfig'
        properties: {
          subnet: { id: firewallSubnetId }
          publicIPAddress: { id: pip.id }
        }
      }
    ]
  }
}

// --- Firewall Policy --------------------------------------------------------

resource policy 'Microsoft.Network/firewallPolicies@2024-05-01' = {
  name: 'afwp-${namePrefix}-hub'
  location: location
  tags: tags
  properties: {
    sku: { tier: sku }
    // IDPS in alert mode (Premium only). Signature tuning is available
    // under configuration.signatureOverrides ({ id: '<sig-id>', mode: 'Off' });
    // fill in real signature IDs with the security team before use.
    intrusionDetection: sku == 'Premium' ? {
      mode: 'Alert'
    } : null
  }
}

// --- rcg-network ------------------------------------------------------------

resource rcgNetwork 'Microsoft.Network/firewallPolicies/ruleCollectionGroups@2024-05-01' = {
  parent: policy
  name: 'rcg-network'
  properties: {
    priority: 100
    ruleCollections: [
      {
        ruleCollectionType: 'FirewallPolicyFilterRuleCollection'
        action: { type: 'Allow' }
        rules: [
          {
            ruleType: 'NetworkRule'
            name: 'azure-platform-dns'
            ipProtocols: ['Udp']
            sourceAddresses: concat(spokeAddressSpaces, [hubAddressSpace])
            destinationAddresses: ['168.63.129.16']
            destinationPorts: ['53']
          }
          {
            ruleType: 'NetworkRule'
            name: 'to-onprem'
            ipProtocols: ['Tcp', 'Udp']
            sourceAddresses: spokeAddressSpaces
            destinationAddresses: onpremCidrs
            destinationPorts: ['22', '53', '80', '443', '1433', '3306', '5432']
          }
          {
            ruleType: 'NetworkRule'
            name: 'azure-vnet-eastwest'
            ipProtocols: ['Tcp', 'Udp']
            sourceAddresses: spokeAddressSpaces
            destinationAddresses: ['172.16.0.0/12']
            destinationPorts: ['*']
          }
          {
            ruleType: 'NetworkRule'
            name: 'internet-baseline'
            ipProtocols: ['Tcp', 'Udp']
            sourceAddresses: spokeAddressSpaces
            destinationAddresses: ['Internet']
            destinationPorts: ['53', '123']
          }
        ]
      }
    ]
  }
}

// --- rcg-application --------------------------------------------------------

resource rcgApplication 'Microsoft.Network/firewallPolicies/ruleCollectionGroups@2024-05-01' = {
  parent: policy
  name: 'rcg-application'
  properties: {
    priority: 200
    ruleCollections: [
      {
        ruleCollectionType: 'FirewallPolicyFilterRuleCollection'
        action: { type: 'Allow' }
        rules: [
          {
            ruleType: 'ApplicationRule'
            name: 'azure-platform'
            sourceAddresses: spokeAddressSpaces
            targetFqdns: [
              '*.microsoft.com'
              '*.windows.net'
              '*.azure.com'
              '*.blob.core.windows.net'
              '*.vault.azure.net'
              '*.data.azure.com'
              'login.microsoftonline.com'
            ]
            protocols: [{ port: 80, protocolType: 'Http' }, { port: 443, protocolType: 'Https' }]
          }
          {
            ruleType: 'ApplicationRule'
            name: 'os-patching'
            sourceAddresses: spokeAddressSpaces
            targetFqdns: ['packages.microsoft.com', 'deb.debian.org', 'archive.ubuntu.com', 'security.ubuntu.com']
            protocols: [{ port: 443, protocolType: 'Https' }]
          }
          {
            ruleType: 'ApplicationRule'
            name: 'ci-source'
            sourceAddresses: spokeAddressSpaces
            targetFqdns: ['github.com', '*.githubusercontent.com', '*.githubassets.com', 'ghcr.io', 'api.github.com']
            protocols: [{ port: 443, protocolType: 'Https' }]
          }
          {
            ruleType: 'ApplicationRule'
            name: 'registries'
            sourceAddresses: spokeAddressSpaces
            targetFqdns: ['mcr.microsoft.com', '*.data.mcr.microsoft.com', 'registry-1.docker.io', 'docker.io', '*.docker.io', 'production.cloudflare.docker.com', 'quay.io', '*.azurecr.io']
            protocols: [{ port: 443, protocolType: 'Https' }]
          }
          {
            ruleType: 'ApplicationRule'
            name: 'build-ecosystems'
            sourceAddresses: spokeAddressSpaces
            targetFqdns: ['pypi.org', 'files.pythonhosted.org', 'pythonhosted.org', 'nodejs.org', 'registry.npmjs.org']
            protocols: [{ port: 443, protocolType: 'Https' }]
          }
        ]
      }
    ]
  }
}

// --- rcg-dnat (empty by design — no inbound DNAT) ---------------------------

resource rcgDnat 'Microsoft.Network/firewallPolicies/ruleCollectionGroups@2024-05-01' = {
  parent: policy
  name: 'rcg-dnat'
  properties: {
    priority: 300
    ruleCollections: []
  }
}

// --- Firewall <-> policy association ---------------------------------------

resource fwPolicy 'Microsoft.Network/azureFirewalls/firewallPolicies@2024-05-01' = {
  parent: firewall
  name: 'default'
  properties: {
    firewallPolicy: { id: policy.id }
  }
}

// --- Diagnostics ------------------------------------------------------------

resource fwDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${namePrefix}-firewall'
  scope: firewall
  properties: {
    workspaceId: logAnalyticsId
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      { categoryGroup: 'allLogs', enabled: true }
    ]
    metrics: [
      { category: 'AllMetrics', enabled: true }
    ]
  }
}

// --- Outputs ----------------------------------------------------------------

output privateIp string = firewall.properties.ipConfigurations[0].properties.privateIPAddress
output firewallId string = firewall.id
output policyId string = policy.id
