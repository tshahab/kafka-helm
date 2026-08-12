#!/usr/bin/env bash
set -euo pipefail
chart_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
identity_values="${chart_dir}/tests/identity-values.yaml"
features_disabled_values="${chart_dir}/tests/features-disabled-values.yaml"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

helm lint "${chart_dir}" --strict --values "${identity_values}"
helm_template() { helm template "$@" --values "${identity_values}"; }
helm_template_core() { helm template "$@" --values "${identity_values}" --values "${features_disabled_values}"; }
helm_template test "${chart_dir}" --namespace kafka > "${tmp_dir}/default.yaml"

if grep -q '^kind: PersistentVolumeClaim$' "${tmp_dir}/default.yaml"; then
  echo "default render unexpectedly contains a PVC" >&2; exit 1
fi
if grep -q 'initContainers:' "${tmp_dir}/default.yaml"; then
  echo "default render unexpectedly contains an init container" >&2; exit 1
fi
if [ "$(grep -c 'mountPath: /tmp' "${tmp_dir}/default.yaml")" -ne 4 ]; then
  echo "default render must mount writable ephemeral /tmp volumes for Kafka, Kafbat, and ACL bootstrap" >&2; exit 1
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
if grep -q 'kafka-kraft-identity\|mountPath: /opt/kafka-secrets/identity' "${tmp_dir}/default.yaml"; then
  echo "render must not reference a KRaft identity Secret" >&2; exit 1
fi
grep -q 'cluster_id="MkU3OEVBNTcwNTJENDM2Qk"' "${tmp_dir}/default.yaml"
grep -q '"OTMxM0FBNzFDRTQxNjExQ0"' "${tmp_dir}/default.yaml"
grep -q 'listener.security.protocol.map=CONTROLLER:SSL' "${tmp_dir}/default.yaml"
grep -q '^kind: NetworkPolicy$' "${tmp_dir}/default.yaml"
grep -q 'authorizer.class.name=org.apache.kafka.metadata.authorizer.StandardAuthorizer' "${tmp_dir}/default.yaml"
grep -q 'ghcr.io/kafbat/kafka-ui:v1.5.0' "${tmp_dir}/default.yaml"
grep -q -- '--topic "\*"' "${tmp_dir}/default.yaml"
grep -q -- '--group "\*"' "${tmp_dir}/default.yaml"
grep -q -- '--operation "Read"' "${tmp_dir}/default.yaml"
grep -q 'KAFKA_CLUSTERS_0_READONLY' "${tmp_dir}/default.yaml"
grep -q 'name: test-kafka-kraft-ui-login-bootstrap' "${tmp_dir}/default.yaml"
grep -q 'resourceNames:' "${tmp_dir}/default.yaml"
grep -q 'test-kafka-kraft-ui-readonly-web-login' "${tmp_dir}/default.yaml"
grep -q 'verbs: \[create\]' "${tmp_dir}/default.yaml"
grep -q 'helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded' "${tmp_dir}/default.yaml"
if grep -q '^kind: Secret$' "${tmp_dir}/default.yaml"; then
  echo "generated Kafbat credentials must not appear in rendered Helm Secrets" >&2; exit 1
fi
bash -n <(yq -r 'select(.kind == "Job" and (.metadata.name | test("ui-login-bootstrap$"))) | .spec.template.spec.containers[0].args[0]' "${tmp_dir}/default.yaml")
helm_template test "${chart_dir}" --namespace kafka \
  -f "${chart_dir}/tests/management-ui-external-login-values.yaml" > "${tmp_dir}/external-ui-login-secret.yaml"
if grep -q 'ui-login-bootstrap' "${tmp_dir}/external-ui-login-secret.yaml"; then
  echo "external Kafbat login Secret mode must not render bootstrap resources" >&2; exit 1
fi
if grep -q '^kind: Route$' "${tmp_dir}/default.yaml"; then
  echo "default management UI must not expose an OpenShift Route" >&2; exit 1
fi

helm_template test "${chart_dir}" --namespace kafka \
  -f "${chart_dir}/tests/management-ui-values.yaml" \
  --api-versions route.openshift.io/v1 > "${tmp_dir}/management-ui.yaml"
