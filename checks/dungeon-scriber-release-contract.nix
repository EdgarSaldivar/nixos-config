{
  lib,
  pkgs,
  nixosConfigurations,
  darwinConfigurations,
  ...
}:

# The Dungeon Scriber release is deployed by digest, from a reviewed revision, and
# only in gate order. This proves the contract rejects every way a placeholder or a
# half-finished release could be staged.
let
  contract = import ../hosts/nixos/minas-tirith/dungeon-scriber-release-contract.nix {
    inherit lib;
  };
  shaA = lib.concatStrings (lib.replicate 40 "a");
  shaB = lib.concatStrings (lib.replicate 40 "b");
  digest = lib.concatStrings (lib.replicate 64 "1");
  # Synthetic fixtures, independent of whichever gates the deployed release raises.
  off = {
    staged = false;
    enabled = false;
    runtimeSecretReady = false;
    registryPullSecretReady = false;
    tailnetExposure = false;
    gitRevision = null;
    apiImage = null;
    apiImageRevision = null;
    placement.nodeName = "fixture-node";
    storage = {
      postgresStorageClass = "local-path-retain";
      postgresSize = "1Gi";
      blobDataset = "storage/fixture/blobs";
      blobHostPath = "/storage/fixture/blobs";
      blobCapacity = "1Gi";
      modelDataset = "storage/fixture/models";
      modelHostPath = "/storage/fixture/models";
      modelCapacity = "1Gi";
    };
    tailnet = {
      port = 30080;
      interface = "tailscale0";
      clientCidr = "100.64.0.0/10";
      https = false;
    };
    public = {
      enable = false;
      hostname = "fixture.saldivar.io";
      ingressNamespace = "traefik";
      ingressApp = "traefik";
    };
    api = {
      trustProxyHops = 0;
      logLevel = "info";
      defaultEntitlements = "beta-all";
      loginRateLimitMax = 60;
      rotationRateLimitMax = 600;
      serverSpeakerNaming = true;
      modelArtifacts = false;
      voiceRetention = "off";
      trainingAudioIntake = "off";
      trainingAudioRetention = "off";
    };
  };
  valid = off // {
    staged = true;
    enabled = true;
    runtimeSecretReady = true;
    registryPullSecretReady = true;
    tailnetExposure = true;
    gitRevision = shaA;
    apiImageRevision = shaA;
    apiImage = "ghcr.io/edgarsaldivar/dungeon-scriber-api@sha256:${digest}";
  };
  served = valid // {
    tailnet = valid.tailnet // {
      https = true;
    };
    api = valid.api // {
      trustProxyHops = 1;
    };
  };
  # The public route in front of each tailnet shape.
  withPublic =
    r: hops:
    r
    // {
      public = r.public // {
        enable = true;
      };
      api = r.api // {
        trustProxyHops = hops;
      };
    };
  # Enabled, not exposed on the tailnet: public route only.
  enabledOnly = valid // {
    tailnetExposure = false;
  };
  accepts = release: (builtins.tryEval (contract.assertValid release)).success;
