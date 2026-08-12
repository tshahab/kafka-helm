# Apache Kafka KRaft Helm Chart

A self-contained Helm chart for Apache Kafka in KRaft mode. Kafka nodes and Kafka lifecycle jobs use only the official JVM-based `apache/kafka` image; the optional management UI uses the separately governed Kafbat image. It does not deploy ZooKeeper, Strimzi, or another Kafka operator.

> **Default safety notice:** TLS, mTLS authorization, and a read-only Kafbat UI are enabled by default; persistence remains disabled. A Helm hook creates the retained UI web-login Secret without placing its password in Helm values or release manifests. Production values must enable durable storage, resource guarantees, topology placement, and reviewed network exposure.

## Compatibility

| Chart | Apache Kafka | Kubernetes | Helm |
|---|---|---|---|
| 0.5.x | 4.2.0 | 1.27+ | 3.12+ |

The default image is `docker.io/apache/kafka:4.2.0`. Never use `latest`. A production release should pin `image.digest`. New Kafka major/minor releases require chart QA and a compatibility-table update; changing an image tag is not considered a supported upgrade by itself.

## Architecture

```mermaid
flowchart TD
  Clients["Producers / consumers / management UI"] -->|"initial connection"| Bootstrap["Bootstrap ClusterIP Service"]
  Clients -.->|"subsequent connections<br/>to advertised pod DNS"| BrokerDNS["Broker headless Service"]

  subgraph Namespace["Kubernetes / OpenShift namespace"]
    subgraph BrokerSet["Broker StatefulSet"]
      direction LR
      B0["Broker 100<br/>data PVC 0"]
      B1["Broker 101<br/>data PVC 1"]
      B2["Broker 102<br/>data PVC 2"]
    end

    ControllerDNS["Controller headless Service"]

    subgraph ControllerSet["Controller StatefulSet"]
      direction LR
      C0["Controller 0<br/>metadata PVC 0"]
      C1["Controller 1<br/>metadata PVC 1"]
      C2["Controller 2<br/>metadata PVC 2"]
      C0 <-->|"KRaft quorum"| C1
      C1 <-->|"KRaft quorum"| C2
      C2 <-->|"KRaft quorum"| C0
    end

    Bootstrap --> B0
    Bootstrap --> B1
    Bootstrap --> B2
    BrokerDNS --> B0
    BrokerDNS --> B1
    BrokerDNS --> B2
    B0 -->|"metadata / leadership"| ControllerDNS
    B1 --> ControllerDNS
    B2 --> ControllerDNS
    ControllerDNS --> C0
    ControllerDNS --> C1
    ControllerDNS --> C2
  end
```

The chart defaults to three dedicated controllers and three dedicated brokers. Kafka 4.2 dynamic KRaft quorum is bootstrapped through the controller headless Service with `controller.quorum.bootstrap.servers` and immutable initial-controller directory IDs. Controllers and brokers receive non-overlapping node IDs derived from their StatefulSet ordinal. The bootstrap Service is discovery-only: clients subsequently connect directly to the advertised broker pod DNS names. External access and per-broker external addresses are not implemented.

| Component | Attached state/configuration |
|---|---|
| Controllers | KRaft IDs from values, optional role TLS material, and one metadata PVC per ordinal when persistence is enabled |
| Brokers | KRaft cluster ID, optional role TLS material, and one Kafka log PVC per ordinal when persistence is enabled |
| Bootstrap Service | Stable client discovery endpoint; it does not proxy established Kafka connections |
| Headless Services | Stable per-pod DNS used by advertised broker listeners and the controller quorum |

When security is enabled, authentication and authorization are a separate request path:

```mermaid
flowchart LR
  AppSecret["Per-client TLS Secret<br/>certificate + private key"] --> Client["Kafka client"]
  Client -->|"mTLS: certificate CN"| Broker["Broker client listener"]
  Broker --> Principal["Principal mapping<br/>CN to User:name"]
  Principal --> Authorizer["StandardAuthorizer"]
  ACLs["ACL records in<br/>KRaft metadata log"] --> Authorizer
  Authorizer -->|"allow or deny"| Resource["Topic / group / cluster /<br/>transactional ID"]
  AdminSecret["Admin TLS Secret"] --> ACLJob["Helm ACL bootstrap Job"]
  ACLJob -->|"add-only ACL reconciliation"| Broker
```

## Prerequisites

- Kubernetes 1.27 or later
- Helm 3.12 or later
- Access to `docker.io/apache/kafka`, or an approved mirror of that exact image
- One cluster ID and one directory ID for each initial controller, supplied in environment values
- For TLS with `provider: certManager`: cert-manager, an Issuer/ClusterIssuer, and a PKCS12 password Secret

Kafka workloads are designed for OpenShift arbitrary UIDs and do not hardcode a container UID/GID. With `compatibility.openshift.adaptSecurityContext: auto`, Helm removes the fixed `fsGroup` when the OpenShift security API is discoverable. Admission under a particular SCC must still be verified on every target cluster. For offline Helm/GitOps rendering, use `force` because API discovery is unavailable:

```yaml
compatibility:
  openshift:
    adaptSecurityContext: force # auto, force, or disabled
```

Use `disabled` on upstream Kubernetes when the configured `fsGroup` should be retained. The optional `volumePermissions` workflow is deliberately privileged and must be explicitly enabled only for CSI drivers that do not honor `fsGroup`.