test "$(grep -c '^kind: Deployment$' "${tmp_dir}/management-ui.yaml")" -eq 1
test "$(grep -c '^kind: Route$' "${tmp_dir}/management-ui.yaml")" -eq 1
grep -q 'ghcr.io/kafbat/kafka-ui:v1.5.0' "${tmp_dir}/management-ui.yaml"
grep -q 'value: LOGIN_FORM' "${tmp_dir}/management-ui.yaml"
grep -q 'name: KAFKA_CLUSTERS_0_READONLY' "${tmp_dir}/management-ui.yaml"
grep -q 'value: "true"' "${tmp_dir}/management-ui.yaml"
grep -q 'automountServiceAccountToken: false' "${tmp_dir}/management-ui.yaml"
grep -q 'test-kafka-kraft-client-kafka-ui-readonly-tls' "${tmp_dir}/management-ui.yaml"
grep -q 'insecureEdgeTerminationPolicy: Redirect' "${tmp_dir}/management-ui.yaml"
grep -q 'key: store-password' "${tmp_dir}/management-ui.yaml"
helm_template test "${chart_dir}" --namespace kafka \
  -f "${chart_dir}/tests/management-ui-values.yaml" \
  --set managementUi.instances[0].route.host=readonly.kafka.example.com \
  --api-versions route.openshift.io/v1 > "${tmp_dir}/management-ui-fqdn.yaml"
grep -q 'host: readonly.kafka.example.com' "${tmp_dir}/management-ui-fqdn.yaml"
helm_template_core test "${chart_dir}" --namespace kafka \
  --set networkPolicy.enabled=true > "${tmp_dir}/network-policy.yaml"
grep -q '^kind: NetworkPolicy$' "${tmp_dir}/network-policy.yaml"
grep -q 'protocol: UDP' "${tmp_dir}/network-policy.yaml"
grep -q 'port: 5353' "${tmp_dir}/network-policy.yaml"
if grep -q 'namespaceSelector: {}' "${tmp_dir}/network-policy.yaml"; then
  echo "DNS egress must support host-network and node-local resolvers" >&2; exit 1
fi

helm_template_core test "${chart_dir}" --namespace kafka \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true > "${tmp_dir}/persistent.yaml"
grep -q 'volumeClaimTemplates:' "${tmp_dir}/persistent.yaml"
if grep -q 'storageClassName: ""' "${tmp_dir}/persistent.yaml"; then
  echo "empty storageClassName must be omitted" >&2; exit 1
fi
grep -q 'metadata.log.dir=/var/lib/kafka/data/metadata' "${tmp_dir}/persistent.yaml"
grep -q 'log.dirs=/var/lib/kafka/data/metadata' "${tmp_dir}/persistent.yaml"
grep -q -- '--ignore-formatted' "${tmp_dir}/persistent.yaml"

helm_template_core test "${chart_dir}" --namespace kafka \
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

helm_template_core test "${chart_dir}" --namespace kafka --is-upgrade \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true > "${tmp_dir}/volume-permissions-upgrade.yaml"
if grep -q '^kind: PersistentVolumeClaim$' "${tmp_dir}/volume-permissions-upgrade.yaml"; then
  echo "upgrade render must not attempt to recreate retained PVC hooks" >&2; exit 1
fi
if grep -q '^kind: Job$' "${tmp_dir}/volume-permissions-upgrade.yaml"; then
  echo "permission Jobs must not run against live PVCs by default" >&2; exit 1
fi
helm_template_core test "${chart_dir}" --namespace kafka --is-upgrade \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true \
  --set volumePermissions.runOnUpgrade=true > "${tmp_dir}/volume-permissions-maintenance-upgrade.yaml"
test "$(grep -c '^kind: Job$' "${tmp_dir}/volume-permissions-maintenance-upgrade.yaml")" -eq 6
grep -q 'helm.sh/hook: pre-install,pre-upgrade' "${tmp_dir}/volume-permissions-maintenance-upgrade.yaml"

helm_template_core test "${chart_dir}" --namespace kafka \
  --set tls.enabled=true \
  --set tls.provider=certManager \
  --set tls.passwordSecret.name=kafka-p12 \
  --set tls.certManager.issuerRef.name=platform-ca > "${tmp_dir}/tls.yaml"
test "$(grep -c '^kind: Certificate$' "${tmp_dir}/tls.yaml")" -eq 2
grep -q 'CLIENT:SSL' "${tmp_dir}/tls.yaml"
grep -q 'commonName: "controller.kafka.svc.cluster.local"' "${tmp_dir}/tls.yaml"
grep -q 'commonName: "broker.kafka.svc.cluster.local"' "${tmp_dir}/tls.yaml"

