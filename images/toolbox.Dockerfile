FROM ubuntu:24.04@sha256:261d8cb462e9e7dba34577fd5e443220b1d9cc650157958bbab4523a5c5124e2

# ubuntu:24.04 ships a default user at uid 1000, which collides with the workshops
# chart's login user (also uid 1000). The container runtime merges that user's
# image /etc/group memberships (adm, sudo, dialout, ...) onto the pod's uid-1000
# process; because the chart then mounts its own generated /etc/group, those GIDs
# show up unnamed in every shell -- "groups: cannot find name for group ID
# 4/27/...". Removing the user leaves uid 1000 with no image group memberships to
# merge, so the process is clean. We delete by UID (1000), not by name, since the
# collision is the uid -- this still catches it if a future base image renames the
# default user. The || true keeps the build working when uid 1000 is already free
# (nothing to delete).
#
# On a new enough cluster this could be handled without touching the image, via
# securityContext.supplementalGroupsPolicy: Strict, which tells the runtime NOT
# to pull any groups from the image /etc/group (only fsGroup / supplementalGroups
# / runAsGroup are attached). But that needs BOTH a new enough Kubernetes
# (feature: alpha 1.31, beta 1.33, GA 1.35) AND a new enough container runtime
# (containerd >= 2.0 / CRI-O >= 1.31); older runtimes like containerd 1.7.x do
# NOT support it (the node reports an empty .status.features). So it is not an
# option everywhere yet -- this image fix needs neither and works on any runtime.
RUN userdel -r "$(getent passwd 1000 | cut -d: -f1)" 2>/dev/null || true

# Install ca-certificates FIRST, before adding the HTTPS third-party apt repos below.
# The base Ubuntu repos are plain HTTP, so this step needs no CA bundle; without it the
# minimal base image has no trusted roots and apt-get update fails EVERY HTTPS repo with
# "Certificate verification failed: the certificate issuer is unknown".
RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates && \
    rm -rf /var/lib/apt/lists/*

###########################
# install useful tools
###########################

# first add gpg signing keys and apt repositories for gh, helm, and kubectl

# NOTE: the kubectl repo URL pins one Kubernetes MINOR (v1.37, newest
# stable at time of writing) and does NOT auto-track newer minors.
# Change the vX.YY in both the deb line below and the key's
# source path to match your cluster, then re-fetch that key.
COPY keys/githubcli-archive-keyring.gpg /etc/apt/keyrings/githubcli-archive-keyring.gpg
COPY keys/kubernetes-apt-keyring.asc    /etc/apt/keyrings/kubernetes-apt-keyring.asc
COPY keys/helm.asc                      /etc/apt/keyrings/helm.asc
RUN chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
               /etc/apt/keyrings/kubernetes-apt-keyring.asc \
               /etc/apt/keyrings/helm.asc && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list && \
    echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.asc] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /' > /etc/apt/sources.list.d/kubernetes.list && \
    echo 'deb [signed-by=/etc/apt/keyrings/helm.asc] https://packages.buildkite.com/helm-linux/helm-debian/any/ any main' > /etc/apt/sources.list.d/helm.list


# The fzf key bindings require `yes|unminimize` to be run before apt
# commands because the bash script that is sourced below is in a `doc`
# directory and apt won't install the docs directory because this ubuntu image
# has  dpkg config that excludes /usr/share/doc and /usr/share/man from
# package installs
RUN yes|unminimize

# now install everything
RUN apt-get update && \
    apt-get upgrade -y && \
    apt-get install -y --no-install-recommends \

    # networking related
    dnsutils \
    iproute2 \
    traceroute \
    iputils-ping \
    netcat-openbsd \
    wget \
    curl \
    ssh \

    # text files
    vim \
    less \
    xxd \
    jq \
    yq \
    bat \
    shellcheck \

    # database related
    postgresql-client \
    sqlite3 \

    # file system related
    tree \
    ncdu \
    lsof \
    rsync \

    # crypto
    gpg \

    # basic utilities
    man \
    sudo \
    htop \
    unzip \
    zip \

    # terminal multiplexing
    screen \
    tmux \

    # shell tools
    bash-completion \
    fzf \

    # build tools
    build-essential \
    make \
    cmake \
    pkg-config \

    # Node.js
    npm \

    # python
    python3 \
    ipython3 \
    python3-pip \
    python3-venv \

    # RUST
    rustup \
    
    # golang
    golang-go \

    # system config
    locales \
    tzdata \

    # git
    git \
    gh \

    # kubernetes
    kubectl \
    helm  \

    # clean up
    && \
    rm -rf /var/lib/apt/lists/*




# generate the en_US.UTF-8 locale. The minimal base image ships no
# generated UTF-8 locale, which breaks tools that assume one; the
# `locales` package is installed above, so uncomment the entry and
# generate it, then make it the default via ENV.
RUN sed -i '/en_US.UTF-8/s/^# //' /etc/locale.gen && \
    locale-gen
ENV LANG=en_US.UTF-8


# allow plain `pip install` by removing Debian's PEP 668 marker.
# Ubuntu marks the system Python "externally managed", which makes
# `pip install` (even `--user`) fail unless you use a venv/pipx or
# pass --break-system-packages. In this disposable container we drop
# the marker so pip installs globally like it used to. (On a long-
# lived host prefer a venv; here the convenience wins.)
RUN rm -f /usr/lib/python3.*/EXTERNALLY-MANAGED