OpenShift normally assigns an allowed `fsGroup` through its SCC. On upstream Kubernetes, if the storage provisioner does not make mounted volumes writable to the image user, set an allowed `podSecurityContext.fsGroup` through your environment values and verify it against local admission policy.

## Configure the KRaft identity

Generate one cluster ID and one directory ID per initial controller using the same tested Kafka image:

```bash
KAFKA_IMAGE=docker.io/apache/kafka:4.2.0
docker run --rm "$KAFKA_IMAGE" /opt/kafka/bin/kafka-storage.sh random-uuid
```

Repeat the command four times for a three-controller cluster, then place the first
value as the cluster ID and the remaining values in controller ordinal order:

```yaml
kraft:
  clusterId: <cluster-id>
  controllerDirectoryIds:
    - <controller-0-directory-id>
    - <controller-1-directory-id>
    - <controller-2-directory-id>
```

These identifiers are not credentials, but they are critical immutable storage
identity. Never change, reorder, regenerate, or reuse them for another cluster
while Kafka storage exists. Helm stores supplied values in release history and
they should also be backed up through the approved configuration repository. The
Kafka startup script verifies existing `cluster.id`, `node.id`, and original
controller `directory.id` values and refuses to start rather than reformat
mismatched storage.

The length of `kraft.controllerDirectoryIds` records the immutable original quorum
size. Its array index is the controller StatefulSet ordinal. Controllers added
later receive a directory ID during Kafka formatting and must be explicitly added
to the dynamic quorum. Controller scale-out does not append to or modify this list.

## Install

Disposable plaintext installation:

```bash
helm upgrade --install kafka . \
  --namespace kafka \
  --create-namespace \
  --values examples/uat-values.yaml \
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

Permission Jobs do not run during upgrades by default because recursively modifying mounted live Kafka data is unsafe and can conflict with `ReadWriteOnce` attachment. `runOnUpgrade: true` does not stop Kafka for you. For repair, schedule a full outage, scale both StatefulSets to zero outside Helm, verify all RWO volumes are detached, run the controlled maintenance upgrade, and restore replicas only after every Job succeeds. Recursive traversal of populated broker disks may exceed `activeDeadlineSeconds`; size the deadline and Job resources from a representative volume test.

The default modes support arbitrary UIDs but allow every local workload identity to write the mounted filesystem. Prefer a platform-approved stable `gid` with directory mode `0770` and file mode `0660` when available. Recursive permission repair can be slow on populated broker disks and is intended primarily for initial provisioning and storage recovery.

Persistence mode, StorageClass, and the StatefulSet volume-claim template are immutable for an existing release. Do not upgrade an ephemeral release into a persistent one in place. Install a new release or follow a reviewed migration procedure. Expand capacity by resizing the bound PVCs through the CSI-supported procedure, then synchronize values; do not assume changing `persistence.size` alone can mutate a StatefulSet claim template.

Estimate broker storage as:

```text
ingress bytes/sec × retention seconds × replication factor ÷ broker count × 1.3–1.5
```

Use expandable, low-latency SSD block storage. Keep normal disk utilization below 70–75%; storage capacity alone is insufficient if the volume cannot sustain the required IOPS and throughput.

## TLS

TLS uses the Helm-managed self-signed provider by default:

```yaml
tls:
  enabled: true
  provider: helmSelfSigned
  clientAuth: required
```

Controller, inter-broker, and client listeners use mutual TLS by default. Set a different provider only after satisfying that provider's Secret/issuer contract.

> **TLS is not Kafka authorization by itself.** With `clientAuth: none`, traffic is encrypted but every network-reachable client is anonymous. With `clientAuth: required`, a CA-trusted certificate authenticates the connection. Topic/operation restrictions apply only when `authorization.enabled: true` and matching ACLs exist. NetworkPolicy reduces reachability but does not replace Kafka authorization.

| Client mode | Encryption | Client identity | Topic/operation authorization |
|---|---|---|---|
| TLS disabled | No | None | None |
| TLS + `clientAuth: none` | Yes | None | None |
| TLS + `clientAuth: required`, ACLs disabled | Yes | X.509 certificate | None |
| TLS + `clientAuth: required`, ACLs enabled | Yes | X.509 certificate | Kafka `StandardAuthorizer` ACLs, deny by default |

### Helm-managed self-signed provider

Use this provider when cert-manager and platform certificate APIs are unavailable:

```yaml
tls:
  enabled: true
  provider: helmSelfSigned
  clientAuth: required
  helmSelfSigned:
    caValidityDays: 3650
    certificateValidityDays: 825
    keySize: 3072
    clientCertificates:
      - name: kafka-admin
        secretName: ""
