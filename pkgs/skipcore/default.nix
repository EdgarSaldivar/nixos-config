# An NVIDIA driver whose libcuda.so keeps every CUDA launch off the core pairs in
# `mask` (./skipcore.c). libcuda gains one dependency, libskipcore.so, in the
# driver's own lib directory: that directory is what /run/opengl-driver links to
# and what the container toolkit mounts, so host programs and containers get the
# mask without setting anything.
#
# Not covered, because they do not go through libcuda: Vulkan, OpenGL and OpenCL.
#
# `skipcore-check` lands on PATH with nvidia-smi. It fails unless a real job ran
# on every core except the masked pair.
{ driver, mask }:
driver.overrideAttrs (old: {
  postFixup = (old.postFixup or "") + ''
    $CC -std=gnu17 -O2 -Wall -Wextra -Werror -shared -fPIC \
      -DSKIPCORE_MASK=${mask}ull -DSKIPCORE_SELF="\"$out/lib/libskipcore.so\"" \
      -Wl,-soname,libskipcore.so -o $out/lib/libskipcore.so ${./skipcore.c}
    $CC -std=gnu17 -O2 -w -DSKIPCORE_MASK=${mask}ull -o $bin/bin/skipcore-check ${./check.c}

    # Containers load this file with their own libc, so it may ask for nothing
    # newer than the driver itself does.
    if $OBJDUMP -T $out/lib/libskipcore.so | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -n1 \
      | grep -vx 'GLIBC_2\.\([0-9]\|1[0-7]\)\(\.[0-9]*\)\?'; then
      echo "libskipcore.so needs a newer glibc than containers have"; exit 1
    fi

    patchelf --add-needed $out/lib/libskipcore.so $out/lib/libcuda.so.${driver.version}
    patchelf --print-needed $out/lib/libcuda.so.1 | grep -qx $out/lib/libskipcore.so
  '';
})
