FROM ubuntu:24.04
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates libgomp1 libnuma1 liburing2 >/dev/null && rm -rf /var/lib/apt/lists/*
ADD cu134.tar.gz /opt/
RUN S=$(find /opt -type f -name seppia | head -1) && ln -s "$S" /usr/local/bin/seppia && ldd "$S" | grep -i "not found" || true
ENTRYPOINT ["/usr/local/bin/seppia"]