```

This mode uses no cert-manager `Certificate`, `Issuer`, `ClusterIssuer`, OpenShift certificate API, custom SCC, or cluster-scoped RBAC. A namespaced pre-install/pre-upgrade Helm hook runs as a non-root pod using the official `apache/kafka` image. OpenSSL creates one private CA plus controller and broker certificates, and Java `keytool` creates the PKCS12 truststore. The hook creates one retained server Secret containing:

```text
ca.crt
ca.key
controller-keystore.p12
broker-keystore.p12
truststore.p12
password
```

Each configured `clientCertificates` identity receives a separate retained Secret named `<fullname>-client-<name>-tls` unless `secretName` is set. It contains `ca.crt`, `keystore.p12`, `truststore.p12`, and `password`, but never the CA key or server private keys. Existing server/client Secrets are preserved on upgrade, allowing new client identities to be added without replacing the CA.

Kafka pods receive only their role keystore, truststore, and password through Secret item projection; the CA private key is not mounted into Kafka. The hook preserves an existing Secret and never silently regenerates the CA during install or upgrade. The Secret name and certificate SANs are derived from the Helm release, namespace, service names, and `clusterDomain`, so the workflow is portable across conformant Kubernetes and OpenShift clusters.

The bootstrap ServiceAccount, Role, RoleBinding, and TLS Secret are retained. Kubernetes RBAC cannot restrict `create` by Secret name, and the current Role permits `get` and `create` for all Secrets in the release namespace. Anyone who can create a pod using this ServiceAccount could read namespace Secrets. Place Kafka in a dedicated namespace, restrict who may use the ServiceAccount, enable API audit logging, and consider deleting the retained RoleBinding and Role after a successful install. A later Helm upgrade can recreate them before the hook runs.

Kafka containers project only the role keystore, truststore, and password; they do not see `ca.key` in their filesystem. However, all artifacts are stored in one Kubernetes Secret referenced by the pods, so a compromised node/kubelet or a principal with Secret-read permission may obtain the CA signing key. Require Kubernetes Secret encryption at rest/KMS, tightly restricted RBAC, encrypted backups, and audit monitoring. Successful hook Jobs and pods are deleted.

Back up the retained Secret using an approved secret-management process: losing its CA private key prevents signing compatible replacement certificates. Do not place CA keys, passwords, KRaft IDs, or PKCS12 data directly in values files or `--set`; Helm values and release history are not a secret store.

There is intentionally no automatic rotation in 0.5.x. The hook preserves existing Secrets forever, so changing validity or key-size values does **not** renew existing certificates. Adding a new client identity creates its Secret, but editing an existing identity does not rotate it. Monitor CA, server leaves, and client leaves and alert well before the rollout window:

```bash
NS=kafka
TLS_SECRET=kafka-kafka-kraft-selfsigned-tls
kubectl -n "$NS" get secret "$TLS_SECRET" -o jsonpath='{.data.ca\.crt}' \
  | base64 -d | openssl x509 -noout -subject -issuer -dates

# Inspect the broker leaf without printing its password.
kubectl -n "$NS" exec kafka-kafka-kraft-broker-0 -- /bin/bash -ec '
  p=$(cat /opt/kafka-secrets/tls-password/password)
  keytool -exportcert -rfc -alias kafka -keystore /etc/kafka/tls/keystore.p12 \
    -storetype PKCS12 -storepass "$p" | openssl x509 -noout -dates -ext subjectAltName
'
```

In-place self-signed rotation is not automated or supported as a single Helm action in 0.5.x. Before expiry, migrate through `existingSecret` or an organizational PKI using a reviewed dual-trust procedure: distribute trust containing old and new CAs, issue new leaf certificates, stage controllers and brokers one at a time, verify quorum and client traffic after each pod, migrate clients, and remove old trust only after rollback is no longer required. Never delete retained TLS Secrets while Kafka is running. Reinstalling under a different release name, namespace, fullname, or cluster domain requires new server certificates because those values determine SANs.

Self-signed certificates provide private encryption trust, not identity anchored in an organizational PKI.

### cert-manager provider

The chart creates role-level `Certificate` resources while the Issuer remains externally managed. All controllers share one role certificate/private key and all brokers share another; this makes ordinal scaling predictable but has a larger key-compromise blast radius than per-pod certificates. Per-pod CSI identities are not part of 0.5.x.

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

Do not rotate the password Secret by itself: existing PKCS12 files would still be encrypted with the old password and Kafka would fail to start. Regenerate/reissue the keystores with the new password, validate the resulting Secrets, and then perform a staged restart. Keep the previous Secrets available for rollback until all roles and clients have been verified.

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

The broker certificate must cover the bootstrap Service and broker headless/pod DNS names; the controller certificate must cover controller headless/pod DNS names. Include the full certificate chain and appropriate server/client key usage for the role. Use PKCS12 stores readable by the Kafka JVM, keep the `kafka` key alias when following the chart-generated convention, and ensure the truststore contains every CA needed during a rotation overlap. Replace the keystore/truststore/password set as one coordinated change and restart roles in a staged sequence; Kubernetes Secret updates alone do not reliably reload Kafka TLS material.

### Kafka client configuration

For server-side TLS, export only the CA certificate to the client’s truststore. For the Helm-managed provider:

```bash
NS=kafka
TLS_SECRET=kafka-kafka-kraft-selfsigned-tls
kubectl -n "$NS" get secret "$TLS_SECRET" -o jsonpath='{.data.ca\.crt}' \
  | base64 -d > kafka-ca.crt
keytool -importcert -noprompt -alias kafka-ca -file kafka-ca.crt \
  -keystore kafka-client-truststore.p12 -storetype PKCS12
