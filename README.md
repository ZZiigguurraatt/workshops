# workshops

> **⚠️ DRAFT — USE AT YOUR OWN RISK.** This chart is a work in progress and unverified.

A Helm chart that turns short lists in a values file into Kubernetes objects you can do work inside of.

**Two Primary Use Cases**

- **Deploy a public service** — run something and expose it with a Service.
- **A private workspace you work *inside*** — a pod you log into and treat as a
  machine for development or ad-hoc workloads. Think of one as an extension of
  your laptop that you never have to carry around, set up, or maintain, and that
  never turns off — an extra Linux box that happens to live in the cluster.

The two aren't exclusive: a private workspace can still expose a **Service** of
its own when you want to reach a development service you've launched by hand
inside it — a quick way to test something running in dev mode, without turning
the box into a permanent public deployment.

That second use runs against the usual container convention. Most Kubernetes
images are bare-bones: only the necessities to run one service. These go the
other way — the [images](#building-the-included-images) are deliberately featureful,
pre-loaded with editors, language toolchains (Go, Rust, Node, Python) and CLIs
(git, gh, helm, kubectl, plus the coding agents), so a pod is a comfortable
machine to work on rather than a minimal runtime. sshd is on by default (see
[sshd](#sshd)), so you `ssh` straight in — and the toolbox ships `xssh`
([continuous-ssh](https://github.com/zziigguurraatt/continuous-ssh)) for a
connection that rides through network changes and laptop sleeps (xssh makes
connection drops unnoticeable by buffering output and automatically reattaching
to the buffer and replaying when you are back online, so switching Wi-Fi or
closing the lid doesn't interrupt your work).

Running in a cluster also lets you **scale your compute on demand**: a workspace
can be as big as the job needs — spin up a pod with lots of CPU and memory for a
heavy build, then scale it back down or delete it when you're done, in seconds,
without buying or managing new hardware.

It also gives you **real isolation for the tools you run**. Because each
deployment mounts its own PVCs, you can sandbox a coding agent to a limited
slice of your files: give the agent pod only the project it's working on, and
keep things like git or PGP credentials on a separate PVC it never mounts —
still reachable from a plain `toolbox` pod (no agents) that mounts everything, so
they live in the cluster but out of the agent's reach. And the
[network policy](#network-egress) blocks pod-to-pod traffic by default, so an
agent pod can reach the outside world and its own files but nothing else inside
the cluster — you can hand it a deliberately narrow scope of trust.

Cluster-wide things (the deletion-protection policy, namespaces,
StorageClasses) are in a separate chart, [cluster-settings](charts/cluster-settings/README.md), installed once.

`values.yaml` is the reference: every setting, its default, and commented
examples. This README covers how to use the chart and why things work the way
they do.

## Contents

- [Layout](#layout)
- [Example: sharing files, sandboxing agents](#example-sharing-files-sandboxing-agents)
- [Checking values](#checking-values)
- [Installing, upgrading, uninstalling](#installing-upgrading-uninstalling)
- [Images and pull policy](#images-and-pull-policy)
- [Building the included images](#building-the-included-images)
  - [Digests and pinning pods to an exact build](#digests-and-pinning-pods-to-an-exact-build)
- [Services and ports](#services-and-ports)
- [Network egress](#network-egress)
  - [Locking an agent down](#locking-an-agent-down)
  - [Allowing specific pods](#allowing-specific-pods)
  - [Narrowing ports](#narrowing-ports)
  - [Reaching Services](#reaching-services)
  - [The safety net](#the-safety-net)
- [Storage](#storage)
  - [Access modes](#access-modes)
  - [Keeping PVCs](#keeping-pvcs)
  - [Protecting PVCs from deletion](#protecting-pvcs-from-deletion)
  - [Keeping data: reclaim policy](#keeping-data-reclaim-policy)
  - [Local-path volumes](#local-path-volumes)
  - [init.script and init.chown](#initscript-and-initchown)
  - [Home folder ownership: fsGroup or init.chown](#home-folder-ownership-fsgroup-or-initchown)
- [ConfigMaps and Secrets](#configmaps-and-secrets)
- [sshd](#sshd)
  - [Non-root or root](#non-root-or-root)
  - [What's generated](#whats-generated)
  - [Host key](#host-key)
  - [Overriding parts](#overriding-parts)
  - [sshd config](#sshd-config)
  - [sshd start-up check](#sshd-start-up-check)
  - [Without sshd](#without-sshd)
- [Debugging as root](#debugging-as-root)
- [Pod Security and the restricted switch](#pod-security-and-the-restricted-switch)
  - [Which level does your namespace use?](#which-level-does-your-namespace-use)
  - [What the switch adds](#what-the-switch-adds)
  - [What the switch refuses](#what-the-switch-refuses)
  - [Your options at each level](#your-options-at-each-level)
  - [sshd in a restricted namespace](#sshd-in-a-restricted-namespace)
  - [Trying it out safely](#trying-it-out-safely)
- [Time zone](#time-zone)
- [Names](#names)
- [Turning a deployment off](#turning-a-deployment-off)
- [Known limitations](#known-limitations)

## Layout

```
workshops/
├── Chart.yaml
├── values.yaml           settings, defaults and commented examples
└── templates/
    ├── _helpers.tpl      shared snippets (names, labels, the init wrapper)
    ├── deployment.yaml   Deployments, with wait-gate init containers and mounts
    ├── service.yaml      Services
    ├── network-policy.yaml  Cilium egress policies and the safety net
    ├── pvc.yaml          PersistentVolumeClaims
    ├── pv.yaml           PersistentVolumes for local-path PVCs
    ├── init-job.yaml     per-PVC Jobs that run init.script/init.chown once
    ├── configmap.yaml    ConfigMaps
    ├── secret.yaml       Secrets
    └── sshd.yaml         generated sshd files (one ConfigMap per sshd deployment)
```

## Example: sharing files, sandboxing agents

A setup that shows the point of per-pod filesystems: three coding-agent images
share one working filesystem, while a plain `toolbox` box mounts that same
shared filesystem **plus** a private one the agents can't see — the place to
keep git and PGP credentials. The agents edit the shared files but have no way
to read what's mounted only into `toolbox`. All four are SSH boxes — sshd is
configured once in `deploymentDefaults`, so you `ssh` (or `xssh`) into any of
them with the same login, no per-pod boilerplate.

```yaml
deploymentDefaults:
  # every pod on one node (replace node-1 with one of yours) so they can share
  # the ReadWriteOnce `shared` PVC below. See also README "Access modes".
  nodeSelector: {kubernetes.io/hostname: node-1}

  # sshd set once here makes every deployment an SSH box: same login, same host
  # key, each its own Service <release>--<name>-ssh. README "sshd".
  sshd:
    users:                       # non-root sshd: exactly one user, on port 2222
      - name: username           # logs in as uid 1000 (deploymentDefaults.runAsUser)
        authorizedKeys:
          - ssh-ed25519 AAAA...your-public-key... you@laptop
    # host key: nothing to set -- it defaults to <release>--host-key, the host-key Secret below

# the sshd host key (<release>--host-key, the default). Generate it with:
#   ssh-keygen -t ed25519 -N '' -f ssh_host_ed25519_key
# then paste the PRIVATE key below, every line indented the same. The chart
# makes Secret <release>--host-key, so the entry name is `host-key`. Shown
# inline for completeness; in practice keep this block in a separate,
# uncommitted file (-f secrets.yaml) -- it's a private key. README "Host key".
secrets:
  - name: host-key
    stringData:
      ssh_host_ed25519_key: |
        -----BEGIN OPENSSH PRIVATE KEY-----
        ...paste your generated private key here...
        -----END OPENSSH PRIVATE KEY-----

pvcs:
  - name: shared              # the shared home, mounted at /home/username below.
    size: 50Gi                # Default ReadWriteOnce; every pod is pinned to one
                              # node (deploymentDefaults.nodeSelector), so they
                              # share it. See also README "Access modes"
  - name: private             # git/PGP credentials etc. Only toolbox mounts it,
    size: 5Gi                 # so no agent pod can read it.

deployments:
  # The box you keep credentials on: it mounts BOTH filesystems. No coding agent.
  - name: toolbox
    image: {repository: toolbox:latest}
    pvcs:
      - {name: shared,  mountPath: /home/username}            # the shared home
      - {name: private, mountPath: /home/username/.private}   # keys, overlaid here

  # Three coding agents, one per image, each mounting ONLY the shared home. None
  # lists `private`, so none can reach your credentials. sshd comes from the
  # defaults above, so you ssh straight into each one.
  - name: opencode
    image: {repository: opencode:latest}
    pvcs:
      - {name: shared, mountPath: /home/username}
  - name: pi
    image: {repository: pi:latest}
    pvcs:
      - {name: shared, mountPath: /home/username}
  - name: claude
    image: {repository: claude:latest}
    pvcs:
      - {name: shared, mountPath: /home/username}
```

You `ssh`/`xssh` into any of them — each sshd gets its own Service,
`<release>--<name>-ssh`, and every login lands in the shared home at
`/home/username`. On `toolbox` only, the `private` PVC is overlaid at
`~/.private`, so your keys sit there for a signed commit or push; the agents
mount just `shared`, so for them `~/.private` holds no credentials. `shared` is
the default `ReadWriteOnce`, which works because
`deploymentDefaults.nodeSelector` pins every pod to one node so they co-locate —
see also [Access modes](#access-modes). You can narrow the agents on the network
too — see [Network egress](#network-egress).

## Checking values

The chart doesn't check setting names. A misspelled setting, such as
`replica: 3` or `runAsUSer: 1000`, is silently ignored and the default is used
instead. So before installing or upgrading, look at what the chart will
actually create:

```sh
helm template new-yankee-workshop ./charts/workshops -f my-values.yaml -f secrets.yaml
```

`-f` takes more than one file and Helm merges them left to right. The split is
a convention: `my-values.yaml` holds your config and `secrets.yaml` holds the
secret values in a separate, uncommitted file — see [Installing, upgrading,
uninstalling](#installing-upgrading-uninstalling).

Check that the settings you changed show up (the image, replicas, ports,
mounts and so on). `helm template` changes nothing in the cluster.

Some mistakes do stop the install with a clear error:

- `image` written as a string instead of a map
- an `init.chown` that isn't a number, like `username`
- a deployment mounting a PVC, ConfigMap or Secret that isn't in its list
  (unless marked `existing: true`), or a file that isn't in it
- a name YAML read as true/false (see [Names](#names))
- a deployment name ending in `-pvc-init` (reserved so its egress policy can't
  collide with a PVC init-Job egress policy)
- the combinations `restricted: true` refuses (see
  [What the switch refuses](#what-the-switch-refuses))

## Installing, upgrading, uninstalling

Keep your settings in your own values file rather than editing `values.yaml`,
and keep anything secret in a separate file you don't commit. `-f` takes more
than one file and Helm merges them left to right, so the
`-f my-values.yaml -f secrets.yaml` below is just two values files combined —
`secrets.yaml` is a second values file holding the secret bits:

```sh
# check the rendered objects first
helm template new-yankee-workshop ./charts/workshops -f my-values.yaml -f secrets.yaml

# install, or upgrade an existing release — one command for both
helm upgrade --install new-yankee-workshop ./charts/workshops -n <namespace> --create-namespace -f my-values.yaml -f secrets.yaml
helm uninstall new-yankee-workshop -n <namespace>
```

The chart doesn't create the namespace. `--create-namespace` makes Helm create a
plain one, with no Pod Security label (see
[Pod Security and the restricted switch](#pod-security-and-the-restricted-switch)).
To give a namespace a label, create it yourself before installing:
`kubectl create namespace <namespace>`, then
`kubectl label namespace <namespace> pod-security.kubernetes.io/enforce=<level>`.
A namespace you create yourself also outlives `helm uninstall`.

Your files only need what differs from `values.yaml`; Helm combines them with
the defaults. Lists are the exception: a list in your file (such as
`deployments` or `pvcs`) replaces the default list completely, it isn't merged
item by item.

**PVCs and uninstall.** `helm uninstall` deletes everything the chart created
except its PVCs, which are kept by default, data included. See
[Keeping PVCs](#keeping-pvcs).

## Images and pull policy

`image` is always a map, on a deployment or in `deploymentDefaults`. Fields a
deployment leaves out come from `deploymentDefaults.image`:

```yaml
deploymentDefaults:
  image:
    repository: ghcr.io/acme/api:2.4   # a full "repo:tag" (or repo@digest) is fine
    tag: ""                            # empty: keep the tag in repository
    pullPolicy: IfNotPresent           # applies to every deployment

deployments:
  - web                                # ghcr.io/acme/api:2.4
  - name: canary
    image: {tag: "2.5"}                # ghcr.io/acme/api:2.5
  - name: worker
    image:
      repository: ghcr.io/acme/worker:1.0
```

The chart's default is `toolbox:latest`, for every deployment. Without a
registry prefix that means Docker Hub, so `toolbox` must be in a registry your
nodes can pull from (write the full name, e.g. `registry.example.com/toolbox:latest`)
or already be on the nodes.

**How the image name is built.** The chart takes `repository` apart into name,
tag and digest, then puts it back together:

1. A digest is everything after `@` (as in `app@sha256:…`).
2. A tag is whatever follows a `:` in the part after the last `/`. So in
   `myreg:5000/team/app:1.4` the tag is `1.4`, and `:5000` is correctly left
   alone as a registry port.
3. A non-empty `tag` setting **replaces** the tag found in `repository` (it
   isn't appended), and a non-empty `digest` setting replaces its digest the
   same way. Empty settings keep what `repository` has.

| `repository` | `tag` | image |
|---|---|---|
| `toolbox:1.27` | `""` | `toolbox:1.27` |
| `toolbox:1.27` | `"1.28"` | `toolbox:1.28` |
| `toolbox` | `"1.27"` | `toolbox:1.27` |
| `myreg:5000/team/app` | `""` | `myreg:5000/team/app` |
| `myreg:5000/team/app:1.4` | `"1.5"` | `myreg:5000/team/app:1.5` |

**Table 1 — How `repository` and a `tag` setting combine into the final image.**

- **Quote tags.** `tag: 1.10` without quotes is the number 1.1 to YAML, so the
  image would get `:1.1`. Write `tag: "1.10"`.
- **No pull policy** anywhere means Kubernetes picks: `Always` for `:latest` or
  no tag, otherwise `IfNotPresent`. The chart's default sets `IfNotPresent`.
- A plain string (`image: toolbox:1.27`) stops the install with an error: put the
  whole reference in `repository`.
- **Careful with field names.** Any other field inside `image` is ignored, and
  the default image is used without a warning. That includes a nested `image:`
  key and typos like `repositry:` or `pullpolicy:`. Check the result with
  `helm template` (see [Checking values](#checking-values)).

**Pinning by digest.** A `digest` pins the pod to one exact image build, so a
later retag can't change what runs. It combines with `tag` just as `repository`
does — keep the tag for readability and add the digest to pin:

```yaml
deployments:
  - name: web
    image:
      repository: ghcr.io/acme/toolbox
      tag: "main-abc1234"      # informational / human-readable
      digest: sha256:9f2e…     # what's actually pulled — pins this exact build
```

Kubernetes resolves the digest, so `web` ignores the tag later moving to other
content. The separate `digest` field is one way; you can instead fold the whole
reference into the `repository` **string** — the chart splits off a trailing
`:tag` and `@digest`, so these two are equivalent:

```yaml
image: {repository: ghcr.io/acme/toolbox, tag: "main-abc1234", digest: sha256:9f2e…}
image: {repository: "ghcr.io/acme/toolbox:main-abc1234@sha256:9f2e…"}
```

The reference still goes **inside** the map, in `repository`: `image` itself must
be a map, so a bare `image: ghcr.io/acme/toolbox@sha256:…` errors (put it in
`repository`). And **don't** put a digest in `tag` — `tag` is a plain tag
(everything after the `:`), so a digest there just makes a broken reference.
`build-images` prints the `repository` / `tag` / `digest` for each image it
builds; see
[Digests and pinning pods to an exact build](#digests-and-pinning-pods-to-an-exact-build).

## Building the included images

The deployments above run container images — by default `toolbox:latest`
(see [Images and pull policy](#images-and-pull-policy)). Those images are
built from the Dockerfiles in `images/`, and the `images/build-images`
script builds **and pushes** them all in one run, from the current working
directory (it does not fetch remote branches or PRs). It requires `docker
buildx` and a registry, and every run pushes:

```sh
./images/build-images --registry my.reg/acme/            # build + push every image, derived tag
./images/build-images --registry my.reg/acme/ --tag dev  # ...tagged `dev` (must be a valid tag)
REGISTRY=my.reg/acme/ ./images/build-images              # registry via the environment
./images/build-images --registry my.reg/acme/ --dry-run  # print the build commands only
```

Four images are built, each layered on the one before it:

```
toolbox   (FROM ubuntu:24.04, pinned by digest)
├── opencode   (FROM toolbox:<tag>@sha256:…)
│   └── claude  (FROM opencode:<tag>@sha256:…)
└── pi          (FROM toolbox:<tag>@sha256:…)
```

| Image | Built from | What it is for |
|---|---|---|
| `toolbox` | `ubuntu:24.04` | The base box: shell tools, the Go/Rust/Node/Python toolchains, CLIs from apt (git, gh, helm, kubectl), and `xssh`. The other three build on it. |
| `opencode` | `toolbox` | Adds the **opencode** coding agent (the `opencode` command). |
| `pi` | `toolbox` | Adds **Node 22** and the **Pi** coding agent (the `pi` command). |
| `claude` | `opencode` | Adds **Claude Code** (the `claude` command) on top of opencode, so one image serves either Claude Code or opencode on a Claude subscription. |

**Table 2 — The four images and what each one adds.**

**One tag per run, and the dependents follow it — by tag *and* digest.** Each
run derives a single tag from this working directory's git state and tags every
image with it: `<branch>-<short-commit>`, plus `-dirty-<timestamp>` when tracked
files are modified (untracked files don't count). `--tag` overrides it, but an
explicit `--tag` must be a valid docker tag (it is rejected otherwise); the
derived tag is coerced to a valid one. The dependent images don't hard-code the
base — their `FROM ${BASE_IMAGE}:${BASE_IMAGE_VERSION}${BASE_IMAGE_DIGEST}` is
filled in by the script with the `toolbox` (or `opencode`) image built in the
same run, pinned to that base's **content digest** (`FROM base:<tag>@sha256:…`),
not just its tag. So a rebuild layers each agent on the exact base built beside
it, never a different image that merely carries the same tag. See
[Digests and pinning pods to an exact build](#digests-and-pinning-pods-to-an-exact-build).

**Before the first build, add the signing keys.** `toolbox` installs gh,
helm and kubectl from their apt repositories using keys committed under
`images/keys/`. Populate that directory once as `images/keys/README.md`
describes, or the `toolbox` build fails at its `COPY keys/…` step.

**buildx and a registry are required, and every run pushes.** Each image is
built and pushed in one step with `docker buildx build --push`. That is
deliberate: it yields a digest BuildKit computes **locally** from the content it
built — never taken on the registry's word — yet is exactly what the registry
serves. The alternative (build locally, then `docker push`) can't give that on
the common **legacy overlay2** image store: a plain `docker build` has no manifest
digest until it's pushed, and even a buildx `--load` is re-serialized by the
daemon at push, so you'd be left **trusting the digest the registry reports
back**. Building and pushing with buildx in one step avoids that and needs no
containerd image store, so the digest you pin pods to is reliable and a rogue
registry can't substitute it. The script also passes `--provenance=false` (when
your buildx supports it) so each image is a plain single manifest with a stable,
content-only digest — otherwise a provenance attestation's timestamps would hand
you a new digest on every run even when nothing changed.

Options and environment variables:

- `--tag TAG` — tag every image `TAG` instead of the derived tag. `TAG` must be
  a valid docker tag (the derived tag is coerced; `--tag` is not).
- `--registry PREFIX` — name prefix for every image, overriding `$REGISTRY`; a
  trailing slash is optional. **Required** (every run pushes): without it an
  image would be `toolbox:TAG`, pushing to `docker.io/library`.
- `--tool CMD` — container CLI to use, overriding `$CONTAINER_TOOL`/`$DOCKER`;
  must provide buildx; may be multi-word, e.g. `sudo docker`.
- `--no-cache` — pass `--no-cache` to every build.
- `--dry-run` — print the build commands without running them.
- `REGISTRY=…` — default name prefix for every image, e.g. `ghcr.io/you/` (a
  trailing slash is optional); `--registry` overrides it. Required.
- `CONTAINER_TOOL=…` / `DOCKER=…` — container CLI (default `docker`; must provide
  buildx; may be multi-word). `--tool` overrides.

**Requirements:** `docker buildx` must be available (the images are built and
pushed with `buildx build --push`), and a registry must be set (`--registry` or
`$REGISTRY`), since every run pushes. Missing either is an error.

### Digests and pinning pods to an exact build

A tag is a moving label — `toolbox:main-abc1234` can be rebuilt and repushed to
point at different content tomorrow. A **digest** (`sha256:…`) names the exact
image content, so a pod that pins one always pulls the same build. Every run of
`build-images` records each image's manifest digest and prints it in the final
summary next to the tag, laid out ready to paste under a deployment's `image:`:

```
  ghcr.io/acme/toolbox:main-abc1234@sha256:9f2e…
    image:
      repository: ghcr.io/acme/toolbox
      tag: "main-abc1234"
      digest: sha256:9f2e…
```

Copy `repository` / `tag` / `digest` into a deployment (see
[Images and pull policy](#images-and-pull-policy)) and the pod pulls that exact
build, immune to the tag later moving. The digest goes in the `digest` field,
**never** in `tag` (which is parsed as a plain tag).

Because the images are built and pushed with `buildx build --push`, that digest
is **computed locally by BuildKit** from the content it built (not taken from the
registry) and is exactly what the registry serves — so it is trustworthy to pin
even against a registry you don't fully control, and a rogue registry can't
substitute content under it (a node pulling by digest re-verifies the bytes
against it, so substitution is caught there too). This holds on any Docker, with
no containerd image store required.

The dependent images inherit the same guarantee: each is pinned to its base's
digest (`FROM base:<tag>@sha256:…`), so `opencode`/`pi`/`claude` layer on the
exact `toolbox`/`opencode` built in the same run.

## Services and ports

Each deployment can have any number of Services, each with any number of
ports, in its `services` list. When sshd is enabled, it adds a Service of its
own (see [sshd](#sshd)):

```yaml
deployments:
  - name: web
    services:
      - name: public                    # Service new-yankee-workshop--web-public
        type: LoadBalancer
        ports:
          - {name: http,  port: 80,  containerPort: 8080}
          - {name: https, port: 443, containerPort: 8443}
      - name: internal                  # Service new-yankee-workshop--web-internal
        ports:
          - {name: metrics, port: 9100}
```

With sshd on (the default), `web` also gets `new-yankee-workshop--web-ssh`, so three
Services in total.

| Setting | Default | Meaning |
|---|---|---|
| `name` | required | the Service's short name; the Service is called `<release>--<deployment>-<name>` |
| `ports` | required | one or more ports, below |
| `type` | `serviceDefaults.type` (`ClusterIP`) | `ClusterIP` (inside the cluster), `NodePort` or `LoadBalancer` |
| `externalIPs` | `serviceDefaults.externalIPs` | extra node IPs it accepts traffic on; `[]` means none |
| `serviceName` | `serviceDefaults.name` | the full name instead, with `{release}`, `{deployment}`, `{service}` and `{namespace}` filled in |

**Table 3 — Settings for a Service entry.**

Each port:

| Setting | Default | Meaning |
|---|---|---|
| `name` | required | up to 15 lowercase letters, digits and `-`, with at least one letter |
| `port` | required | what clients connect to |
| `containerPort` | same as `port` | what the app listens on inside the pod |
| `protocol` | `serviceDefaults.protocol` (`TCP`) | `TCP`, `UDP` or `SCTP` |

**Table 4 — Settings for a single port.**

- **Why several Services.** `type` and `externalIPs` belong to a whole Service,
  not to single ports. Ports that need different ones (say ssh reachable from
  outside, metrics only inside the cluster) go in separate Services.
- **The container's ports.** The container declares every port of every
  Service, once per port name. Two Services may share a port name if it means
  the same container port (as with an `http` port in both a public and an
  internal Service). The same name for different container ports stops the
  install, since the container can't declare both.
- **Defaults.** `deploymentDefaults.services` gives every deployment the same
  Services; a deployment's own `services` replaces that list (`[]` means none,
  apart from sshd's).
- **No ports, no Service.** A deployment with no services and sshd off gets no
  Service at all, and its container declares no ports.

The install stops with a clear error for a Service without a name or ports, two
Services of one deployment with the same name (sshd's is `ssh` by default), a
port name breaking the rules above, or a port outside 1–65535.

## Network egress

Pod networking is governed by [**Cilium**](https://cilium.io)
`CiliumNetworkPolicy` objects, so the chart's network policies need Cilium as
the cluster's CNI — a plain Kubernetes `NetworkPolicy` won't do. Every policy's
`egress` section always starts with a single empty rule (`- {}`), which puts the
pod into Cilium's default-deny egress mode; the pod's allows (if any) union on
top. That's a long-standing Cilium idiom, so **no special minimum version is
needed** beyond running Cilium as the CNI.

**Cilium ≠ Kubernetes here — the exact trap.** In a `CiliumNetworkPolicy`,
`egress: - {}` (a single empty rule) **denies** all egress, and `egress: []` (an
empty list) is a no-op. In a plain Kubernetes
[`NetworkPolicy`](https://kubernetes.io/docs/reference/kubernetes-api/networking/network-policy-v1/)
the two are **reversed** — `- {}` *allows* all egress and `[]` denies. Never copy
this form between the two policy kinds. (Cilium's own
[`deny-all-egress` example](https://docs.cilium.io/en/stable/security/policy/layer3/)
uses `egress: - {}`.)

Having that `egress` section *is* the default-deny behavior — the same as an
explicit `enableDefaultDeny: egress: true`, on old and new Cilium alike. The
chart deliberately omits the explicit field: it's redundant, and it exists only
on Cilium ≥ 1.16, so adding it would reintroduce a version floor for no change
in behavior. (`enableDefaultDeny`'s real use is the opposite — allows *without*
default-deny via `enableDefaultDeny: false` — which old Cilium can't express and
this chart never needs.)

**The chart** makes every pod default-deny for egress — its baseline is that
nothing leaves. **The values file** then decides what's allowed back and
`deploymentDefaults.egress` ships with `dns: true` and `internet: true`, so out of
the box a pod actually reaches DNS and the internet (not other pods); set those to
`false` and the deny baseline then takes effect. **Ingress is not restricted**,
so your Services (sshd included) stay reachable from outside.

A deployment's **`egress`** block adds egress, and the keys combine:

- **`egress.dns`** (default `true`) — DNS (UDP/TCP 53) to `kube-dns`, so names resolve.
- **`egress.internet`** (default `true`) — the **outside world** (the internet).
- **`egress.kube-apiserver`** (default `false`) — the **Kubernetes API server**. It's
  its own Cilium entity, so `internet`/`world` does **not** reach it, and neither do the
  pod-to-pod scopes (the apiserver isn't a pod). Port = `networkPolicy.apiserverPort`
  (default `6443`; `""`/null = any port).
- **Pod-to-pod egress, three concentric scopes** (each default `false`) — open only
  as wide as you need:
  - **`egress.currentRelease`** — your **own release's** pods, an effective
    "sub-namespace" inside the namespace.
  - **`egress.currentNamespace`** — any pod in your **namespace** (other releases and
    non-chart pods included).
  - **`egress.cluster`** — **cross-namespace / cluster-wide**.

  Each is `false` (none), `true` (the whole scope), or a **list of specific targets**
  (see [Allowing specific pods](#allowing-specific-pods)). A list target can add
  `ports: [...]` to allow only those ports (see [Narrowing ports](#narrowing-ports)).
- **`egress.services`** (default `[]`) — reach Kubernetes **Services** by name or label
  (Cilium `toServices` tracks their backend pods). See
  [Reaching Services](#reaching-services).

A deployment's `egress` block merges over `deploymentDefaults.egress`, so you can
set just one key and inherit the rest. The three pod-to-pod scopes defaulting to
`false` is the deliberate part. It's mainly for the coding-agent case: an agent
should reach the outside world and its own pod, but not poke around the cluster at
internal things the outside world can't see, which keeps the scope you trust it with
narrow.

| `egress` setting | Default | What it adds to the pod's reach |
|---|---|---|
| `dns` | `true` | DNS — names resolve via `kube-dns` |
| `internet` | `true` | the outside world (the internet) |
| `kube-apiserver` | `false` | the Kubernetes API server |
| `currentRelease` | `false` | your own release's pods |
| `currentNamespace` | `false` | any pod in your namespace |
| `cluster` | `false` | any pod cluster-wide |
| `services` | `[]` | the listed Services' backend pods |

**Table 5 — each `egress` setting, its default, and what it adds to a pod's reach; with every setting off, the default-deny baseline leaves the pod fully sealed.**

- Each allow just adds a Cilium target to the pod's egress list: `egress.internet`
  adds `world` (outside the cluster), `egress.cluster: true` adds `cluster` (every
  in-cluster pod), the two `current*` scopes add selectors pinned to your release or
  namespace, and any list adds only the targets you name — all independent.
- **PVC init Jobs** get the same treatment: each has its own egress policy,
  resolving `deploymentDefaults.egress` → `pvcDefaults.init.egress` → the PVC's own
  `init.egress` (see [init.script and init.chown](#initscript-and-initchown)).

### Locking an agent down

Some of these are **local coding agents** — their model and compute run on
hardware you host, not a cloud API, so they never need outside access at all.
`egress: {internet: false}` leaves a pod with DNS only — no internet, no other
pods — and adding `dns: false` leaves it with **no egress whatsoever**, able to
talk only to itself (a partial `egress` override inherits the rest of the block):

```yaml
deployments:
  - name: web                            # the default: internet yes, other pods no
  - name: agent                          # no internet; DNS still resolves
    egress: {internet: false}
  - name: sealed-agent                   # no egress at all, not even DNS
    egress: {internet: false, dns: false}
```

### Allowing specific pods

Instead of opening a whole scope with `true`, give any of the three scope keys a
**list** to allow only the targets you name — a non-agent box reaching a database,
say. The key you use sets the namespace scope:

```yaml
deployments:
  - name: toolbox
    egress:
      currentRelease:                 # pods of THIS release
        - deployment: db              #   this release's "db" deployment (by its pod labels)
      currentNamespace:               # pods in THIS namespace (any release)
        - matchLabels: {app: redis}   #   same-namespace pods with these labels
      cluster:                        # cross-namespace / any namespace
        - namespace: data             #   every pod in namespace "data"
        - namespace: data             #   pods in "data" that also match these labels
          matchLabels: {app: postgres}
        - matchLabels: {app: cache}   #   pods in ANY namespace with these labels
```

- **`currentRelease`** takes `{deployment: NAME}` targets — a deployment **of this
  release**. A network policy selects pods only by their labels, so the chart matches
  the `app.kubernetes.io/name` + `app.kubernetes.io/instance` labels it stamps on the
  pods; a same-named deployment from *another* release in the namespace is **not**
  matched.
- **`currentNamespace`** takes `{matchLabels}` targets — pods anywhere in your
  namespace carrying those labels, so you can reach a shared service another release
  or a raw Deployment owns.
- **`cluster`** takes `{namespace: NS}` (optionally narrowed by `matchLabels`) or a
  bare `{matchLabels}` for pods in **any** namespace.

Each list **replaces** the all-or-nothing `true`/`false` for *its* scope only, and
the scopes union, so you can combine them. They do **not** touch `egress.dns` or
`egress.internet`: those union in on top exactly as before (each allow is
independent, as in Table 5). So with the defaults (`egress.dns: true`,
`egress.internet: true`) an egress list **also** still allows DNS and the outside
world — the lists narrow which *in-cluster* pods are reachable, not whether the
internet is. To reach only the listed pods and nothing else, set
`egress.internet: false` (and `egress.dns: false` if you don't need name resolution)
alongside the lists.

### Narrowing ports

Any list target — in `currentRelease`, `currentNamespace`, `cluster`, or `services` —
can add a **`ports`** list to allow only those ports on the target. **Omit `ports` and
every port on the target is allowed**, so narrow it if you don't want everything:

```yaml
egress:
  cluster:
    - matchLabels: {app: postgres}
      ports: [5432]                                 # a number...
    - matchLabels: {app: dns-cache}
      ports: ["dns", {port: 53, protocol: UDP}]     # ...a NAMED port, or {port, protocol}
```

A port is a number, a `{port, protocol}` map (protocol `TCP` (default), `UDP`, or
`SCTP`), or a **named port**. The name is the backend pod's **container** port name
(`containerPorts[].name`) — **not** the Service's `spec.ports` name. They often coincide
(a Service's `targetPort` can reference the container's name), but where they differ, use
the container's name (or the number); the target pods must actually declare named ports.

### Reaching Services

`egress.services` targets Kubernetes **Services** instead of pod labels — Cilium's
`toServices` resolves each Service to its current backend pods and keeps it in sync:

```yaml
egress:
  services:
    - name: postgres              # a Service by name...
      namespace: data
      ports: [5432]               # narrow the ports (omit = ALL backend ports)
    - serviceLabels: {tier: cache}   # ...or match Services by their labels
      namespace: shared
```

Each entry is `name` (one Service) **or** `serviceLabels` (Services carrying those
labels), with an optional `namespace` (defaults to this release's) and `ports`.

**Why you need this even for a "public" Service.** A Service — *including* a
`LoadBalancer` or `externalIPs` Service with a public IP — is reached through its
**backend pods**: Cilium's socket load-balancer rewrites the Service VIP (the ClusterIP
*or* the public IP) to a backend *before* egress policy runs, so the policy sees the
backend pod, not the public address. So `egress.internet` (the `world` entity = outside
the cluster) does **not** reach an in-cluster Service even when the outside world can —
you must allow its backends (via `services`, or a pod-to-pod scope). The internal path
also bypasses the public edge (its LB rules, WAF, auth), which is why restricting
pod-to-pod deliberately keeps it closed.

### The safety net

`networkPolicy.safetyNet` (default `true`) adds one namespace-wide policy —
`endpointSelector: {}` + `egress: - {}` — that puts **every** pod in the
namespace into default-deny egress, allowing nothing itself. The per-deployment
allows union on top, so it never restricts a pod that has its own policy; it only
sets the floor. It's there for two things:

- **Pods the chart doesn't manage** — a `kubectl`/debug pod, a `Job`, another
  workload, something added to the namespace later. These have no per-deployment
  policy, so the safety net denies their egress by default.
- **A fail-closed floor for the chart's own pods** — if a chart pod ever ends up
  without an effective policy, it gets no egress instead of open egress. This can
  happen even when the install succeeded: a **chart templating bug that still
  renders valid YAML** (e.g. a policy whose selector stops matching its
  Deployment's pods, so it covers nothing), a partial apply (Helm isn't atomic by
  default), or out-of-band drift (the policy is deleted or edited). *(A bug that
  renders malformed YAML can't slip through — the Cilium CRD rejects it and the
  install fails.)*

It can't claw back a **per-deployment** policy that mistakenly allows *too much*
— allows only ever union, so an over-permissive deployment policy sails through
untouched. And because it selects **every** pod in the namespace, **give the
chart its own namespace**, or set `networkPolicy.safetyNet: false` to turn it off
when you must share one.

To confirm Cilium is your CNI:

```sh
# the running agent's image tag — no extra tooling needed
kubectl -n kube-system get daemonset cilium \
  -o jsonpath='{.spec.template.spec.containers[*].image}'
# e.g. quay.io/cilium/cilium:v1.18.4

# or, with the Cilium CLI installed
cilium version        # shows "cilium image (running): v1.18.4"
```

(Cilium usually runs in `kube-system`; if yours is elsewhere, change `-n`. The
chart's policies use only long-standing `CiliumNetworkPolicy` features, so any
Cilium release running as your CNI will do.)

## Storage

### Access modes

PVCs default to `ReadWriteOnce`. Keep it: `ReadWriteMany` is slow and buggy
with Piraeus, so only use it for a volume that truly must be written from pods
on different nodes at the same time.

With `ReadWriteOnce`, two pods can still share a PVC if they run on the same
node; pods on another node wait until it's free.

To share one `ReadWriteOnce` PVC across **several deployments**, they have to
land on the same node, which the scheduler won't arrange on its own. Pin them
there with a matching `nodeSelector` — a map of node labels, set per deployment
or once in `deploymentDefaults`:

```yaml
deploymentDefaults:
  nodeSelector: {kubernetes.io/hostname: node-1}   # every pod on node-1
```

A `localPath` PVC co-locates its pods for you (its volume is fixed to one node,
so pods that mount it are scheduled there automatically). `ReadWriteMany` is the
other way — it lets the pods run on different nodes, at the cost of an RWX-capable
storage class (slower and buggy on Piraeus).

### Keeping PVCs

Helm normally deletes what a chart created when you uninstall it, and also
deletes anything that disappears from your values on `helm upgrade`. For a PVC,
that usually means its data is gone. Editing the `pvcs` list is enough, which
makes it an easy accident.

So this chart keeps PVCs by default (`pvcDefaults.keep: true`): the safe choice
is on without you having to ask for it, so a volume survives an uninstall or a
slip while editing `pvcs` unless you deliberately turn keeping off. You protect
your data by not having to remember to. The chart puts Helm's
`helm.sh/resource-policy: keep` annotation on each PVC, and Helm then never
deletes it:

- `helm uninstall` removes everything else and lists the PVCs it kept;
- a PVC removed from your `pvcs` list stays in the cluster, no longer managed
  by Helm;
- a local-path PVC's PersistentVolume is kept too. A kept PVC without its PV
  would be left pointing at nothing.

Reinstalling with the **same release name and namespace** takes the kept PVCs
back into the release, data and all. A different release name gives different
PVC names (`<release>--<name>`), so the old ones would just sit unused.

To delete a PVC on purpose, do it yourself after removing it from your values
or uninstalling:

```sh
kubectl -n <namespace> delete pvc <release>--<name>
# local-path PVCs: also delete their PV
kubectl delete pv <namespace>--<release>--<name>
```

Whether the data survives that depends on the volume's reclaim policy; see
[Keeping data: reclaim policy](#keeping-data-reclaim-policy).

To let Helm delete a PVC like everything else, set `keep: false` on it, or in
`pvcDefaults` for all of them. A `keep: false` PVC also needs `protect: false`,
because a protected PVC can't be one Helm deletes (see
[Protecting PVCs from deletion](#protecting-pvcs-from-deletion)):

```yaml
pvcs:
  - name: scratch
    keep: false      # deleted on uninstall and when removed from this list
    protect: false   # required with keep: false
```

`keep` only covers Helm. It doesn't stop `kubectl delete pvc`, or deleting the
whole namespace, which deletes every PVC in it. For that, see
[Protecting PVCs from deletion](#protecting-pvcs-from-deletion).

### Protecting PVCs from deletion

`keep` stops Helm from deleting PVCs. To stop **every** delete, including
`kubectl delete pvc` and deleting the namespace, Kubernetes needs a
deletion-blocking admission policy. The chart's part is a label:

```yaml
metadata:
  labels:
    workshops/protect: "true"
```

The label key is `deletionProtection.label` (default `workshops/protect`). It
**must match** [cluster-settings](charts/cluster-settings/README.md)' own `deletionProtection.label` — the policy only
acts on the exact key it's configured for — so if you change it, change it in
**both** charts.

The chart puts the `workshops/protect` label on every PVC (and on a local-path
PVC's PersistentVolume) unless you turn it off; a `keep: false` PVC must turn it
off (see below):

```yaml
pvcDefaults:
  protect: true        # the default

pvcs:
  - name: cache
    protect: false     # no label on this one
```

`keep` and `protect` guard different delete paths. `keep: true` sets the
`helm.sh/resource-policy: keep` **annotation**, which stops just one thing:
**Helm** deleting the PVC (on `helm uninstall`, or when you drop it from
`pvcs`). It does nothing about a `kubectl delete pvc` or the namespace being
deleted. `protect: true` sets the `workshops/protect` **label**, which the
cluster-settings admission policy reads to refuse **every** delete of the PVC,
from Helm or anyone else. (Deleting the whole namespace is blocked separately, by
the same `workshops/protect` label on the namespace — see below.) Both are on by
default, so a PVC is kept and protected out of the box.

`protect: true` is for a PVC you're keeping and never want to lose — so it should
not be paired with a `keep: false` PVC, which is one you *want* Helm to delete.
The two work against each other: the `workshops/protect` label makes the
admission policy refuse *every* delete of the PVC, Helm's own included. So if a
`keep: false` PVC carried the label, `helm uninstall` would try to delete it, the
policy would refuse, and the uninstall would fail partway — most of the release
deleted, the protected PVC blocked and left behind, the release left in a failed,
half-removed state. (An upgrade that drops the PVC from your list fails the same
way.) So rather than let you configure that, the chart requires a `keep: false`
PVC to set `protect: false`.

Here are all the `keep` × `protect` combinations — first when set through the
chart's values, then when the annotation and label are set by hand with
`kubectl`.

**Set through the chart's values.** `keep`/`protect` resolve to the entry's own
value, else `pvcDefaults`, else the chart's default of `true`. `not set` in a
cell means set neither on the entry nor in `pvcDefaults`.

| # | `keep` (entry) | `protect` (entry) | `helm.sh/resource-policy` annotation | `workshops/protect` label | Chart (at install) | Helm (`helm uninstall` / removed from `pvcs`) | Kubernetes (also `kubectl delete`, namespace deletion) | Recommendation |
|---|---|---|---|---|---|---|---|---|
| 1 | `true` | `true` | `"keep"` | `"true"` | emits both | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | refuses every delete — the `workshops/protect` label is `"true"`, so `kubectl delete pvc`, a forced Helm delete, or deleting the namespace is blocked | when you want a safety net for protecting against multiple mistakes |
| 2 | `true` | `false` | `"keep"` | not set | emits the annotation only | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | allows every delete — no `workshops/protect` label, so `kubectl delete pvc` or deleting the namespace removes it | when you want to be able to delete it manually outside Helm but not within Helm, or you aren't worried about accidental deletion outside Helm |
| 3 | `false` | `true` | never set | never set | **fails the install** — refuses this pairing | never happens — the install fails, so there's no PVC to uninstall | never happens — the install fails, so there's no PVC to protect or delete | never |
| 4 | `false` | `false` | not set | not set | emits neither | deletes it — no `helm.sh/resource-policy: "keep"` annotation to skip it | allows every delete — no `workshops/protect` label, so `kubectl delete pvc` or deleting the namespace removes it | when the volume is disposable — deleted with the release |
| 5 | `true` | not set → `pvcDefaults`: `true`, else chart `true` | `"keep"` | `"true"` | emits both | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | refuses every delete — the `workshops/protect` label is `"true"`, so `kubectl delete pvc`, a forced Helm delete, or deleting the namespace is blocked | when you want a safety net for protecting against multiple mistakes |
| 6 | `false` | not set → `pvcDefaults`: `true`, else chart `true` | never set | never set | **fails the install** — `protect` inherits the `pvcDefaults.protect: true` default, giving `keep: false` + `protect: true` | never happens — the install fails, so there's no PVC to uninstall | never happens — the install fails, so there's no PVC to protect or delete | never — set `protect: false` explicitly when `keep: false` |
| 7 | not set → `pvcDefaults`: `true`, else chart `true` | not set → `pvcDefaults`: `true`, else chart `true` | `"keep"` | `"true"` | emits both | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | refuses every delete — the `workshops/protect` label is `"true"`, so `kubectl delete pvc`, a forced Helm delete, or deleting the namespace is blocked | when you want a safety net for protecting against multiple mistakes (the shipped default — omit both and you get this) |
| 8 | not set → `pvcDefaults`: `true`, else chart `true` | `true` | `"keep"` | `"true"` | emits both | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | refuses every delete — the `workshops/protect` label is `"true"`, so `kubectl delete pvc`, a forced Helm delete, or deleting the namespace is blocked | when you want a safety net for protecting against multiple mistakes |
| 9 | not set → `pvcDefaults`: `true`, else chart `true` | `false` | `"keep"` | not set | emits the annotation only | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | allows every delete — no `workshops/protect` label, so `kubectl delete pvc` or deleting the namespace removes it | when you want to be able to delete it manually outside Helm but not within Helm, or you aren't worried about accidental deletion outside Helm |

**Table 6 — every `keep` × `protect` input, grouped as both-set (1–4), `protect` not set (5–7), `keep` not set with `protect` set (8–9); how each resolves through `pvcDefaults` and the chart's default-`true` fallback, and what it produces.**

**Set by hand after install** — the chart isn't setting these; you add the
annotation with `kubectl annotate pvc … helm.sh/resource-policy=keep` and/or the
label with `kubectl label pvc … workshops/protect=true` (or `=false`):

| `helm.sh/resource-policy` annotation | `workshops/protect` label | Helm (`helm uninstall` / removed from `pvcs`) | Kubernetes (admission policy; also `kubectl delete`, namespace deletion) | Recommendation |
|---|---|---|---|---|
| `"keep"` | `"true"` | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | refuses every delete — the `workshops/protect` label is `"true"`, so `kubectl delete pvc`, a forced Helm delete, or deleting the namespace is blocked | when you want a safety net for protecting against multiple mistakes |
| `"keep"` | `"false"` | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | allows every delete — the `workshops/protect` label is `"false"`, not `"true"`, so the policy ignores it (same as no label) — `kubectl delete pvc` removes it | when you want to be able to delete it manually outside Helm but not within Helm, or you aren't worried about accidental deletion outside Helm |
| `"keep"` | not set | keeps it — reads the `helm.sh/resource-policy: "keep"` annotation and skips it, so the uninstall succeeds and the PVC stays | allows every delete — no `workshops/protect` label, so `kubectl delete pvc` or deleting the namespace removes it | when you want to be able to delete it manually outside Helm but not within Helm, or you aren't worried about accidental deletion outside Helm |
| not set | `"true"` | tries to delete it and fails (because there is no `helm.sh/resource-policy: "keep"` annotation to tell Helm to skip it), and Kubernetes protects it, leaving the chart half uninstalled | refuses every delete — the `workshops/protect` label is `"true"`, so `kubectl delete pvc` and deleting the namespace are blocked too | never |
| not set | `"false"` | deletes it — no `helm.sh/resource-policy: "keep"` annotation to skip it | allows every delete — the `workshops/protect` label is `"false"`, not `"true"`, so the policy ignores it — `kubectl delete pvc` removes it | when the volume is disposable — deleted with the release |
| not set | not set | deletes it — no `helm.sh/resource-policy: "keep"` annotation to skip it | allows every delete — no `workshops/protect` label, so `kubectl delete pvc` removes it | when the volume is disposable — deleted with the release |

**Table 7 — the `helm.sh/resource-policy: keep` annotation and `workshops/protect` label set by hand with `kubectl`: which layer stops a deletion, and when to use it.**

- **The `not set` + `"true"` row is the pairing Table 6's chart guard refuses**
  (`keep: false` + `protect: true`). Done by hand, nothing stops you — and the
  half-uninstalled result is exactly what the guard exists to prevent.
- **Metadata you set by hand isn't managed by the chart.** A normal `helm
  upgrade` leaves it in place (Helm's three-way merge doesn't touch keys the
  chart doesn't render), but `helm upgrade --force` replaces the object and drops
  it.

**The `workshops/protect` label alone does nothing.** It's just a marker. The
policy that reads it is cluster-wide, so it lives in the separate
[cluster-settings](charts/cluster-settings/README.md) chart, installed once by
someone with cluster-admin rights (Kubernetes 1.30 or newer). That chart can
also take over your namespace and label it, so deleting the namespace — which
would delete every PVC in it — is refused too. The `workshops` chart can't label
the namespace itself, because it doesn't own it.

Installing the cluster-settings chart is the normal way to get the policy — it's
a plain Kubernetes `ValidatingAdmissionPolicy` and binding. A cluster admin not
using cluster-settings can install an equivalent policy of their own and, to
cover namespace deletion, label the namespace with
`kubectl label namespace <namespace> workshops/protect=true`. Either way needs
cluster-admin rights, so a workshops user can't set it up alone. See
[`deletion-protection.yaml`](charts/cluster-settings/templates/deletion-protection.yaml)
for the exact policy.

**Deleting a protected PVC on purpose.** Turn its protection off first:

1. Set `protect: false` on the PVC in your values and run `helm upgrade`. The
   chart removes the `workshops/protect` label.
2. Delete it: `kubectl -n <namespace> delete pvc <release>--<name>`.

`kubectl label pvc <release>--<name> workshops/protect-` (note the trailing `-`)
removes the `workshops/protect` label right away, but the next `helm upgrade`
puts it back, so delete the PVC before upgrading again.

**When the `workshops/protect` label can be removed or overridden.** Protection
depends on the `workshops/protect` label being there, so it helps to know what
can take it away:

| What (in workshops) | Effect on a PVC's label | Effect on the namespace's label (set by cluster-settings) |
|---|---|---|
| `protect: false` in your values, then `helm upgrade` | removed (the intended way) | none |
| `kubectl label … workshops/protect-` | removed until the next `helm upgrade`, which puts it back | removed until cluster-settings's next `helm upgrade` |
| `helm upgrade --force` | kept: it's part of what the chart renders. Labels added by hand to chart objects are lost. Avoid `--force` with PVCs anyway. | none |
| `helm rollback` to a revision from before `protect` existed | removed | none |
| `helm uninstall` | kept: the PVC itself is kept (`keep`), label included, so protection continues | none |
| a PVC with `keep: false` | never labeled — it must also set `protect: false`, or the install fails | none |

**Table 8 — What can remove or override a PVC's `protect` label.**

The policy is a second thing to keep in place: deleting it, or the binding,
switches protection off everywhere. It protects against accidents, not against
a cluster admin who removes it on purpose. For how cluster-settings keeps it in
place, including through `helm uninstall`, see its README.

### Keeping data: reclaim policy

`keep` stops Helm from deleting a PVC. The **reclaim policy** decides what
happens to the data when a PVC is deleted anyway, for example with
`kubectl delete pvc` or by deleting the namespace:

- **`Retain`**: the volume and its data stay. The PersistentVolume shows as
  `Released`, and an admin can recover the data or delete it deliberately.
- **`Delete`**: the volume and its data are deleted with the PVC.

Each volume gets its reclaim policy when it's created:

| Volume | Reclaim policy comes from | Chart default |
|---|---|---|
| local-path PVC | `localPath.reclaimPolicy` / `localPathDefaults.reclaimPolicy` | `Retain` |
| any other PVC | its StorageClass | whatever the class says; many, Piraeus ones included, say `Delete` |

**Table 9 — Where each volume's reclaim policy comes from, and the chart's default.**

**Check yours.** For a class, and for the volumes that already exist:

```sh
kubectl get storageclass <class> -o jsonpath='{.reclaimPolicy}{"\n"}'
kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.name,POLICY:.spec.persistentVolumeReclaimPolicy
```

**New volumes: a StorageClass with `Retain`.** A PVC can't choose a reclaim
policy itself; its StorageClass does. The
[cluster-settings](charts/cluster-settings/README.md) chart can create a class of
your own: a copy of your Piraeus class with only the reclaim policy changed
(see its README, "StorageClasses"). This chart then uses it by name:

```yaml
pvcDefaults:
  storageClassName: piraeus-retain     # all PVCs; or set it on individual ones
```

This only affects new volumes. A PVC's `storageClassName` can't be changed once
it exists, and switching an existing PVC to another class makes `helm upgrade`
fail. For volumes that already exist, change the policy directly:

**Existing volumes.** Set `Retain` on the PersistentVolume itself. This works for any volume,
whichever class created it:

```sh
kubectl patch pv <pv-name> -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

Find the PV of a PVC with
`kubectl -n <namespace> get pvc <release>--<name> -o jsonpath='{.spec.volumeName}'`.

### Local-path volumes

A PVC with `localPath` gets its own PersistentVolume, made by the chart, on one
node's disk. Two paths are involved, and they're set in different places:

```
  ON THE HOST (worker-node-1)                INSIDE THE CONTAINER
  /media/disks/logs/  <== same files ==>     /var/log/worker/
  ^ pvcs[].localPath.path                    ^ deployments[].pvcs[].mountPath
```

The host side belongs to the storage, so it's set once on the PVC. The
container side is set by each deployment that mounts it, so two deployments can
mount the same PVC at different paths.

- **Pods follow the data.** The PV is pinned to `node`, and Kubernetes only
  schedules pods using it onto that node. If the node is down or full, those
  pods wait in `Pending`. The node name must match the node's
  `kubernetes.io/hostname` label; check with
  `kubectl get nodes -L kubernetes.io/hostname`.
- **`node` is required** for both types; the install stops without it. With
  `type: local` Kubernetes itself insists on it. With `type: hostPath` it's what
  keeps the data reachable: without it, a pod restarted on another node would
  find an empty directory there and carry on, so the data would look lost
  though it's still on the first node. On a single-node cluster, write that
  node's name.
- **`type: local`** (the default) needs the directory to exist already.
- **`type: hostPath`** with `DirectoryOrCreate` creates the directory for you.
  Two differences from `local`: Kubernetes doesn't apply `fsGroup` to it, so a
  non-root pod's derived `fsGroup` can't make it writable (and `init.chown` is
  root-pod-only) — the host directory must already be owned by, or writable for,
  the pod's `runAsUser`, or mount it on a root pod with `init.chown`. And Pod
  Security doesn't block it, since pods reach it through their PVC like any other
  volume (see
  [Pod Security and the restricted switch](#pod-security-and-the-restricted-switch));
  only who may create PersistentVolumes, normally cluster admins, limits it.
- **Uninstall.** The default `reclaimPolicy: Retain` keeps the data on disk.
  Reinstalling with the same PV may need its old claim cleared first, or the PV
  deleted and recreated.

### init.script and init.chown

These two PVC settings prepare a volume **the first time it is created**. The
work runs in a Kubernetes **Job** — one per PVC, not in the app's pods — and
runs **exactly once** per volume. Once it has succeeded it is never redone, and
there is no automatic re-run; applying it again takes a deliberate manual step
(below). They are for one-time setup (skeleton files, ownership), not something
that should repeat on every pod start.

- **`init.script`**: a shell script, run **first**. The Job mounts the PVC
  at `/pvc` and sets `HOME=/pvc`, so `~` in the script means the PVC's root.
- **`init.chown`**: a numeric `"UID:GID"` (or just UID), or `true` to derive it
  from the PVC's home user; applied **second**: after the script (if any), the
  whole PVC is handed over with `chown -R`. The Job runs as **root** for this, so
  the PVC must be mounted only by root pods (`runAsUser: 0`). A PVC can set
  `init.chown` without an `init.script`.
- **`init.runAsUser`**: a numeric non-root UID the Job runs as — **only** for an
  orphan `init.script` PVC that no deployment mounts (pre-provisioning). When a
  deployment mounts the PVC, the Job's uid is derived from that deployment's
  `runAsUser`, so you don't set it. Can't be combined with `init.chown` (root).

**The order is fixed: `init.script` first, then `init.chown`.** So the script can
create files as whatever user the Job runs as, and the `chown -R` afterwards
hands everything — those new files included — to the target user.

```yaml
pvcs:
  - name: alice-home       # a ROOT pod's user home
    init:
      chown: true          # applied second: chown -R to alice (derived from her homePVC)
      script: |            # runs first (as root, since this PVC also has init.chown)
        touch ~/.hushlogin
        cp /etc/skel/.bashrc /etc/skel/.profile ~/
```

(A **non-root** pod's home needs no `init.chown`: the pod's `fsGroup` — equal to
its `runAsUser` — owns the volume, and the `init.script` Job runs as that user.)

**How it runs.** For each PVC with an `init.script` or `init.chown`, the chart
creates a Job named `<release>--<pvc>-init-<hash>` that mounts the whole PVC and
does the setup once. Every deployment that mounts the PVC also gets a tiny
**wait-gate** init container (`wait-init-<pvc>`) that does nothing but block
until `.pvc-init-done` records the current init settings, so the app never
starts on an un-initialized or half-set-up volume.
The wait-gate image is `deploymentDefaults.initWaitImage` (`busybox` by
default); the Job image is the PVC's `init.image`, which defaults to the
deployments' default image, so the script has the app's tools.

**Runs once, tracked by two markers.** The Job records its progress in two
files at the PVC root:

| Marker | Meaning |
|---|---|
| `.pvc-init-started` | a run has begun; removed when it finishes cleanly |
| `.pvc-init-done` | a run finished; holds a hash of the init settings it finished for |

**Table 10 — The two markers that track an init Job's progress.**

The names contain no chart, release or namespace, so a PVC reused by another
release is still recognised.

**To re-run `init.script`/`init.chown` on a volume** — say you changed the script
and want it applied to an existing PVC — delete **both** marker files in the PVC
*and* delete the Job, then `helm upgrade`. Nothing re-runs on its own: this is
deliberate, so a changed script never silently reprocesses a volume that already
holds data. Every outcome:

| Situation | What happens |
|---|---|
| PVC first created, init succeeds | The Job runs `init.script` then `init.chown`, writes `.pvc-init-done` with the current hash; the wait-gates unblock and the app starts. |
| Pod restart or new replica, init unchanged | `.pvc-init-done` already holds the matching hash; the Job (if it reruns at all) is a no-op and the wait-gate passes at once. Nothing is reprocessed. |
| Several pods start together on the PVC | The single per-PVC Job does the work; every pod's wait-gate blocks on the same marker. No two pods ever run the init. |
| `init.script` fails (non-zero exit) | `.pvc-init-started` is left, `.pvc-init-done` is not; the Job fails and does **not** retry (`backoffLimit: 0`). The wait-gates keep blocking, so the rollout stalls. Fix the script, delete both markers and the Job, then upgrade. |
| Job pod dies part-way (node crash) | `.pvc-init-started` present, `.pvc-init-done` absent. A fresh run **refuses** (exit 1) rather than re-run a maybe half-done volume. Inspect it, delete both markers and the Job, then upgrade. |
| You change `init.script` or `init.chown` on an already-initialized PVC | The marker hash changes, so a **new** Job is created; it finds `.pvc-init-done` holding the old hash and **refuses** (exit 1). The mounting pods roll (their wait-gate hash changed) and block on the new hash, so the rollout stalls until you delete both markers and the Job and upgrade. |
| You change only the Job's image (`init.image` or `deploymentDefaults.image`), its uid, or its nodeSelector | A new-named Job is created (the Job name covers those), but the **marker** hash is unchanged, so it finds `.pvc-init-done` still valid and exits as a **no-op** — no re-init, no stall, and the pods don't roll for init. |
| You delete both markers and the Job (script unchanged) | The next upgrade recreates the Job; with no markers it runs the init from scratch, then the wait-gates unblock. |
| You delete both markers and the Job (script changed) | The new-hash Job runs the new script from scratch; the wait-gates (new hash) unblock once it finishes. |
| PVC has pre-existing data but no markers | It counts as new, so the init runs once on it. Use non-destructive commands (`cp -n` rather than `cp`) if that matters. |
| PVC has an orphan `init.script` and no deployment mounts it | The Job runs and sets up the volume; there are no wait-gates (no pods to gate). You must set `init.runAsUser` — there is no mounting deployment to derive the uid from. |
| A non-root deployment mounts a PVC with `init.chown` | The chart stops the install: `init.chown` runs a root Job, so the PVC must be mounted only by root pods — a non-root mounter's `fsGroup` would re-chgrp (undo) the chown. For a non-root pod's home, drop `init.chown`; its `fsGroup` owns the volume. |
| A root-only-mounted PVC has an `init.script` but no `init.chown` | The chart stops the install: a script-only Job runs non-root and has no non-root mounter to take its uid from. A root pod does its own setup, or use `init.chown`. |

**Table 11 — When `init.script`/`init.chown` re-runs on a volume, and when it doesn't.**

**Which user the Job runs as.** It mirrors a deployment: the Job's root-ness and
uid follow the same model.

- With `init.chown`, the Job runs as **root** (so `chown -R` works), then hands
  the files — any the script created included — to the target user. The PVC must
  be mounted only by root pods.
- Without `init.chown` (a script-only PVC), the Job runs **non-root and
  restricted-compatible** (`runAsNonRoot`, seccomp, dropped capabilities, and an
  `fsGroup` so it can write a fresh volume). Its uid is **derived** from the PVC's
  (non-root) mounting deployment's `runAsUser` — so a script-only init Job is
  always admitted in a restricted namespace and never stalls. The only time you
  set `init.runAsUser` is an orphan PVC that no deployment mounts. See
  [Pod Security and the restricted switch](#pod-security-and-the-restricted-switch).

The init image needs `sh` and, for `init.chown`, `chown`; any normal Linux base
image has them. The wait-gate image needs only `sh` and `cat`, which `busybox`
provides.

**Network access during init.** Each init Job gets its **own** Cilium egress
policy, just like each deployment, so under default-deny its `init.script` can
still resolve names and reach the internet (`apt`, `curl`, `git clone`). The
`init.egress` block resolves over three layers, lowest to highest precedence:
`deploymentDefaults.egress` (`dns: true`, `internet: true`, and the three pod-to-pod
scopes `currentRelease`/`currentNamespace`/`cluster` all `false`) →
`pvcDefaults.init.egress` (a site-wide init default, if you set one) → the PVC's
own `init.egress` — a `{dns, internet, currentRelease, currentNamespace, cluster}`
map, same meanings and forms as a deployment's `egress` (see
[Network egress](#network-egress)). So a PVC whose init needs nothing off-box can
seal it with `init.egress: {internet: false, dns: false}`, one whose init pulls from
an in-cluster mirror can set `init.egress.cluster`, and
`pvcDefaults.init.egress.internet: false` seals every init Job by default. The
policy selects only that PVC's init-Job pods, so it never changes the app pods'
access.

### Home folder ownership: fsGroup or init.chown

A new volume's top folder is usually owned by root with mode `755`, so a normal
user can read it but not create files in it. Which fix applies follows from
whether the pod is non-root or root — you don't choose per volume:

| | `fsGroup` (non-root pod) | `init.chown` (root pod) |
|---|---|---|
| When it applies | every non-root pod (`runAsUser` ≠ 0) | a root pod's per-user homes |
| What it does | Kubernetes gives the volume's files to the pod's group (= `runAsUser`) and makes them group-writable, at every mount — automatic, nothing to set | `chown -R` once, to the exact user and group, by the init Job |
| Result | owned by root, group-writable by the user | owned by the user |
| Works with `hostPath` | no | yes |
| Set by | derived — the chart sets `fsGroup` for you | the PVC's `init.chown` (a value, or `true` to derive it) |
| Needs to run as root | no | yes (the init Job runs as root) |
| Allowed with `restricted: true` | yes | no (a root init Job; mount only by root pods) |

**Table 12 — Home-folder ownership: `fsGroup` for a non-root pod versus `init.chown` for a root pod.**

A non-root pod's volumes (homes included) are made writable automatically by the
`fsGroup` the chart derives from `runAsUser` — there is nothing to configure.
`fsGroup` also applies to ConfigMap and Secret mounts, which is how a non-root
sshd reads its host key. A **root** pod can't use `fsGroup` (one group per pod
can't serve several users, and root ignores permissions anyway), so each user's
home is chowned per-user with `init.chown`. Whether a storage driver honours
`fsGroup` varies, and when it's automatic a driver that ignores it fails
**silently** — check it for Piraeus before relying on it. See
[Your options at each level](#your-options-at-each-level).

## ConfigMaps and Secrets

The chart creates them from the `configMaps` and `secrets` lists, named
`<release>--<name>`. A deployment mounts them with its own `configMaps` and
`secrets` lists, in one of two ways:

```yaml
configMaps:
  - name: users                  # single files, each at its own path
    items:
      - { key: passwd, mountPath: /etc/passwd, mode: 0644 }
  - name: app-config             # a whole folder: every file appears in it
    mountPath: /etc/app
```

- Files are read-only. `mode` and `defaultMode` take octal values like `0600`;
  Kubernetes shows them as decimal (`384`).
- **Restarts on change.** Single files (mounted with `subPath`) never update in
  a running pod. So the chart puts a checksum of the mounted contents on each
  pod: change a ConfigMap or Secret, run `helm upgrade`, and the pods restart
  with the new files.
- **`existing: true`** mounts one made outside the chart (for example with
  `kubectl`). It's used by its exact name, and because the chart never sees its
  contents it isn't in that checksum — so the chart can't check its files or
  restart pods when it changes; restart them yourself with
  `kubectl -n <namespace> rollout restart deployment/<release>--<name>`.

**Keep secrets out of `values.yaml`.** Put your `secrets:` list in a separate
file that isn't committed, and pass it with an extra `-f secrets.yaml`.

## sshd

Every deployment runs an SSH server by default. From a few settings, the chart
generates everything sshd needs and mounts it: the login users' accounts, the
sshd config, each user's authorized keys and the host key. You only need to
provide the users' public keys and a host-key Secret, usually once for all
deployments:

```yaml
deploymentDefaults:
  sshd:
    users:
      - name: username
        authorizedKeys:
          - ssh-ed25519 AAAA... you@laptop
        homePVC: username-home              # optional: a PVC mounted at /home/username
    # host key defaults to <release>--host-key -- no setting needed. See "Host key" below

deployments:
  - test                                    # runs as uid 1000 (deploymentDefaults.runAsUser)
```

> **sshd is authorization, not identity.** sshd settings decide which keys log in
> and to which home; **who** the pod runs as is `runAsUser` (and, for a root pod,
> the deployment-level `users` list), not sshd. There is no `uid` under
> `sshd.users` — a non-root pod's one login user takes the pod's `runAsUser`, and
> a root pod's users take their uid from the identity list, matched by name.

> **One login user, unless the pod runs as root.** A non-root pod's sshd runs as
> its one login user, and a non-root sshd can only log in the user it runs as. So
> `sshd.users` must have **exactly one** user. For two or more users, run a **root
> pod** (`runAsUser: 0`) and list each identity under the deployment-level `users`
> list. A root pod rules out the `restricted` switch (see
> [Non-root or root](#non-root-or-root)). With more than one user on a non-root
> pod, the install stops with:
>
> ```
> sshd.users has 2 users, but a non-root sshd can only log in the one user it
> runs as; use a root pod (runAsUser: 0) with a deployment-level users list for
> several users
> ```

The settings, in `deploymentDefaults.sshd`. A deployment's own `sshd:` block
replaces individual fields:

| Setting | Default | Meaning |
|---|---|---|
| `enabled` | `true` | run sshd. `false`: see [Without sshd](#without-sshd) |
| `users` | one user, `username` | the login users; see below. Exactly one on a non-root pod |
| `rootAuthorizedKeys` | `[]` | root's public keys; only on a root pod (`runAsUser: 0`); on a non-root pod, keys here stop the install. None means no root login |
| `hostKeySecret` | `""` | full name of the Secret holding `ssh_host_ed25519_key`, used as-is; overrides `shortHostKeySecret` when set |
| `shortHostKeySecret` | `host-key` | short name for that Secret, prefixed with the release (`<release>--<short>`). With neither field set the host key resolves to `<release>--host-key` |
| `port` | `2222` non-root pod, `22` root pod | the port sshd listens on inside the pod |
| `service` | `{name: ssh, port: 22, portName: ssh}` | sshd's own Service; also takes `type`, `externalIPs` and `serviceName`, as in a [services](#services-and-ports) entry. Its fields are replaced one by one, so `service: {type: LoadBalancer}` keeps the name and port |
| `extraConfig` | `""` | extra sshd config lines; see [sshd config](#sshd-config) |

**Table 13 — Settings for a deployment's `sshd` block.**

Each entry in `sshd.users` is login config only:

| Setting | Default | Meaning |
|---|---|---|
| `name` | required | the user's name (`ssh alice@…`): lowercase letters, digits, `_` and `-`. Its uid is `runAsUser` (non-root pod) or the matching `users` entry's `uid` (root pod); the group is the same number |
| `authorizedKeys` | `[]` | the user's public keys; each user logs in only with their own |
| `homePVC` | none | a PVC from the `pvcs` list to mount at `/home/<name>` |

**Table 14 — Settings for each `sshd.users` entry.**

**Several users need a root pod** (see the note above): set `runAsUser: 0`, list
each identity under the deployment-level `users`, and give its login config under
`sshd.users`, matched by name. For example:

```yaml
runAsUser: 0                             # root pod: needed for more than one user
restricted: false                        # root needs this
users:                                   # the identity list (name + uid)
  - {name: username, uid: 1000}
  - {name: alice,    uid: 1001}
sshd:
  users:                                 # login config, matched by name
    - {name: username, authorizedKeys: [ssh-ed25519 AAAA... username@laptop], homePVC: username-home}
    - {name: alice,    authorizedKeys: [ssh-ed25519 AAAA... alice@laptop],    homePVC: alice-home}
```

Lists replace rather than merge: a deployment that sets `users` or `sshd.users`
gets exactly its own list, and the same goes for `authorizedKeys` and
`rootAuthorizedKeys`.

**sshd's Service.** sshd gets a Service of its own,
`<release>--<deployment>-ssh`, separate from the deployment's `services` list,
so it can have its own type (say `LoadBalancer`) while the others stay inside
the cluster. Clients connect to its port 22 (`sshd.service.port`), whichever
port sshd uses inside the pod:

```yaml
sshd:
  service:
    type: LoadBalancer
```

### Non-root or root

The two modes differ in which user the pod (and so sshd) runs as, which follows
directly from `runAsUser`: `0` is a root pod, anything else is non-root. There is
no `sshd.root` flag. How the home folder becomes writable (`fsGroup` or
`init.chown`) follows from that too.

| | non-root pod (`runAsUser` ≠ 0) | root pod (`runAsUser: 0`) |
|---|---|---|
| sshd runs as | its one login user (uid = `runAsUser`) | root |
| Port inside the pod | 2222 (ports below 1024 need root) | 22 |
| Login users | exactly one: a non-root sshd can only log in the user it runs as | any number (listed under the deployment's `users`) |
| Who can log in | only that user | every user in `users`, and root if `rootAuthorizedKeys` has keys |
| `runAsGroup`, `fsGroup` | derived: both are `runAsUser`, set automatically | none: root ignores file permissions |
| Volume ownership | the pod's `fsGroup` (= `runAsUser`) owns mounted volumes | `init.chown` per PVC (root can chown) |
| Host key mounted as | `0640`, readable by the user through `fsGroup` | `0600` (a root sshd refuses a group-readable key) |
| `/etc/shadow` | not mounted (a non-root sshd can't read it) | generated, with `*` for every account |
| Start command | the start-up check, then `sshd -D -e` | creates `/run/sshd` (which a root sshd insists on), then the start-up check, then `sshd -D -e` (see [sshd start-up check](#sshd-start-up-check)) |
| `restricted: true` | works | not possible: set `restricted: false` |

**Table 15 — Non-root pod versus root pod, across each aspect.**

**Root login** uses `PermitRootLogin prohibit-password`: root may log in with a
key, never a password. It's only set on a root pod with at least one key in
`rootAuthorizedKeys`; otherwise the config says `PermitRootLogin no`.

**Why root mode needs the shadow file.** A root sshd with PAM off refuses any
account whose `/etc/shadow` entry is locked (`!`), even with a valid key. Users
created with `useradd` get exactly that entry. The generated file marks every
account with `*` (no password, but not locked). A non-root sshd can't read
`/etc/shadow` at all, so it never hits this.

**`/run/sshd`.** A root sshd refuses to start without it, or if it's writable by
others. The start command creates it (root-owned, mode `0755`) and does nothing
if it already exists, so an image that creates it (`mkdir /var/run/sshd` in a
Debian or Ubuntu Dockerfile, where `/var/run` is `/run`) works too.

Both modes were checked end to end against a real OpenSSH 9.6: the generated
files installed at their mount paths and modes, sshd started with the rendered
command, and logins tried. In non-root mode `username` logs in and root is refused.
In root mode both `username` and root log in.

### What's generated

For each deployment with sshd enabled, the chart creates a ConfigMap,
`<release>--<deployment>-sshd`, and mounts its files:

| File | Mounted at | Contents |
|---|---|---|
| `passwd` | `/etc/passwd` (`0644`) | the system accounts sshd and the image need (`root`, `_apt`, `nobody`, `sshd`), plus every login user |
| `group` | `/etc/group` (`0644`) | `root`, `tty`, `nogroup`, plus each group the users use (a shared one once) |
| `shadow` | `/etc/shadow` (`0600`), root mode only | `*` for every account |
| `00-k8s.conf` | `/etc/ssh/sshd_config.d/00-k8s.conf` (`0644`) | the sshd config |
| `keys-<name>` | `/etc/ssh/authorized_keys/<name>` (`0644`), one per user | that user's public keys |
| `root-keys` | `/etc/ssh/authorized_keys/root` (`0644`), root login only | root's public keys |

**Table 16 — The files sshd generates, where they mount, and their contents.**

Plus the host key, from the host-key Secret (see [Host key](#host-key)), at
`/etc/ssh/host_keys/ssh_host_ed25519_key`, and each user's `homePVC`, if set,
at their `home`. The generated `/etc/passwd` and `/etc/group` replace the
image's, so accounts the image defines beyond these aren't there; mount your
own files over them if you need more (see [Overriding parts](#overriding-parts)).

Editing a setting changes the ConfigMap, and `helm upgrade` then restarts the
pods with the new files.

### Host key

sshd's host key must stay the same across restarts, or clients warn that the
host key changed. So it's kept in a Secret, named one of two ways:

- `sshd.shortHostKeySecret` is a **short** name the chart prefixes with the
  release, `<release>--<short>`. It defaults to `host-key`, so with nothing set
  the host key resolves to `<release>--host-key`.
- `sshd.hostKeySecret` is a **full** Secret name used as-is — point it at any
  Secret, including a shared or external one. When set, it wins over
  `shortHostKeySecret`.

Either way the chart mounts the Secret's `ssh_host_ed25519_key` entry. The
zero-config default, `<release>--host-key`, is exactly the name the chart gives
a `host-key` entry in your `secrets` list (Option 1), so that case needs no sshd
settings at all.

**Option 1: in your secrets file.** Make a key:

```sh
ssh-keygen -t ed25519 -N '' -f ssh_host_ed25519_key
```

and paste the private key into your secrets file:

```yaml
secrets:
  - name: host-key
    stringData:
      ssh_host_ed25519_key: |
        -----BEGIN OPENSSH PRIVATE KEY-----
        ...
        -----END OPENSSH PRIVATE KEY-----
```

Every line of the key must be indented the same, and deeper than
`ssh_host_ed25519_key:`. The `|` keeps the line breaks, which the key needs, and
YAML removes the shared indentation, so the Secret gets the file exactly. A
line indented less ends the block early and breaks the key. This prints the
file with 8 spaces added, ready to paste at the depth above:

```sh
sed 's/^/        /' ssh_host_ed25519_key
```

Don't put comment lines between `ssh_host_ed25519_key: |` and the key: inside
the `|` block they'd become part of the key.

The chart names this Secret `<release>--host-key`, which is exactly what the
default `shortHostKeySecret: host-key` resolves to, so you need **no**
`hostKeySecret` pointer — leave both fields unset and sshd finds it.

Your "secrets file" here is a **separate values file you don't commit** — it
holds a private key. Keep it out of `values.yaml` and pass it with an extra
`-f secrets.yaml` (see [ConfigMaps and Secrets](#configmaps-and-secrets)), or
use Option 2 below, which never writes the key into a values file at all.

**Option 2: a Secret made straight from `ssh-keygen`.** The key is never in a
file you keep:

```sh
d=$(mktemp -d) && ssh-keygen -q -t ed25519 -N '' -C '' -f "$d/key" &&
kubectl -n <namespace> create secret generic new-yankee-workshop--host-key \
  --from-file=ssh_host_ed25519_key="$d/key"; rm -rf "$d"
```

The example names the Secret `new-yankee-workshop--host-key` — the
`<release>--host-key` default — so sshd finds it with no settings at all. To use
any other name, point `hostKeySecret` at that full name:

```yaml
deploymentDefaults:
  sshd:
    hostKeySecret: my-host-key-secret   # full name, used as-is
```

*Why the temporary folder:* it's hard to do without one. `ssh-keygen` only
writes keys to files. Given `-f /dev/stdout`, it asks `Overwrite (y/n)?` on
that same output, so the question ends up inside the key, and it still tries
to write the public key to a second file (`/dev/stdout.pub`). The folder is
deleted as soon as the Secret is made.

Things to get right with Option 2:

1. **Same namespace.** `-n <namespace>` must be the namespace the chart is
   installed into; pods can only mount Secrets from their own namespace.
2. **Create it before installing.** Until it exists, the pod waits in
   `ContainerCreating` with a "secret not found" event.
3. **Matching names.** Name the Secret `<release>--host-key` to rely on the
   default, or set `hostKeySecret` to whatever full name you used; the file
   name in `--from-file` is `ssh_host_ed25519_key`, which the chart looks for.
4. **Remove `host-key`** from your `secrets` list, if it's there, so the chart
   doesn't also make an unused Secret.
5. **Restart after replacing the key yourself.** The chart can't see inside a
   Secret it didn't make, so it won't restart pods when it changes:
   `kubectl -n <namespace> rollout restart deployment/<release>--test`.

Helm doesn't manage a Secret made this way, so `helm uninstall` leaves it, and
the host key stays the same if you reinstall.

### Overriding parts

Anything a deployment sets itself wins over what the sshd settings generate,
wherever that can work. The chart stops only on combinations that can't:

| A deployment sets its own… | Result |
|---|---|
| `command` or `args` | used instead of the sshd start command, which also skips the [start-up check](#sshd-start-up-check); sshd then runs only if your command starts it. On a root pod, creating `/run/sshd` is also up to you |
| `sshd.port` | sshd listens on that port: the generated config, the container port and sshd's Service all follow it |
| `runAsUser` | decides who the pod (and sshd) runs as: `0` = root pod (many users), non-zero = non-root pod (its one login user). The login user's uid is this number; there is no mismatch to reconcile |
| a mount at one of the generated paths (say its own `/etc/passwd` from a ConfigMap) | its own is mounted, and the generated file is skipped |
| a mount of a user's `homePVC`, or anything at a user's `/home/<name>` | its own is kept, and that home mount is skipped |

**Table 17 — What overriding each `sshd` part does.**

The install also stops if `rootAuthorizedKeys` has keys on a non-root pod (keys
inherited from `deploymentDefaults.sshd` count too; set `rootAuthorizedKeys: []`
on such a deployment), or if `sshd.users` is empty, has more than one user on a
non-root pod, or has a user whose `name` isn't a Linux
user name (or was read by YAML as true/false), is listed twice, is a generated
system account or group (`root`, `_apt`, `nobody`, `sshd`, `tty`, `nogroup`; root
logs in with `rootAuthorizedKeys`), resolves to a system uid (`42`, `100`, `65534`)
via `runAsUser`, carries a removed field (`uid`/`gid`/`group`/`home`/`shell` — the
old public-keys field `keys` is now `authorizedKeys`), or — on a root pod — is not
in the deployment's `users` identity list.

### sshd config

The generated `00-k8s.conf`, for non-root mode:

```
Port 2222
HostKey /etc/ssh/host_keys/ssh_host_ed25519_key
PidFile /tmp/sshd.pid
AuthorizedKeysFile /etc/ssh/authorized_keys/%u
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
UsePAM no
```

In root mode `Port` is 22, and `PermitRootLogin` is `prohibit-password` when
root has keys.

- **`extraConfig` comes first.** sshd keeps the first value it reads for each
  setting, so lines in `sshd.extraConfig` are written above the generated ones
  and win over them:

  ```yaml
  sshd:
    extraConfig: |
      ClientAliveInterval 60
      AllowTcpForwarding no
  ```

- **An extra file, not a replacement.** `00-k8s.conf` is mounted as one more
  file in `/etc/ssh/sshd_config.d/`. The image's own `sshd_config`, and any
  other files in that folder, stay as they are, so everything not set here
  (such as the `Subsystem sftp` line, whose path differs between distributions)
  keeps the image's default.
- **Why the drop-in wins.** Debian's and Ubuntu's `sshd_config` includes
  `sshd_config.d/*.conf` at the very top, before its own `UsePAM yes`. If your
  image's `sshd_config` puts that `Include` lower down, or has none, its own
  settings win.
- **Why `00-`.** Files in `sshd_config.d` are read in name order, so a file
  that sorts earlier wins on any setting it also sets. Some Ubuntu images ship
  `50-cloud-init.conf`, which can set `PasswordAuthentication yes`. The `00-`
  prefix puts this file first.
- **Check what sshd actually uses,** inside the container:

  ```sh
  sshd -T | grep -i -e port -e usepam -e permitrootlogin
  ```

- **Why `UsePAM no`.** With PAM on, its account check reads `/etc/shadow`, which
  a non-root sshd can't. With PAM off, sshd does its own simpler checks.
- **`sudo`.** Other programs read `/etc/shadow` too (`sudo`, `su`, `passwd`,
  `cron`). On a non-root pod there's no shadow file for the user; if the user
  ever needs `sudo`, run a root pod (`runAsUser: 0`, whose generated shadow file
  has a `*` entry) and add `NOPASSWD` in sudoers, since the user has no password.
- **`PidFile`** points at `/tmp` because a normal user can't write `/run`.

### sshd start-up check

The chart's sshd settings live in one extra file, `00-k8s.conf`, next to the
image's own sshd configuration, which the chart doesn't control. Several things
in an image can stop that file from taking effect, and sshd still starts
normally when they do, so nothing looks wrong: it simply runs with other
settings than the ones the chart wrote. The start-up check turns that into a
pod that refuses to start, with a message saying which setting is off.

**What it guards against.** Each of these was reproduced against a real
OpenSSH 9.6, and each stops sshd before it accepts a single connection:

| Case | What would happen without the check | What the check reports |
|---|---|---|
| The image's `sshd_config` sets something **before** its `Include` line (e.g. `PasswordAuthentication yes`) | sshd keeps the first value it reads, so the image's value wins: password login back on | `passwordauthentication is 'yes', but the chart set 'no'` |
| The image's `sshd_config` has **no `Include` line** for `sshd_config.d` (common outside Debian and Ubuntu, e.g. some Alpine images) | `00-k8s.conf` is never read, so none of the chart's settings apply: wrong port (the Service points at nothing), PAM on, password login possible | `sshd -T reported an error: … no hostkeys available` (sshd falls back to host keys it can't read), plus a hint about the `Include` line |
| An **older OpenSSH** (before 8.2), which doesn't understand `Include` | the same as above | the same as above |
| The image's `sshd_config` sets its own **`Port`** before the `Include` line | `Port` lines add up, so sshd listens on the image's port too (and a non-root sshd can't bind port 22 at all) | `sshd would listen on port(s) 22 2222, but the chart set only 2222` |
| **Another file** in `sshd_config.d` sorts before `00-k8s.conf` (e.g. `00-aaa.conf` with `UsePAM yes`) | that file's settings win | `usepam is 'yes', but the chart set 'no'` |
| A **later image update** brings any of the above | a box that worked last month quietly changes behavior | whichever of the above applies |

**Table 18 — What each network-policy check guards against, and what it reports.**

**How it works.** The start command runs a short script (generated, visible
in the Deployment's `args`) before sshd:

1. In root mode, it creates `/run/sshd`, which `sshd -T` also needs.
2. It runs `sshd -T`, which prints the settings sshd will actually use after
   reading every config file. If that fails (a config error, or no usable host
   key), it stops with sshd's own message.
3. It compares those settings with what the chart generated: the port (which
   must be the **only** port), the host key (which must be among sshd's host
   keys), `UsePAM no`, `PasswordAuthentication no`,
   `KbdInteractiveAuthentication no`, `AuthorizedKeysFile`, `PidFile`, and
   `PermitRootLogin` (`no`, or `prohibit-password` when root may log in,
   which some sshd versions print as `without-password`).
4. If everything matches, it prints `sshd config check passed` and starts sshd
   exactly as before.

**When it fails**, the container exits before sshd starts, and Kubernetes keeps
restarting it (`CrashLoopBackOff`). The reason is in its log:

```sh
kubectl -n <namespace> logs deploy/<release>--<deployment>
# sshd config check failed: passwordauthentication is 'yes', but the chart set 'no'
#   The chart's sshd settings are in /etc/ssh/sshd_config.d/00-k8s.conf. Check that
#   the image's /etc/ssh/sshd_config has an Include line for sshd_config.d, ...
```

Fix the image (move or add its `Include` line, remove the conflicting file or
setting), or set the value you actually want with `sshd.extraConfig`.

**What it doesn't check:**

- **Settings in `extraConfig`.** Those are chosen on purpose, so the check skips
  them. With `extraConfig: "PasswordAuthentication yes"`, sshd starts with
  password login on, as asked.
- **Settings an older sshd doesn't report.** Some versions name some options
  differently; a setting `sshd -T` doesn't print is noted in the log and
  skipped rather than failing.
- **Anything outside the sshd config,** such as whether the users and keys are
  right. The chart generates those itself.
- **A deployment's own `command` or `args`,** which replace the generated start
  command and so the check with it.

It costs a few milliseconds per start.

### Without sshd

With `sshd.enabled: false`, nothing sshd-related is generated or mounted, and
unless the deployment (or `deploymentDefaults`) sets a `command` or `args`, the
container runs a command that just keeps it running:

```yaml
command:
  - bash
args:
  - -c
  - trap 'date; echo SIGTERM_received; exit 0' SIGTERM SIGINT; sleep infinity & wait
```

It waits until Kubernetes stops the pod, then prints the time and exits
cleanly instead of being killed after the grace period. You can still get a
shell with `kubectl exec`. A `command` or `args` of the deployment's own is used
instead, as always. The deployment's `services` still apply; with none, it
gets no Service and its container declares no ports.

## Debugging as root

The `test` deployment runs as `username`, but you can attach a temporary root
container to a running pod without changing the chart (needs `kubectl` 1.30 or
newer). A namespace enforcing the restricted level refuses a root debug
container; see [Your options at each level](#your-options-at-each-level) for
the non-root version.

```sh
cat > root.yaml <<'EOF'
securityContext: {runAsUser: 0, runAsGroup: 0, runAsNonRoot: false}
EOF

pod=$(kubectl -n <namespace> get pod -o name \
  -l app.kubernetes.io/instance=<release>,app.kubernetes.io/name=test | head -1)
kubectl -n <namespace> debug -it "$pod" --image=busybox --target=test \
  --custom=root.yaml
```

- `--target=test` shares the `test` container's processes, so `ps` shows sshd.
  As root, that container's files, mounts included, are under
  `/proc/<sshd pid>/root/`.
- The debug container is removed when the pod restarts.
- `--custom` is what makes it root; `--profile=sysadmin` makes a container
  privileged but doesn't change its user.

## Pod Security and the restricted switch

Kubernetes can check every pod against one of three standard rule sets, called
Pod Security levels. Each namespace chooses its level with a label:

| Level | What it allows |
|---|---|
| **privileged** | anything; the default for a namespace without a label |
| **baseline** | most normal workloads; blocks clearly dangerous things like privileged containers or host networking. Running as root is allowed. |
| **restricted** | only pods that state they're harmless: no root, no privilege escalation, no special kernel capabilities, a syscall filter |

**Table 19 — The three Pod Security levels and what each allows.**

This chart defaults to **restricted** (`restricted: true`), so its pods fit a
restricted namespace as they are. Features that need root — `init.chown` and the
root debug container — need `restricted: false`, which a **privileged** or
**baseline** namespace allows.

### Which level does your namespace use?

```sh
kubectl get namespace <namespace> --show-labels
```

Look for `pod-security.kubernetes.io/enforce=<level>`. No such label means
privileged, unless your cluster's admins set a stricter default for all
namespaces.

If a level rejects a pod, `helm install` still succeeds, which makes it
confusing: Helm creates the Deployment, but its pods are refused a moment later
and never appear. The reason is in the ReplicaSet's events:

```sh
kubectl -n <namespace> describe replicaset -l app.kubernetes.io/instance=<release>
# Warning  FailedCreate  ... violates PodSecurity "restricted:latest": ...
```

### What the switch adds

It's on by default for every deployment. Turn it off for one that needs root:

```yaml
deployments:
  - name: legacy
    restricted: false       # this one needs root; the others stay restricted
```

With `restricted: true`, the chart adds these settings, which the restricted
level requires and which aren't set otherwise:

| Setting | Where | Meaning |
|---|---|---|
| `runAsNonRoot: true` | pod | Kubernetes refuses to start any container as root |
| `seccompProfile: {type: RuntimeDefault}` | pod | every container gets the container runtime's standard syscall filter |
| `allowPrivilegeEscalation: false` | every container (main and init) | a process can't gain privileges; setuid programs like `sudo` and `su` stop working |
| `capabilities: {drop: [ALL]}` | every container (main and init) | no special kernel capabilities |

**Table 20 — What the restricted switch sets on each pod.**

Your `runAsUser` is used as usual, and the derived `runAsGroup` and `fsGroup`
(both equal to `runAsUser`) are set on every non-root pod whether or not the
switch is on. With the switch off, none of these four restricted settings are
added.

The chart's volumes are all allowed by the restricted level: PVCs, ConfigMaps
and Secrets. A local-path PVC is fine too, because the pod only refers to the
PVC; the `hostPath` PersistentVolume behind it isn't checked.

### What the switch refuses

Some settings could never pass. Instead of letting `helm install` succeed and the
pods be silently rejected, the chart stops the install with an error:

| Situation | Why it can't pass | Error tells you to |
|---|---|---|
| `runAsUser: 0` | root is forbidden | use a normal user, or `restricted: false` |
| a mounted PVC has `init.chown` | `init.chown` needs a root init Job, so the PVC must be mounted only by root pods — and a `restricted` pod is non-root | drop `init.chown` (the non-root pod's `fsGroup` owns the volume), or make it a root pod with `restricted: false` |

**Table 21 — What the restricted switch refuses, and what the error tells you to do.**

`runAsUser` is required on **every** deployment (not only restricted ones), so
there is no "image's `USER` decides" case to guard against — the image's `USER`
never decides anything. Everything else a non-root pod needs (the group, the
`fsGroup` that owns its volumes, a hardened `init.script` Job) is derived from
`runAsUser`, so a restricted pod with an `init.script` PVC just works: the Job
runs non-root at the pod's uid and is admitted. See
[Which user the Job runs as](#initscript-and-initchown).

The chart can only refuse what it sees in your values. It can't read the
namespace's enforce level, so the reverse mismatch — a `restricted: false`
deployment in a namespace that enforces `restricted` — isn't caught here;
Kubernetes rejects the pod at admission instead (`helm install` succeeds, but no
pod appears; diagnose with the `describe replicaset` above). Set `restricted:
true`, or install that deployment in a namespace that allows root.

### Your options at each level

| Need | privileged / baseline namespace | restricted namespace |
|---|---|---|
| Run as a normal user | `runAsUser` (required everywhere) | `runAsUser` (required, not 0); `restricted: true` is the default |
| Make a volume writable for that user | automatic: the non-root pod's derived `fsGroup` owns it. A root pod uses `init.chown` | automatic: the derived `fsGroup` owns it (root pods / `init.chown` aren't available here) |
| Run a one-time `init.script` | yes — the per-PVC init Job runs it (as root when the PVC has `init.chown`, else non-root at the mounting deployment's `runAsUser`) | yes — a script-only Job runs non-root at the mounting deployment's `runAsUser` and is admitted automatically; `init.chown` (a root Job) isn't allowed |
| Debug a running pod | root debug container ([Debugging as root](#debugging-as-root)) | non-root debug container, below |

**Table 22 — Your options for each need, by namespace Pod Security level.**

**Debugging in a restricted namespace.** The debug container must meet the same
rules, so it runs as the pod's user rather than root. It takes the user and
syscall filter from the pod, and needs the other two settings in its own file:

```sh
cat > restricted.yaml <<'EOF'
securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
EOF

kubectl -n <namespace> debug -it "$pod" --image=busybox --target=test \
  --custom=restricted.yaml
```

It can see the `test` container's processes, but as a normal user it may not be
able to read that container's files through `/proc/<pid>/root/`.

### sshd in a restricted namespace

The default non-root sshd fits the restricted level as it is: it runs as the
login user (uid 1000) on port 2222, and `restricted: true` is already the
default. The `test` example's `username-home` PVC needs no special handling:

- Its home folder is made writable for `username` automatically — the pod's
  derived `fsGroup` (= `runAsUser`, 1000) owns the volume (root-owned and
  group-writable; see
  [Home folder ownership](#home-folder-ownership-fsgroup-or-initchown)).
- Its `init.script` Job runs non-root as `username` (uid 1000, derived from the
  mounting deployment), so it is admitted under restricted with nothing to set.

A **root** pod (`runAsUser: 0`) can't be used there: restricted forbids root, so
the install stops with an error.

Running as a normal user, sshd needs no capabilities. This was checked with a
real OpenSSH 9.6 running as UID 1000 with privilege escalation blocked and
every capability removed: key login works. The one part that couldn't be
tested outside a cluster is the `RuntimeDefault` syscall filter, which comes
from your cluster's container runtime; sshd normally runs fine under it, but
confirm with a test login.

### Trying it out safely

Kubernetes can warn instead of refusing, which is a good way to see what would
fail before a namespace enforces anything:

```sh
kubectl label namespace <namespace> pod-security.kubernetes.io/warn=restricted
```

New pods that wouldn't meet the restricted level then produce a warning when
they're created (for example during `helm upgrade`), but still start.

## Time zone

Each container's time zone is set with the `TZ` environment variable, with a
default of `America/New_York` on every deployment. Override it per deployment,
or turn it off:

```yaml
deploymentDefaults:
  timezone: Europe/London        # all deployments

deployments:
  - name: api
    timezone: UTC                # just this one
  - name: raw
    timezone: ""                 # don't set TZ; the image's own default (UTC)
```

`timezone` is a tz database name (`America/New_York`, `Europe/London`,
`Asia/Tokyo`, and so on). It sets `TZ` on the deployment's main container only,
so the image needs its time-zone data (`tzdata`) for the name to resolve — the
`toolbox` image installs it. `timezone: ""` leaves `TZ` unset, and the
container keeps its own default (usually UTC).

Setting the zone here, rather than baking it into the image, keeps one image
usable across time zones.

## Names

The release name (`new-yankee-workshop` above) is chosen at install time and keeps
installs apart. Objects are named from it:

| Object | Name | Example (release `new-yankee-workshop`) |
|---|---|---|
| Deployment, PVC, ConfigMap, Secret | `<release>--<name>` | `new-yankee-workshop--test` |
| Service | `serviceDefaults.name` pattern, default `{release}--{deployment}-{service}`, or the entry's `serviceName` | `new-yankee-workshop--test-ssh` |
| PersistentVolume (local-path) | `<namespace>--<release>--<pvc>` (PVs aren't per-namespace) | `default--new-yankee-workshop--home` |
| Container | the deployment entry's name | `test` |
| Pod hostname (single-replica) | `<namespace>--<release>--<deployment>`, 63-char cap | `default--new-yankee-workshop--test` |

**Table 23 — How each object is named, with examples for release `new-yankee-workshop`.**

Entry names must be valid Kubernetes names — lowercase letters, digits and
`-`, 63 characters or fewer — otherwise the chart stops with an error (the
name is also used as a label value, which Kubernetes does not truncate).
Keep the release name short too, since names become `<release>--<name>`.
The pod hostname — the shell-prompt name on a single-replica deployment — is
`<namespace>--<release>--<deployment>`, also a 63-character DNS label, so the
namespace counts against that budget too: if it goes over 63 characters the
install stops with a "shorten the name (or the release/namespace)" error.
Quote names that
YAML would read as something else: unquoted `on`, `off`, `yes`, `no`, `true`
and `false` become true/false, so write `name: "on"`. The chart stops with an
error if it gets one unquoted. The Service name
pattern can use `{release}`, `{deployment}`, `{service}` and `{namespace}`; if
two Services would get the same name, the chart stops with an error.
ConfigMaps and Secrets made outside the chart are used by their exact name (see
[`existing: true`](#configmaps-and-secrets)).

## Turning a deployment off

Set its `replicas` to `0` and run `helm upgrade`:

```yaml
deployments:
  - name: test
    replicas: 0      # no pods; everything else stays
```

Kubernetes stops the deployment's pods, and nothing else changes: the
Deployment, its Service, its PVCs (with their data), ConfigMaps and Secrets all
stay. To turn it back on, set `replicas` back (or remove the line to use
`deploymentDefaults.replicas`) and run `helm upgrade` again. The `init.script`
marker is still on the volume, so nothing is set up twice.

While it's off, the Service still exists but nothing answers, so connections
to it fail.

Deployments are on by default (`deploymentDefaults.replicas: 1`), so you only
mention `replicas` on the ones you want off.

There are other ways to switch something off, with different results:

| Method | Pods | Deployment and Service | PVCs and data | Lasts |
|---|---|---|---|---|
| `replicas: 0` in your values | stopped | kept | kept | until you change it |
| remove the entry from `deployments` | deleted | deleted | kept (PVCs are in their own `pvcs` list) | until you add it back |
| remove the PVC from `pvcs` too | deleted | deleted | PVC deleted; with most storage classes the data goes with it | permanent |
| `kubectl scale deployment/<release>--<name> --replicas=0` | stopped | kept | kept | until a later `helm upgrade` or `helm rollback`, which may set it back |

**Table 24 — Ways to turn a deployment off, and what each keeps or deletes.**

`replicas: 0` is the one to use for "off for now": it's recorded in your values
file, so a later `helm upgrade` won't quietly turn the deployment back on, the
way it might undo a `kubectl scale`.

## Known limitations

- **Setting names aren't checked.** A misspelled setting is ignored and its
  default used; see [Checking values](#checking-values).
- **`existing: true`** ConfigMaps and Secrets are made outside the chart, so
  (unlike chart-managed ones) they aren't in the restart checksum — changing
  them won't roll the pods — and their file keys aren't checked.
- **`fsGroup`** doesn't apply to `hostPath` volumes, and storage drivers vary in
  honouring it.