# install the current stable Rust toolchain via rustup.
# NOTE: the apt `rustc`/`cargo` packages are frozen at 1.75 for the 24.04 LTS, so we
# install the `rustup` package (universe, in the apt list above) instead. It provides
# cargo/rustc/rustfmt/clippy proxies in /usr/bin (already on PATH); `rustup default
# stable` downloads the current stable toolchain into RUSTUP_HOME, and we add the
# `rust-analyzer` component (not in the default profile) for editor/LSP use.
#
# RUSTUP_HOME is shared under /usr/local and made READ-ONLY (a+rX): every user can use
# the toolchain, none can modify it (no world-writable compiler binaries). CARGO_HOME
# is deliberately NOT set, so cargo defaults to each user's own ~/.cargo -- writable and
# per-user, instead of a shared world-writable dir. (Trade-off: `rustup update` /
# `component add` at runtime would need RUSTUP_HOME writable, so pre-install components
# here rather than at runtime.)
ENV RUSTUP_HOME=/usr/local/rustup
RUN mkdir -p $RUSTUP_HOME && \
    rustup default stable && \
    rustup component add rust-analyzer && \
    chmod -R a+rX $RUSTUP_HOME


# install markdownlint-cli2 (the de-facto Markdown linter) via npm;
# it is not in apt (the apt `markdownlint` is the older Ruby `mdl`).
# PINNED to 0.17.2, the last release that supports noble's Node 18 —
# 0.18+ needs Node 20 and the latest needs Node 22, and apt caps us at
# Node 18. npm fetches over its own HTTP, not the curl/wget binary.
RUN npm install -g markdownlint-cli2@0.17.2


# enable system-wide bash tab completion (git, apt, ssh, make, cargo,
# xssh, etc.). The `bash-completion` package provides the loader plus
# many command completions; packages like git, rustup/cargo, and xssh
# drop their own completion files into
# /usr/share/bash-completion/completions/ for the loader to pick up.
# The base image doesn't source it, so wire it into /etc/bash.bashrc
# (before the fzf lines below, so the framework loads first).
RUN echo 'source /usr/share/bash-completion/bash_completion'>>/etc/bash.bashrc

# generate completions for tools that don't ship a bash-completion
# file: npm (via `npm completion`) and cargo (via rustup). Written
# into the loader's completions dir so they lazy-load like the rest.
# (go has no completion generator, so it is not covered here.)
RUN npm completion > /usr/share/bash-completion/completions/npm && \
    rustup completions bash cargo > /usr/share/bash-completion/completions/cargo

