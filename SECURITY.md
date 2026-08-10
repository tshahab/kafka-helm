# Security policy

Do not report credentials, private keys, KRaft identities, or production configuration in a public issue. Report suspected vulnerabilities through the owning organization's private security channel.

Only chart versions listed as supported in `README.md` receive fixes. Kafka and base-image vulnerabilities are addressed by validating a supported upstream Apache Kafka release and issuing a chart release with an updated compatibility matrix and image digest.

The chart never owns an issuing CA or generates application credentials. Rotate exposed certificates and keys using the organization's PKI process, then perform the documented controlled Kafka restart.
