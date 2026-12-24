# A minimal build-and-test environment for nimProjStatic: what its CI uses, nothing more.
# Ubuntu 24.04, gcc, CMake and Ninja, Nim, and zig for the Windows cross-build.
# See README.md in this folder. tests/tcontainer.nim keeps it in step with .github/workflows/ci.yml.
FROM ubuntu:24.04

ARG NIM_VERSION=2.4.2
ARG ZIG_VERSION=0.17.1
ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000
ENV DEBIAN_FRONTEND=noninteractive

# build.sh downloads with curl; cmake unpacks the sources.
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      build-essential ca-certificates cmake curl git ninja-build xz-utils \
 && rm -rf /var/lib/apt/lists/*

# Nim from nim-lang.org's release archive (x86-64 or arm64).
RUN arch=$(dpkg --print-architecture) \
 && case "$arch" in amd64) a=linux_x64 ;; arm64) a=linux_arm64 ;; *) echo "no Nim archive for $arch" >&2; exit 1 ;; esac \
 && curl -fsSL -o /tmp/nim.tar.xz "https://nim-lang.org/download/nim-${NIM_VERSION}-${a}.tar.xz" \
 && mkdir -p /opt/nim && tar -xJf /tmp/nim.tar.xz -C /opt/nim --strip-components=1 && rm /tmp/nim.tar.xz

# zig from ziglang.org's archive, for `nim buildNativeWindows` and `nim windowsTests`.
# The checksums are those of ZIG_VERSION: change them with it.
RUN case "$(dpkg --print-architecture)" in \
      amd64) a=x86_64 sum=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;; \
      arm64) a=aarch64 sum=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;; \
      *) echo "no zig archive for this architecture" >&2; exit 1 ;; esac \
 && curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/${ZIG_VERSION}/zig-${a}-linux-${ZIG_VERSION}.tar.xz" \
 && echo "$sum  /tmp/zig.tar.xz" | sha256sum --check --strict - \
 && mkdir -p /opt/zig && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 && rm /tmp/zig.tar.xz
ENV PATH=/opt/nim/bin:/opt/zig:$PATH

# A user of its own (Ubuntu 24.04's image has `ubuntu` at 1000: replaced).
RUN (userdel -r ubuntu 2>/dev/null || true) \
 && groupadd -o --gid "${USER_GID}" "${USERNAME}" \
 && useradd -o --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USERNAME}"
USER ${USERNAME}
