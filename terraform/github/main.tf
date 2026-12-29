# Playground repo for learning Terraform, safe to destroy.

resource "github_repository" "playground" {
  name        = "tf-playground"
  description = "My terraform playground"
  visibility  = "private"
  auto_init   = true
}

# The repo that holds this code. Made by hand, imported, now built from the module.
module "infra" {
  source      = "./modules/protected-repo"
  name        = "infra"
  description = "Infrastructure and GitOps for my home lab: Terraform, Ansible, k3s, Argo CD"

  required_checks = [
    "ansible",
    "terraform (terraform/github)",
    "terraform (terraform/vms)",
  ]
}

# Same repo and ruleset, new address inside the module. Renames state only.
moved {
  from = github_repository.infra
  to   = module.infra.github_repository.this
}

moved {
  from = github_repository_ruleset.infra_main
  to   = module.infra.github_repository_ruleset.main
}

module "gitops" {
  source      = "./modules/protected-repo"
  name        = "gitops"
  description = "What runs in my k3s cluster: Argo CD apps, manifests and Helm values"
  auto_init   = true
}

module "slm_text2sql" {
  source      = "./modules/protected-repo"
  name        = "slm-text2sql"
  description = "Fine-tuning a small language model for text-to-SQL"
}
