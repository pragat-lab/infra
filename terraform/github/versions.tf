# What this folder needs before it can run:
# a recent Terraform and the GitHub provider.

terraform {
  # Tested on 1.17. Older versions are refused; 2.0 may break things,
  # so it is refused until tested.
  required_version = ">= 1.17, < 2.0"

  required_providers {
    github = {
      # Where the provider is downloaded from (its publisher on the
      # Terraform Registry). Not our org.
      source = "integrations/github"

      # Any 6.x. A new major version can have breaking changes.
      # The exact version used is pinned in .terraform.lock.hcl.
      version = "~> 6.0"
    }
  }
}

provider "github" {
  # The GitHub org this folder manages.
  owner = "pragat-lab"

  # Log in as our GitHub App, not as a person. Empty on purpose:
  # the provider reads GITHUB_APP_ID, GITHUB_APP_INSTALLATION_ID and
  # GITHUB_APP_PEM_FILE from the environment. No secret is in this file.
  app_auth {}
}