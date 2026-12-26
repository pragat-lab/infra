# A repo that can't be deleted, with main protected by a ruleset.

resource "github_repository" "this" {
  name        = var.name
  description = var.description
  visibility  = var.visibility
  auto_init   = var.auto_init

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

  # Terraform must never delete these repos.
  lifecycle {
    prevent_destroy = true
  }
}

# main changes only through a PR (with green CI, if the repo has CI).
resource "github_repository_ruleset" "main" {
  name        = "protect-main"
  repository  = github_repository.this.name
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

    # Only when the repo has CI jobs to require.
    dynamic "required_status_checks" {
      for_each = length(var.required_checks) > 0 ? [1] : []
      content {
        strict_required_status_checks_policy = true

        dynamic "required_check" {
          for_each = var.required_checks
          content {
            context        = required_check.value
            integration_id = 15368
          }
        }
      }
    }
  }
}
