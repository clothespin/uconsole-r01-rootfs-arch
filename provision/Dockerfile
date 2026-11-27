# The uConsole R-01 Arch root filesystem, built inside the riscv64 base under qemu-user.
# scripts/mkrootfs.sh assembles the build context (base.tar and provision/) and runs this with
# `docker buildx build --platform linux/riscv64 --output type=tar`, so the result is the final
# filesystem as a tar and no container is ever created from it.
FROM scratch
ADD base.tar /
COPY provision/ /provision/
RUN ["/usr/bin/bash", "/provision/provision.sh"]
