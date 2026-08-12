# Changelog

## 0.5.0 - 2026-08-12

- Breaking: replace the external KRaft identity Secret contract with explicit
  `kraft.clusterId` and ordered `kraft.controllerDirectoryIds` values.
- Derive the immutable original-controller count from the directory-ID list and
  remove the duplicate `kraft.initialControllerReplicas` setting.
- Add Kafka UUID, uniqueness, list-size, render, and no-identity-Secret tests.
- Update UAT, production examples, recovery guidance, and security classification.
- Add separate Kafbat UI instances with local LOGIN_FORM authentication,
  dedicated mTLS principals, read-only profiles, HTTPS Routes, and NetworkPolicies.
- Enable one internal Kafbat UI by default with read/describe access to all topics
  and groups, cluster describe access, and no mutation permissions.
- Generate each enabled Kafbat instance's retained local-login Secret through a
  create-once hook with transient RBAC and no credentials in Helm release state.
- Reject overrides of chart-owned Kafka security properties and mutating ACLs for
  read-only UI identities; validate UI client identities and Route API support.
- Give cert-manager role certificates deterministic subjects matching Kafka's
  internal principals, support Route FQDNs, and use the configured TLS password key.
- Remove environment-specific UAT values from the repository and history and use
  sanitized fixtures while keeping future environment values trackable.

## 0.4.0 - 2026-08-10

- Add opt-in Kafka KRaft `StandardAuthorizer` with deny-by-default ACL enforcement.
- Add Helm-managed per-client mTLS certificate Secrets for the self-signed provider.
- Add an idempotent, add-only post-install/post-upgrade ACL bootstrap Job.
- Add schema validation, render tests, UAT authorization profiles, detailed architecture/security diagrams, and ACL operations documentation.

All notable chart changes are documented here. This project follows Semantic Versioning for the chart; Kafka compatibility is tracked separately in `README.md`.

## 0.3.0 - 2026-08-10

- Added an optional Helm-managed self-signed TLS provider with no cert-manager or OpenShift certificate API dependency.
- Added atomic retained CA/PKCS12 Secret creation using OpenSSL and `keytool` from the official Apache Kafka image.
- Limited bootstrap RBAC to namespace-scoped Secret `get/create` and prevented Kafka pods from mounting the CA private key.

## 0.2.0 - 2026-08-10

- Added opt-in pre-install/pre-upgrade PVC permission repair with retained ordinal PVCs, a dedicated retained OpenShift SCC service account, and temporary privileged Jobs.
- Allowed configurable DNS endpoint ports 53 and 5353 in NetworkPolicy while retaining release-scoped Kafka traffic rules.
- Fixed controller storage formatting by making `log.dirs` equal `metadata.log.dir` and making format operations idempotent with `--ignore-formatted`.

## 0.1.0 - 2026-08-06

- Initial KRaft-only chart using the official Apache Kafka 4.2.0 JVM image.
- Dedicated dynamic-quorum controllers and brokers.
- Optional persistence and TLS through cert-manager or existing PKCS12 Secrets, including optional client mTLS.
- OpenShift-compatible security defaults, NetworkPolicy, PDBs, identity validation, and render QA.
