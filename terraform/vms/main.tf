resource "multipass_instance" "server" {
  name                = "k3s-server"
  image               = "24.04"
  cpus                = 2
  memory              = "2G"
  disk                = "10G"
  cloud_init_file     = "${path.module}/cloud-init.yml"
  wait_for_cloud_init = true
}

resource "multipass_instance" "worker" {
  count               = 2
  name                = "k3s-worker-${count.index + 1}"
  image               = "24.04"
  cpus                = 1
  memory              = "1G"
  disk                = "10G"
  cloud_init_file     = "${path.module}/cloud-init.yml"
  wait_for_cloud_init = true
}

output "server_ip"  { value = multipass_instance.server.ipv4[0] }
output "worker_ips" { value = multipass_instance.worker[*].ipv4[0] }