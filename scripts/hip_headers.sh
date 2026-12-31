#!/bin/bash
# Optional header-only dependencies for machines without hipCUB and rocPRIM packages.
set -eu
cd "$(dirname "$0")/.."
rev=beee56bacd7385273238995b77edf24166e0ae4f
git clone --filter=blob:none --sparse --depth 1 --revision="$rev" https://github.com/ROCm/rocm-libraries.git build/libs
cd build/libs
git sparse-checkout set projects/{hipcub/hipcub,rocprim/rocprim}/include

# Generate the two version headers normally configured by CMake.
for lib in hipcub rocprim; do
    header=projects/$lib/$lib/include/$lib/${lib}_version.hpp
    sed -e 's/@hipcub_VERSION_NUMBER@/400701/g;s/@hipcub_VERSION_MAJOR@/4/g;s/@hipcub_VERSION_MINOR@/7/g;s/@hipcub_VERSION_PATCH@/1/g' \
        -e 's/@rocprim_VERSION_NUMBER@/400800/g;s/@rocprim_VERSION_MAJOR@/4/g;s/@rocprim_VERSION_MINOR@/8/g;s/@rocprim_VERSION_PATCH@/0/g' \
        -e 's/@HIPCUB_CCCL_VERSION_NUMBER@/200802/g;s/@HIPCUB_CCCL_VERSION_MAJOR@/2/g;s/@HIPCUB_CCCL_VERSION_MINOR@/8/g;s/@HIPCUB_CCCL_VERSION_PATCH@/2/g' \
        "$header.in" > "$header"
done