```

Example Java client properties:

```properties
bootstrap.servers=kafka-kafka-kraft-bootstrap.kafka.svc.cluster.local:9092
security.protocol=SSL
ssl.truststore.type=PKCS12
ssl.truststore.location=/path/kafka-client-truststore.p12
ssl.truststore.password=<client-truststore-password>
ssl.endpoint.identification.algorithm=https
```

With `clientAuth: required`, also configure `ssl.keystore.*` for a client private key and certificate chaining to a CA already present in the broker truststore. The Helm self-signed provider can issue these through `clientCertificates`; other providers require a separate organizational/cert-manager client-certificate workflow. Require client-auth key usage when your PKI enforces EKUs and never distribute the CA private key to applications. A client certificate grants topic-level restrictions only when authorization and matching ACLs are enabled.

## Authentication and ACL authorization

For Kafbat UI deployment without LDAP/OAuth, the limitation of local Basic
authentication, and exact runtime mTLS identity/ACL administration commands, see
[Kafka UI and runtime access administration](docs/KAFKA-UI-AND-RUNTIME-ACCESS.md).

Authorization is enabled by default and configures Kafka 4.2 `StandardAuthorizer` on every controller and broker, following the [Apache Kafka 4.2 authorization model](https://kafka.apache.org/42/security/authorization-and-acls/). ACLs are stored in the KRaft metadata log; ZooKeeper and an external ACL database are not used. The default Kafbat identity can read, describe, and inspect configuration for every topic, read/describe every consumer group, and describe the cluster. It cannot produce, create, alter, or delete resources.

The chart intentionally requires mTLS client authentication before authorization can be enabled:

The complete example is available in `examples/authorization-values.yaml`.

```yaml
tls:
  enabled: true
  provider: helmSelfSigned
  clientAuth: required
  helmSelfSigned:
    clientCertificates:
      - {name: kafka-admin, secretName: ""}
      - {name: orders-app, secretName: ""}
      - {name: orders-readonly, secretName: ""}

authorization:
  enabled: true
  allowEveryoneIfNoAclFound: false
  principalMappingRules: "RULE:^CN=([^,]+).*$/$1/,DEFAULT"
  superUsers: [kafka-admin]
  aclBootstrap:
    enabled: true
    runOnUpgrade: true
    adminPrincipal: kafka-admin
    adminSecretName: ""
  rules:
    - name: orders-app-write
      principal: orders-app
      resourceType: topic
      resourceName: orders
      patternType: literal
      operations: [Write, Describe, Create]
      host: "*"
    - name: orders-readonly-topic
      principal: orders-readonly
      resourceType: topic
      resourceName: orders
      patternType: literal
      operations: [Read, Describe]
      host: "*"
    - name: orders-readonly-group
      principal: orders-readonly
      resourceType: group
      resourceName: orders-readonly-
      patternType: prefixed
      operations: [Read, Describe]
      host: "*"
```

The default principal mapping converts certificate `CN=orders-app` to Kafka principal `User:orders-app`. Keep identity names unique and stable. Changing `principalMappingRules` can instantly change authorization identities and must be treated as a breaking security migration.

The chart automatically makes its derived controller and broker certificate principals superusers so KRaft request forwarding and internal replication continue to work. Values in `authorization.superUsers` are also unrestricted and bypass ACL evaluation. Keep this list minimal; application identities should use ACLs, not superuser access. `allowEveryoneIfNoAclFound` defaults to `false`, meaning a resource without a matching ACL is accessible only to superusers.

### ACL bootstrap lifecycle

The post-install/post-upgrade ACL Job authenticates with `aclBootstrap.adminPrincipal`, which must also be listed in `superUsers`. With `helmSelfSigned`, an empty `adminSecretName` resolves to the matching generated client Secret. With `certManager` or `existingSecret`, supply an external Secret containing `keystore.p12`, `truststore.p12`, and the configured `passwordKey`.

Rules support `topic`, `group`, `transactional-id`, and `cluster` resources; `literal` and `prefixed` patterns; Kafka operations listed in `values.schema.json`; and an ACL host (`*` or an IP address). A cluster rule must use an empty `resourceName`. Use separate rules when an application needs topic and consumer-group permissions.

ACL reconciliation is deliberately **add-only** and idempotent:

- Installing or upgrading ensures every declared ACL exists.
- Removing or changing a rule in values does not delete the old ACL from KRaft metadata.
- Remove obsolete access explicitly with `kafka-acls.sh --remove`, verify the exact binding first, and preserve a rollback record.
- `runOnUpgrade: false` disables the post-upgrade Job; use this only when ACLs are managed separately.

This prevents a typo or incomplete values file from silently deleting production access. It also means Helm uninstall does not delete ACL records from retained KRaft metadata.

### Supplying client credentials

Do not copy a generated client Secret into Helm values. Mount it directly into an application pod or export it through an approved secret-distribution system. For a Java client using the generated layout:

```properties
security.protocol=SSL
ssl.truststore.type=PKCS12
ssl.truststore.location=/opt/kafka-client/truststore.p12
ssl.truststore.password=<value from password key>
ssl.keystore.type=PKCS12
ssl.keystore.location=/opt/kafka-client/keystore.p12
ssl.keystore.password=<value from password key>
ssl.key.password=<value from password key>
ssl.endpoint.identification.algorithm=https
```

Example Kubernetes projection for `orders-app`:

```yaml
volumes:
  - name: kafka-client
    secret:
      secretName: kafka-kafka-kraft-client-orders-app-tls
