# base image is parameterized so build-images can pin it to the
# toolbox image built in the same run -- by tag AND by content digest.
# BASE_IMAGE_DIGEST is "@sha256:..." (note the leading @) when build-images
# passes the toolbox digest, so the FROM becomes toolbox:<tag>@sha256:...,
# the same tag+digest form toolbox itself uses to pin ubuntu. Empty by
# default, so a plain `docker build` is still FROM toolbox:latest.
ARG BASE_IMAGE=toolbox
ARG BASE_IMAGE_VERSION=latest
ARG BASE_IMAGE_DIGEST=
FROM ${BASE_IMAGE}:${BASE_IMAGE_VERSION}${BASE_IMAGE_DIGEST}

# install a newer version of node beyond what 24.04 has (seems to be needed by Pi)
RUN npm install -g node@22

# install Pi
RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent

