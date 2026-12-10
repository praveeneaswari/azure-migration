# ---------------------------------------------------------------------------
# apim module — Azure API Management, the AWS API Gateway equivalent
# (docs/10). Ships: gateway + API (sample-app operations), usage plan
# (product/subscription key), throttling policy, named-value backend
# rewrite, developer portal, App Insights + GatewayLogs diagnostics.
#
# SKU choice drives cost + backend reachability (docs/10 §4):
#   Consumption -> $0 idle (pay per call); shared egress, no SLA
#   Developer   -> $/hr, no SLA; exclusive static IPs
#   Standard    -> $/hr + 99.9% SLA; exclusive static IPs (prod default)
# ---------------------------------------------------------------------------

variable "name_prefix" { type = string }
variable "location" { type = string }
variable "rg_name" { type = string }
variable "tags" { type = map(string) }

variable "sku" {
  type    = string
  default = "Consumption"
  validation {
    condition     = contains(["Consumption", "Developer", "Basic", "Standard", "Premium"], var.sku)
    error_message = "sku must be Consumption, Developer, Basic, Standard or Premium."
  }
}

variable "capacity" {
  type        = number
  default     = 1
  description = "Units (forced to 0 for Consumption)."
}

variable "backend_url" {
  type        = string
  default     = ""
  description = "Backend base URL (App Service FQDN). Empty = API/policy skipped (appservice disabled)."
}

variable "publisher_name" {
  type    = string
  default = "Platform Team"
}
variable "publisher_email" {
  type    = string
  default = "platform@northwind.example"
}

variable "app_insights_instrumentation_key" { type = string }
variable "log_analytics_id" { type = string }

data "azurerm_client_config" "current" {}

locals {
  capacity = var.sku == "Consumption" ? 0 : var.capacity
  api_on   = var.backend_url != ""

  # API-level policy — static XML; the backend host travels as the named
  # value {{sample-backend}} (the APIM answer to an API Gateway stage
  # variable, and it keeps this file interpolation-free).
  policy_xml = <<-POLICY
    <policies>
      <inbound>
        <base />
        <!-- AWS usage-plan throttle: 100 calls/min per subscription key -->
        <rate-limit calls="100" renewal-period="60" />
        <cors allow-credentials="false">
          <allowed-origins><origin>*</origin></allowed-origins>
          <allowed-methods><method>GET</method><method>POST</method></allowed-methods>
          <allowed-headers><header>*</header></allowed-headers>
        </cors>
        <set-backend-service base-url="{{sample-backend}}" />
        <!-- JWT auth (Entra ID) — enable when the app registration exists,
             see docs/10 §5:
        <validate-jwt header-name="Authorization" require-scheme="Bearer"
                      require-expiration-time="true" failed-validation-httpcode="401">
          <openid-config url="https://login.microsoftonline.com/common/v2.0/.well-known/openid-configuration" />
        </validate-jwt>
        -->
      </inbound>
      <backend><base /></backend>
      <outbound>
        <base />
        <set-header name="X-Content-Type-Options" exists-action="override">
          <value>nosniff</value>
        </set-header>
      </outbound>
      <on-error><base /></on-error>
    </policies>
  POLICY
}

# --- Gateway (the "api.xxx.execute-api" equivalent) -------------------------

resource "azurerm_api_management" "main" {
  # globally unique: name prefix + subscription slice (same trick as ACR)
  name                = "apim-${var.name_prefix}-${substr(data.azurerm_client_config.current.subscription_id, 0, 6)}"
  location            = var.location
  resource_group_name = var.rg_name
  publisher_name      = var.publisher_name
  publisher_email     = var.publisher_email
  sku_name            = "${var.sku}_${local.capacity}"
  tags                = var.tags
}

# --- Named value = backend base URL ({{sample-backend}} in policies) --------

resource "azurerm_api_management_named_value" "backend" {
  count               = local.api_on ? 1 : 0
  name                = "sample-backend"
  resource_group_name = var.rg_name
  api_management_name = azurerm_api_management.main.name
  display_name        = "sample-backend"
  value               = var.backend_url
}

# --- API + operations (sample-app routes) ----------------------------------

