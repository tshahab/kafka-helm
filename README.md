# Apache Kafka KRaft Helm Chart

A self-contained Helm chart for Apache Kafka in KRaft mode using only the official JVM-based `apache/kafka` image. It does not deploy ZooKeeper, Strimzi, or another Kafka operator.

> **Default safety notice:** TLS and persistence are disabled by default. The default installation is suitable only for disposable development or UAT. Production values must enable durable storage, resource guarantees, topology placement, and transport security.

## Compatibility

| Chart | Apache Kafka | Kubernetes | Helm |
|---|---|---|---|
| 0.2.x | 4.2.0 | 1.27+ | 3.12+ |

The default image is `docker.io/apache/kafka:4.2.0`. Never use `latest`. A production release should pin `image.digest`. New Kafka major/minor releases require chart QA and a compatibility-table update; changing an image tag is not considered a supported upgrade by itself.

## Architecture

```mermaid
flowchart TB
  Clients["Kafka clients"] --> Bootstrap["Client bootstrap Service"]
  UI["Kafka management UI"] --> Bootstrap
  subgraph Kubernetes
    subgraph Controllers["Controller StatefulSet"]
      C0["Controller 0"]
      C1["Controller 1"]
      C2["Controller 2"]
      C0 <-->|"KRaft metadata quorum"| C1
      C1 <-->|"KRaft metadata quorum"| C2
      C2 <-->|"KRaft metadata quorum"| C0
    end
    subgraph Brokers["Broker StatefulSet"]
      B0["Broker 100 + data"]
      B1["Broker 101 + data"]
      B2["Broker 102 + data"]
    end
    Bootstrap --> B0
    Bootstrap --> B1
    Bootstrap --> B2
    Controllers -->|"metadata and leadership"| Brokers
  end
```

The chart defaults to three dedicated controllers and three dedicated brokers. Kafka 4.2 dynamic KRaft quorum is bootstrapped with `controller.quorum.bootstrap.servers` and immutable controller directory IDs. Controllers and brokers receive non-overlapping node IDs derived from their StatefulSet ordinal.

## Prerequisites

- Kubernetes 1.27 or later
- Helm 3.12 or later
- Access to `docker.io/apache/kafka`, or an approved mirror of that exact image
- A pre-created immutable KRaft identity Secret
- For TLS with `provider: certManager`: cert-manager, an Issuer/ClusterIssuer, and a PKCS12 password Secret

OpenShift Kafka workloads run without hardcoded UIDs/GIDs under `restricted-v2`. The optional `volumePermissions` repair workflow is deliberately privileged and must be explicitly enabled only for CSI drivers that do not honor `fsGroup`.

OpenShift normally assigns an allowed `fsGroup` through its SCC. On upstream Kubernetes, if the storage provisioner does not make mounted volumes writable to the image user, set an allowed `podSecurityContext.fsGroup` through your environment values and verify it against local admission policy.

## Create the KRaft identity

Generate one cluster ID and one directory ID per initial controller using the same tested Kafka image:

```bash
KAFKA_IMAGE=docker.io/apache/kafka:4.2.0
docker run --rm "$KAFKA_IMAGE" /opt/kafka/bin/kafka-storage.sh random-uuid
```

Repeat the command four times for a three-controller cluster, then create the Secret:

```bash
kubectl create namespace kafka
kubectl -n kafka create secret generic kafka-production-kraft-identity \
  --from-literal=cluster-id='<cluster-id>' \
  --from-literal=controller-0-directory-id='<controller-0-directory-id>' \
  --from-literal=controller-1-directory-id='<controller-1-directory-id>' \
  --from-literal=controller-2-directory-id='<controller-2-directory-id>'
```

Never delete or regenerate this Secret while Kafka storage exists. The init container verifies existing `cluster.id` and `node.id` values and refuses to start rather than reformat mismatched storage.

`kraft.initialControllerReplicas` records the size of the original quorum and is immutable after bootstrap. Its default is three. Controller scale-out does not change it.

## Install

Disposable plaintext installation:

```bash
helm upgrade --install kafka . \
  --namespace kafka \
  --create-namespace \
  --set kraft.existingSecret=kafka-production-kraft-identity \
  --wait
```

Production installation:

```bash
cp examples/production-values.yaml production-values.yaml
# Replace all placeholders, set storage classes/sizes, and pin image.digest.
helm upgrade --install kafka . -n kafka -f production-values.yaml --wait --timeout 15m
```

Bootstrap address for a release named `kafka`:

```text
kafka-kafka-kraft-bootstrap.kafka.svc.cluster.local:9092
```

Clients use the bootstrap Service only for discovery, then connect to the advertised broker pod DNS names.

## Persistence

Persistence is disabled by default. With persistence disabled, pod recreation loses data and may form an empty cluster using the same identity.

```yaml
controller:
  persistence:
    enabled: true
    size: 10Gi
    storageClass: ""
broker:
  persistence:
    enabled: true
    size: 1Ti
    storageClass: ""
```

