# -----------------------------------------------------------------------------
# WorkAdventure office self-host — single small EC2 VM running the production
# docker-compose stack (contrib/docker/docker-compose.prod.yaml), sized for
# < 25 concurrent users. See docs/OFFICE_DEPLOYMENT.md.
#
# This uses the account's DEFAULT VPC/subnet to stay simple and applyable in
# most accounts. If you need an isolated VPC, replace the data sources below
# with an aws_vpc/aws_subnet/aws_internet_gateway/aws_route_table set.
# -----------------------------------------------------------------------------

locals {
  tags = {
    Project   = var.name_prefix
    ManagedBy = "terraform"
    App       = "workadventure"
  }
}

# --- Network: use the default VPC + one default subnet -----------------------

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# --- AMI: latest Ubuntu 24.04 LTS (Canonical) unless overridden --------------

data "aws_ami" "ubuntu" {
  count       = var.ami_id == null ? 1 : 0
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  ami_id = var.ami_id != null ? var.ami_id : data.aws_ami.ubuntu[0].id
}

# --- Security group ----------------------------------------------------------

resource "aws_security_group" "wa" {
  name_prefix = "${var.name_prefix}-"
  description = "WorkAdventure office self-host"
  vpc_id      = data.aws_vpc.default.id
  tags        = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

# HTTP (80): Let's Encrypt HTTP-01 challenge + redirect to HTTPS. World-open.
resource "aws_security_group_rule" "http" {
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "HTTP (ACME challenge + redirect)"
}

# HTTPS (443): app + WebSocket. World-open.
resource "aws_security_group_rule" "https" {
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "HTTPS (app + websocket)"
}

# SSH (22): admin only. No rule created if ssh_admin_cidrs is empty.
resource "aws_security_group_rule" "ssh" {
  count             = length(var.ssh_admin_cidrs) > 0 ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_blocks       = var.ssh_admin_cidrs
  description       = "SSH (admin)"
}

# Coturn TURN/STUN control ports (3478, 5349) tcp+udp.
resource "aws_security_group_rule" "coturn_3478_tcp" {
  count             = var.enable_coturn_ports ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 3478
  to_port           = 3478
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "Coturn TURN/STUN (tcp)"
}

resource "aws_security_group_rule" "coturn_3478_udp" {
  count             = var.enable_coturn_ports ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "udp"
  from_port         = 3478
  to_port           = 3478
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "Coturn TURN/STUN (udp)"
}

resource "aws_security_group_rule" "coturn_5349_tcp" {
  count             = var.enable_coturn_ports ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 5349
  to_port           = 5349
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "Coturn TURNS (tcp/tls)"
}

resource "aws_security_group_rule" "coturn_5349_udp" {
  count             = var.enable_coturn_ports ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "udp"
  from_port         = 5349
  to_port           = 5349
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "Coturn TURNS (udp)"
}

# Coturn UDP media relay range (narrow; must match Coturn --min-port/--max-port).
resource "aws_security_group_rule" "coturn_relay_udp" {
  count             = var.enable_coturn_ports ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "udp"
  from_port         = var.coturn_udp_relay_min
  to_port           = var.coturn_udp_relay_max
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "Coturn UDP media relay range"
}

# Room API gRPC (50051): opt-in and CIDR-restricted.
resource "aws_security_group_rule" "room_api" {
  count             = var.enable_room_api && length(var.room_api_cidrs) > 0 ? 1 : 0
  security_group_id = aws_security_group.wa.id
  type              = "ingress"
  protocol          = "tcp"
  from_port         = 50051
  to_port           = 50051
  cidr_blocks       = var.room_api_cidrs
  description       = "Room API gRPC"
}

# Egress: allow all outbound (pull images, ACME, OIDC discovery, STUN).
resource "aws_security_group_rule" "egress" {
  security_group_id = aws_security_group.wa.id
  type              = "egress"
  protocol          = "-1"
  from_port         = 0
  to_port           = 0
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "All outbound"
}

# --- Instance ----------------------------------------------------------------

resource "aws_instance" "wa" {
  ami                    = local.ami_id
  instance_type          = var.instance_type
  key_name               = var.key_name
  subnet_id              = tolist(data.aws_subnets.default.ids)[0]
  vpc_security_group_ids = [aws_security_group.wa.id]

  root_block_device {
    volume_size = var.root_volume_size_gb
    volume_type = "gp3"
    encrypted   = true
  }

  # cloud-init: installs Docker, writes .env, brings up the prod compose stack.
  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", {
    wa_version                 = var.wa_version
    domain                     = var.domain
    acme_email                 = var.acme_email
    secret_key                 = var.secret_key
    start_room_url             = var.start_room_url
    map_storage_auth_user      = var.map_storage_auth_user
    map_storage_auth_password  = var.map_storage_auth_password
    disable_anonymous          = var.disable_anonymous
    oidc_client_id             = var.oidc_client_id
    oidc_client_secret         = var.oidc_client_secret
    oidc_username_claim        = var.oidc_username_claim
    map_editor_allowed_users   = var.map_editor_allowed_users
    map_editor_allow_all_users = var.map_editor_allow_all_users
    turn_static_auth_secret    = var.turn_static_auth_secret
    stun_server                = var.stun_server
    max_per_group              = var.max_per_group
  })

  # Re-provision if the app config changes.
  user_data_replace_on_change = true

  tags = merge(local.tags, { Name = var.name_prefix })
}

# --- Elastic IP (stable address to point DNS at) ----------------------------

resource "aws_eip" "wa" {
  instance = aws_instance.wa.id
  domain   = "vpc"
  tags     = merge(local.tags, { Name = var.name_prefix })
}

# --- Optional Route 53 A record ---------------------------------------------

resource "aws_route53_record" "wa" {
  count   = var.route53_zone_id != null ? 1 : 0
  zone_id = var.route53_zone_id
  name    = var.domain
  type    = "A"
  ttl     = 300
  records = [aws_eip.wa.public_ip]
}
