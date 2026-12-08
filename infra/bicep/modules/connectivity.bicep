// connectivity.bicep — S2S VPN gateway (ExpressRoute-ready). Mirrors
// infra/terraform/modules/connectivity (docs/02 §5).

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param gatewaySubnetId string

param vpnGwSku string = 'VpnGw1'
param onpremCidrs array

// IPsec pre-shared key. @secure() keeps the value out of deployment history
// and template outputs. Previously a literal 'replace-via-pipeline-${i}' was
// committed to git for every tunnel and every environment, and no pipeline
// ever substituted it. Source this from Key Vault in the env param file, e.g.
//   param vpnSharedKey = loadTextSecret('vpn-shared-key')
// or wire it as a Key Vault parameter reference.
@secure()
@description('IPsec pre-shared key — supply from Key Vault, never commit.')
param vpnSharedKey string

// On-prem endpoints — placeholders; confirm with network team.
param onpremGatewayIps array = ['203.0.113.10', '203.0.113.11']
param onpremAsn int = 65001
param bgpPeerIp string = '10.255.255.1'

var activeActive = length(onpremGatewayIps) > 1 && vpnGwSku == 'VpnGw2'

// --- Public IPs -------------------------------------------------------------
resource pip0 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-${namePrefix}-vpngw-0'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource pip1 'Microsoft.Network/publicIPAddresses@2024-05-01' = if (activeActive) {
  name: 'pip-${namePrefix}-vpngw-1'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

// --- VPN Gateway ------------------------------------------------------------
resource vpngw 'Microsoft.Network/virtualNetworkGateways@2024-05-01' = {
  name: 'vgw-${namePrefix}-hub'
  location: location
  tags: tags
  properties: {
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    sku: { name: vpnGwSku, tier: vpnGwSku }
    enableBgp: true
    activeActive: activeActive
    ipConfigurations: concat(
      [
        {
          name: 'gw-ipconfig-0'
          properties: {
            publicIPAddress: { id: pip0.id }
            subnet: { id: gatewaySubnetId }
          }
        }
      ],
      activeActive
        ? [
            {
              name: 'gw-ipconfig-1'
              properties: {
                publicIPAddress: { id: pip1!.id }
                subnet: { id: gatewaySubnetId }
              }
            }
          ]
        : []
    )
    bgpSettings: { asn: 65515 }
  }
}

// --- Local network gateways + connections ----------------------------------

// Note on virtualNetworkGateway1/localNetworkGateway2: ARM expects the
// SubResource shape { id } here (the same payload Terraform sends); Bicep's
// 2024-05-01 type models the full gateway and asks for "properties" — a known
// type inaccuracy (BCP035), so the warnings below are expected and safe.
resource lgw 'Microsoft.Network/localNetworkGateways@2024-05-01' = [for (ip, i) in onpremGatewayIps: {
  name: 'lgw-${namePrefix}-dc-${i}'
  location: location
  tags: tags
  properties: {
    gatewayIpAddress: ip
    localNetworkAddressSpace: {
      addressPrefixes: [onpremCidrs[i % length(onpremCidrs)]]
    }
    bgpSettings: {
      asn: onpremAsn
      bgpPeeringAddress: bgpPeerIp
    }
  }
}]

resource conns 'Microsoft.Network/connections@2024-05-01' = [for (ip, i) in onpremGatewayIps: {
  name: 'con-${namePrefix}-dc-${i}'
  location: location
  tags: tags
  properties: {
    connectionType: 'IPsec'
    virtualNetworkGateway1: { id: vpngw.id }
    localNetworkGateway2: { id: lgw[i].id }
    connectionProtocol: 'IKEv2'
    enableBgp: true
    usePolicyBasedTrafficSelectors: false
    // Shared key from Key Vault via the secure param above — no literal in git
    sharedKey: vpnSharedKey
  }
}]

// --- ExpressRoute-ready -----------------------------------------------------
// To upgrade later (docs/02 §5): add alongside the VPN gateway in the same
// GatewaySubnet (coexistence supported):
//
// resource erCircuit 'Microsoft.Network/expressRouteCircuits@2024-05-01' = {
//   name: 'erc-${namePrefix}'
//   location: location
//   sku: { name: 'Standard', tier: 'Standard' }
//   properties: {
//     bandwidthInMbps: 1000
//     peeringLocation: '<fill>'
//     serviceProviderName: '<fill>'
//   }
// }
//
// resource erGw 'Microsoft.Network/virtualNetworkGateways@2024-05-01' = {
//   ... gatewayType: 'ExpressRoute', sku: { name: 'ErGw1AZ', tier: 'ErGw1AZ' }
// }

output gatewayId string = vpngw.id
// BCP144: index the collection — direct collection references are not
// supported in output expressions.
output connectionIds array = [for i in range(0, length(onpremGatewayIps)): conns[i].id]
