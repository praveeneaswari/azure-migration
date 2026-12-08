// ---------------------------------------------------------------------------
// dns.bicep — public DNS zone + records (docs/02 §6).
// The customer's recursive resolver ends up here: A record -> App Gateway
// static IP. Nothing else in the landing zone needs a public record (VMs,
// AKS nodes and PaaS have no public IPs — docs/02 §1).
// ---------------------------------------------------------------------------

targetScope = 'resourceGroup'

@description('Public zone apex, e.g. example.com — set per environment (docs/02 §6).')
param zoneName string

@description('A records: [{ name: "", ttl: 300, records: ["x.x.x.x"] }] — name "" = apex.')
param records array = []

resource zone 'Microsoft.Network/dnsZones@2018-05-01' = {
  name: zoneName
  location: 'global'
}

resource aRecords 'Microsoft.Network/dnsZones/A@2018-05-01' = [for r in records: {
  parent: zone
  name: r.name
  properties: {
    // PascalCase in the 2018-05-01 contract (learn.microsoft.com template ref)
    TTL: r.ttl
    ARecords: [for ip in r.records: {
      ipv4Address: ip
    }]
  }
}]

output zoneId string = zone.id
output zoneName string = zone.name
output nameServers array = zone.properties.nameServers