in
if
  !accepts valid
  || !accepts off
  || !accepts served
  # The deployed release must itself be valid, whatever its gates.
  || !accepts (import ../hosts/nixos/minas-tirith/dungeon-scriber-release.nix)
  || accepts (off // { staged = true; })
  || accepts (valid // { apiImage = null; })
  || accepts (valid // { apiImage = "ghcr.io/edgarsaldivar/dungeon-scriber-api:latest"; })
  || accepts (valid // { apiImage = "ghcr.io/edgarsaldivar/pin-collector-api@sha256:${digest}"; })
  || accepts (
    valid
    // {
      apiImage = "ghcr.io/edgarsaldivar/dungeon-scriber-api@sha256:${lib.concatStrings (lib.replicate 64 "0")}";
    }
  )
  || accepts (valid // { gitRevision = builtins.substring 0 39 shaA; })
  || accepts (valid // { apiImageRevision = shaB; })
  || accepts (builtins.removeAttrs valid [ "apiImageRevision" ])
  || accepts (
    valid
    // {
      runtimeSecretReady = false;
      registryPullSecretReady = false;
    }
  )
  || accepts (off // { registryPullSecretReady = true; })
  || accepts (off // { enabled = true; })
  || accepts (off // { tailnetExposure = true; })
  || accepts (valid // { enabled = false; })
  || accepts (
    valid
    // {
      staged = false;
      enabled = false;
    }
  )
  || accepts (
    off
    // {
      tailnet = off.tailnet // {
        https = true;
      };
    }
  )
  # Serve with 0 hops is the transitional state; more than one hop never is.
  || !accepts (
    served
    // {
      api = served.api // {
        trustProxyHops = 0;
      };
    }
  )
  || accepts (
    served
    // {
      api = served.api // {
        trustProxyHops = 2;
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        trustProxyHops = 1;
      };
    }
  )
  || accepts (
    valid
    // {
      tailnet = valid.tailnet // {
        port = 30301;
      };
    }
  )
  || accepts (
    valid
    // {
      tailnet = valid.tailnet // {
        port = 3001;
      };
    }
  )
  || accepts (
    valid
    // {
      storage = valid.storage // {
        postgresStorageClass = "local-path";
      };
    }
  )
  || accepts (
    valid
    // {
      storage = valid.storage // {
        blobHostPath = "/var/lib/rancher/k3s/storage/blobs";
      };
    }
  )
  # The speaker-naming switch is a boolean, never a string or absent.
  || !accepts (
    valid
    // {
      api = valid.api // {
        serverSpeakerNaming = false;
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        serverSpeakerNaming = "true";
      };
    }
  )
  || accepts (
    valid
    // {
      api = builtins.removeAttrs valid.api [ "serverSpeakerNaming" ];
    }
  )
  # Voice retention is exactly off, count or on, never absent.
  || !accepts (
    valid
    // {
      api = valid.api // {
        voiceRetention = "count";
      };
    }
  )
  || !accepts (
    valid
    // {
      api = valid.api // {
        voiceRetention = "on";
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        voiceRetention = "ON";
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        voiceRetention = true;
      };
    }
  )
  || accepts (
    valid
    // {
      api = builtins.removeAttrs valid.api [ "voiceRetention" ];
    }
  )
  # Training audio intake is "off" only, never absent; its retention is off, count or on.
  || accepts (
    valid
    // {
      api = valid.api // {
        trainingAudioIntake = "on";
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        trainingAudioIntake = false;
      };
    }
  )
  || accepts (
    valid
    // {
      api = builtins.removeAttrs valid.api [ "trainingAudioIntake" ];
    }
  )
  || !accepts (
    valid
    // {
      api = valid.api // {
        trainingAudioRetention = "count";
      };
    }
  )
  || !accepts (
    valid
    // {
      api = valid.api // {
        trainingAudioRetention = "on";
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        trainingAudioRetention = "OFF";
      };
    }
  )
  || accepts (
    valid
    // {
      api = builtins.removeAttrs valid.api [ "trainingAudioRetention" ];
    }
  )
  # The model switch is a boolean too, and the model store is its own dataset.
  || !accepts (
    valid
    // {
      api = valid.api // {
        modelArtifacts = true;
      };
    }
  )
  || accepts (
    valid
    // {
      api = valid.api // {
        modelArtifacts = "true";
      };
    }
  )
  || accepts (
    valid
    // {
      api = builtins.removeAttrs valid.api [ "modelArtifacts" ];
    }
  )
  || accepts (
    valid
    // {
      storage = valid.storage // {
        modelHostPath = "/storage/fixture/blobs";
      };
    }
  )
  || accepts (
    valid
    // {
      storage = valid.storage // {
        modelHostPath = "/storage/fixture/blobs/models";
      };
    }
  )
  || accepts (
    valid
    // {
      storage = valid.storage // {
        modelHostPath = "/var/lib/rancher/k3s/storage/models";
      };
    }
  )
  # Public route: one hop (Traefik) behind it alone, beside Serve, and 0 while rolling.
  || !accepts (withPublic enabledOnly 1)
  || !accepts (withPublic enabledOnly 0)
  || !accepts (withPublic served 1)
  || !accepts (withPublic served 0)
  || accepts (withPublic served 2)
  || accepts (withPublic enabledOnly 2)
  # A direct tailnet client could forge the header, so direct exposure forbids a hop
  # even with the public route on.
  || accepts (withPublic valid 1)
  || !accepts (withPublic valid 0)
  # No proxy at all: no hop.
  || accepts (
    enabledOnly
    // {
      api = enabledOnly.api // {
        trustProxyHops = 1;
      };
    }
  )
  # Publishing needs a running API and a name under the wildcard certificate.
  || accepts (withPublic off 0)
  || accepts (
    withPublic (
      valid
      // {
        staged = true;
        enabled = false;
        tailnetExposure = false;
      }
    ) 0
  )
  || accepts (
    withPublic enabledOnly 1
    // {
      public = enabledOnly.public // {
        enable = true;
        hostname = "dungeon.example.com";
      };
    }
  )
then
  throw "Dungeon Scriber release contract accepted a placeholder, mutable, mismatched or out-of-order release"
else
  pkgs.runCommand "dungeon-scriber-release-contract-ok" { } "touch $out"
