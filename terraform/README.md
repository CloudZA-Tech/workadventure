# Terraform — WorkAdventure office self-host (Phase 2, AWS)

Infrastructure-as-code for the **Phase 2** AWS deployment described in
[`../docs/OFFICE_DEPLOYMENT.md`](../docs/OFFICE_DEPLOYMENT.md): a **single small
EC2 VM** running the production Docker Compose stack
([`contrib/docker/docker-compose.prod.yaml`](../contrib/docker/docker-compose.prod.yaml)),
sized for **< 25 concurrent users**, with **Google Workspace SSO** and TLS via
Let's Encrypt.

> Do Phase 1 (local run, see the deployment doc) first. This is the follow-on.

## What this creates

| Resource | Notes |
|---|---|
| `aws_instance` | Ubuntu 24.04 LTS, `t3.medium` by default. `cloud-init` installs Docker and brings up the pinned WA prod stack. |
| `aws_security_group` (+ rules) | 80/443 world-open; 22 admin-only; Coturn 3478/5349 + UDP relay range (toggle); Room API 50051 (opt-in). |
| `aws_eip` | Stable public IP to point DNS at. |
| `aws_route53_record` | Optional A record (only if `route53_zone_id` is set). |

Networking uses your account's **default VPC/subnet** to keep the module small
and applyable. Swap the `data "aws_vpc"/"aws_subnets"` sources in `main.tf` for a
dedicated VPC if your policy requires isolation.

## Files

- `versions.tf` — provider/version pins (Terraform ≥ 1.5, AWS provider ~> 5.40).
- `variables.tf` — all inputs, documented inline.
- `main.tf` — VPC/AMI data sources, security group, instance, EIP, optional DNS.
- `outputs.tf` — public IP, app URL, **`oidc_redirect_uri`** (register this in Google), SSH command.
- `templates/user_data.sh.tftpl` — cloud-init: Docker + pinned compose + `.env` + `docker compose up`.
- `terraform.tfvars.example` — copy to `terraform.tfvars` and fill in.

## Usage

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars — set domain, acme_email, secret_key,
# map_storage_auth_password, key_name, ssh_admin_cidrs (and OIDC vars when ready)

terraform init
terraform plan
terraform apply
```

Then:

1. **DNS** — if you didn't set `route53_zone_id`, create an A record pointing
   `domain` → the `public_ip` output. TLS won't issue until DNS resolves.
2. **Wait** a few minutes for cloud-init to install Docker and pull images, and
   for Traefik to obtain the Let's Encrypt cert. Watch progress over SSH:
   ```bash
   ssh ubuntu@<public_ip>
   sudo cat /var/log/cloud-init-output.log        # bootstrap log
   cd /opt/workadventure && sudo docker compose ps # all containers running?
   sudo docker compose logs -f
   ```
3. **Open** `https://<domain>/` — you should land in the map.

## Google Workspace SSO

1. In Google Cloud Console create a **Web application** OAuth client in a project
   owned by your Workspace org; set the **OAuth consent screen to "Internal"**
   (this is what restricts logins to your domain — WA does not filter by domain
   itself).
2. Set the **Authorized redirect URI** to exactly the value of:
   ```bash
   terraform output oidc_redirect_uri     # https://<domain>/openid-callback
   ```
   The cloud-init script fixes the upstream trailing-slash bug so this URI is
   clean (no double slash). See `templates/user_data.sh.tftpl` step 3 and the
   deployment doc §2.1c.
3. Put the client ID/secret in `terraform.tfvars`, set `disable_anonymous = true`,
   and `terraform apply`. Because `user_data_replace_on_change = true`, changing
   app config **replaces the instance** and re-bootstraps it (the map-storage and
   redis data live on the root volume, so back up maps first — see the deploy
   doc §5 — or move `map-storage-data` to a separate persistent EBS volume before
   relying on replace-in-place upgrades).

## Coturn (WebRTC relay)

The security group opens the Coturn ports (`enable_coturn_ports = true` by
default) and the app is configured with `TURN_SERVER=turn:<domain>:3478,...` when
you set `turn_static_auth_secret`. **This module does not run Coturn itself** —
deploy a Coturn container alongside the stack (same VM is fine for < 25 users)
using the **same** static secret and the UDP relay range
(`coturn_udp_relay_min`..`coturn_udp_relay_max`). Rationale and a config sketch
are in the deployment doc §4.

## Scope / limitations (honest about what's real vs. skeleton)

- **Applyable as-is** for the core WorkAdventure stack: instance, firewall, EIP,
  DNS, and an automated Docker Compose bring-up from pinned upstream images.
- **Not included (deliberate):** the Coturn container itself, LiveKit (only needed
  for bubbles > 4 users), and Synapse/Matrix chat. These are documented as
  follow-ons in the deployment doc; wiring them is a config/compose addition, not
  a Terraform change beyond the firewall rules already provided.
- **Single VM, no HA.** Appropriate for an internal office tool at this scale.
  Data durability relies on backups (deploy doc §5).
- Not validated with a live `terraform apply` in this environment (no AWS
  credentials here). It passes `terraform init`/`validate`/`fmt` and is written
  against real upstream file paths and the AWS provider schema. Run
  `terraform plan` against your account before applying.