helm_template_core test "${chart_dir}" --namespace kafka \
  --set tls.enabled=true \
  --set tls.provider=existingSecret \
  --set tls.passwordSecret.name=kafka-p12 \
  --set tls.existingSecret.controllerSecretName=controller-tls \
  --set tls.existingSecret.brokerSecretName=broker-tls > "${tmp_dir}/tls-existing.yaml"
if grep -q '^kind: Certificate$' "${tmp_dir}/tls-existing.yaml"; then
  echo "existingSecret TLS must not create Certificates" >&2; exit 1
fi

helm_template_core test "${chart_dir}" --namespace kafka \
  --set tls.enabled=true \
  --set tls.provider=helmSelfSigned > "${tmp_dir}/tls-selfsigned.yaml"
if grep -q '^kind: Certificate$' "${tmp_dir}/tls-selfsigned.yaml"; then
  echo "helmSelfSigned must not require cert-manager resources" >&2; exit 1
fi
test "$(grep -c '^kind: Job$' "${tmp_dir}/tls-selfsigned.yaml")" -eq 1
test "$(grep -c '^kind: Role$' "${tmp_dir}/tls-selfsigned.yaml")" -eq 1
grep -q 'verbs: \[get, create\]' "${tmp_dir}/tls-selfsigned.yaml"
grep -q 'controller-keystore.p12' "${tmp_dir}/tls-selfsigned.yaml"
grep -q 'broker-keystore.p12' "${tmp_dir}/tls-selfsigned.yaml"
grep -q 'truststore.p12' "${tmp_dir}/tls-selfsigned.yaml"
grep -q 'helm.sh/resource-policy.*keep' "${tmp_dir}/tls-selfsigned.yaml"
grep -q 'openssl req -x509' "${tmp_dir}/tls-selfsigned.yaml"
grep -q 'keytool -importcert' "${tmp_dir}/tls-selfsigned.yaml"
if grep -q 'security.openshift.io\|cert-manager.io' "${tmp_dir}/tls-selfsigned.yaml"; then
  echo "helmSelfSigned must not depend on OpenShift SCC or cert-manager APIs" >&2; exit 1
fi
bash -n <(yq -r 'select(.kind == "Job" and .metadata.name == "test-kafka-kraft-tls-bootstrap") | .spec.template.spec.containers[0].args[0]' "${tmp_dir}/tls-selfsigned.yaml")

helm_template test "${chart_dir}" --namespace kafka \
  -f "${chart_dir}/tests/authorization-values.yaml" > "${tmp_dir}/authorization.yaml"
grep -q 'authorizer.class.name=org.apache.kafka.metadata.authorizer.StandardAuthorizer' "${tmp_dir}/authorization.yaml"
grep -q 'allow.everyone.if.no.acl.found=false' "${tmp_dir}/authorization.yaml"
grep -q 'ssl.principal.mapping.rules=RULE:' "${tmp_dir}/authorization.yaml"
grep -q 'User:kafka-admin' "${tmp_dir}/authorization.yaml"
grep -q 'helm.sh/hook: post-install,post-upgrade' "${tmp_dir}/authorization.yaml"
grep -q -- '--allow-principal "User:orders-writer"' "${tmp_dir}/authorization.yaml"
grep -q -- '--topic "orders"' "${tmp_dir}/authorization.yaml"
grep -q 'client-kafka-admin-tls' "${tmp_dir}/authorization.yaml"
grep -q 'client-orders-writer-tls' "${tmp_dir}/authorization.yaml"
test "$(grep -c '^kind: Job$' "${tmp_dir}/authorization.yaml")" -eq 2
bash -n <(yq -r 'select(.kind == "Job" and (.metadata.name | test("acl-bootstrap$"))) | .spec.template.spec.containers[0].args[0]' "${tmp_dir}/authorization.yaml")
bash -n <(yq -r 'select(.kind == "Job" and (.metadata.name | test("tls-bootstrap$"))) | .spec.template.spec.containers[0].args[0]' "${tmp_dir}/authorization.yaml")

long_release=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
helm_template "${long_release}" "${chart_dir}" --namespace kafka > "${tmp_dir}/long-name.yaml"
if yq -r 'select(.metadata.name != null) | .metadata.name' "${tmp_dir}/long-name.yaml" | awk 'length($0)>63 {exit 1}'; then :; else
  echo "derived resource name exceeds 63 characters" >&2; exit 1
fi
helm_template "${long_release}" "${chart_dir}" --namespace kafka \
  --set controller.persistence.enabled=true \
  --set broker.persistence.enabled=true \
  --set volumePermissions.enabled=true > "${tmp_dir}/long-name-permissions.yaml"
