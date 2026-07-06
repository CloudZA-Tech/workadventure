output "public_ip" {
  description = "Elastic IP of the WorkAdventure instance. Point your DNS A record here (if not using Route 53)."
  value       = aws_eip.wa.public_ip
}

output "instance_id" {
  description = "EC2 instance ID."
  value       = aws_instance.wa.id
}

output "app_url" {
  description = "URL of the WorkAdventure instance (valid once DNS resolves and Let's Encrypt has issued a cert)."
  value       = "https://${var.domain}/"
}

output "oidc_redirect_uri" {
  description = "Register EXACTLY this as the Authorized redirect URI in the Google OAuth client."
  value       = "https://${var.domain}/openid-callback"
}

output "map_storage_url" {
  description = "Map editor / map-storage URL (Basic auth)."
  value       = "https://${var.domain}/map-storage/"
}

output "ssh_command" {
  description = "SSH into the instance (requires key_name set and your IP in ssh_admin_cidrs)."
  value       = var.key_name != null ? "ssh ubuntu@${aws_eip.wa.public_ip}" : "SSH disabled (no key_name set)"
}

output "dns_setup_note" {
  description = "Reminder about DNS."
  value       = var.route53_zone_id != null ? "Route 53 A record for ${var.domain} created automatically." : "Create a DNS A record: ${var.domain} -> ${aws_eip.wa.public_ip}, then wait for Let's Encrypt."
}
