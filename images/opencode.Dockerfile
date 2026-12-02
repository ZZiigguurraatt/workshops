# base image is parameterized so build-images can pin it to the
# toolbox tag built in the same run (defaults to toolbox:latest for a
# plain `docker build`).
ARG BASE_IMAGE=toolbox
ARG BASE_IMAGE_VERSION=latest
FROM ${BASE_IMAGE}:${BASE_IMAGE_VERSION}

# install opencode
RUN npm install -g @opencode/cli
