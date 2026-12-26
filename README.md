# Inception of Things

Kubernetes lab for the 42 Inception-of-Things subject, version 4.1. The three mandatory parts and GitLab bonus run inside a Debian 13 evaluation VM. Run one part at a time.

## Evaluation VM

On an x86-64 Linux host with QEMU/KVM, libvirt, UEFI firmware (OVMF), Python 3, SSH and either genisoimage or xorriso installed:

```bash
bash environment/create-vm.sh
ssh -i environment/.state/id_ed25519 -p 2222 -o UserKnownHostsFile=environment/.state/known_hosts iot@127.0.0.1
# Create a key, add the printed line to GitHub (Settings > SSH and GPG keys), then clone.
# Without a key, clone https://github.com/mtellami/IOT.git instead (read-only).
ssh-keygen -t ed25519
cat ~/.ssh/id_ed25519.pub
git clone git@github.com:mtellami/IOT.git ~/IOT
cd ~/IOT
ls -l /dev/kvm
virsh -c qemu:///system list --all
vagrant --version
getent hosts vagrant.almalinux.org
```

The bootstrap uses Debian's official generic cloud image, verifies its SHA512 checksum, expands its sparse disk to 50 GB and boots with up to six virtual CPUs (never more than the host has by default), 4 GiB RAM and host CPU passthrough. Set `IOT_VM_CPUS` and `IOT_VM_RAM` (MiB) to override the size when creating the VM. The bonus needs more memory, for example `IOT_VM_RAM=14336`. The cloud-init configuration installs Vagrant, the libvirt plugin, Git, SSH and utilities. Use the generated SSH key, which is stored in the ignored environment state directory.

After cloud-init finishes, the script installs Docker, K3d, kubectl, the Argo CD CLI and `gh` using `p3/scripts/install-tools.sh`. It sets up the environment only and does not copy the project source, so clone the repository inside the VM. Run the script again to start a stopped VM or finish an interrupted setup. The tools are reinstalled only when their installer or versions change.

The VM boots Debian's cloud kernel by default, which includes the KVM, TUN and bridge modules that nested guests need. No reboot is required before starting them.

Run `./environment/verify.sh` inside the cloned project to check KVM access, Vagrant, libvirt, Docker, the Kubernetes tools, DNS and internet access. All remaining commands run inside the evaluation VM from `~/IOT`, except where indicated. If libvirt access fails, log out and back in after cloud-init finishes so the new groups take effect.

```mermaid
flowchart TD
 H[Physical host] -->|KVM| E[Debian 13 evaluation VM]
 E -->|Vagrant + libvirt| P1[Two AlmaLinux K3s VMs]
 E -->|Vagrant + libvirt| P2[One AlmaLinux K3s VM]
 E -->|Docker + K3d| P3[Argo CD + GitHub]
 E -->|Docker + K3d| B[Argo CD + local GitLab]
```

## Part 1 — K3s

```bash
cd ~/IOT/p1
vagrant up --provider=libvirt
vagrant ssh mtellamiS -c 'hostname; ip -4 -br a show eth1; kubectl get nodes -o wide; kubectl get pods -A'
vagrant ssh mtellamiSW -c 'hostname; ip -4 -br a show eth1; systemctl is-active k3s-agent'
```

Expect both nodes `Ready`, every pod `Running` and the agent `active`. Pods can need a minute after `vagrant up` returns.

Each machine is provisioned in two steps:

1. `scripts/prepare.sh` sets the static address on `eth1` and installs the netfilter kernel modules that K3s networking needs. Vagrant 2.3.8 does not apply static addresses on AlmaLinux 10, so the Vagrantfile uses `auto_config: false`. The machine then reboots into the updated kernel.
2. `scripts/server.sh` or `scripts/worker.sh` installs K3s in server or agent mode. The worker waits for the server first.

