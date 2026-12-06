# ADR 001: Azure CLI scripts, not infrastructure as code (for now)

**Status:** accepted for this baseline

## Context

The deployment could be written as Bicep or Terraform, or as a PowerShell script of Azure CLI calls.

## Decision

A PowerShell script of Azure CLI calls (`deploy.ps1`) and a matching `teardown.ps1`.

## Why

- This project is about the identity wiring: AcrPull, Key Vault RBAC, a contained database user for a managed
  identity, and the order those have to happen in. A script shows that order step by step, with the waits for
  role-assignment propagation written out where they happen.
- Two steps are not plain resource declarations: creating the database user (a T-SQL statement run with my
  Entra token) and writing the secret (a data-plane call). In Bicep those need deployment scripts, which would
  hide the very part this project is meant to show.
- One script up, one script down, same day, is enough for a resource group that lives for an hour.

## Consequences

- The script is imperative. Running it twice creates a second deployment with new names; it does not converge
  an existing one. It refuses to start while `.deploy-state.json` exists.
- There is no drift detection and no preview of changes (`what-if` / `plan`).
- For anything that lives longer than a day, or is shared by a team, this should be Bicep (or Terraform) for the
  resources, with the database user and secret steps kept as a small script after the deployment. The resource
  list in `deploy.ps1` maps one to one onto Bicep resources, so the move is mechanical.
