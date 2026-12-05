# Jenkins X v3 lab on kind

A hands-on lab for learning Jenkins X v3. It spins up a local [kind](https://kind.sigs.k8s.io/) cluster and installs Jenkins X v3 with the GitOps git operator. Then you follow the walkthrough to create or import a project, run CI/CD with preview environments, and promote to staging and production.

**Walkthrough:** [rozdolsky33.github.io/jenkins-x-lab](https://rozdolsky33.github.io/jenkins-x-lab/) (source: [docs/WALKTHROUGH.md](docs/WALKTHROUGH.md))

**Lab path:** `make up` (this README) → create or import a project (walkthrough §2–3) → open a PR and watch its preview (§4) → customize pipelines and build packs (§4–5) → merge and promote (§6) → go further: administration, extending, MLOps (§11).

## Layout

| Path | Purpose |
|---|---|
| `kind/cluster.yaml` | 1 control-plane + 2 workers. Ingress published on `127.0.0.1:9080` / `:9443` |
| `scripts/cluster-up.sh` | creates the cluster, installs ingress-nginx (default IngressClass), applies the CoreDNS rewrite |
| `manifests/coredns-nip-io.yaml` | resolves `*.127.0.0.1.nip.io` inside pods to the ingress-nginx Service |
| `scripts/install-jx.sh` | creates the cluster repo from `jx3-gitops-repositories/jx3-minikube` (that template targets kind), sets `jx-requirements.yml`, runs `jx admin operator` |
| `.env.example` | GitHub credentials, repo name, domain, optional webhook host |
| `docs/` | The walkthrough: `WALKTHROUGH.md` and the published page `index.html` (served by GitHub Pages) |

## Prerequisites

`docker`, `kind`, `kubectl`, `jx` (3.x), `gh`, `yq`, `git`. Give Docker at least 4 CPU and 8 GB RAM.

## Usage

```bash
cp .env.example .env        # fill in GIT_USERNAME / GIT_TOKEN (scopes: repo, admin:repo_hook, workflow)
make up                     # = make cluster + make jx
make logs                   # follow the boot job until it finishes
make status
```

`make jx` creates a **private GitHub repo** `$GIT_OWNER/$CLUSTER_REPO`, commits the kind settings to it, and installs the git operator. The boot job then creates the staging and production environment repos under `$GIT_OWNER`.

The settings `install-jx.sh` writes to `jx-requirements.yml`:

```yaml
cluster:
  provider: kind
  clusterName: jx
  environmentGitOwner: <GIT_OWNER>
  devEnvApprovers: [<GIT_USERNAME>]
ingress:
  kind: ingress              # classic Ingress, served by ingress-nginx
  domain: 127.0.0.1.nip.io
  ignoreLoadBalancer: true   # do not try to derive the domain from a LoadBalancer IP
  tls: {enabled: false}
```

UIs are served at `http://<name>-jx.127.0.0.1.nip.io:9080`, for example `http://dashboard-jx.127.0.0.1.nip.io:9080`.

### DNS caveat

Some routers drop DNS answers that point at `127.x`. This is called DNS-rebinding protection, and the router at `192.168.1.1` does it. If `dig +short dashboard-jx.127.0.0.1.nip.io` returns nothing, do one of these:

- add the hosts to `/etc/hosts`: `make hosts | sudo tee -a /etc/hosts`
- or use another DNS server (e.g. 1.1.1.1), or allow `nip.io` on the router.

Inside the cluster, the CoreDNS rewrite handles these names, so the problem only affects your browser.

### Webhooks (optional)

GitHub can't reach a laptop. To get webhooks working:

```bash
make hook                   # ngrok http 9080 --host-header=hook-jx.127.0.0.1.nip.io
# put the ngrok host in .env as HOOK_HOST=xxxx.ngrok-free.app, then:
make jx                     # commits ingress.customHosts.hook and re-runs the operator
```

## Teardown

```bash
make down                   # deletes the kind cluster only
gh repo delete $GIT_OWNER/$CLUSTER_REPO   # plus the environment-*-staging / -production repos, if wanted
```

## Notes

- Host ports 9080/9443 are used because Docker Desktop here cannot bind ports below 1024, and the `argo-lab` kind cluster already uses 8880/8443.
- The template includes an Envoy Gateway helmfile. It only turns on when `ingress.kind: httproute`, so with `ingress` it stays off.
- The kind ingress-nginx manifest comes from `https://kind.sigs.k8s.io/examples/ingress/deploy-ingress-nginx.yaml`. Set `INGRESS_NGINX_MANIFEST` to pin a different one.

## Next steps

Read the [walkthrough](https://rozdolsky33.github.io/jenkins-x-lab/) ([Markdown](docs/WALKTHROUGH.md)) to create or import a project, run CI/CD, set up staging and production promotion, and use Jenkins X with AI coding agents.
