# Build environment for Allwinner H616/H618 (YuzukiHD Chameleon).
#
# Local usage (from repo root):
#   docker build --build-arg UID="$(id -u)" --build-arg GID="$(id -g)" -t chameleon-bsp .
#   docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
#     -v "$PWD:/work" chameleon-bsp bash -lc './build.sh fetch && ./build.sh all'

FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

RUN apt-get update && apt-get install -y --no-install-recommends \
      bc \
      binfmt-support \
      bison \
      build-essential \
      ca-certificates \
      debootstrap \
      device-tree-compiler \
      dosfstools \
      e2fsprogs \
      fastboot \
      fdisk \
      flex \
      gcc-aarch64-linux-gnu \
      git \
      kmod \
      libelf-dev \
      libgnutls28-dev \
      libncurses-dev \
      libssl-dev \
      locales \
      parted \
      pkg-config \
      python3 \
      python3-dev \
      python3-pyelftools \
      python3-serial \
      python3-setuptools \
      qemu-user-static \
      sudo \
      swig \
      tar \
      u-boot-tools \
      xz-utils \
    && locale-gen C.UTF-8 \
    && git config --system --add safe.directory '*' \
    && rm -rf /var/lib/apt/lists/*

ARG UID=1000
ARG GID=1000

RUN groupadd -o -g "${GID}" builder \
    && useradd -o -m -u "${UID}" -g "${GID}" -s /bin/bash builder \
    && mkdir -p /work \
    && chown -R "${UID}:${GID}" /work

USER builder
WORKDIR /work