The server is 192.168.56.110 and the worker is 192.168.56.111. Vagrant manages SSH keys. Kubernetes node names are lowercase while the VM hostnames use the required capital suffixes. The two machines share a fixed lab token from the Vagrantfile. The box and K3s versions are pinned. Part 1 uses nftables for kube-proxy and disables Traefik.

The server has 2 CPUs and 1792 MiB because its API timed out with 1 CPU and 1024 MiB. The worker has 1 CPU and 1024 MiB. To change the sizes, edit the Vagrantfile, then run `vagrant destroy -f` and `vagrant up`.

Stop with `vagrant halt` before starting Part 2, which uses the same server address.

## Part 2 — Ingress

```bash
cd ~/IOT/p2
vagrant up --provider=libvirt
./scripts/verify.sh
curl -H 'Host: app1.com' http://192.168.56.110
curl -H 'Host: app2.com' http://192.168.56.110
curl http://192.168.56.110
curl -H 'Host: unknown.test' http://192.168.56.110
```

```mermaid
flowchart LR
 C[Client] --> I[Traefik]
 I -->|app1.com| A[App 1 service / 1 pod]
 I -->|app2.com| B[App 2 service / 3 pods]
 I -->|Other hosts| D[App 3 service / 1 pod]
```

Each deployment specifies its replica count. Services select matching pods and Traefik routes the HTTP Host header. The Nginx responses expose the pod identity in the `X-Pod-Hostname` header, which the verification script checks across all three App 2 replicas.

From the Debian VM, add `192.168.56.110 app1.com app2.com` to `/etc/hosts` for browser access. For a pod replacement demonstration:

```bash
vagrant ssh mtellamiS
kubectl get pods -l app=app2
kubectl delete pod "$(kubectl get pod -l app=app2 -o jsonpath='{.items[0].metadata.name}')"
kubectl rollout status deployment/app2
kubectl get pods -l app=app2
exit
./scripts/verify.sh
vagrant halt
```

## Part 3 — GitOps

`create-vm.sh` already installs Docker Engine 29.10.1 from its official apt repository, K3d 5.9.0, kubectl 1.36.8 and Argo CD 3.6.7. The K3s VMs and K3d use K3s 1.36.8+k3s1, and the Vagrant box is AlmaLinux 10.3.20261207.

```bash
cd ~/IOT
# Only on a VM not set up by create-vm.sh: ./p3/scripts/install-tools.sh, then reconnect.
docker info
gh auth login
./p3/scripts/init-github.sh
./p3/scripts/setup.sh
./p3/scripts/verify.sh v1
```

