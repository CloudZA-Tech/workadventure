# -----------------------------------------------------------------------------
# Core / networking
# -----------------------------------------------------------------------------

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "eu-west-1"
}

variable "name_prefix" {
  description = "Prefix applied to the names/tags of all created resources."
  type        = string
  default     = "workadventure-office"
}

variable "instance_type" {
  description = <<-EOT
    EC2 instance type. Default t3.medium (2 vCPU / 4 GB) is sized for < 25 users
    with the full compose stack plus a co-located Coturn. t3.small (2 GB) is a
    tolerable minimum. See docs/OFFICE_DEPLOYMENT.md section 3 (Sizing).
  EOT
  type        = string
  default     = "t3.medium"
}

variable "root_volume_size_gb" {
  description = "Root EBS volume size in GB. 20-30 GB is plenty (OS + images + volumes)."
  type        = number
  default     = 30
}

variable "key_name" {
  description = <<-EOT
    Name of an EXISTING EC2 key pair for SSH access. Create one first
    (aws ec2 create-key-pair / console) and pass its name here. Leave null to
    launch without SSH access (not recommended for first setup).
  EOT
  type        = string
  default     = null
}

variable "ami_id" {
  description = "Override the AMI. Leave null to use the latest Ubuntu 24.04 LTS (amd64) for the region."
  type        = string
  default     = null
}

# -----------------------------------------------------------------------------
# Firewall / access
# -----------------------------------------------------------------------------

variable "ssh_admin_cidrs" {
  description = "CIDR blocks allowed to reach SSH (22). RESTRICT THIS to the office / admin IPs. Empty list = SSH closed."
  type        = list(string)
  default     = []
}

variable "enable_coturn_ports" {
  description = "Open the Coturn TURN/STUN ports (3478, 5349, and the UDP relay range). Set true when running a co-located Coturn."
  type        = bool
  default     = true
}

variable "coturn_udp_relay_min" {
  description = "Lower bound of the Coturn UDP media-relay port range (must match Coturn --min-port)."
  type        = number
  default     = 49160
}

variable "coturn_udp_relay_max" {
  description = "Upper bound of the Coturn UDP media-relay port range (must match Coturn --max-port)."
  type        = number
  default     = 49200
}

variable "enable_room_api" {
  description = "Open the Room API gRPC port (50051). Leave false unless you use the Room API."
  type        = bool
  default     = false
}

variable "room_api_cidrs" {
  description = "CIDR blocks allowed to reach the Room API (50051) when enable_room_api = true."
  type        = list(string)
  default     = []
}

# -----------------------------------------------------------------------------
# DNS (optional Route 53)
# -----------------------------------------------------------------------------

variable "domain" {
  description = "Public FQDN for the instance, e.g. work.ourcompany.com. Must resolve to the instance IP for Let's Encrypt to issue a cert. Required."
  type        = string
}

variable "route53_zone_id" {
  description = "Route 53 hosted-zone ID. If set, an A record for `domain` -> the Elastic IP is created. Leave null to manage DNS yourself."
  type        = string
  default     = null
}

# -----------------------------------------------------------------------------
# WorkAdventure application configuration (rendered into /opt/workadventure/.env)
# -----------------------------------------------------------------------------

variable "wa_version" {
  description = "WorkAdventure release tag to deploy (e.g. v1.31.0). Do NOT use 'master' in production. Must match a real tag: https://github.com/workadventure/workadventure/releases"
  type        = string
  default     = "v1.31.0"
}

variable "acme_email" {
  description = "Email used by Let's Encrypt for renewal warnings. Required."
  type        = string
}

variable "secret_key" {
  description = "Random secret used to sign JWTs and encrypt cookies. Generate with `openssl rand -hex 32`. Treat as sensitive."
  type        = string
  sensitive   = true
}

variable "start_room_url" {
  description = "The default room/map URL users land on."
  type        = string
  default     = "/_/global/workadventure.github.io/map-starter-kit/office.tmj"
}

variable "map_storage_auth_user" {
  description = "Basic-auth username for the map-storage / map editor."
  type        = string
  default     = "admin"
}

variable "map_storage_auth_password" {
  description = "Basic-auth password for map-storage. Generate a strong one. Treat as sensitive."
  type        = string
  sensitive   = true
}

# --- Google Workspace OIDC (optional; leave client id empty to allow anonymous) ---

variable "oidc_client_id" {
  description = "Google OAuth client ID (…apps.googleusercontent.com). Empty = SSO disabled, anonymous access."
  type        = string
  default     = ""
}

variable "oidc_client_secret" {
  description = "Google OAuth client secret. Treat as sensitive."
  type        = string
  default     = ""
  sensitive   = true
}

variable "disable_anonymous" {
  description = "If true, require SSO (no guest access). Only set true once OIDC is verified working."
  type        = bool
  default     = false
}

variable "oidc_username_claim" {
  description = "OIDC claim to use as the username. Google has no 'username' claim; use 'name' or 'email'."
  type        = string
  default     = "name"
}

variable "map_editor_allowed_users" {
  description = "Comma-separated emails allowed to edit maps (used when SSO is on). Empty + allow_all=false locks editing to admin/editor tags."
  type        = string
  default     = ""
}

variable "map_editor_allow_all_users" {
  description = "Allow every authenticated user to edit maps. Set false to restrict to map_editor_allowed_users."
  type        = bool
  default     = false
}

# --- Coturn (TURN) credentials passed to the app ---

variable "turn_static_auth_secret" {
  description = "Shared static secret for the co-located Coturn (recommended over user/pass). Generate with `openssl rand -hex 32`. Empty = TURN disabled. Sensitive."
  type        = string
  default     = ""
  sensitive   = true
}

variable "stun_server" {
  description = "STUN server URL. Google's public STUN is fine."
  type        = string
  default     = "stun:stun.l.google.com:19302"
}

variable "max_per_group" {
  description = "Max users per bubble. Keep at 4 (peer-to-peer mesh) unless a LiveKit server is configured."
  type        = number
  default     = 4
}
