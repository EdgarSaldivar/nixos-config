FROM nvcr.io/nvidia/cuda:13.4.3-runtime-ubuntu24.04
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates python3 python3-venv libavcodec60 libavformat60 libavutil58 libswscale7 && rm -rf /var/lib/apt/lists/*
COPY --from=ghcr.io/astral-sh/uv:0.9 /uv /usr/local/bin/uv
ADD basalt.tar.gz /opt/
WORKDIR /opt/basalt-v0.12.0-ada.2-linux-x64
RUN UV_PYTHON=/usr/bin/python3 UV_PYTHON_DOWNLOADS=never uv sync --frozen && chmod -R a+rX /opt
RUN mkdir -p /data && chown 1000:1000 /data
ENV HOME=/data PYTHONUNBUFFERED=1
USER 1000:1000
ENTRYPOINT ["bin/basalt"]
