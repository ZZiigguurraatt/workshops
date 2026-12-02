# base image is parameterized so build-images can pin it to the
# toolbox tag built in the same run (defaults to toolbox:latest for a
# plain `docker build`).
ARG BASE_IMAGE=toolbox
ARG BASE_IMAGE_VERSION=latest
FROM ${BASE_IMAGE}:${BASE_IMAGE_VERSION}

# install a newer version of node beyond what 24.04 has (seems to be needed by Pi)
RUN npm install -g node@22

# install Pi
RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent

