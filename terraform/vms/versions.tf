terraform {
  required_version = ">= 1.6"

  required_providers {
    multipass = {
      source  = "todoroff/multipass"
      version = "~> 2.3"
    }
  }
}

provider "multipass" {}