<!--
  Header for the complete example README. Edit this file, then run `just docs`
  (or ./Sort-LdoTerraform.ps1 -IncludeExamples) to regenerate the section between the markers.
  The example's main.tf is embedded into the README automatically (see .terraform-docs.yml).
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="200">
    </picture>
  </a>
</div>


# Complete example

The workspace, two labels, and a discovery group built from the `seeds` variable. The providers and
the discovery group script all sign in as the managed identity, set with `managed_identity_client_id`
for a user-assigned one.

The default seeds are documentation values (`example.com` from RFC 2606, `192.0.2.0/24` from
RFC 5737). Replace them with your own estate. No discovery run starts unless `run_discovery = true`,
because discovery fills the inventory Defender EASM bills for once the trial ends.

Applying it creates a real workspace. `just e2e complete` applies then always destroys, and needs
`EASM_ACCEPT_BILLING=yes`.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