if yq -r 'select(.metadata.name != null) | .metadata.name' "${tmp_dir}/long-name-permissions.yaml" | awk 'length($0)>63 {exit 1}'; then :; else
  echo "volume-permission resource name exceeds 63 characters" >&2; exit 1
fi

helm_template test "${chart_dir}" --namespace kafka --api-versions security.openshift.io/v1 > "${tmp_dir}/openshift.yaml"
if yq 'select(.kind == "StatefulSet") | .spec.template.spec.securityContext.fsGroup' "${tmp_dir}/openshift.yaml" | grep -qv '^null$\|^---$'; then
  echo "OpenShift auto mode must omit fixed fsGroup" >&2; exit 1
fi

if helm_template test "${chart_dir}" --set broker.nodeIdBase=1 >/dev/null 2>&1; then
  echo "overlapping node IDs should fail" >&2; exit 1
fi
if helm template test "${chart_dir}" >/dev/null 2>&1; then
  echo "missing KRaft identity values should fail" >&2; exit 1
fi
if helm template test "${chart_dir}" --values "${identity_values}" --set kraft.controllerDirectoryIds[1]=OTMxM0FBNzFDRTQxNjExQ0 >/dev/null 2>&1; then
  echo "duplicate controller directory IDs should fail" >&2; exit 1
fi
if helm template test "${chart_dir}" --values "${identity_values}" --set kraft.controllerDirectoryIds[2]=short >/dev/null 2>&1; then
  echo "malformed controller directory IDs should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" --set volumePermissions.enabled=true >/dev/null 2>&1; then
  echo "volume permissions without persistence should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" --set tls.enabled=true --set tls.provider=helmSelfSigned --set tls.helmSelfSigned.certificateValidityDays=4000 >/dev/null 2>&1; then
  echo "leaf validity beyond CA validity should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" --set broker.replicas=2 >/dev/null 2>&1; then
  echo "replication factors above broker count should fail" >&2; exit 1
fi
if helm_template_core test "${chart_dir}" --set authorization.enabled=true >/dev/null 2>&1; then
  echo "authorization without TLS client authentication should fail" >&2; exit 1
fi
if helm_template_core test "${chart_dir}" --set managementUi.enabled=true >/dev/null 2>&1; then
  echo "management UI without secure instances should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" -f "${chart_dir}/tests/management-ui-values.yaml" --set tls.helmSelfSigned.clientCertificates[1].name=wrong-ui --api-versions route.openshift.io/v1 >/dev/null 2>&1; then
  echo "management UI principal without a matching self-signed certificate should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" -f "${chart_dir}/tests/management-ui-values.yaml" --set authorization.rules[1].operations[0]=Write --api-versions route.openshift.io/v1 >/dev/null 2>&1; then
  echo "read-only management UI principal with mutating ACLs should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" -f "${chart_dir}/tests/management-ui-values.yaml" --set managementUi.instances[0].route.tls.termination=reencrypt --api-versions route.openshift.io/v1 >/dev/null 2>&1; then
  echo "unsupported reencrypt UI Route should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" -f "${chart_dir}/tests/management-ui-values.yaml" >/dev/null 2>&1; then
  echo "management UI Route without OpenShift Route API should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" --set tls.enabled=true --set tls.provider=helmSelfSigned --set tls.clientAuth=required --set authorization.enabled=true --set authorization.aclBootstrap.enabled=true --set authorization.aclBootstrap.adminPrincipal=missing >/dev/null 2>&1; then
  echo "ACL bootstrap without a superuser/client Secret should fail" >&2; exit 1
fi
if helm_template test "${chart_dir}" -f "${chart_dir}/tests/authorization-values.yaml" --set-string authorization.rules[0].resourceName='orders$(id)' >/dev/null 2>&1; then
  echo "unsafe ACL resource names should fail schema validation" >&2; exit 1
fi
if helm_template test "${chart_dir}" --set-string kafkaConfig.listeners=PLAINTEXT://:9092 >/dev/null 2>&1; then
  echo "managed Kafka properties must not be overridden" >&2; exit 1
fi
if helm_template test "${chart_dir}" --set-string broker.extraConfig.authorizer.class.name=evil.Authorizer >/dev/null 2>&1; then
  echo "chart-managed security properties must not be overridden" >&2; exit 1
fi
if helm_template test "${chart_dir}" -f "${chart_dir}/tests/invalid-reserved-label.yaml" >/dev/null 2>&1; then
  echo "selector labels must not be overridden" >&2; exit 1
fi
echo "All render tests passed"
