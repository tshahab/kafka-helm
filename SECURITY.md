# Security policy

## Privileged PVC repair

`volumePermissions.enabled` is disabled by default. Enabling it creates a retained service account authorized for the configured OpenShift SCCs and runs privileged Helm hook Jobs against Kafka PVCs. Restrict who may install such values, review the generated RoleBindings, and prefer storage that natively honors `fsGroup`. Remove the retained service account and bindings manually when the repair capability is no longer required.

Do not report credentials, private keys, KRaft identities, or production configuration in a public issue. Report suspected vulnerabilities through the owning organization's private security channel.

Only chart versions listed as supported in `README.md` receive fixes. Kafka and base-image vulnerabilities are addressed by validating a supported upstream Apache Kafka release and issuing a chart release with an updated compatibility matrix and image digest.

The chart never owns an issuing CA or generates application credentials. Rotate exposed certificates and keys using the organization's PKI process, then perform the documented controlled Kafka restart.
