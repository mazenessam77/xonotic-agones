# Xonotic on EKS with Agones - Phase 1

Goal: open the Xonotic client on your laptop and play on a Xonotic dedicated
server running inside EKS, connecting directly over UDP to a node's public IP
and a dynamic port assigned by Agones.

```
Laptop (Xonotic client)
        | UDP
        v
Node public IP : dynamic port (7000-8000)   <- security group must allow this
        v
Xonotic dedicated server (container, UDP 26000)
        v
Agones GameServer (sidecar: health + Ready + Allocated lifecycle)
        v
EKS managed node group (public subnets, public IPs)
```

Key concept: nothing proxies gameplay. Agones only manages lifecycle and
tells you which IP:port to connect to. The UDP packets go laptop -> node.

Repo layout:

```
eksctl/cluster.yaml        EKS cluster definition
xonotic-image/             Dockerfile + entrypoint (Agones SDK wrapper) + server.cfg
k8s/gameserver.yaml        single test GameServer
k8s/fleet.yaml             fleet of warm servers
k8s/allocation.yaml        GameServerAllocation request
scripts/build-and-push.sh  build linux/amd64 image, push to ECR
scripts/open-udp.sh        open UDP 7000-8000 on the cluster security group
```

Prerequisites on your laptop: awscli v2 (authenticated), eksctl, kubectl,
helm, docker, and the Xonotic client (https://xonotic.org).

Pick your region once and use it everywhere. The files default to
`eu-central-1`; change `eksctl/cluster.yaml` and export `REGION` if you use
another one.

---

## Step 1 - Deploy EKS

WHY: We need somewhere to run containers. EKS gives us a managed Kubernetes
control plane; the worker nodes are plain EC2 instances.

HOW: eksctl creates the VPC, public/private subnets, IAM roles, control
plane, and a managed node group from one config file. Our nodes use
`privateNetworking: false`, so they land in public subnets and get public
IPs - required, because players connect straight to the node.

```sh
eksctl create cluster -f eksctl/cluster.yaml     # takes ~15-20 min
```

Verify before moving on:

```sh
kubectl get nodes -o wide
```

Both nodes must be `Ready` and must show a value in the `EXTERNAL-IP`
column. If EXTERNAL-IP is `<none>`, players will never reach the servers -
stop and fix this first.

## Step 2 - Install Agones

WHY: Kubernetes alone does not understand game servers. Agones adds the
`GameServer`, `Fleet`, and `GameServerAllocation` resources plus a
controller that manages their lifecycle (Scheduled -> Ready -> Allocated ->
Shutdown) and assigns each server a dynamic host port.

HOW: Agones installs with Helm into its own namespace. It also injects an
"SDK sidecar" container into every GameServer pod; our game container talks
to that sidecar over localhost HTTP to report health and readiness.

```sh
helm repo add agones https://agones.dev/chart/stable
helm repo update
helm install agones agones/agones \
  --namespace agones-system \
  --create-namespace
```

Verify:

```sh
kubectl get pods -n agones-system    # controller, extensions, allocator, ping - all Running
kubectl get crd | grep agones        # gameservers, fleets, gameserverallocations...
```

## Steps 3-5 - Build, containerize, push the Xonotic server

WHY: EKS can only run container images. We package the official Xonotic
0.8.6 dedicated server plus a small wrapper script that speaks to the Agones
sidecar. Without the wrapper, Agones would never see the server become
`Ready` and would eventually kill it as unhealthy.

HOW `xonotic-image/` works:

- `Dockerfile` downloads the official release, keeps only `data/` and the
  linux64 dedicated binary, and runs as a non-root user.
- `entrypoint.sh` starts the server on UDP 26000, sends `POST /health` to
  the sidecar every 2 seconds, and sends `POST /ready` once the log shows
  `Server listening` (i.e. the UDP socket is actually open).
- `server.cfg` sets hostname, max players, loads the map `xoylent`, and
  fills with bots up to 2 players so a solo connect is playable.

```sh
export REGION=eu-central-1
./scripts/build-and-push.sh          # first build downloads ~1 GB, be patient
```

The script builds for linux/amd64 (EKS nodes are x86_64 even if your Mac is
arm64) and prints the pushed image URI.

Verify: the script ends with `Pushed: <uri>`. Now put that URI into the
`image:` field of both `k8s/gameserver.yaml` and `k8s/fleet.yaml`.

## Steps 6-7 - Create one GameServer

WHY: Prove the whole chain (image pulls, server boots, sidecar wiring,
dynamic port) with a single server before creating a fleet.

HOW: The GameServer spec declares `containerPort: 26000` with
`portPolicy: Dynamic`. Agones picks a free port in 7000-8000 on the node and
maps it to 26000 in the container.

```sh
kubectl create -f k8s/gameserver.yaml
kubectl get gameservers        # short name: gs
```

Verify: within ~1-2 minutes STATE must be `Ready`, with ADDRESS and PORT
filled in. First start is slower because nodes pull the large image.

Troubleshooting:

```sh
kubectl describe gs <name>                         # events: pull errors, health failures
kubectl logs <pod-name> -c xonotic                 # game + wrapper output
kubectl logs <pod-name> -c agones-gameserver-sidecar
```

- Stuck `Scheduled`: usually image pull (check pod events; is the image URI right?).
- Stuck `RequestReady`/never `Ready`: entrypoint never saw "Server listening" - read the xonotic container log.
- Flapping `Unhealthy`: health pings not arriving - check sidecar log.

## Step 8 - Open the UDP port range

WHY: The node's security group blocks inbound traffic by default. Game
traffic arrives on the dynamic host port (7000-8000/UDP), so that range must
be open to the internet.

HOW: Managed node groups attach the EKS cluster security group to every
node, so one ingress rule covers all current and future nodes.

```sh
./scripts/open-udp.sh
```

Verify without the game client - Xonotic speaks the Quake query protocol, so
a raw UDP probe from your laptop should get a reply:

```sh
printf '\xff\xff\xff\xffgetstatus\n' | nc -u -w 2 <ADDRESS> <PORT>
```

If you see a blob of server info (hostname, map, players), UDP end-to-end
works. If nothing comes back: re-check the security group rule, that ADDRESS
is really the node's public IP, and that you used the GameServer's PORT (not
26000).

You can already connect the client at this point if you want. When done
testing, delete the standalone server (`kubectl delete gs <name>`) - the
fleet replaces it.

## Steps 9-10 - Create a Fleet of warm servers

WHY: One-off GameServers die when a match ends and nothing replaces them. A
Fleet maintains N warm `Ready` servers, replacing any that get used up -
this is the pool a matchmaker will later allocate from.

```sh
kubectl apply -f k8s/fleet.yaml
kubectl get fleet
kubectl get gs
```

Verify: `kubectl get fleet` shows READY 2/2, and `kubectl get gs` lists two
`Ready` servers, each with its own port (possibly on different nodes).

## Steps 11-13 - Allocate a server

WHY: Allocation is the "give me a server for a match" operation. It picks
one `Ready` server from the fleet, marks it `Allocated` (protecting it from
scale-down), and returns its address and port - exactly what a backend will
do via API in Phase 2. Today we do it by hand.

```sh
kubectl create -f k8s/allocation.yaml -o yaml
```

(`create`, not `apply` - every create is a new allocation request.)

Read `status` in the output:

```yaml
status:
  state: Allocated
  gameServerName: xonotic-xxxxx-yyyyy
  address: 3.121.55.10        # node public IP
  ports:
    - name: game
      port: 7412              # your UDP port
```

Verify: `kubectl get gs` now shows that server as `Allocated`, and the
fleet spins up a replacement so READY count returns to 2.

If `status.state` is `UnAllocated`, no server was `Ready` - check the fleet.

## Steps 14-16 - Connect and play

1. Open Xonotic on your laptop.
2. Multiplayer -> Join, and in the address field enter `ADDRESS:PORT`
   (e.g. `3.121.55.10:7412`). Or open the console (Shift+Esc) and run:
   `connect 3.121.55.10:7412`
3. You should load into `xoylent` with a couple of bots and be able to move,
   shoot, and score.

Verify before calling Phase 1 done:

- You spawned in the map and gameplay is smooth (ping in the scoreboard is
  sane for your region).
- `kubectl logs <pod> -c xonotic` shows your client connecting.
- Disconnecting and reconnecting to the same IP:port works.

---

## Cost and teardown

This runs a real EKS cluster: control plane ~0.10 USD/hour plus two
t3.medium nodes (~0.10 USD/hour combined, region-dependent). Tear it down
when you are not using it:

```sh
eksctl delete cluster -f eksctl/cluster.yaml
```

(ECR images survive cluster deletion; the repo costs cents/month.)

## What Phase 2 will change

The manual `kubectl create -f k8s/allocation.yaml` step is exactly what the
game backend will automate: an HTTP endpoint that calls the Kubernetes API
to create a GameServerAllocation and returns `address:port` to the client.
Nothing about the gameplay path changes.
