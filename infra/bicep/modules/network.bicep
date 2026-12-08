// network.bicep — hub + spoke VNets, subnets, NSGs, peering, egress route
// table. Mirrors infra/terraform/modules/network (docs/02 §1-3).

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object
param hubCidr string
param spokeCidr string
param subnets object
param firewallPrivateIp string

// --- VNets -------------------------------------------------------------------
// Both VNets deploy into the spoke RG here (single Bicep module scope);
// Terraform splits hub -> hub RG per docs/02 §1. The hub-RG firewall and VPN
// gateway reference these subnets cross-resource-group by ID.

resource hubVnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-${namePrefix}-hub'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [hubCidr]
    }
  }
}

resource spokeVnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-${namePrefix}-spoke'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [spokeCidr]
    }
  }
}

// --- Hub subnets (platform names exact) ------------------------------------

resource hubVnetSubnets 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${hubVnet.name}/AzureFirewallSubnet'
  properties: {
    addressPrefix: subnets.hubFirewall
  }
}

resource hubGatewaySubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${hubVnet.name}/GatewaySubnet'
  properties: {
    addressPrefix: subnets.hubGateway
  }
}

resource hubBastionSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${hubVnet.name}/AzureBastionSubnet'
  properties: {
    addressPrefix: subnets.hubBastion
  }
}

resource hubSharedSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${hubVnet.name}/shared-servers'
  properties: {
    addressPrefix: subnets.hubShared
  }
}

// --- Spoke subnets ---------------------------------------------------------

resource appgwSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/appgw'
  properties: {
    addressPrefix: subnets.spokeAppgw
  }
}

resource aksSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/aks-nodes'
  properties: {
    addressPrefix: subnets.spokeAksNodes
  }
}

resource caeSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/cae'
  properties: {
    addressPrefix: subnets.spokeCae
    delegations: [
      {
        name: 'cae-delegation'
        properties: {
          serviceName: 'Microsoft.App/environments'
        }
      }
    ]
  }
}

resource appsvcSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/appsvc'
  properties: {
    addressPrefix: subnets.spokeAppsvc
    delegations: [
      {
        name: 'appsvc-delegation'
        properties: {
          serviceName: 'Microsoft.Web/serverFarms'
        }
      }
    ]
  }
}

resource dataSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/data'
  properties: {
    addressPrefix: subnets.spokeData
  }
}

resource mgmtSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/mgmt'
  properties: {
    addressPrefix: subnets.spokeMgmt
  }
}

resource workloadsSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: '${spokeVnet.name}/workloads'
  properties: {
    addressPrefix: subnets.spokeWorkloads
  }
}

// --- NSGs ------------------------------------------------------------------

resource nsgAppgw 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${namePrefix}-appgw'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-internet-443-in'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '443'
        }
      }
      {
        // WAF_v2 data-path/management traffic — mandatory for gateway health.
        // Without 65200-65535 the gateway fails provisioning/health checks.
        name: 'allow-appgw-v2-mgmt-in'
        properties: {
          priority: 105
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['65200-65535']
        }
      }
      {
        name: 'allow-lb-healthprobe-in'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['80', '443']
        }
      }
      {
        // Port 80 must be open or the 80 -> 443 redirect listener
        // (appgateway.bicep redirect-http rule) is unreachable and HTTP
        // clients time out instead of being redirected.
        name: 'allow-internet-80-in'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '80'
        }
      }
      {
        name: 'deny-any-in'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource nsgAks 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${namePrefix}-aks-nodes'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-ingress-from-appgw'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: subnets.spokeAppgw
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['80', '443']
        }
      }
      {
        name: 'allow-lb-and-kubelet-in'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['443', '10250', '10255']
        }
      }
      {
        // AKS control plane -> node traffic is sourced from the VNet and the
        // API server. Without this the priority-4096 deny shadows Azure's
        // default AllowVNetInBound and the cluster cannot be managed.
        name: 'allow-vnet-controlplane-in'
        properties: {
          priority: 115
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        // LoadBalancer Services probe arbitrary node ports (not just 443).
        name: 'allow-lb-nodeport-in'
        properties: {
          priority: 116
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '30000-32767'
        }
      }
      {
        name: 'deny-any-in'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'allow-vnet-east-west-out'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource nsgData 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${namePrefix}-data'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-workload-data-in'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['443', '1433', '3306', '5432', '6379']
        }
      }
      {
        name: 'deny-any-in'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource nsgMgmt 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${namePrefix}-mgmt'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-bastion-only-in'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'AzureBastion'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['22', '3389']
        }
      }
      {
        name: 'allow-hub-mgmt-in'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: subnets.hubShared
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['22', '3389', '5985', '5986']
        }
      }
      {
        name: 'deny-any-in'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource nsgWorkloads 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${namePrefix}-workloads'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-bastion-only-in'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'AzureBastion'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['22', '3389']
        }
      }
      {
        name: 'allow-app-ingress-in'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefixes: [subnets.spokeAppgw, subnets.spokeAksNodes, subnets.spokeCae]
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '8080'
        }
      }
      {
        name: 'deny-any-in'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'allow-egress-out'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: ['53', '80', '443', '1433', '3306']
        }
      }
    ]
  }
}

// --- Peering (hub <-> spoke, gateway transit) ------------------------------

resource hubToSpokePeering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = {
  parent: hubVnet
  name: 'peer-hub-to-spoke'
  properties: {
    remoteVirtualNetwork: {
      id: spokeVnet.id
    }
    allowGatewayTransit: true
    useRemoteGateways: false
    allowForwardedTraffic: true
    allowVirtualNetworkAccess: true
  }
}

