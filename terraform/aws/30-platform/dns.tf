# =============================================================================
# Stage 4: the project's own DNS zone (D0.8, D1.8, D4.4).
#
#   ccp.roncohen.click is a child zone of roncohen.click. All of this
#   project's records live in it, so the parent zone is touched only once:
#   one NS record that hands "ccp." over to the child zone's name servers.
#   A rebuilt child zone gets new name servers, and this NS record follows
#   them automatically.
# =============================================================================

locals {
  stage4_tags = { stage = "4" } # overrides the provider's default stage tag
}

# The existing parent zone. Read only: Terraform never manages or changes it,
# apart from the single NS record below.
data "aws_route53_zone" "parent" {
  name         = var.parent_domain
  private_zone = false
}

resource "aws_route53_zone" "project" {
  name    = "${var.project_subdomain}.${var.parent_domain}"
  comment = "cross-cloud-project: app and failover records (D4.4)"
  tags    = local.stage4_tags
}

# The delegation: "for anything under ccp.roncohen.click, ask these servers".
resource "aws_route53_record" "delegation" {
  zone_id = data.aws_route53_zone.parent.zone_id
  name    = aws_route53_zone.project.name
  type    = "NS"
  ttl     = 300
  records = aws_route53_zone.project.name_servers
}
