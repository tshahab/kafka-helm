# Changelog

All notable chart changes are documented here. This project follows Semantic Versioning for the chart; Kafka compatibility is tracked separately in `README.md`.

## 0.1.0 - 2026-08-06

- Initial KRaft-only chart using the official Apache Kafka 4.2.0 JVM image.
- Dedicated dynamic-quorum controllers and brokers.
- Optional persistence and TLS through cert-manager or existing PKCS12 Secrets, including optional client mTLS.
- OpenShift-compatible security defaults, NetworkPolicy, PDBs, identity validation, and render QA.
