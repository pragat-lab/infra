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

# Rules for main on the infra repo: changes only through a PR with green CI.
resource "github_repository_ruleset" "infra_main" {
  name        = "protect-main"
  repository  = github_repository.infra.name
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  rules {
    deletion                = true
    non_fast_forward        = true
    required_linear_history = true

    pull_request {
      required_approving_review_count = 0
    }

    required_status_checks {
      strict_required_status_checks_policy = true

      required_check {
        context        = "ansible"
        integration_id = 15368
      }
      required_check {
        context        = "terraform (terraform/github)"
        integration_id = 15368
      }
      required_check {
        context        = "terraform (terraform/vms)"
        integration_id = 15368
      }
    }
  }
}