# kubectl and helm don't ship a bash-completion file either (gh does, via its
# apt package), so generate theirs the same way -- into the loader's
# completions dir, named after the command, to lazy-load on first <TAB>.
# Neither `completion bash` subcommand needs a running cluster.
RUN helm completion bash > /usr/share/bash-completion/completions/helm && \
    kubectl completion bash > /usr/share/bash-completion/completions/kubectl

# configure fzf
RUN echo 'source /usr/share/bash-completion/completions/fzf'>>/etc/bash.bashrc && \
    echo 'source /usr/share/doc/fzf/examples/key-bindings.bash'>>/etc/bash.bashrc

# define command aliases
RUN echo 'alias bat="batcat -n"'>>/etc/bash.bashrc && \
    echo 'alias ll="ls -alFh"'>>/etc/bash.bashrc

# put the Go and Rust per-user install dirs on PATH for every interactive
# shell. `go install` drops binaries in $HOME/go/bin (GOPATH defaults to
# $HOME/go, GOBIN to $GOPATH/bin) and `cargo install` in $HOME/.cargo/bin
# (CARGO_HOME is left unset above, so cargo uses each user's own ~/.cargo).
# Neither the apt Go/Rust packages nor our rustup setup adds these to PATH.
# This goes in /etc/bash.bashrc -- image-global and re-read by every
# interactive bash (login shells source it via /etc/profile; non-login ones
# like tmux panes and `kubectl exec -- bash` read it directly) -- rather than
# /etc/skel/.profile, which is copied into a home PVC once and would miss
# already-provisioned homes on a rebuild. Single-quoted so $HOME/$PATH are
# written literally and expand when bash sources the file. Re-sourcing down a
# shell chain prepends these again, so $PATH may list them more than once;
# that is harmless (add a `case` dedup guard if it ever matters).
RUN echo 'export PATH="$HOME/go/bin:$HOME/.cargo/bin:$PATH"'>>/etc/bash.bashrc

# Retain a much larger bash history than Ubuntu's 1000/2000-line default. Both
# rc files ship HISTSIZE=1000 / HISTFILESIZE=2000 uncommented, and we raise
# them in each:
#   - /etc/skel/.bashrc  (from the bash pkg): the template each login user's
#     ~/.bashrc is seeded from, copied into the home PVC by its init Job.
#   - /root/.bashrc      (from base-files):   root's own shell.
# NOTE: Editing /etc/skel only reaches login users whose home PVC is set up
# after this image ships (an already-provisioned home keeps its copy).
# The grep before/after each sed is a guard: if we bump the ubuntu base image
# and the new image's bash files no longer have these lines, "|| exit 1" fails
# the build so we find out, instead of sed silently changing nothing.
RUN for f in /etc/skel/.bashrc /root/.bashrc; do \
        grep -q 'HISTSIZE='     "$f" || exit 1; \
        grep -q 'HISTFILESIZE=' "$f" || exit 1; \
        sed -i '/HISTSIZE=/cHISTSIZE=1000000'         "$f" || exit 1; \
        sed -i '/HISTFILESIZE=/cHISTFILESIZE=2000000' "$f" || exit 1; \
        grep -qx 'HISTSIZE=1000000'     "$f" || exit 1; \
        grep -qx 'HISTFILESIZE=2000000' "$f" || exit 1; \
    done

# install continuous-ssh (xssh) from source at a pinned commit.
# NOTE: continuous-ssh has no Debian package release published, so
# it is not available via `apt install` and must be built from
# source. Of the source installs we deliberately clone and run
# `make install-system` rather than `go install`. It does a system
# install into /usr/local/bin, installs the bash/zsh shell
# completions, and stamps version metadata (build time + git
# revision via -ldflags -X) into the binary. A plain `go install`
# only drops the bare binary into GOBIN (~/go/bin) with no
# completions and a blank `xssh --version`, so it is not an
# equivalent system install.
RUN git clone https://github.com/zziigguurraatt/continuous-ssh /tmp/continuous-ssh && \
    cd /tmp/continuous-ssh && \
    git reset --hard 8aeccdef3f26b0f10f6f0dc44aafd185314fb84e && \
    make install-system






