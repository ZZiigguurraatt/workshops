
# opencode needs claude to use a claude subscription and it doesn't hurt to
# have opencode in claude container (but we may want opencode in a container
# without claude code), so build a claude container from an opencode container
# and use it for either claude code or opencode connected to a claude
# subscription
# base image is parameterized so build-images can pin it to the
# opencode image built in the same run -- by tag AND by content digest.
# BASE_IMAGE_DIGEST is "@sha256:..." (note the leading @) when build-images
# passes the opencode digest, so the FROM becomes opencode:<tag>@sha256:...,
# the same tag+digest form toolbox uses to pin ubuntu. Empty by default, so
# a plain `docker build` is still FROM opencode:latest.
ARG BASE_IMAGE=opencode
ARG BASE_IMAGE_VERSION=latest
ARG BASE_IMAGE_DIGEST=
FROM ${BASE_IMAGE}:${BASE_IMAGE_VERSION}${BASE_IMAGE_DIGEST}


###############################################
# download anthropic GPG key and verify it
###############################################

# download the key
RUN install -d -m 0755 /etc/apt/keyrings && \
    curl -fsSL https://downloads.claude.ai/keys/claude-code.asc \
    -o /etc/apt/keyrings/claude-code.asc

# define expected fingerprint
# copied from https://code.claude.com/docs/en/setup#install-with-linux-package-managers
ARG ANTHROPIC_FINGERPRINT="31DD DE24 DDFA B679 F42D 7BD2 BAA9 29FF 1A7E CACE"

# compare the downloaded key to the expected fingerprint
# this could print a clearer error to the console, but right now it just
# fails the entire `RUN` instead of explaining why it failed.
    # show the key in a : delimited format
RUN gpg --show-keys --with-colons /etc/apt/keyrings/claude-code.asc \
    # extract and compare with awk
    | awk \
    # set field delimiter to `:`
    -F: \
    # set the variable `e` to `ANTHROPIC_FINGERPRINT`
    -v e="$ANTHROPIC_FINGERPRINT" \
    # remove spaces from `ANTHROPIC_FINGERPRINT` and make sure it is uppercase
    'BEGIN{gsub(/[[:space:]]/,"",e); e=toupper(e)} \
    # if the first field is `fpr` and the 10th field matches `e` then set `ok` to 1
    # `ok` has an initial value of `0`, so if no match it stays at `0`
    $1=="fpr"{ok=($10==e); \
    # stop searching on first match (so it only matches the primary key) and go to `END`
    exit} \
    # exit setting exit code
    #    match returns exit code `0` (success)
    # no match returns exit code `1` (failure)
    END{exit(!ok)}'

###############################################


# install claude-code
RUN echo "deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main" \
    | tee /etc/apt/sources.list.d/claude-code.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends claude-code && \
    rm -rf /var/lib/apt/lists/*



