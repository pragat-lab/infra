# Playground repo for learning Terraform, safe to destroy.

resource "github_repository" "playground" {
  name        = "tf-playground"
  description = "My terraform playground"
  visibility  = "private"
  auto_init   = true
}

# The infra repo was made by hand before Terraform. This adopts it
# (no recreate). Can be removed after the first apply.
import {
  to = github_repository.infra
  id = "infra"
}

# The repo that holds this code. Made by hand, adopted by the import block above.
resource "github_repository" "infra" {
  name        = "infra"
  description = "Infrastructure and GitOps for my home lab: Terraform, Ansible, k3s, Argo CD"
  visibility  = "public"

  has_issues   = true
  has_projects = true
  has_wiki     = true

  # Block pushes that contain secrets (keys, tokens).
  security_and_analysis {
    secret_scanning {
      status = "enabled"
    }
    secret_scanning_push_protection {
      status = "enabled"
    }
  }

  # Terraform must never delete the repo that holds its own code.
  lifecycle {
    prevent_destroy = true
  }
}
