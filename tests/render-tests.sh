#!/usr/bin/env bash
set -euo pipefail
chart_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

helm lint "${chart_dir}" --strict
helm template test "${chart_dir}" --namespace kafka > "${tmp_dir}/default.yaml"

if grep -q '^kind: PersistentVolumeClaim$' "${tmp_dir}/default.yaml"; then
  echo "default render unexpectedly contains a PVC" >&2; exit 1
fi
if grep -q 'initContainers:' "${tmp_dir}/default.yaml"; then
  echo "default render unexpectedly contains an init container" >&2; exit 1
fi
if [ "$(grep -c 'mountPath: /tmp' "${tmp_dir}/default.yaml")" -ne 2 ]; then
  echo "default render must mount a writable ephemeral /tmp for both Kafka roles" >&2; exit 1
fi
if grep -q 'name: data' "${tmp_dir}/default.yaml"; then
  echo "ephemeral default must not mount a root-owned data volume" >&2; exit 1
fi
if grep -q '^kind: Certificate$' "${tmp_dir}/default.yaml"; then
  echo "default render unexpectedly contains a Certificate" >&2; exit 1
fi
grep -q 'repository: apache/kafka' "${chart_dir}/values.yaml"
grep -q 'process.roles=controller' "${tmp_dir}/default.yaml"
grep -q 'process.roles=broker' "${tmp_dir}/default.yaml"
grep -q 'controller.quorum.bootstrap.servers=' "${tmp_dir}/default.yaml"
grep -q 'listener.security.protocol.map=CONTROLLER:PLAINTEXT' "${tmp_dir}/default.yaml"
if grep -q '^kind: NetworkPolicy$' "${tmp_dir}/default.yaml"; then
  echo "default render unexpectedly contains a platform-specific NetworkPolicy" >&2; exit 1
fi
helm template test "${chart_dir}" --namespace kafka \
  --set networkPolicy.enabled=true > "${tmp_dir}/network-policy.yaml"
grep -q '^kind: NetworkPolicy$' "${tmp_dir}/network-policy.yaml"
grep -q 'protocol: UDP' "${tmp_dir}/network-policy.yaml"
grep -q 'port: 5353' "${tmp_dir}/network-policy.yaml"
if grep -q 'namespaceSelector: {}' "${tmp_dir}/network-policy.yaml"; then
  echo "DNS egress must support host-network and node-local resolvers" >&2; exit 1
fi

helm template test "${chart_dir}" --namespace kafka \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true > "${tmp_dir}/persistent.yaml"
grep -q 'volumeClaimTemplates:' "${tmp_dir}/persistent.yaml"
if grep -q 'storageClassName: ""' "${tmp_dir}/persistent.yaml"; then
  echo "empty storageClassName must be omitted" >&2; exit 1
fi
grep -q 'metadata.log.dir=/var/lib/kafka/data/metadata' "${tmp_dir}/persistent.yaml"
grep -q 'log.dirs=/var/lib/kafka/data/metadata' "${tmp_dir}/persistent.yaml"
grep -q -- '--ignore-formatted' "${tmp_dir}/persistent.yaml"

helm template test "${chart_dir}" --namespace kafka \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true > "${tmp_dir}/volume-permissions.yaml"
test "$(grep -c '^kind: PersistentVolumeClaim$' "${tmp_dir}/volume-permissions.yaml")" -eq 6
test "$(grep -c '^kind: Job$' "${tmp_dir}/volume-permissions.yaml")" -eq 6
test "$(grep -c 'system:openshift:scc:' "${tmp_dir}/volume-permissions.yaml")" -eq 2
grep -q 'helm.sh/hook: pre-install' "${tmp_dir}/volume-permissions.yaml"
grep -q 'helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded' "${tmp_dir}/volume-permissions.yaml"
grep -q 'privileged: true' "${tmp_dir}/volume-permissions.yaml"
grep -q 'name: DIRECTORY_MODE' "${tmp_dir}/volume-permissions.yaml"
grep -q 'value: "0777"' "${tmp_dir}/volume-permissions.yaml"
grep -q 'name: FILE_MODE' "${tmp_dir}/volume-permissions.yaml"
grep -q 'value: "0666"' "${tmp_dir}/volume-permissions.yaml"