The public repository is [mtellami/mtellami-iot-gitops](https://github.com/mtellami/mtellami-iot-gitops). Its main branch is initialized with the supplied workload. The initializer preserves existing history on reruns.

```mermaid
flowchart LR
 D[Developer] -->|git push| G[GitHub main]
 G -->|30-second reconciliation| A[Argo CD / argocd]
 A -->|Deploy| K[Playground / dev]
 R[Docker Hub] -->|Image pull| K
 C[localhost:8888] --> K
```

Open Argo CD in a second VM terminal:

```bash
kubectl --context k3d-iot-p3 -n argocd port-forward svc/argocd-server 8080:443
```

Visit https://localhost:8080 with user `admin`. Retrieve the initial password with:

```bash
kubectl --context k3d-iot-p3 -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

From the physical host, use an SSH tunnel to view the services locally:

```bash
ssh -i environment/.state/id_ed25519 -p 2222 -o UserKnownHostsFile=environment/.state/known_hosts -N \
  -L 8080:localhost:8080 -L 8888:localhost:8888 -L 8081:localhost:8081 \
  iot@127.0.0.1
```

### Live defense

```bash
cd ~/IOT/p3/.state/gitops
git pull --ff-only
sed -i 's|wil42/playground:v1|wil42/playground:v2|' deployment.yaml
git add deployment.yaml
git commit -m 'Deploy playground v2'
gh auth setup-git
git push
cd ~/IOT
./p3/scripts/verify.sh v2
curl http://localhost:8888/
```

The verification waits for Argo CD to report Healthy and Synced, checks the deployment image and confirms the application's HTTP response. No manual sync is required. To show rollback:

```bash
cd ~/IOT/p3/.state/gitops
git revert --no-edit HEAD
git push
cd ~/IOT
./p3/scripts/verify.sh v1
```

Demonstrate self-healing by changing the live deployment to v2 while Git still declares v1:

```bash
kubectl --context k3d-iot-p3 -n dev set image deployment/playground playground=wil42/playground:v2
./p3/scripts/verify.sh v1
```

Stop with `k3d cluster stop iot-p3`. The setup script restarts a stopped cluster and reuses it.

## Bonus — GitLab

After completing Part 3, stop the Argo CD port-forward and run:

```bash
cd ~/IOT
./bonus/scripts/setup.sh
./bonus/scripts/verify.sh v1
```

The setup stops Part 3, creates the separate `iot-bonus` cluster, installs GitLab CE 19.6.4 in the `gitlab` namespace, initializes a public local repository and configures Argo CD. GitLab requests 8 GiB of memory; allow up to 30 minutes for initialization after its image has downloaded. The bootstrap wait allows up to 60 minutes including the image download.

```mermaid
flowchart LR
 D[Developer] --> G[GitLab / gitlab]
 G --- P[Persistent volumes]
 G --> A[Argo CD / argocd]
 A --> K[Playground / dev]
 D --> C[localhost:8888]
 C --> K
```

GitLab is available at http://gitlab.iot.test:8081. The VM hosts file and CoreDNS rewrite resolve this hostname on both sides of the cluster. For browser access from the physical host through the SSH tunnel, add `127.0.0.1 gitlab.iot.test` to the host's `/etc/hosts` as well.

Initial GitLab login is `root`; retrieve the generated password while it is available:

```bash
kubectl --context k3d-iot-bonus -n gitlab exec gitlab-0 -- cat /etc/gitlab/initial_root_password
```

The initializer creates a personal access token stored under `bonus/.state/gitlab-token`. Use it as the password for Git HTTP authentication if prompted. The token expires after 30 days, and the initializer can generate a replacement.

```bash
cd ~/IOT/bonus/.state/gitops
git pull --ff-only
sed -i 's|wil42/playground:v1|wil42/playground:v2|' deployment.yaml
git add deployment.yaml
git commit -m 'Deploy playground v2'
git push
cd ~/IOT
./bonus/scripts/verify.sh v2
cd bonus/.state/gitops
git revert --no-edit HEAD
git push
cd ~/IOT
./bonus/scripts/verify.sh v1
```

Show persistence by deleting the GitLab pod, waiting for the StatefulSet, and verifying again:

```bash
kubectl --context k3d-iot-bonus -n gitlab delete pod gitlab-0
kubectl --context k3d-iot-bonus -n gitlab rollout status statefulset/gitlab --timeout=1800s
./bonus/scripts/verify.sh v1
k3d cluster stop iot-bonus
k3d cluster start iot-bonus
./bonus/scripts/verify.sh v1
```

Argo CD dashboard uses the same port-forward command as Part 3 with context `k3d-iot-bonus`.

## Cleanup and troubleshooting

- Stop Vagrant machines with `vagrant halt` in their own directory. Both parts share an IP and must be run sequentially.
- Stop K3d clusters with `k3d cluster stop iot-p3` or `k3d cluster stop iot-bonus`. GitLab PVCs survive a normal stop/start.
- Inspect nested virtualization using `ls -l /dev/kvm` and `virt-host-validate`. Check the physical host's KVM nested module parameter if unavailable.
- Inspect K3s services with `sudo journalctl -u k3s` or `sudo journalctl -u k3s-agent` inside the relevant Vagrant VM.
- Check Kubernetes events with `kubectl get events -A --sort-by=.lastTimestamp`. For Argo CD inspect `kubectl -n argocd describe application playground` with the appropriate context.
- If the evaluation VM's DHCP-provided DNS repeatedly fails during registry downloads, verify that a direct IPv4 resolver is reachable and switch the VM link DNS temporarily. For an existing K3d server, update its resolver and restart CoreDNS:
  
  ```bash
  iface=$(ip -4 route show default | awk '{print $5; exit}')
  sudo resolvectl dns "$iface" 1.1.1.1 8.8.8.8
  docker exec k3d-iot-p3-server-0 sh -c 'printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\n" > /etc/resolv.conf'
  kubectl --context k3d-iot-p3 -n kube-system rollout restart deployment/coredns
  ```
  
  For the bonus, substitute `k3d-iot-bonus-server-0` and `k3d-iot-bonus`. The link DNS override is temporary and can be restored with `sudo resolvectl revert "$iface"`.
- For GitLab startup inspect `kubectl --context k3d-iot-bonus -n gitlab logs gitlab-0` and check available memory, disk space and PVC status.

### Destructive reset

Run `vagrant destroy -f` from the appropriate part to remove its VMs. To remove a K3d environment use `k3d cluster delete iot-p3` or `k3d cluster delete iot-bonus`. Deleting the bonus cluster also removes its local GitLab storage and repository. Back up any needed data first.

Shut down the outer VM from the physical host with `virsh -c qemu:///session shutdown iot-evaluation`. Start it again with `environment/create-vm.sh`.

To permanently remove the evaluation VM, nested guests, disk and generated SSH keys, run `./environment/destroy-vm.sh` on the host and type `yes`. Use `--dry-run` to preview or `--yes` to skip confirmation. After 30 seconds the script forces shutdown if necessary. The host group lookup cache is retained.

## Concepts

- K3s packages Kubernetes, its runtime and commonly required components for lightweight nodes. The server runs the control plane and the agent runs workloads.
- K3d runs K3s inside Docker containers. The load balancer exposes chosen node ports on the VM.
- Kubernetes Deployments manage replica counts and rollouts, Services give workloads stable network addresses, and Ingress maps HTTP hosts and paths to Services.
- Argo CD monitors a Git repository and reconciles the live Kubernetes state with its desired manifests. Git commits provide version history, rollback and automatic deployment. Self-healing repairs drift and pruning removes resources removed from Git.
- GitLab CE supplies the local repository for the bonus. Its StatefulSet retains its configuration, logs and data through persistent volume claims.

## Version references

- [AlmaLinux official box catalog](https://vagrant.almalinux.org/)
- [K3s releases](https://github.com/k3s-io/k3s/releases)
- [K3d v5.9.0](https://github.com/k3d-io/k3d/releases/tag/v5.9.0)
- [Argo CD Kubernetes compatibility](https://argo-cd.readthedocs.io/en/stable/operator-manual/tested-kubernetes-versions/)
- [GitLab CE 19.6.4 release](https://docs.gitlab.com/releases/patches/patch-release-gitlab-19-6-4-released/)

## Implementation verification

The following checks were performed on the Debian 13 evaluation VM on December 19, 2026.

| Environment | Observed result |
|---|---|
| Evaluation VM | Nested KVM access, libvirt, Vagrant and official box-catalog DNS/HTTPS verified. |
| Part 1 | Rebuilt on December 26, 2026 using only `vagrant up`. Both nodes Ready at their required addresses, with working SSH and all system pods running. DNS and service access worked from a pod on each node, and pods communicated across nodes. |
| Part 2 | Fresh Vagrant provisioning completed. All four Host-header requests returned the expected pages, deployment availability was 1/3/1, and requests reached each of the three App 2 pods. Deleting one App 2 pod produced a new Ready replica and the checks passed again. |
| Part 3 | Docker 29.10.1, K3d 5.9.0, kubectl 1.36.8 and Argo CD 3.6.7 installed. Argo CD was Healthy and Synced at the initial v1 revision, GitHub commit `85b55de` automatically deployed v2, and revert `c247868` restored v1. A manual image drift was repaired by self-healing, and the HTTPS dashboard version endpoint responded. |
