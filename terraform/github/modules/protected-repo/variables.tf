variable "name" {
  description = "Repository name."
  type        = string
}

variable "description" {
  description = "Repository description shown on GitHub."
  type        = string
}

variable "visibility" {
  description = "Repository visibility: public or private"
  type        = string
  default     = "public"
}

variable "auto_init" {
  description = "Create the repo with a first commit, so main exists. Only used when creating."
  type        = bool
  default     = false
}

variable "required_checks" {
  description = "CI job names that must pass before merging to main. Empty = no check rule (a repo without CI yet)."
  type        = list(string)
  default     = []
}