resource spokeToHubPeering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = {
  parent: spokeVnet
  name: 'peer-spoke-to-hub'
  properties: {
    remoteVirtualNetwork: {
      id: hubVnet.id
    }
    allowGatewayTransit: false
    useRemoteGateways: false
    allowForwardedTraffic: true
    allowVirtualNetworkAccess: true
  }
}

// --- Egress route table -> firewall ----------------------------------------

resource egressRt 'Microsoft.Network/routeTables@2024-05-01' = {
  name: 'rt-${namePrefix}-spoke-egress'
  location: location
  tags: tags
  properties: {
    disableBgpRoutePropagation: true
    // no default route when firewallPrivateIp is '' (sandbox, no firewall) —
    // egress goes direct, NSGs still enforce (SANDBOX.md)
    routes: firewallPrivateIp != '' ? [
      {
        name: 'default-to-firewall'
        properties: {
          addressPrefix: '0.0.0.0/0'
          nextHopType: 'VirtualAppliance'
          nextHopIpAddress: firewallPrivateIp
        }
      }
    ] : []
  }
}

resource appgwRtAssoc 'Microsoft.Network/virtualNetworks/subnets/routeTables@2024-05-01' = {
  name: '${appgwSubnet.name}/${egressRt.name}'
  properties: {
    routeTable: { id: egressRt.id }
  }
}

resource aksRtAssoc 'Microsoft.Network/virtualNetworks/subnets/routeTables@2024-05-01' = {
  name: '${aksSubnet.name}/${egressRt.name}'
  properties: {
    routeTable: { id: egressRt.id }
  }
}

resource caeRtAssoc 'Microsoft.Network/virtualNetworks/subnets/routeTables@2024-05-01' = {
  name: '${caeSubnet.name}/${egressRt.name}'
  properties: {
    routeTable: { id: egressRt.id }
  }
}

resource appsvcRtAssoc 'Microsoft.Network/virtualNetworks/subnets/routeTables@2024-05-01' = {
  name: '${appsvcSubnet.name}/${egressRt.name}'
  properties: {
    routeTable: { id: egressRt.id }
  }
}

resource dataRtAssoc 'Microsoft.Network/virtualNetworks/subnets/routeTables@2024-05-01' = {
  name: '${dataSubnet.name}/${egressRt.name}'
  properties: {
    routeTable: { id: egressRt.id }
  }
}

resource workloadsRtAssoc 'Microsoft.Network/virtualNetworks/subnets/routeTables@2024-05-01' = {
  name: '${workloadsSubnet.name}/${egressRt.name}'
  properties: {
    routeTable: { id: egressRt.id }
  }
}

// --- NSG associations ------------------------------------------------------
// Without these the NSGs above are inert: declaring an NSG does NOT apply it
// to a subnet. Terraform does this in modules/network/main.tf:460-488.

resource appgwNsgAssoc 'Microsoft.Network/virtualNetworks/subnets/networkSecurityGroups@2024-05-01' = {
  name: '${appgwSubnet.name}/${nsgAppgw.name}'
  properties: {
    networkSecurityGroup: { id: nsgAppgw.id }
  }
}

resource aksNsgAssoc 'Microsoft.Network/virtualNetworks/subnets/networkSecurityGroups@2024-05-01' = {
  name: '${aksSubnet.name}/${nsgAks.name}'
  properties: {
    networkSecurityGroup: { id: nsgAks.id }
  }
}

resource dataNsgAssoc 'Microsoft.Network/virtualNetworks/subnets/networkSecurityGroups@2024-05-01' = {
  name: '${dataSubnet.name}/${nsgData.name}'
  properties: {
    networkSecurityGroup: { id: nsgData.id }
  }
}

resource mgmtNsgAssoc 'Microsoft.Network/virtualNetworks/subnets/networkSecurityGroups@2024-05-01' = {
  name: '${mgmtSubnet.name}/${nsgMgmt.name}'
  properties: {
    networkSecurityGroup: { id: nsgMgmt.id }
  }
}

resource workloadsNsgAssoc 'Microsoft.Network/virtualNetworks/subnets/networkSecurityGroups@2024-05-01' = {
  name: '${workloadsSubnet.name}/${nsgWorkloads.name}'
  properties: {
    networkSecurityGroup: { id: nsgWorkloads.id }
  }
}

// shared-servers uses the mgmt NSG (Bastion-only ingress), matching Terraform.
resource sharedNsgAssoc 'Microsoft.Network/virtualNetworks/subnets/networkSecurityGroups@2024-05-01' = {
  name: '${hubSharedSubnet.name}/${nsgMgmt.name}'
  properties: {
    networkSecurityGroup: { id: nsgMgmt.id }
  }
}

// --- Outputs ----------------------------------------------------------------

output hubVnetId string = hubVnet.id
output spokeVnetId string = spokeVnet.id
output firewallSubnetId string = hubVnetSubnets.id
output gatewaySubnetId string = hubGatewaySubnet.id
output bastionSubnetId string = hubBastionSubnet.id
output spokeSubnetIds object = {
  appgw: appgwSubnet.id
  aksNodes: aksSubnet.id
  cae: caeSubnet.id
  appsvc: appsvcSubnet.id
  data: dataSubnet.id
  mgmt: mgmtSubnet.id
  workloads: workloadsSubnet.id
}