containers:
  - name: application
    volumeMounts:
      - name: kafka-client
        mountPath: /opt/kafka-client
        readOnly: true
```

Protect the admin Secret separately from application Secrets. Anyone holding a superuser keystore has unrestricted Kafka access. Generated client Secrets are retained and are not rotated or deleted merely because an identity is removed from values.

### Enabling authorization on an existing cluster

Enabling mTLS/ACLs is a breaking client migration, not a routine flag flip:

1. Define and distribute every required client certificate before enforcement.
2. Back up values, TLS Secrets, and KRaft metadata; keep a tested admin credential outside the cluster.
3. Stage controller and broker configuration with StatefulSet rolling-update partitions; do not allow both roles to roll concurrently.
4. Confirm each controller rejoins the quorum and each broker returns to full ISR.
5. Allow the ACL bootstrap Job to complete, then test admin, allowed, read-only, and denied operations.
6. Keep the previous values and credentials until application traffic is verified.

If no valid superuser credential is available after authorization becomes active, normal clients cannot repair ACLs. Recovery then requires a controlled configuration rollback or restoration of the intended admin Secret.

## Resources and scheduling

No resources are imposed by default because actual requirements depend on traffic, partitions, retention, and storage performance. Production values must set requests and memory limits. Prefer no CPU limit, or a generous limit, to avoid latency caused by CPU throttling. Keep the Kafka heap below total pod memory to preserve filesystem page cache.

The default uses preferred pod anti-affinity across Kubernetes nodes. Use `podAntiAffinity: required`, explicit `topologySpreadConstraints`, `affinity`, `nodeSelector`, and `tolerations` when production policy requires hard node or zone separation. Explicit topology selectors must include the release's `app.kubernetes.io/instance` label so separate Kafka clusters do not constrain each other.

The shipped examples are starting points, not capacity guarantees:

| Environment | Controllers (each) | Brokers (each) | Controller PVC | Broker PVC |
|---|---|---|---|---|
| UAT baseline | 1 CPU / 4Gi memory | 2 CPU / 8Gi memory | 10Gi | Calculate from UAT retention; 100Gi is only a default |
| Production baseline | 1 CPU / 5Gi memory | 4 CPU / 16Gi memory | 10Gi | Calculated capacity; example uses 1Ti |

Controller disks store the KRaft metadata log and snapshots, not topic payload. They are normally much smaller than broker disks, but must be durable, low-latency, and large enough for metadata growth, compaction/snapshot headroom, and operational margin. Ten GiB is a conservative starting point, not a universal requirement. Load-test CPU, memory, heap, page-cache headroom, network, IOPS, and throughput before approving either profile.

## NetworkPolicy

NetworkPolicy is disabled by default, which means the chart creates no network isolation. Enforcement also requires a CNI that implements Kubernetes NetworkPolicy.

```yaml
networkPolicy:
  enabled: true
  allowExternalClients: false
  dnsPorts: [53, 5353]
  extraIngress: []
  extraEgress: []
