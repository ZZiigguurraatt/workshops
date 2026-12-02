# Signing keys for third-party apt repos

`images/toolbox.Dockerfile` installs `gh`, `helm`, and `kubectl`
from their own apt repositories. The repo signing keys are
**committed here** and `COPY`ied into the image, so the build trusts
a key you have checked (below) — not an unverified download that
could be tampered with in transit.

These keys are already committed here, so you don't normally fetch
them. The steps below are how they were obtained — re-run them only
to refresh a key (for example to track a different kubectl minor
release) or to add a new one:

    # gh -- already a BINARY gpg keyring, save verbatim as .gpg
    wget -qO githubcli-archive-keyring.gpg \
      https://cli.github.com/packages/githubcli-archive-keyring.gpg

    # kubectl -- ASCII-armored key for the pinned minor release (v1.37), save as .asc
    wget -qO kubernetes-apt-keyring.asc \
      https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key

    # helm -- ASCII-armored key, save as .asc
    wget -qO helm.asc \
      https://packages.buildkite.com/helm-linux/helm-debian/gpgkey

Confirm each file's encoding matches its extension (apt infers the
format from the extension: `.gpg` = binary, `.asc` = ASCII-armored):

    file   githubcli-archive-keyring.gpg   # binary OpenPGP key
    head -1 kubernetes-apt-keyring.asc      # -----BEGIN PGP PUBLIC KEY BLOCK-----
    head -1 helm.asc                        # -----BEGIN PGP PUBLIC KEY BLOCK-----

Verify each key's fingerprint against the value its project publishes
before trusting it -- a key committed here is trusted until you
replace it:

    gpg --show-keys githubcli-archive-keyring.gpg
    gpg --show-keys kubernetes-apt-keyring.asc
    gpg --show-keys helm.asc

- gh: fingerprint shown at <https://cli.github.com/packages>
- kubectl: the `isv:kubernetes` OBS key, via <https://pkgs.k8s.io>
- helm: in the "From Apt" section of <https://helm.sh/docs/intro/install/>

## kubectl is pinned to a specific minor release

The kubectl apt repo URL pins a single Kubernetes minor release
(currently `v1.37`); it does not follow newer ones. To track a
different minor release, change `v1.37` in BOTH
`images/toolbox.Dockerfile` (the `kubernetes.list` deb line) and the
`Release.key` URL above, then re-fetch `kubernetes-apt-keyring.asc`.
kubectl is supported within one minor release of your cluster's
control plane, so match it to your cluster.

Each minor release's repo has its own signing key: `pkgs.k8s.io` is
hosted on the OpenSUSE Build Service, which signs each repo (one per
minor release) separately, so a new minor release means a new key —
an artifact of the hosting, not a deliberate rotation. There's no
long-lived root behind them, so trust rests on HTTPS to `pkgs.k8s.io`
plus the fingerprint you check at each bump. To skip the churn,
install `kubectl` from a checksum- or cosign-verified binary from
`dl.k8s.io` instead of apt, which drops the apt signing key entirely.

## Build context

The `COPY keys/...` lines are relative to the Docker **build context**,
not the Dockerfile's location. `build-images` uses the `images/`
directory as the context, so `keys/` (that is, `images/keys/`) sits at
the context root. If you build with a different context directory, place
`keys/` at that context's root.
