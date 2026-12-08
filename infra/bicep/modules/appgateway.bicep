// ---------------------------------------------------------------------------
// appgateway.bicep — Application Gateway WAF v2, the customer-facing public
// frontend (docs/02 §7): internet terminates here, never on a workload.
// The public DNS record (dns.bicep) points at this gateway's static IP.
//
// TLS: self-signed cert in a module-owned Key Vault (RBAC), read by the
// gateway via a user-assigned identity — swap in a CA-signed cert by
// replacing the KV certificate (docs/02 §7).
//
// Routing ownership:
//   manageRouting = true  (default) platform listeners/rules: 80 -> 443
//                          redirect, 443 -> backend pool + /healthz probe
//   manageRouting = false AGIC owns the config from K8s Ingress objects
//                          (deployAgic at the root — docs/03 §2)
// ---------------------------------------------------------------------------

targetScope = 'resourceGroup'

param namePrefix string
param location string
param tags object

param subnetId string

@description('Public hostname served by the 443 listener (CN of the TLS cert).')
param hostname string = 'www.example.com'

@description('WAF_v2 capacity units (fixed ~$0.25/hr + per-unit — docs/08).')
param capacity int = 1

@description('Private IPs behind the gateway (e.g. VMSS internal LB). Empty = 502 until wired.')
param backendAddresses array = []

@description('Backend service port (8080 for the VMSS internal LB).')
param backendPort int = 80

@description('false = AGIC owns listeners/rules (deployAgic).')
param manageRouting bool = true

var gwName = 'agw-${namePrefix}'
var gwId = resourceId('Microsoft.Network/applicationGateways', gwName)
var pipName = 'pip-${namePrefix}-appgw'
var kvName = 'kv-${namePrefix}-appgw'
var uamiName = 'id-${namePrefix}-appgw'

// Hoisted so the for-expression sits at a variable declaration (BCP138
// forbids it inside the conditional array below).
var backendPoolAddresses = [for ip in backendAddresses: {
  ipAddress: ip
}]

// Built-in role definitions (see modules/rbac.bicep for the same technique)
var kvCertificatesOfficerRoleDef = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'a4261592-f4d6-4b25-8812-3651061c54c5')
var kvSecretsUserRoleDef = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')

// --- Static public IP (the address the DNS A record points at) ---------------

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: pipName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
  zones: ['1', '2', '3'] // zone-redundant edge
}

// --- TLS stack (module-owned Key Vault) --------------------------------------
// Always created even when AGIC owns the routing: it is ~free, and the cert
// is ready the day the platform rules take the gateway back.

resource uami 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: uamiName
  location: location
  tags: tags
}

resource kv 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: kvName
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
  }
}

// Same pattern as modules/security: the deploying identity needs a data-plane
// role or the certificate create fails on an RBAC-enabled vault.
// (allow ~1 min for AAD propagation before the first cert create succeeds)
resource deployerCertOfficer 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kv.id, deployer().objectId, 'kvcertsofficer')
  scope: kv
  properties: {
    principalId: deployer().objectId
    roleDefinitionId: kvCertificatesOfficerRoleDef
  }
}

resource cert 'Microsoft.KeyVault/vaults/certificates@2023-07-01' = {
  parent: kv
  name: 'appgw-tls'
  properties: {
    certificatePolicy: {
      issuer: {
        name: 'Self' // replace with CA/Unknown + uploaded cert in prod if required
      }
      keyProperties: {
        exportable: true
        keySize: 2048
        keyType: 'RSA'
        reuseKey: true
      }
      secretProperties: {
        contentType: 'application/x-pkcs12'
      }
      x509CertificateProperties: {
        subject: 'CN=${hostname}'
        keyUsage: ['digitalSignature', 'keyEncipherment']
        validityInMonths: 12
      }
      lifetimeActions: [
        {
          trigger: {
            lifetimePercentage: 80
          }
          action: {
            actionType: 'AutoRenew'
          }
        }
      ]
    }
  }
  dependsOn: [
    deployerCertOfficer
  ]
}

// App Gateway reads the cert secret at gateway-create time — this role must
// exist BEFORE the gateway resource (explicit dependsOn below).
resource uamiKvSecretsUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  // guid seed must be deployment-start-computable (BCP120) — uamiName, not
  // the (deploy-time) principalId; role assignment names only need uniqueness
  // per scope.
  name: guid(kv.id, uamiName, 'kvsecretsuser')
  scope: kv
  properties: {
    principalId: uami.properties.principalId
    roleDefinitionId: kvSecretsUserRoleDef
    principalType: 'ServicePrincipal'
  }
}