```

When enabled, controller/inter-broker ports are limited to this Helm release. `allowExternalClients: false` permits the client listener from **every pod in the release namespace**, not from a named application set. `true` permits that port from any source allowed to reach the pod network. `extraIngress` and `extraEgress` only add allowed flows; they cannot narrow the built-in rules because Kubernetes NetworkPolicies are additive. Use a dedicated namespace and platform network boundaries, or extend the chart and its tests if production requires named client selectors. Test rendered rules with the target CNI. DNS egress has no destination selector for cross-platform compatibility, so it permits TCP/UDP traffic to any reachable destination on the configured DNS ports; constrain this with a platform DNS policy where possible.

## Scaling

Helm does not make Kafka-aware scaling decisions.

- Broker scale-out: increase replicas, wait for registration, then reassign partitions.
- Broker scale-in: evacuate all replicas from the target broker before reducing replicas.
- Controller scale-out: increase `controller.replicas` but leave `kraft.controllerDirectoryIds` unchanged. The new ordinal formats with `--no-initial-controllers`; wait for catch-up, then run `kafka-metadata-quorum.sh add-controller`.
- Controller scale-in: only controllers added above the immutable initial count can be removed through the documented 0.5.x chart workflow. Run `remove-controller` before reducing replicas; the initial-controller identity contract cannot be reduced through chart values.

Do not change `controller.nodeIdBase`, `broker.nodeIdBase`, `kraft.clusterId`, the order or contents of `kraft.controllerDirectoryIds`, or an existing pod/PVC ordinal mapping.

Scaling does not rebalance partitions or rewrite existing topic replication factors. The `kafkaConfig.*replication.factor` settings are defaults for newly created topics and internal topics where applicable, not topic reconciliation. Before broker scale-in, move every replica away from the removed broker and ensure existing topics/internal topics remain satisfiable; the default RF=3 configuration cannot safely operate below three brokers without a separately reviewed reconfiguration.

Changing controller replicas updates pod-template inputs used by both roles and may roll controllers and brokers. A newly formatted controller starts outside the voter set; confirm it is caught up before `add-controller`. If storage for a dynamically added voter is lost, remove the old directory identity and add the replacement while a quorum majority remains healthy.

### Immutable cluster identity values

After first format, treat the release name/fullname, namespace, `clusterDomain`, listener names/ports, node-ID bases, `kraft.clusterId`, and the ordered `kraft.controllerDirectoryIds` list as immutable. Changing them can invalidate stored identities, TLS names, advertised listeners, or quorum membership. Replacing the disk of a dynamically added controller creates a new directory ID; remove the old voter and add the replacement explicitly while monitoring quorum redundancy.

## Upgrades and rollback

1. Confirm zero offline and under-replicated partitions.
2. Inspect `kafka-metadata-quorum.sh ... describe --status`.
3. Back up the values, identity/TLS material, PVC mapping, and dependencies listed in the disaster-recovery section.
4. Stage production changes explicitly; do not rely on `helm --wait` as a Kafka-aware orchestrator.
5. Confirm broker API versions, quorum health, and application traffic.
6. Upgrade Kafka feature levels separately only after the binary rollout is stable.

The chart never finalizes Kafka metadata or KRaft feature levels. This preserves the rollback window. A Kafka binary downgrade is supported only when the Apache Kafka upgrade documentation explicitly allows it.

Kubernetes rolls one pod at a time **within each StatefulSet**, but the controller and broker StatefulSets may reconcile concurrently. PDBs govern voluntary evictions and do not serialize StatefulSet updates. For binary, configuration, or TLS changes, use `controller.updateStrategy.rollingUpdate.partition` and `broker.updateStrategy.rollingUpdate.partition` to stage one ordinal at a time. Verify quorum lag and majority after every controller, then offline/under-replicated partitions and application traffic after every broker. Keep rollback values and old TLS material until the complete rollout passes. Automated zero-touch production sequencing is outside chart scope.

Probe success is not a Kafka health verdict: TCP readiness proves that a listener accepts connections, and liveness primarily verifies that the process remains alive. Neither verifies quorum correctness, ISR health, consumer lag, TLS authorization, or data availability. External monitoring and Kafka-aware rollout gates are mandatory.

## Configuration ownership

- `kafkaConfig` supplies broker-wide Kafka defaults such as partition count, replication factors, and auto-topic creation.
- `controller.extraConfig` and `broker.extraConfig` append role-specific properties.
- Chart-owned identity, listener, quorum, advertised-address, and log-directory properties are rejected if supplied through these maps.
- Configuration checksum changes roll the affected StatefulSets; Kafka dynamic configuration is not reconciled.
- Topic configuration and existing topic replication are never reconciled by Helm.

Listener names/ports, release identity, node-ID bases, and storage paths are chart-managed. PDBs, update strategy, probes, ServiceAccount, priority class, image pull Secrets, labels/annotations, affinity, selectors, and tolerations can be customized through their corresponding values. Render and diff every environment before upgrade.

## Monitoring and management UI

The official Kafka image does not bundle a Prometheus JMX exporter, and this chart does not introduce third-party sidecar images. Monitor Kafka using an independently governed JMX/OpenTelemetry integration. Alert on offline/under-replicated partitions, active controller count, quorum lag, request latency/errors, consumer lag, disk capacity, JVM memory/GC, and broker availability.

The chart deploys one read-only Kafbat UI Deployment by default, controlled by
`managementUi`. Kafbat `LOGIN_FORM` supports one local
user per instance and is incompatible with Kafbat RBAC, so different access
profiles require separate instances. Each instance uses a dedicated Kafka mTLS
principal whose ACLs define the maximum access available through that UI.

With `webLoginSecret.create: true`, a pre-install/pre-upgrade hook creates the
login Secret once and preserves it across upgrades. When its name is empty, the
chart derives `<release-fullname>-ui-<instance>-web-login`; for release `kafka`
and instance `readonly`, it is `kafka-kafka-kraft-ui-readonly-web-login`.
Retrieve the generated username and password when needed:

```bash
kubectl -n kafka get secret kafka-kafka-kraft-ui-readonly-web-login \
  -o jsonpath='{.data.username}' | base64 -d; echo
kubectl -n kafka get secret kafka-kafka-kraft-ui-readonly-web-login \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

The hook uses transient RBAC: `get` is limited to declared login Secret names;
Kubernetes cannot scope `create` by resource name, so namespace-wide Secret create
exists only while the hook runs and its ServiceAccount/Role/Binding are deleted on
success. Set `webLoginSecret.create: false` to supply a pre-created Secret instead.

Kafbat requires a retrievable password and does not provide a hashed local-user
database, so never put this password in values or Git. With `helmSelfSigned`, declare the UI principal
under `tls.helmSelfSigned.clientCertificates`; otherwise provide an explicit client
Secret containing `keystore.p12`, `truststore.p12`, and `password`.

Never reuse the Kafka admin Secret or make an UI principal a superuser. Kafbat
`readOnly` is an additional UI guard; Kafka ACLs are the enforcement boundary.
Routes are HTTPS-only with redirect, dynamic configuration, Swagger, and MCP are
disabled, and UI egress is limited to DNS and the broker client port. The optional
UI uses the pinned third-party `ghcr.io/kafbat/kafka-ui` image; Kafka nodes and
Kafka lifecycle jobs continue to use only the official `apache/kafka` image.

See [Kafka UI and runtime access administration](docs/KAFKA-UI-AND-RUNTIME-ACCESS.md)
for the values example, password-Secret command, ACLs, and multi-instance model.

