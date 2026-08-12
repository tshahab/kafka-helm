# Kafka UI and runtime access administration

This guide applies to this chart's current security model:

- Kafka client authentication uses mutual TLS (mTLS).
- The certificate common name (CN) becomes the Kafka principal, for example
  `CN=orders-api` becomes `User:orders-api`.
- Kafka `StandardAuthorizer` ACLs grant permissions directly to principals.
- SASL username/password authentication is not implemented by this chart.

## Important terminology

Kafka and Kafbat UI enforce access at different boundaries:

```text
Browser --web login--> Kafbat UI --mTLS service identity--> Kafka --ACLs--> resources
```

Kafka has no native reusable role object in this setup. Entries under
`authorization.rules` and ACLs created with `kafka-acls.sh` are direct grants to a
Kafka principal; names such as `readonly` are permission conventions, not Kafka
roles.

Kafbat UI's local Basic login (`LOGIN_FORM`) supports one local user and is
incompatible with Kafbat UI RBAC. Therefore, one Kafbat UI instance cannot provide
multiple local usernames with different UI roles. Without LDAP/OAuth or another
identity provider, the supported choices are:

1. one UI instance with one local login and one fixed access level; or
2. separate UI instances, such as read-only and operator, each with its own URL,
   local login, Kafka mTLS identity, and Kafka ACL boundary.

The second option provides different access levels, but it is not per-person RBAC.
Everyone who knows one instance's login receives that instance's access.

## Recommended Kafbat UI layout without LDAP/OAuth

```text
readonly users --> kafka-ui-readonly route --> Basic login
                                           --> User:kafka-ui-readonly
                                           --> read/describe ACLs

operators -----> kafka-ui-operator route --> different Basic login
                                           --> User:kafka-ui-operator
                                           --> explicitly selected operational ACLs
```

Do not connect either UI as `User:kafka-admin`. The Kafka identity used by an UI
instance defines the maximum access available through that instance. The web login
only protects access to the UI; Kafka does not see the human username and sees all
requests from that instance as its fixed Kafka principal.

## Add Kafka UI identities

Add stable client identities to the environment values file:

```yaml
tls:
  helmSelfSigned:
    clientCertificates:
      - {name: kafka-admin, secretName: ""}
      - {name: simosa-app, secretName: ""}
      - {name: simosa-readonly, secretName: ""}
      - {name: kafka-ui-readonly, secretName: ""}
      - {name: kafka-ui-operator, secretName: ""}
```

Apply the values using the same release name and namespace. Adding a client
identity causes the TLS hook to create its retained Secret; it does not require a
Kafka StatefulSet restart because the issuing CA is already trusted:

```bash
helm upgrade simosa . \
  --namespace kafka \
  --values my-values.yaml \
  --wait --timeout 20m
```

Expected Secrets are:

```text
kafka-kafka-kraft-client-kafka-ui-readonly-tls
kafka-kafka-kraft-client-kafka-ui-operator-tls
```

Do not print or copy their data into values files. Mount the selected Secret
read-only into the corresponding UI pod.

## Grant the UI minimum Kafka access

Use runtime ACL commands from the administration procedure below, or declare the
same ACLs under `authorization.rules`. Start with read-only access and add an
operation only when an UI feature demonstrably requires it.

A topic visibility/message-reading identity commonly needs topic `Read` and
`Describe`, plus consumer-group `Read` and `Describe`. Example for topics prefixed
with `simosa-` and UI-created consumer groups prefixed with `kafka-ui-readonly-`:

```bash
kafka-acls --add --force \
  --allow-principal User:kafka-ui-readonly \
  --operation Read --operation Describe \
  --topic simosa- --resource-pattern-type prefixed

kafka-acls --add --force \
  --allow-principal User:kafka-ui-readonly \
  --operation Read --operation Describe \
  --group kafka-ui-readonly- --resource-pattern-type prefixed
```

Do not grant `Alter`, `Delete`, `ClusterAction`, ACL administration, or unrestricted
topic creation merely to make every UI button work. Kafka ACLs should remain the
final enforcement boundary even if the UI is misconfigured.

## Configure one Kafbat UI instance

The same Kafka chart renders a separate Kafbat Deployment, Service, NetworkPolicy,
and optional OpenShift Route. Keep the pinned Kafbat image under the organization's
normal image-review process; do not use `latest` in production.

