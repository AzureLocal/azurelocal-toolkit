# Role: arc-registration

Registers each Azure Local node with Azure Arc (endpoint check, `Connect-AzAccount`, Arc initialization, validation). Used by `src/ansible/playbooks/03-arc-registration.yml`; the matching scripts are in `scripts/deploy/04-cluster-deployment/phase-04-arc-registration/`.

## Client secret: the one remaining use

This role still signs in with a service principal and a **client secret**. `spn_client_secret` is a required variable (the playbook asserts it) and is passed at run time, for example `-e @vault.yml` from an `ansible-vault` file. It is never in a committed file.

- This is the **only** place in the toolkit that uses a client secret. The pipelines and every other script use OIDC (a federated credential) and hold no secret.
- **Owner decision pending:** how this role signs in without a secret (for example a federated credential or a certificate). Until that is decided the behaviour is unchanged.

## Variables

| Variable | Source |
| --- | --- |
| `azure_tenant_id`, `azure_subscription_azure_local`, `azure_location`, `cluster_resource_group`, `spn_client_id` | group_vars written from `infrastructure.yml` |
| `spn_client_secret` | run time only (`-e @vault.yml`); see above |
| `arc_proxy`, `arc_gateway_id`, `arc_registration_timeout` | `defaults/main.yml` (empty means not used) |
