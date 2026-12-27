# LicenseFlow

LicenseFlow is a Salesforce DX application that manages a rotating pool of Salesforce user licenses. It identifies inactive managed users, protects users with active sessions or frequent-login behavior, frees licenses when availability falls below a configured target, and reactivates users through SSO/JIT or an authenticated REST endpoint.

The repository includes Apex automation, custom objects and settings, a Lightning dashboard, a setup wizard, and Apex test classes.

## Core Behavior

- `License_Assignment__c` is the source of truth for managed users.
- `License_Settings__c` stores org-wide thresholds and process settings.
- `LicenseManagerService` calculates real license availability and runs the deactivation/reactivation logic.
- Effective inactivity uses the latest of login activity, password-change activity, and assignment-level activity.
- The system protects live sessions, excluded users, and inactive or non-internal users as applicable.
- The keep-warm policy protects frequent-login users first, while still allowing them to be selected when the license deficit requires it.
- `License_Swap_Log__c` records deactivation, reactivation, skip, and error decisions.

## User Interface

The `licenseFlowApp` Lightning component provides two tabs:

- **Dashboard**: license capacity, active/inactive managed-user counts, live sessions, frequent users, scheduler status, and recent swap logs.
- **Setup Wizard**: process mode, inactivity threshold, license target, notification and dry-run settings, scheduling, out-of-band access, and managed-user review.

## Prerequisites

- Salesforce CLI
- VS Code with the Salesforce Extension Pack
- A Salesforce Dev Hub for scratch org creation
- A Salesforce org or scratch org with Lightning Experience enabled
- SAML or another supported SSO configuration for JIT reactivation

## Project Structure

```text
force-app/main/default/
├── applications/       Lightning application metadata
├── classes/            Apex services, controllers, JIT, REST, jobs, and tests
├── flexipages/         Lightning page layout
├── lwc/                licenseFlowApp, licenseFlowDashboard, licenseFlowSetupWizard
├── objects/            License settings, assignments, and audit logs
├── permissionsets/     Admin and viewer permissions
├── tabs/               License manager tabs
└── triggers/           User trigger integration
config/                 Scratch-org definition
scripts/apex|soql/      Apex and SOQL examples
docs/                   Detailed design specification
```

## Setup

1. Authenticate with a Salesforce org:

   ```sh
   sf org login web --alias licenseflow-dev
   sf org open --target-org licenseflow-dev
   ```

2. Create and open a scratch org:

   ```sh
   sf org create scratch --definition-file config/project-scratch-def.json --alias licenseflow-scratch --set-default
   ```

3. Deploy the project:

   ```sh
   sf project deploy start --target-org licenseflow-scratch
   ```

4. Open the LicenseFlow application, run the Setup Wizard, configure the license type and thresholds, and enroll users.

Use `sf project deploy start --dry-run --target-org <alias>` for a metadata validation check before deployment.

## GitHub Deployment

LicenseFlow can be deployed as unmanaged metadata from a GitHub repository with the GitHub Salesforce Deploy Tool:

```text
https://githubsfdeploy.herokuapp.com/
```

Enter the GitHub repository and branch in the tool and authorize the destination Salesforce org. Use a branch that contains the complete `force-app/main/default` metadata, the `package.xml` manifest, and `sfdx-project.json`.

The repository itself is not a Salesforce managed-package artifact. GitHub Salesforce Deploy deploys the source as unmanaged metadata in the destination org.

## Development Commands

Install the JavaScript and test dependencies:

```sh
npm install
```

Run available local checks:

```sh
npm run lint
npm run prettier:verify
npm run test:unit
npm run test:unit:coverage
```

Run local Apex tests from Salesforce CLI:

```sh
sf apex run test --test-level RunLocalTests --target-org <alias> --wait 30
```

## Reactivation Entry Points

- **SAML JIT**: `LicenseJitHandler` matches a federation identifier or email, activates the user, and enqueues pool enforcement.
- **REST**: `LicenseManagerRestApi` exposes `POST /services/apexrest/licenseflow/v1/reactivate` and accepts Email, Username, or FederationIdentifier.
- **Daily scheduled job**: `LicenseDailyJobSchedulable` calls the central pool evaluation.
- **Queueable and batch processing**: `LicenseSwapQueueable` and `LicenseAssignmentSyncBatch` handle asynchronous enforcement and assignment synchronization.

The REST and JIT entry points require appropriate Salesforce authentication, sharing, and permission configuration. The standard username/password login page cannot reactivate an inactive Salesforce user.

## Design Reference

See [docs/license-management-design.md](docs/license-management-design.md) for the detailed functional specification, data model, eligibility algorithm, and platform constraints.

## REST Example

```http
POST /services/apexrest/licenseflow/v1/reactivate
Content-Type: application/json
Authorization: Bearer <authenticated-session-or-connected-app-token>

{
  "identifier": "jdoe@example.com",
  "identifierType": "Email",
  "reason": "Slack reactivation"
}
```

The endpoint response reports `reactivated`, `already_active`, `not_managed`, or `error`.