The UI needs two separate credential sets:

1. a local web username/password for browser login; and
2. the Kafka client Secret mounted as files for UI-to-Kafka mTLS.

By default Helm creates the web-login Secret through a create-once hook. The
random password never appears in Helm values or rendered manifests, and a valid
existing Secret is preserved across upgrades. Use `create: false` only when an
operator or external secret workflow supplies it beforehand.

Declare the matching self-signed client identity and UI instance in the Kafka
values file:

```yaml
tls:
  enabled: true
  provider: helmSelfSigned
  clientAuth: required
  helmSelfSigned:
    clientCertificates:
      - name: kafka-ui-readonly
        secretName: ""

authorization:
  enabled: true
  allowEveryoneIfNoAclFound: false
  # Add the least-privilege rules described above for kafka-ui-readonly.

managementUi:
  enabled: true
  image:
    registry: ghcr.io
    repository: kafbat/kafka-ui
    tag: v1.5.0
  instances:
    - name: readonly
      kafkaPrincipal: kafka-ui-readonly
      kafkaClientSecretName: "" # derived for helmSelfSigned
      readOnly: true
      webLoginSecret:
        name: "" # derive from release and instance
        create: true
        username: kafka-ui-readonly
        passwordLength: 32
        usernameKey: username
        passwordKey: password
      service:
        port: 8080
        annotations: {}
      route:
        enabled: true
        host: "" # let OpenShift allocate, or provide a valid FQDN
        annotations: {}
        tls:
          termination: edge
          insecureEdgeTerminationPolicy: Redirect
      resources:
        requests: {cpu: 100m, memory: 256Mi}
        limits: {cpu: 500m, memory: 512Mi}
```

The chart rejects a UI principal that is a superuser, lacks its declared
self-signed client certificate, or receives a mutating ACL while `readOnly` is
true. It also rejects Route enablement when the OpenShift Route API is unavailable.
Only edge TLS is currently supported because Kafbat serves HTTP behind the router;
HTTP requests are redirected to HTTPS. Repeat the instance with distinct web and
Kafka Secrets only when a separate permission envelope is required. Secret changes
are not automatically rolled into the Deployment; perform a controlled rollout.

## Open a temporary Kafka administration pod

The following pod mounts the currently retained `kafka-admin` credential. Anyone
who can use this pod or read this Secret has Kafka superuser access.

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: kafka-admin-cli
  namespace: kafka
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  containers:
    - name: kafka-admin-cli
      image: docker.io/apache/kafka:4.2.0
      command: [/bin/bash, -ec]
      args: ["sleep infinity"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: [ALL]}
      volumeMounts:
        - name: admin-tls
          mountPath: /opt/kafka-client
          readOnly: true
  volumes:
    - name: admin-tls
      secret:
        secretName: kafka-kafka-kraft-client-kafka-admin-tls
        # The official image can run with an OpenShift-assigned UID. Keep the
        # projection readable but mount it only into this short-lived pod.
        defaultMode: 0444
```

Apply and enter it:

```bash
oc apply -f kafka-admin-cli.yaml
oc -n kafka rsh kafka-admin-cli
```

Inside the pod, create a protected client configuration and a small wrapper. The
commands do not print the password:

```bash
umask 077
password="$(cat /opt/kafka-client/password)"
cat > /tmp/admin.properties <<EOF
security.protocol=SSL
ssl.truststore.type=PKCS12
ssl.truststore.location=/opt/kafka-client/truststore.p12
ssl.truststore.password=${password}
ssl.keystore.type=PKCS12
ssl.keystore.location=/opt/kafka-client/keystore.p12
ssl.keystore.password=${password}
ssl.key.password=${password}
ssl.endpoint.identification.algorithm=https
EOF
unset password

