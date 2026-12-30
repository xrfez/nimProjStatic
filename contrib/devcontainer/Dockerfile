# A minimal build-and-test environment for nimProjStatic: what its CI uses, nothing more.
# Ubuntu 24.04, gcc, CMake and Ninja, Nim, nph, and zig for the Windows cross-build.
# See README.md in this folder. tests/tcontainer.nim keeps it in step with .github/workflows/ci.yml.
FROM ubuntu:24.04

ARG NIM_VERSION=2.4.4
ARG NIM_NIGHTLY=2026-12-14-version-2-4-fb70e19b9ad56e973408e95ddbf90eced9c41ce9
ARG NIM_SHA256_LINUX_X64=8b6b8f7c633d2dd90051dbf22ab3b7cbac24a59d33dcf9a6426dceac2ac4ecd2
ARG NIM_SHA256_LINUX_ARM64=b951de829180147c75f53cc253b0e10129a538d986de26d11096412612df879b
ARG ZIG_VERSION=0.17.1
ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000
ENV DEBIAN_FRONTEND=noninteractive

# build.sh downloads with curl; cmake unpacks the sources.
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      build-essential ca-certificates cmake curl git llvm ninja-build xz-utils \
 && rm -rf /var/lib/apt/lists/*

# Nim's release archive (x86-64 or arm64) from nim-lang.org, or from nim-lang/nightlies on
# GitHub when that fails. The nightly tag and checksums are those of NIM_VERSION.
RUN case "$(dpkg --print-architecture)" in \
      amd64) a=linux_x64 sum=$NIM_SHA256_LINUX_X64 ;; \
      arm64) a=linux_arm64 sum=$NIM_SHA256_LINUX_ARM64 ;; \
      *) echo "no Nim archive for this architecture" >&2; exit 1 ;; esac \
 && file="nim-${NIM_VERSION}-${a}.tar.xz" && good= \
 && for url in "https://nim-lang.org/download/$file" \
      "https://github.com/nim-lang/nightlies/releases/download/${NIM_NIGHTLY}/$file"; do \
      if curl -fsSL --connect-timeout 20 --speed-limit 10000 --speed-time 30 --max-time 600 \
           -o /tmp/nim.tar.xz "$url" \
         && echo "$sum  /tmp/nim.tar.xz" | sha256sum --check --strict -; then good=1; break; fi; \
      echo "warning: no good Nim archive at $url" >&2; \
    done \
 && test -n "$good" \
 && mkdir -p /opt/nim && tar -xJf /tmp/nim.tar.xz --no-same-owner -C /opt/nim --strip-components=1 && rm /tmp/nim.tar.xz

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

# nph formats Nim sources. The 0.7.0 arm64 archive contains an x86-64 executable.
ARG NPH_VERSION=0.7.0
ARG NPH_SHA256=1a01337e704e18471cf5d584547ff82ce92cb54df1e44b25c5027c73cc67479f
RUN if [ "$(dpkg --print-architecture)" = amd64 ]; then \
      curl -fsSL -o /tmp/nph.tar.gz "https://github.com/arnetheduck/nph/releases/download/v${NPH_VERSION}/nph-linux_x64.tar.gz" \
      && echo "${NPH_SHA256}  /tmp/nph.tar.gz" | sha256sum --check --strict - \
      && tar -xzf /tmp/nph.tar.gz -C /usr/local/bin --no-same-owner nph && rm /tmp/nph.tar.gz \
      && nph --version; \
    fi

# A user of its own (Ubuntu 24.04's image has `ubuntu` at 1000: replaced).
RUN (userdel -r ubuntu 2>/dev/null || true) \
 && groupadd -o --gid "${USER_GID}" "${USERNAME}" \
 && useradd -o --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USERNAME}"
# Git needs to trust a checkout on a Windows drive, which can appear owned by root here.
RUN git config --system --add safe.directory '*'
USER ${USERNAME}
