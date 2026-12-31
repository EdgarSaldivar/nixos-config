# BookOrbit acquisition egress candidate

`egress-candidate.yaml` is an offline, additive NetworkPolicy proposal. It is
not referenced by the household catalog, BookOrbit production manifest, or
pelargir delivery. Do not apply it as a standalone acquisition enablement step.
Expected host closure delta: none; no delivery input is changed.

It selects only `app=bookorbit` Pods in namespace `bookorbit` and adds these
two destination edges:

| Internal endpoint | Namespace selector | Pod selector | Destination port | Source |
| --- | --- | --- | --- | --- |
| `http://prowlarr.media.svc.cluster.local:9696` | `kubernetes.io/metadata.name=media` | `app=prowlarr` | TCP 9696 | [Prowlarr Deployment and Service](../../../manifests/prowlarr.yaml) |
| `http://gluetun.books.svc.cluster.local:8080` | `kubernetes.io/metadata.name=books` | `app=books-netns` | TCP 8080 | [books-netns Deployment](../../../manifests/books-netns.yaml), [gluetun Service](../../../manifests/readmeabook.yaml) |

Namespace names come from [namespaces.yaml](../../../manifests/namespaces.yaml).
Kubernetes supplies the immutable `kubernetes.io/metadata.name` namespace label;
it is not a custom label that needs adding to these manifests. Each peer combines
namespace and pod selectors in the **same** `to` entry (AND). Separate rules keep
each port bound to its intended peer. The tests resolve each Service's named
`targetPort: http` against its selected Deployment's container port.

The downloader Service is named `gluetun`, not `qbittorrent`. The `prowlarr`
Service in `books` is only an ExternalName alias; the actual Prowlarr Pods are in
`media`. No Service IP, hostPort, node address, or public ingress hostname is an
allowlist destination. Kubernetes policy selects Pods, not containers: TCP 8080
is the qBittorrent WebUI/API listener in a shared network namespace. This does
not grant its other listeners (Gluetun control, DNS, Flaresolverr, peer ports).

The existing [BookOrbit manifest](../bookorbit.json) supplies default-deny,
app DNS, database, issuer, and Traefik ingress policies. This candidate adds no
DNS, Internet, CIDR, whole-namespace, database-Pod egress, or ingress rules.
NetworkPolicy allows are additive: this candidate neither replaces those
policies nor overrides a broader policy added elsewhere.

## Prerequisites before a separately reviewed enablement

- **Download path isolation is missing.** The qBittorrent container mounts
  `/storage/Media/Torrents` at `/downloads`. BookOrbit has separate PVCs mounted
  at `/books/dock` and `/books/library`; neither exposes those completed files.
  Define a dedicated acquisition save path/category and a reviewed transfer or
  narrowly scoped mount into the dock, including path translation, UID/GID,
  permissions, completion detection, seeding retention, and cleanup ownership.
  Keep the managed library separate. A category or remote path mapping alone is
  not a filesystem or API security boundary. Do not mount the shared Torrents
  root or existing media library into BookOrbit. The shared client's broad
  filesystem access and ability to manage other jobs require an explicit
  isolation decision before granting its API to BookOrbit.
- **Application configuration and API authorization are missing.** No indexer,
  download client, API key, password, or runtime Secret is supplied here.
  Review the existing services' authentication and API privilege boundaries,
  then supply secrets only through the approved runtime secret mechanism.
  NetworkPolicy restricts address/port, not HTTP methods, API operations, save
  paths, or content. It cannot prevent the allowed services from fetching on
  BookOrbit's behalf. Any workflow requiring BookOrbit to follow an external
  indexer redirect or fetch a torrent URL directly remains blocked and needs a
  separate design; do not open general HTTPS or Internet egress to fix it.
- **Destination ingress and VPN firewall behavior need validation.** The source
  namespace manifests document no default-deny policy for `media` and `books`;
  this is not proof of current cluster state. If target Pods are ingress
  isolated, their owners must separately allow namespace `bookorbit` AND
  `app=bookorbit` on the matching TCP port only, preserving existing consumers.
  The books Pod also has Gluetun firewall and tunnel routing constraints; API
  arrival and reply paths must work without broad outbound subnet exceptions.
  No target-side ingress policy or firewall change is supplied here.
- **BookOrbit ingress remains separate.** Existing Traefik-to-app TCP 3000
  ingress is declared in the production manifest. This candidate creates no
  route or callback access from Prowlarr/qBittorrent into BookOrbit. If an
  integration requires callbacks, define their narrow authenticated ingress
  separately. Replies to app-initiated allowed connections do not require a
  reverse new-connection policy.
- **Enforcement and delivery remain unverified.** Retain the existing
  BookOrbit default-deny and narrow DNS policy; review all additive policies,
  namespace labels, Service endpoints and CNI enforcement before any activation.
  A later authorized validation must use fresh connections to prove both
  allowed API paths and denied wrong namespaces, Pods, ports and external
  destinations. Offline parsing cannot prove live enforcement, DNS, firewall,
  authentication, or acquisition/import success. Delivery requires its own
  reviewed change and the repository's master-only deployment process.

## Offline verification

From the repository root, with Ruby's standard library (YAML and Minitest):

```sh
ruby hosts/nixos/minas-tirith/household/bookorbit/acquisition/test_contract.rb
python3 hosts/nixos/minas-tirith/household/bookorbit/test_contract.py
```

The candidate tests enforce the complete two-rule shape and compare selectors,
namespaces and resolved ports with parsed source manifests. They also check
the storage gap and that the existing explicit delivery inputs exclude the
candidate. They use local files only; neither command contacts a cluster.