BOOTSTRAP=kafka-kafka-kraft-bootstrap.kafka.svc.cluster.local:9092
kafka-acls() {
  /opt/kafka/bin/kafka-acls.sh \
    --bootstrap-server "${BOOTSTRAP}" \
    --command-config /tmp/admin.properties "$@"
}
```

Delete the pod after administration:

```bash
exit
oc -n kafka delete pod kafka-admin-cli
```

## Runtime identity management

With mTLS there is no Kafka `create user` command and no Kafka password database.
Creating an identity means issuing a client certificate whose CN maps to the
principal. With the current Helm self-signed implementation, the supported method
is:

1. add the identity to `tls.helmSelfSigned.clientCertificates`;
2. run `helm upgrade`;
3. mount only the resulting client Secret into that workload; and
4. add ACLs for the new principal.

Example:

```yaml
tls:
  helmSelfSigned:
    clientCertificates:
      - name: orders-api
        secretName: ""
```

The generated identity is `User:orders-api`. Merely creating the certificate grants
no topic access while `allowEveryoneIfNoAclFound: false`; ACLs must be added.

Removing an entry from values does not revoke or delete its retained Secret, and a
copied certificate remains valid until expiry. To off-board an identity:

1. remove all of its ACLs;
2. stop workloads using it;
3. remove it from values so Helm does not treat it as desired;
4. inventory and explicitly delete its retained Secret; and
5. record that certificate revocation is not implemented by this self-signed mode.

Because this chart does not publish a CRL or perform OCSP validation, deleting a
Secret does not cryptographically revoke a previously copied certificate. For an
actual compromise, rotate the trusted CA and all certificates using the documented
staged TLS migration procedure.

## Runtime ACL recipes

Run these inside the administration pod after defining the `kafka-acls` wrapper.
ACL changes are written to the KRaft metadata log and survive normal broker and
controller pod restarts when controller storage is preserved.

### List ACLs

```bash
kafka-acls --list
kafka-acls --list --topic orders --resource-pattern-type literal
```

### Producer access to one topic

```bash
kafka-acls --add --force \
  --allow-principal User:orders-api \
  --operation Write --operation Describe --operation Create \
  --topic orders --resource-pattern-type literal
```

Omit `Create` when topics are provisioned separately.

### Consumer access to one topic and a group prefix

```bash
kafka-acls --add --force \
  --allow-principal User:orders-readonly \
  --operation Read --operation Describe \
  --topic orders --resource-pattern-type literal

kafka-acls --add --force \
  --allow-principal User:orders-readonly \
  --operation Read --operation Describe \
  --group orders-readonly- --resource-pattern-type prefixed
```

The consumer must use a group ID beginning with `orders-readonly-`.

### Access to every topic with a controlled prefix

```bash
kafka-acls --add --force \
  --allow-principal User:billing-api \
  --operation Read --operation Describe \
  --topic billing- --resource-pattern-type prefixed
```

### Remove an exact grant

First list and review the target binding. Then specify the same principal,
operations, resource, pattern, and host used when adding it:

```bash
kafka-acls --remove --force \
  --allow-principal User:orders-api \
  --allow-host '*' \
  --operation Write --operation Describe --operation Create \
  --topic orders --resource-pattern-type literal
```

Do not use broad wildcard removal against a production principal.

## Runtime changes versus Helm values

Runtime ACL changes do not need a pod restart and do not need to be present in Helm
values to persist. They remain in KRaft metadata. However, this chart's Helm ACL
bootstrap is add-only:

- ACLs declared in values are added again idempotently on eligible upgrades.
- ACLs created only at runtime are not deleted by Helm.
- Removing a rule from values does not remove the stored ACL.

Choose and document a source of truth. For reviewed production access, record the
final desired ACL in `authorization.rules` after testing it at runtime. Explicitly
remove obsolete ACLs with `kafka-acls.sh`; never assume deleting YAML revokes
access.

## Verification checklist

For every new identity or UI instance, verify all four paths:

1. its permitted operation succeeds;
2. a deliberately unpermitted operation fails with an authorization error;
3. a client without a certificate fails mTLS authentication; and
4. the UI is unreachable without its web login and cannot exceed its Kafka ACLs.

Never perform these tests with the `kafka-admin` identity because a superuser
bypasses normal ACL evaluation.

## References

- [Kafbat UI Basic authentication](https://ui.docs.kafbat.io/configuration/authentication/for-the-ui/basic-authentication)
- [Kafbat UI Helm configuration](https://ui.docs.kafbat.io/configuration/helm-charts/configuration)
- [Apache Kafka authorization and ACLs](https://kafka.apache.org/42/security/authorization-and-acls/)