Useful Kafka-aware checks from a pod containing the Kafka CLI are:

```bash
# Add --command-config /path/client.properties when TLS is enabled.
kafka-metadata-quorum.sh --bootstrap-server "$BOOTSTRAP" describe --status
kafka-topics.sh --bootstrap-server "$BOOTSTRAP" --describe --under-replicated-partitions
kafka-topics.sh --bootstrap-server "$BOOTSTRAP" --describe --unavailable-partitions
kafka-consumer-groups.sh --bootstrap-server "$BOOTSTRAP" --all-groups --describe
```

Treat management visibility, metrics export, alerting, and access control as separate workloads with independent lifecycle and resource limits.

## Backup, disaster recovery, uninstall, and reinstall

A recoverable installation requires more than PVC snapshots. Securely inventory and back up:

- Helm values and the exact chart/image versions;
- the environment values containing the KRaft cluster ID and ordered initial controller directory IDs;
- the Helm-managed CA key, server/client keystores, truststores, and password Secrets, or the external TLS/password Secrets and issuer/CA recovery dependencies;
- controller and broker PVC names, ordinals, StorageClasses, snapshots, and topology mapping;
- Kafka metadata, topic configuration, and any externally managed ACL/credential state.

Backups containing CA keys or passwords must be encrypted, access-controlled, audited, and restore-tested. Restore the exact identity values and TLS material before attaching retained PVCs, preserve the release fullname, namespace, ordinal-to-PVC mapping, cluster ID, and initial directory-ID order, and never attach an old Kafka disk to a different cluster ID. Replace a controller disk only while a quorum majority is healthy and follow Kafka's remove/add-controller procedure where its directory identity changes.

Helm uninstall intentionally does not remove everything. StatefulSet PVC retention, hook-created PVCs, and `helm.sh/resource-policy: keep` may leave PVCs, the self-signed TLS Secret, bootstrap ServiceAccounts/RBAC, and volume-permission SCC RoleBindings. Preserve the exact KRaft identity values separately before uninstall. Inventory retained objects before uninstall:

```bash
NS=kafka
RELEASE=kafka
kubectl -n "$NS" get pvc,secret,serviceaccount,role,rolebinding \
  -l app.kubernetes.io/instance="$RELEASE"
kubectl -n "$NS" get rolebinding \
  -l app.kubernetes.io/component=volume-permissions
```

Do not delete retained identity, TLS, or PVC data merely to make a reinstall clean. Reinstall against retained storage only with the exact immutable identity and naming contract. If data destruction is intentional, confirm backups and enumerate explicit resource names before deletion; never use broad label deletion without reviewing the matched objects.

## Security and operational boundaries

- The chart uses only the official JVM `apache/kafka` image for Kafka, permission Jobs, and self-signed TLS bootstrap.
- Helm templates never embed credential values. With `helmSelfSigned`, a Helm hook generates a CA, private keys, and a random PKCS12 password at install time and stores them in a retained Secret. KRaft IDs are externally generated non-secret identifiers stored in Helm values and release history.
- External access is intentionally out of scope in 0.5.x; it requires per-broker advertised addresses.
- The chart can add declared native Kafka ACLs, but destructive ACL removal, credential rotation, emergency access, connectors, schemas, replication across clusters, and automatic partition balancing remain operator responsibilities.
- SASL/SCRAM is not included in 0.5.x. Client identity uses mTLS certificate principals; `StandardAuthorizer` and add-only ACL bootstrap are enabled by default for the read-only Kafbat profile and remain configurable through values.
- NetworkPolicy is opt-in and its exact reachability boundaries are described above. DNS egress includes ports 53 and 5353 because OpenShift commonly translates DNS Service port 53 to endpoint port 5353. Validate `dnsPorts` against the target CNI before production use.
- PVC snapshots alone are not a complete Kafka disaster-recovery design. Test application-level replay, replication, and cluster recovery procedures.

## Troubleshooting

Start with release events, pod status, and the failing container logs:

```bash
helm status kafka -n kafka
kubectl -n kafka get pods,pvc,events --sort-by=.metadata.creationTimestamp
kubectl -n kafka logs kafka-kafka-kraft-controller-0
kubectl -n kafka logs kafka-kafka-kraft-broker-0
```

Common failure patterns:

| Symptom | Likely cause | Action |
|---|---|---|
| `manifest unknown` | The configured image tag/digest is absent from the registry | Verify the exact official image or approved mirrored digest before changing values |
| `AccessDeniedException` under `/var/lib/kafka/data` | CSI ownership/mode is incompatible with the workload UID/GID | Validate `fsGroup`; use the privileged `volumePermissions` workflow only if the CSI cannot support non-root access |
| `Log directory ... is already formatted` | Multiple format targets or stale/mismatched data | Do not delete `meta.properties`; verify chart version, configured log directories, cluster ID, node ID, and PVC ordinal mapping |
| Identity mismatch/refuses to format | Retained PVC is paired with different KRaft values, release identity, or ordinal | Restore the original values/naming contract; never force-format populated storage |
| TLS bootstrap hook times out | Image pull, API reachability, ServiceAccount/RBAC, or admission failure | Inspect the hook Job/pod and namespace events; confirm API TCP 443 and `get/create` Secret permission |
| TLS hostname verification fails | Client used an address absent from certificate SANs | Use the in-cluster bootstrap/pod DNS names or issue certificates for the intended addresses |
| Pods remain `Terminating` | Kafka is using the configured graceful shutdown window or storage detach is pending | Allow at least `terminationGracePeriodSeconds`, inspect events/finalizers, and do not force-delete a broker/controller unless quorum and data risk are understood |

