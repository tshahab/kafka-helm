# Changelog

All notable chart changes are documented here. This project follows Semantic Versioning for the chart; Kafka compatibility is tracked separately in `README.md`.

## 0.2.0 - 2026-08-10

- Added opt-in pre-install/pre-upgrade PVC permission repair with retained ordinal PVCs, a dedicated retained OpenShift SCC service account, and temporary privileged Jobs.
- Allowed configurable DNS endpoint ports 53 and 5353 in NetworkPolicy while retaining release-scoped Kafka traffic rules.
- Fixed controller storage formatting by making `log.dirs` equal `metadata.log.dir` and making format operations idempotent with `--ignore-formatted`.

## 0.1.0 - 2026-08-06

- Initial KRaft-only chart using the official Apache Kafka 4.2.0 JVM image.
- Dedicated dynamic-quorum controllers and brokers.
- Optional persistence and TLS through cert-manager or existing PKCS12 Secrets, including optional client mTLS.
- OpenShift-compatible security defaults, NetworkPolicy, PDBs, identity validation, and render QA.