resource "azurerm_api_management_api" "sample" {
  count                 = local.api_on ? 1 : 0
  name                  = "sample-api"
  resource_group_name   = var.rg_name
  api_management_name   = azurerm_api_management.main.name
  revision              = "1"
  display_name          = "Sample App API"
  path                  = "api"
  protocols             = ["https"]
  subscription_required = true # usage plan: key required (AWS usage-plan parity)
  description           = "sample-app business endpoints fronted by APIM (docs/10)"
}

resource "azurerm_api_management_api_operation" "list_items" {
  count               = local.api_on ? 1 : 0
  operation_id        = "list-items"
  api_name            = azurerm_api_management_api.sample[0].name
  resource_group_name = var.rg_name
  api_management_name = azurerm_api_management.main.name
  display_name        = "List items"
  method              = "GET"
  url_template        = "/v1/items"
  description         = "GET /api/v1/items?limit=10"
}

resource "azurerm_api_management_api_operation" "get_item" {
  count               = local.api_on ? 1 : 0
  operation_id        = "get-item"
  api_name            = azurerm_api_management_api.sample[0].name
  resource_group_name = var.rg_name
  api_management_name = azurerm_api_management.main.name
  display_name        = "Get item"
  method              = "GET"
  url_template        = "/v1/items/{itemId}"
  description         = "GET /api/v1/items/{itemId}"

  template_parameter {
    name        = "itemId"
    required    = true
    type        = "string"
    description = "Item ID"
  }
}

# --- Usage plan (product + subscription key) --------------------------------

resource "azurerm_api_management_product" "starter" {
  product_id            = "starter"
  display_name          = "Starter"
  description           = "100 calls/min, subscription key required (docs/10)"
  resource_group_name   = var.rg_name
  api_management_name   = azurerm_api_management.main.name
  subscription_required = true
  approval_required     = false
  published             = true
}

resource "azurerm_api_management_product_api" "sample" {
  count               = local.api_on ? 1 : 0
  product_id          = azurerm_api_management_product.starter.product_id
  api_name            = azurerm_api_management_api.sample[0].name
  resource_group_name = var.rg_name
  api_management_name = azurerm_api_management.main.name
}

resource "azurerm_api_management_api_policy" "sample" {
  count               = local.api_on ? 1 : 0
  api_name            = azurerm_api_management_api.sample[0].name
  resource_group_name = var.rg_name
  api_management_name = azurerm_api_management.main.name
  xml_content         = local.policy_xml
}

# --- Observability (parity with every other module: LA + App Insights) ------

resource "azurerm_api_management_logger" "appinsights" {
  name                = "appinsights"
  resource_group_name = var.rg_name
  api_management_name = azurerm_api_management.main.name

  application_insights {
    instrumentation_key = var.app_insights_instrumentation_key
  }
}

resource "azurerm_api_management_api_diagnostic" "sample" {
  count                     = local.api_on ? 1 : 0
  identifier                = "applicationinsights"
  api_name                  = azurerm_api_management_api.sample[0].name
  resource_group_name       = var.rg_name
  api_management_name       = azurerm_api_management.main.name
  api_management_logger_id  = azurerm_api_management_logger.appinsights.id
  sampling_percentage       = 100.0
  always_log_errors         = true
  http_correlation_protocol = "W3C"
  log_client_ip             = true
}

resource "azurerm_monitor_diagnostic_setting" "apim" {
  name                       = "diag-${var.name_prefix}-apim"
  target_resource_id         = azurerm_api_management.main.id
  log_analytics_workspace_id = var.log_analytics_id

  enabled_log {
    category = "GatewayLogs"
  }
}

# --- Outputs -----------------------------------------------------------------

output "name" {
  value = azurerm_api_management.main.name
}

output "gateway_url" {
  value = azurerm_api_management.main.gateway_url
}

output "portal_url" {
  value = azurerm_api_management.main.portal_url
}

# Exclusive egress IPs (Developer/Basic/Standard/Premium). Consumption runs on
# shared infrastructure and may report nothing — apps use them to allow-list
# APIM as a backend caller (root passes them into the appservice module).
output "public_ip_addresses" {
  value = try(azurerm_api_management.main.public_ip_addresses, [])
}

output "api_url" {
  value = local.api_on ? "${azurerm_api_management.main.gateway_url}/api/v1/items" : ""
}