For hooks that Helm deletes after success, run the installation with `--debug`, watch Jobs/events in another terminal, or temporarily reproduce the render in a disposable namespace. Do not print Secret data into CI logs while diagnosing TLS.

## Development and QA

```bash
chmod +x tests/render-tests.sh
tests/render-tests.sh
helm package .
```

Render an environment exactly as Helm sees it:

```bash
helm lint . --strict -f tests/identity-values.yaml -f tests/management-ui-values.yaml
helm template test . -n kafka \
  -f tests/identity-values.yaml \
  -f tests/management-ui-values.yaml \
  --api-versions route.openshift.io/v1 > /tmp/kafka-kraft.yaml
```

Recommended release gates also include kubeconform against the supported Kubernetes version, Pod Security restricted-policy checks, a disposable cluster smoke test, produce/consume validation, broker/controller failure tests, persistence restart tests, TLS hostname verification, certificate rotation, and OpenShift `restricted-v2` admission testing.

`tests/render-tests.sh` performs strict Helm linting plus schema, manifest, and generated-shell assertions. It is not a runtime, CNI, CSI, Kafka failover, certificate-rotation, or OpenShift admission test. Record those integration results separately for every supported platform and release.

## Key values

| Value | Default | Description |
|---|---:|---|
| `image.repository` | `apache/kafka` | Official Kafka JVM image repository |
| `image.tag` | `4.2.0` | Tested Kafka version; never `latest` |
| `kraft.clusterId` | required | Immutable 22-character Kafka cluster UUID; not a credential |
| `kraft.controllerDirectoryIds` | required | Ordered immutable UUID list for the original controller ordinals |
| `controller.replicas` | `3` | Dedicated KRaft controllers |
| `broker.replicas` | `3` | Dedicated Kafka brokers |
| `controller.persistence.enabled` | `false` | Controller metadata durability |
| `broker.persistence.enabled` | `false` | Broker log durability |
| `*.persistence.storageClass` | `""` | Omit storageClassName/use cluster default |
| `volumePermissions.enabled` | `false` | Run privileged preflight Jobs for CSI permission repair |
| `tls.enabled` | `true` | Enable encrypted listeners |
| `tls.provider` | `helmSelfSigned` | `certManager`, `existingSecret`, or `helmSelfSigned` |
| `tls.helmSelfSigned.secretName` | derived | Retained CA/server PKCS12 Secret |
| `tls.helmSelfSigned.clientCertificates` | `kafka-admin`, `kafka-ui-readonly` | Retained per-client mTLS Secrets generated by the Helm hook |
| `tls.clientAuth` | `required` | Require CA-signed client certificates |
| `authorization.enabled` | `true` | Enable KRaft `StandardAuthorizer`; requires mTLS client authentication |
| `authorization.superUsers` | `[kafka-admin]` | Additional unrestricted client principals; internal role principals are derived |
| `authorization.aclBootstrap.enabled` | `true` | Run the add-only ACL post-install/post-upgrade Job |
| `authorization.rules` | read-only Kafbat wildcard ACLs | Declarative ACL bindings to ensure; omission never deletes stored ACLs |
| `managementUi.enabled` | `true` | Deploy one internal read-only Kafbat UI instance |
| `networkPolicy.enabled` | `false` | Opt in to chart-managed Kafka network flows after platform validation |
| `networkPolicy.dnsPorts` | `[53, 5353]` | DNS service/endpoint ports permitted for egress |
| `compatibility.openshift.adaptSecurityContext` | `auto` | `auto`, `force`, or `disabled` OpenShift fsGroup adaptation |
| `controller.updateStrategy` / `broker.updateStrategy` | `RollingUpdate` | Kubernetes rollout strategy; use partitions for staged production changes |
| `*.podDisruptionBudget.enabled` | `true` | Protect voluntary disruption; does not serialize StatefulSet rollouts |

Additional configuration groups are documented inline in `values.yaml` and constrained by `values.schema.json`:

| Group | Purpose |
|---|---|
| `listeners`, `service`, `clusterDomain` | Internal listener names/ports and Kubernetes DNS contract |
| `controller`, `broker` | Replicas, heap, resources, persistence, scheduling, PDBs, rollout strategy, and role config |
| `kafkaConfig` | Broker defaults; not an existing-topic reconciler |
| `podSecurityContext`, `containerSecurityContext`, `serviceAccount` | Workload security and identity settings |
| `volumePermissions` | Opt-in privileged PVC repair lifecycle |
| `tls` | Provider, trust/password Secret contract, client-certificate policy, and bootstrap resources |
| `networkPolicy` | Opt-in ingress/egress policy and extension rules |
| `probes`, `terminationGracePeriodSeconds`, `priorityClassName` | Pod lifecycle and scheduling priority |
| `commonLabels`, `commonAnnotations` | Shared metadata; reserved selector labels cannot be overridden |
| `compatibility.openshift` | Online/offline OpenShift security-context adaptation |