// --- The gateway ---------------------------------------------------------------

resource gw 'Microsoft.Network/applicationGateways@2024-05-01' = {
  name: gwName
  location: location
  tags: tags
  zones: ['1', '2', '3']
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${uami.id}': {}
    }
  }
  properties: {
    sku: {
      name: 'WAF_v2'
      tier: 'WAF_v2'
      capacity: capacity
    }
    enableHttp2: true

    // Inline WAF policy (OWASP CRS, Prevention mode) — no separate policy cost
    webApplicationFirewallConfiguration: {
      enabled: true
      firewallMode: 'Prevention'
      ruleSetType: 'OWASP'
      ruleSetVersion: '3.2'
      requestBodyCheck: true
      maxRequestBodySizeInKb: 128
      fileUploadLimitInMb: 100
    }

    // App GW platform egress rides the firewall's azure-platform rule
    // (*.azure.com, *.blob.core.windows.net, *.vault.azure.net,
    // login.microsoftonline.com — docs/02 §5)
    gatewayIPConfigurations: [
      {
        name: 'default'
        properties: {
          subnet: {
            id: subnetId
          }
        }
      }
    ]

    frontendIPConfigurations: [
      {
        name: 'public'
        properties: {
          publicIPAddress: {
            id: pip.id
          }
        }
      }
    ]

    frontendPorts: manageRouting ? [
      {
        name: 'http'
        properties: {
          port: 80
        }
      }
      {
        name: 'https'
        properties: {
          port: 443
        }
      }
    ] : []

    sslCertificates: manageRouting ? [
      {
        name: 'tls'
        properties: {
          keyVaultSecretId: cert.properties.secretId
        }
      }
    ] : []

    probes: manageRouting ? [
      {
        name: 'health'
        properties: {
          protocol: 'Http'
          host: hostname
          path: '/healthz'
          interval: 30
          timeout: 30
          unhealthyThreshold: 3 // no healthyThreshold in this API version
        }
      }
    ] : []

    backendAddressPools: manageRouting ? [
      {
        name: 'default'
        properties: {
          backendAddresses: backendPoolAddresses
        }
      }
    ] : []

    backendHttpSettingsCollection: manageRouting ? [
      {
        name: 'default'
        properties: {
          port: backendPort
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
          requestTimeout: 30
          probe: {
            id: '${gwId}/probes/health'
          }
        }
      }
    ] : []

    httpListeners: manageRouting ? [
      {
        name: 'http'
        properties: {
          frontendIPConfiguration: {
            id: '${gwId}/frontendIPConfigurations/public'
          }
          frontendPort: {
            id: '${gwId}/frontendPorts/http'
          }
          protocol: 'Http'
        }
      }
      {
        name: 'https'
        properties: {
          frontendIPConfiguration: {
            id: '${gwId}/frontendIPConfigurations/public'
          }
          frontendPort: {
            id: '${gwId}/frontendPorts/https'
          }
          protocol: 'Https'
          hostName: hostname
          requireServerNameIndication: true
          sslCertificate: {
            id: '${gwId}/sslCertificates/tls'
          }
        }
      }
    ] : []

    redirectConfigurations: manageRouting ? [
      {
        name: 'to-https'
        properties: {
          redirectType: 'Permanent'
          targetUrl: 'https://${hostname}'
          includePath: true
          includeQueryString: true
        }
      }
    ] : []

    requestRoutingRules: manageRouting ? [
      {
        name: 'redirect-http'
        properties: {
          ruleType: 'Basic'
          httpListener: {
            id: '${gwId}/httpListeners/http'
          }
          redirectConfiguration: {
            id: '${gwId}/redirectConfigurations/to-https'
          }
          priority: 10
        }
      }
      {
        name: 'to-backend'
        properties: {
          ruleType: 'Basic'
          httpListener: {
            id: '${gwId}/httpListeners/https'
          }
          backendAddressPool: {
            id: '${gwId}/backendAddressPools/default'
          }
          backendHttpSettings: {
            id: '${gwId}/backendHttpSettingsCollection/default'
          }
          priority: 20
        }
      }
    ] : []
  }
  dependsOn: [
    uamiKvSecretsUser
  ]
}

// --- Outputs -------------------------------------------------------------------

output id string = gw.id
output name string = gw.name
output publicIp string = pip.properties.ipAddress
output publicIpId string = pip.id
output hostname string = hostname
