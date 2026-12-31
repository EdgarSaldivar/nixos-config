"""Render a suspended offline candidate to stdout; never contact Kubernetes."""

import argparse
import hashlib
import json
from pathlib import Path
import re

from handoff import validate_selection


def candidate(name, image, filename, size, sha256, completed=False):
    validate_selection(filename, size, sha256, completed)
    if not re.fullmatch(r"bookorbit-handoff-[a-z0-9](?:[-a-z0-9]{0,28}[a-z0-9])?", name):
        raise ValueError("name must start bookorbit-handoff- and have a short DNS-label suffix")
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9./:_-]*@sha256:[0-9a-f]{64}", image):
        raise ValueError("supply a reviewed, locally preloaded Python image pinned by digest")
    script = Path(__file__).with_name("handoff.py").read_text()
    config_name = name + "-" + hashlib.sha256(script.encode()).hexdigest()[:10]
    labels = {"app": "bookorbit-handoff"}
    return {
        "apiVersion": "v1", "kind": "List", "items": [
            {
                "apiVersion": "v1", "kind": "ConfigMap",
                "metadata": {"name": config_name, "namespace": "bookorbit"},
                "immutable": True, "data": {"handoff.py": script},
            },
            {
                "apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy",
                "metadata": {"name": name, "namespace": "bookorbit"},
                "spec": {
                    "podSelector": {"matchLabels": labels},
                    "policyTypes": ["Ingress", "Egress"], "ingress": [], "egress": [],
                },
            },
            {
                "apiVersion": "batch/v1", "kind": "Job",
                "metadata": {"name": name, "namespace": "bookorbit"},
                "spec": {
                    "suspend": True, "backoffLimit": 0, "completions": 1,
                    "parallelism": 1, "activeDeadlineSeconds": 1800,
                    "template": {
                        "metadata": {"labels": labels},
                        "spec": {
                            "nodeSelector": {"kubernetes.io/hostname": "minas-tirith"},
                            "restartPolicy": "Never", "automountServiceAccountToken": False,
                            "enableServiceLinks": False,
                            "securityContext": {
                                "runAsNonRoot": True, "runAsUser": 1000, "runAsGroup": 1000,
                                "seccompProfile": {"type": "RuntimeDefault"},
                            },
                            "containers": [{
                                "name": "handoff", "image": image, "imagePullPolicy": "Never",
                                "command": ["python3", "-I", "-B", "/code/handoff.py"],
                                "args": ["--file=" + filename, "--size", str(size),
                                         "--sha256", sha256, "--completed"],
                                "securityContext": {
                                    "allowPrivilegeEscalation": False,
                                    "readOnlyRootFilesystem": True,
                                    "capabilities": {"drop": ["ALL"]},
                                },
                                "resources": {
                                    "requests": {"cpu": "50m", "memory": "32Mi"},
                                    "limits": {"cpu": "500m", "memory": "128Mi"},
                                },
                                "volumeMounts": [
                                    {"name": "source", "mountPath": "/source", "readOnly": True},
                                    {"name": "dock", "mountPath": "/dock", "readOnly": False},
                                    {"name": "code", "mountPath": "/code", "readOnly": True},
                                ],
                            }],
                            "volumes": [
                                {"name": "source", "persistentVolumeClaim": {
                                    "claimName": "bookorbit-complete", "readOnly": True}},
                                {"name": "dock", "persistentVolumeClaim": {
                                    "claimName": "bookorbit-dock", "readOnly": False,
                                }},
                                {"name": "code", "configMap": {
                                    "name": config_name, "defaultMode": 292,
                                }},
                            ],
                        },
                    },
                },
            },
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--image", required=True)
    parser.add_argument("--file", required=True)
    parser.add_argument("--size", required=True, type=int)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--completed", action="store_true")
    args = parser.parse_args()
    try:
        result = candidate(args.name, args.image, args.file, args.size, args.sha256, args.completed)
    except ValueError as exc:
        parser.error(str(exc))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
