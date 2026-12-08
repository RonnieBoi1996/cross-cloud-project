# =============================================================================
# Stage 4: AWS Load Balancer Controller (D4.2). It creates the Network Load
# Balancer in front of Envoy Gateway, and nothing else (the controller runs
# with ServiceTypeLoadBalancerOnly).
#
# The permissions are AWS's published policy for this exact version, unchanged:
#   https://github.com/kubernetes-sigs/aws-load-balancer-controller/blob/v3.7.1/docs/install/iam_policy.json
# Its write actions are limited to load balancers, target groups and security
# groups tagged elbv2.k8s.aws/cluster (i.e. ones the controller created).
# Upgrading the controller: replace the JSON file with the new version's.
# =============================================================================

resource "aws_iam_role" "load_balancer_controller" {
  name               = "ccp-aws-load-balancer-controller"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = local.stage4_tags
}

resource "aws_iam_role_policy" "load_balancer_controller" {
  name   = "aws-load-balancer-controller-v3.7.1"
  role   = aws_iam_role.load_balancer_controller.id
  policy = file("${path.module}/policies/aws-load-balancer-controller-v3.7.1.json")
}

resource "aws_eks_pod_identity_association" "load_balancer_controller" {
  cluster_name    = local.cluster_name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.load_balancer_controller.arn
  tags            = local.stage4_tags
}
