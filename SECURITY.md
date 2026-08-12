# Security policy

## Privileged PVC repair

`volumePermissions.enabled` is disabled by default. Enabling it creates a retained service account authorized for the configured OpenShift SCCs and runs privileged Helm hook Jobs against Kafka PVCs. Restrict who may install such values, review the generated RoleBindings, and prefer storage that natively honors `fsGroup`. Remove the retained service account and bindings manually when the repair capability is no longer required.

Do not report credentials, private keys, or production configuration in a public issue. KRaft IDs are not credentials, but their integrity is critical: changing them can prevent startup or format replacement storage with the wrong identity. Protect identity-value changes with destructive-change review and preserve the exact ordered values for recovery.

## KRaft identity values

`kraft.clusterId` and `kraft.controllerDirectoryIds` are non-secret identifiers
stored in Helm values, release history, and rendered workload configuration. They
must be generated explicitly with the pinned Kafka tooling and are never generated
by Helm. Treat their order and content as immutable once any Kafka storage has been
formatted. Anyone permitted to change these values can cause a cluster-wide outage
or influence how empty replacement storage is formatted; use CODEOWNERS or an
equivalent protected approval path. Existing populated storage is checked against
the configured identity and fails closed on mismatch.

Only chart versions listed as supported in `README.md` receive fixes. Kafka and base-image vulnerabilities are addressed by validating a supported upstream Apache Kafka release and issuing a chart release with an updated compatibility matrix and image digest.

Except when the explicitly enabled `helmSelfSigned` provider is used, the chart does not own an issuing CA or generate application credentials. With that provider, each declared client identity receives a retained Secret containing its private key and PKCS12 stores. Restrict each application to its own Secret and never mount the admin identity or CA key into application workloads. Rotate exposed certificates and keys using the documented provider-specific process, then perform a controlled Kafka restart.

## Helm-managed self-signed CA

The optional `helmSelfSigned` provider creates a private CA in a retained namespace Secret. Its bootstrap identity has namespace-only `get/create` permission covering all Secrets and uses no cluster-scoped or OpenShift-specific API. Kafka containers project only selected keys, but a node/kubelet or Secret-reader compromise can expose the complete server Secret including `ca.key`. Restrict use of the bootstrap ServiceAccount, protect and back up retained Secrets, and treat disclosure of `ca.key` as compromise of every certificate signed by that CA. Automatic CA, server-leaf, and client-leaf rotation is intentionally unsupported.

## Kafka authorization

Native `StandardAuthorizer`, mTLS client authentication, and ACL bootstrap are enabled by default for the read-only Kafbat profile. Authorization is deny-by-default and derives the internal broker/controller superusers required by KRaft request forwarding. The default UI principal has wildcard read/describe visibility across topics and consumer groups, which exposes all message data and metadata to anyone who knows the UI web login. Additional `authorization.superUsers` bypass all ACL checks; keep that list minimal and protect its client Secrets as break-glass credentials.

The Helm hook reconciles ACLs add-only. Removing a rule from values does not revoke the ACL stored in KRaft metadata. Operators must review and explicitly remove obsolete bindings, retain an audited rollback record, test denied operations as well as allowed operations, and maintain a recoverable admin identity outside the cluster. ACLs do not replace NetworkPolicy, Secret encryption at rest, or application-level credential rotation.

The management UI login bootstrap hook generates a random password directly in the cluster and creates a retained Kubernetes Secret; the credential is not rendered into Helm manifests or values. Existing non-empty username/password keys are preserved on upgrades. Its temporary Role restricts Secret reads to the exact declared names. Kubernetes RBAC cannot restrict Secret creation by name, so the hook temporarily has namespace-wide Secret `create`; the hook ServiceAccount, Role, and RoleBinding are deleted after success. Anyone with permission to read the resulting Secret can retrieve the UI credential.