An empty `storageClass` omits `storageClassName`, allowing the cluster default StorageClass to apply. It does not render `storageClassName: ""`. PVC retention is `Retain` for StatefulSet deletion and scale-down.

### Optional PVC permission repair

Some CSI drivers provision filesystem roots writable only by root and do not honor the pod `fsGroup`. Enable the repair workflow only when normal non-root mounting has been tested and fails:

```yaml
volumePermissions:
  enabled: true
  openshift:
    createSccBindings: true
    sccNames: [anyuid, privileged]
  uid: ""
  gid: ""
  directoryMode: "0777"
  fileMode: "0666"
```

On installation, Helm creates and retains each ordinal PVC as a weighted pre-install hook, then runs one privileged permission Job per PVC. Helm waits for successful hooks before creating Kafka StatefulSets. Successful Jobs and temporary pods are deleted; the dedicated ServiceAccount and SCC RoleBindings remain. The Helm caller must be authorized to bind `system:openshift:scc:anyuid` and `system:openshift:scc:privileged`.

Permission Jobs do not run during upgrades by default because recursively modifying mounted live Kafka data is unsafe and can conflict with `ReadWriteOnce` attachment. Set `volumePermissions.runOnUpgrade: true` only during a controlled maintenance upgrade after Kafka has been stopped or when repairing an otherwise non-running release.

The default modes support arbitrary UIDs but allow every local workload identity to write the mounted filesystem. Prefer a platform-approved stable `gid` with directory mode `0770` and file mode `0660` when available. Recursive permission repair can be slow on populated broker disks and is intended primarily for initial provisioning and storage recovery.

Persistence mode, StorageClass, and the StatefulSet volume-claim template are immutable for an existing release. Do not upgrade an ephemeral release into a persistent one in place. Install a new release or follow a reviewed migration procedure. Expand capacity by resizing the bound PVCs through the CSI-supported procedure, then synchronize values; do not assume changing `persistence.size` alone can mutate a StatefulSet claim template.

Estimate broker storage as:

```text
ingress bytes/sec × retention seconds × replication factor ÷ broker count × 1.3–1.5
```

Use expandable, low-latency SSD block storage. Keep normal disk utilization below 70–75%; storage capacity alone is insufficient if the volume cannot sustain the required IOPS and throughput.

## TLS

TLS is disabled by default:

```yaml
tls:
  enabled: false
```

When enabled, controller and inter-broker listeners use mutual TLS. The client listener uses server-side TLS by default and can require application client certificates with `tls.clientAuth: required`.

### cert-manager provider

The chart creates role-level `Certificate` resources while the Issuer remains externally managed. All controllers share one role certificate/private key and all brokers share another; this makes ordinal scaling predictable but has a larger key-compromise blast radius than per-pod certificates. Per-pod CSI identities are not part of 0.1.x.

```bash
kubectl -n kafka create secret generic kafka-pkcs12-password \
  --from-literal=password='<strong-random-password>'
```

```yaml
tls:
  enabled: true
  provider: certManager
  passwordSecret:
    name: kafka-pkcs12-password
    key: password
  certManager:
    issuerRef:
      name: internal-platform-ca
      kind: ClusterIssuer
      group: cert-manager.io
```

cert-manager generates `keystore.p12` and `truststore.p12` in the managed Secrets and renews certificates before expiration. Use a private organizational CA for internal Kubernetes DNS names. Certificate renewal does not guarantee automatic Kafka reload; perform a controlled rolling restart after renewal and never restart more than one controller at a time.

The configured issuer must return a usable `ca.crt`; cert-manager needs that CA bundle to generate `truststore.p12`. The default `Modern2023` PKCS12 profile requires a cert-manager release that supports that profile and a compatible JVM. Override `tls.certManager.pkcs12Profile` only after platform validation. The PKCS12 password must be 16–128 characters containing only letters, digits, or `._~!@#%^+=,:/-`; this prevents ambiguous Java-properties and shell encoding.

### Existing Secret provider

```yaml
tls:
  enabled: true
  provider: existingSecret
  passwordSecret:
    name: kafka-pkcs12-password
    key: password
  existingSecret:
    controllerSecretName: kafka-controller-tls
    brokerSecretName: kafka-broker-tls
```

Each TLS Secret must contain `keystore.p12` and `truststore.p12`, encrypted with the referenced password. Certificates must cover the pod/headless-service DNS names derived from the release name, namespace, and `clusterDomain`.

## Resources and scheduling

No resources are imposed by default because actual requirements depend on traffic, partitions, retention, and storage performance. Production values must set requests and memory limits. Prefer no CPU limit, or a generous limit, to avoid latency caused by CPU throttling. Keep the Kafka heap below total pod memory to preserve filesystem page cache.

The default uses preferred pod anti-affinity across Kubernetes nodes. Use `podAntiAffinity: required`, explicit `topologySpreadConstraints`, `affinity`, `nodeSelector`, and `tolerations` when production policy requires hard node or zone separation. Explicit topology selectors must include the release's `app.kubernetes.io/instance` label so separate Kafka clusters do not constrain each other.