helm template test "${chart_dir}" --namespace kafka --is-upgrade \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true > "${tmp_dir}/volume-permissions-upgrade.yaml"
if grep -q '^kind: PersistentVolumeClaim$' "${tmp_dir}/volume-permissions-upgrade.yaml"; then
  echo "upgrade render must not attempt to recreate retained PVC hooks" >&2; exit 1
fi
if grep -q '^kind: Job$' "${tmp_dir}/volume-permissions-upgrade.yaml"; then
  echo "permission Jobs must not run against live PVCs by default" >&2; exit 1
fi
helm template test "${chart_dir}" --namespace kafka --is-upgrade \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true \
  --set volumePermissions.runOnUpgrade=true > "${tmp_dir}/volume-permissions-maintenance-upgrade.yaml"
test "$(grep -c '^kind: Job$' "${tmp_dir}/volume-permissions-maintenance-upgrade.yaml")" -eq 6
grep -q 'helm.sh/hook: pre-install,pre-upgrade' "${tmp_dir}/volume-permissions-maintenance-upgrade.yaml"

helm template test "${chart_dir}" --namespace kafka \
  --set tls.enabled=true \
  --set tls.provider=certManager \
  --set tls.passwordSecret.name=kafka-p12 \
  --set tls.certManager.issuerRef.name=platform-ca > "${tmp_dir}/tls.yaml"
test "$(grep -c '^kind: Certificate$' "${tmp_dir}/tls.yaml")" -eq 2
grep -q 'CLIENT:SSL' "${tmp_dir}/tls.yaml"

helm template test "${chart_dir}" --namespace kafka \
  --set tls.enabled=true \
  --set tls.provider=existingSecret \
  --set tls.passwordSecret.name=kafka-p12 \
  --set tls.existingSecret.controllerSecretName=controller-tls \
  --set tls.existingSecret.brokerSecretName=broker-tls > "${tmp_dir}/tls-existing.yaml"
if grep -q '^kind: Certificate$' "${tmp_dir}/tls-existing.yaml"; then
  echo "existingSecret TLS must not create Certificates" >&2; exit 1
fi

long_release=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
helm template "${long_release}" "${chart_dir}" --namespace kafka > "${tmp_dir}/long-name.yaml"
if yq -r 'select(.metadata.name != null) | .metadata.name' "${tmp_dir}/long-name.yaml" | awk 'length($0)>63 {exit 1}'; then :; else
  echo "derived resource name exceeds 63 characters" >&2; exit 1
fi
helm template "${long_release}" "${chart_dir}" --namespace kafka \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true > "${tmp_dir}/long-name-permissions.yaml"
if yq -r 'select(.metadata.name != null) | .metadata.name' "${tmp_dir}/long-name-permissions.yaml" | awk 'length($0)>63 {exit 1}'; then :; else
  echo "volume-permission resource name exceeds 63 characters" >&2; exit 1
fi

helm template test "${chart_dir}" --namespace kafka --api-versions security.openshift.io/v1 > "${tmp_dir}/openshift.yaml"
if yq 'select(.kind == "StatefulSet") | .spec.template.spec.securityContext.fsGroup' "${tmp_dir}/openshift.yaml" | grep -qv '^null$\|^---$'; then
  echo "OpenShift auto mode must omit fixed fsGroup" >&2; exit 1
fi

if helm template test "${chart_dir}" --set broker.nodeIdBase=1 >/dev/null 2>&1; then
  echo "overlapping node IDs should fail" >&2; exit 1
fi
if helm template test "${chart_dir}" --set volumePermissions.enabled=true >/dev/null 2>&1; then
  echo "volume permissions without persistence should fail" >&2; exit 1
fi
if helm template test "${chart_dir}" --set broker.replicas=2 >/dev/null 2>&1; then
  echo "replication factors above broker count should fail" >&2; exit 1
fi
if helm template test "${chart_dir}" --set-string kafkaConfig.listeners=PLAINTEXT://:9092 >/dev/null 2>&1; then
  echo "managed Kafka properties must not be overridden" >&2; exit 1
fi
if helm template test "${chart_dir}" -f "${chart_dir}/tests/invalid-reserved-label.yaml" >/dev/null 2>&1; then
  echo "selector labels must not be overridden" >&2; exit 1
fi
echo "All render tests passed"
