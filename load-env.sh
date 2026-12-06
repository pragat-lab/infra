# Loads Terraform credentials into THIS terminal. Run with: source load-env.sh
# No secrets here: the IDs come from .env (gitignored), the keys from Keychain.
set -a; source .env; set +a
export GITHUB_APP_PEM_FILE="$(security find-generic-password -s pragat-lab-tf-key -w | base64 -d)"
export TF_TOKEN_app_terraform_io="$(security find-generic-password -s hcp-terraform-token -w)"
echo "Terraform credentials loaded"