## Scaling

Helm does not make Kafka-aware scaling decisions.

- Broker scale-out: increase replicas, wait for registration, then reassign partitions.
- Broker scale-in: evacuate all replicas from the target broker before reducing replicas.
- Controller scale-out: increase `controller.replicas` but leave `kraft.initialControllerReplicas` unchanged. The new ordinal formats with `--no-initial-controllers`; wait for catch-up, then run `kafka-metadata-quorum.sh add-controller`.
- Controller scale-in: only controllers added above the immutable initial count can be removed in 0.1.x. Run `remove-controller` before reducing replicas; the initial controllers cannot be removed through chart values.

Do not change `controller.nodeIdBase`, `broker.nodeIdBase`, the KRaft identity Secret, or an existing pod/PVC ordinal mapping.

### Immutable cluster identity values

After first format, treat the release name/fullname, namespace, `clusterDomain`, listener names/ports, node-ID bases, `kraft.initialControllerReplicas`, initial directory IDs, and cluster ID as immutable. Changing them can invalidate stored identities, TLS names, advertised listeners, or quorum membership. Replacing the disk of a dynamically added controller creates a new directory ID; remove the old voter and add the replacement explicitly while monitoring quorum redundancy.

## Upgrades and rollback

1. Confirm zero offline and under-replicated partitions.
2. Inspect `kafka-metadata-quorum.sh ... describe --status`.
3. Back up values and identity Secrets through your approved secret-management process.
4. Upgrade the chart with `--wait`; StatefulSets roll one pod at a time.
5. Confirm broker API versions, quorum health, and application traffic.
6. Upgrade Kafka feature levels separately only after the binary rollout is stable.

The chart never finalizes Kafka metadata or KRaft feature levels. This preserves the rollback window. A Kafka binary downgrade is supported only when the Apache Kafka upgrade documentation explicitly allows it.

## Monitoring and management UI

The official Kafka image does not bundle a Prometheus JMX exporter, and this chart does not introduce third-party sidecar images. Monitor Kafka using an independently governed JMX/OpenTelemetry integration. Alert on offline/under-replicated partitions, active controller count, quorum lag, request latency/errors, consumer lag, disk capacity, JVM memory/GC, and broker availability.

Kafbat UI or AKHQ can connect to the bootstrap Service for topic and consumer-group visibility. Deploy management tools separately and provide the same TLS CA and, when client mTLS is required, a CA-signed client certificate.

## Security and operational boundaries

- The chart uses only the official JVM `apache/kafka` image for Kafka and permission Jobs.
- No credentials, CAs, KRaft IDs, or private keys are generated by Helm.
- External access is intentionally out of scope in 0.1.x; it requires per-broker advertised addresses.
- Authorization/ACL lifecycle, connectors, schemas, replication across clusters, and automatic partition balancing are external concerns.
- SASL/SCRAM is intentionally not included in 0.1.x; it requires a tested credential bootstrap and rotation lifecycle rather than a template-only implementation.
- NetworkPolicy is opt-in. When enabled, it permits controller, inter-broker, and client flows required by this release. DNS egress includes ports 53 and 5353 because OpenShift commonly translates DNS Service port 53 to endpoint port 5353. Validate `dnsPorts` against the target CNI before production use.
- PVC snapshots alone are not a complete Kafka disaster-recovery design. Test application-level replay, replication, and cluster recovery procedures.

## Development and QA

```bash
chmod +x tests/render-tests.sh
tests/render-tests.sh
helm package .
```

Recommended release gates also include kubeconform against the supported Kubernetes version, Pod Security restricted-policy checks, a disposable cluster smoke test, produce/consume validation, broker/controller failure tests, persistence restart tests, TLS hostname verification, certificate rotation, and OpenShift `restricted-v2` admission testing.

## Key values

| Value | Default | Description |
|---|---:|---|
| `image.repository` | `apache/kafka` | Official Kafka JVM image repository |
| `image.tag` | `4.2.0` | Tested Kafka version; never `latest` |
| `kraft.existingSecret` | derived name | Immutable identity Secret |
| `controller.replicas` | `3` | Dedicated KRaft controllers |
| `broker.replicas` | `3` | Dedicated Kafka brokers |
| `controller.persistence.enabled` | `false` | Controller metadata durability |
| `broker.persistence.enabled` | `false` | Broker log durability |
| `*.persistence.storageClass` | `""` | Omit storageClassName/use cluster default |
| `volumePermissions.enabled` | `false` | Run privileged preflight Jobs for CSI permission repair |
| `tls.enabled` | `false` | Enable encrypted listeners |
| `tls.provider` | `certManager` | `certManager` or `existingSecret` |
| `tls.clientAuth` | `none` | Set `required` to require CA-signed client certificates |
| `networkPolicy.enabled` | `false` | Opt in to chart-managed Kafka network flows after platform validation |
| `networkPolicy.dnsPorts` | `[53, 5353]` | DNS service/endpoint ports permitted for egress |
