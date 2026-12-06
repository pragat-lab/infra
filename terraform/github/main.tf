# Playground repo for learning Terraform, safe to destroy.

resource "github_repository" "playground" {
  name        = "tf-playground"
  description = "My terraform playground"
  visibility  = "private"
  auto_init   = true
}