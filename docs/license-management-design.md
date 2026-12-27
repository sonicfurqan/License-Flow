# Automated User License Management System — Design Specification

**Project:** `licenseflow` (Salesforce DX)
**Status:** Draft v1.1
**Audience:** Salesforce architects, Apex developers, system administrators
**Platform:** Salesforce (Apex, Custom Settings, SSO/SAML JIT, `AuthSession`, Scheduled Apex, REST)

> **v1.1 changes:** Config moved to a **Custom Setting** holding **package-level settings only**
> (no profile/permission scoping); `License_Assignment__c` is now the **single source of managed
> users** (admins enroll a user by creating one record); deactivation/reactivation decisions now
> also consider **`LastLoginDate`**, **`LastPasswordChangeDate`**, **never-logged-in users**, and
> **live `AuthSession`** state; a **Setup Wizard** lets admins choose process mode
> (**SSO-only**, **Keep-warm**, or **both**); **Out-of-band reactivation** is now a first-class,
> platform-agnostic REST feature.

---

## 1. Purpose & Summary

This document specifies an **Automated User License Management System** that keeps a
fixed-size pool of *active* Salesforce user licenses in continuous, efficient rotation.

The system:

1. On each user login, detects users who have been inactive for a configurable number of
   hours (default **6h**) and **deactivates the single longest-inactive user** to free a
   license.
2. **Reactivates** an inactive user automatically when they return and attempt to log in.
3. Keeps a configurable **minimum number of licenses available** (`Min_Available_Licenses__c`,
   default **1**) measured against the org's **actual** license count, so a free license is always
   on hand and licenses are swapped efficiently. There is no artificial pool cap.
4. Runs a nightly **scheduled job** that deactivates eligible idle users using the same single
   threshold and availability target.
5. Exposes **all timing and availability parameters** to the administrator as configuration.
6. Reactivates users **on the fly** during login via **SSO / SAML JIT** and the standard
   Salesforce login page (with the documented platform constraints in §4).

---

## 2. Definitions

| Term | Meaning |
|------|---------|
| **Managed user** | A user enrolled by the existence of a `License_Assignment__c` record pointing to them. **`License_Assignment__c` is the single source of truth** for who is managed. Only managed users are ever auto-(de)activated. |
| **Active license** | A managed user whose `User.IsActive = true`. Consumes one of the org's licenses. |
| **Effective last-seen** | The latest of `User.LastLoginDate`, `User.LastPasswordChangeDate`, and `Last_Activity__c` — used to measure inactivity (§6.3). These signals are **always** part of core logic (no on/off toggles). |
| **Never-logged-in user** | A managed user with `User.LastLoginDate = null` (newly created, never signed in). Handled by the global `Require_Prior_Login__c` flag (§5.1, §6.4). |
| **Session-protected user** | A managed user with a live `AuthSession` (currently signed in). Never deactivated regardless of inactivity. Always enforced (§6.4). |
| **Frequent-login user** | A managed user whose typical login cadence is at least once every `Frequent_Login_Window_Days__c` days (default 2). Protected from deactivation (§6.5). |
| **Inactivity threshold** | The single, unified hours-of-inactivity value (`Inactivity_Threshold_Hours__c`, default **6h**) above which a user becomes deactivation-eligible. Used by both login-triggered and nightly evaluations. |
| **Org license capacity** | The org's real license count for the managed license type: `UserLicense.TotalLicenses` and `UserLicense.UsedLicenses` (queried live, §6.4e). |
| **Available licenses** | `TotalLicenses − UsedLicenses` for the managed license type — i.e., licenses currently free in the org. |
| **Min available licenses** | The single configurable target (`Min_Available_Licenses__c`, default **1**). The system deactivates eligible idle users **only when** available licenses fall below this value. Replaces the former pool-size + buffer pair. |
| **Process mode** | Admin-selected operating strategy: **SSO-only enforcement**, **Keep-warm policy**, or **both** (§5.1, §11-wizard). |
| **Internal user** | A user with `User.UserType = 'Standard'`. **Only internal users may be managed** (§6.4); portal/community/guest users are excluded. |
| **Swap** | Deactivating one eligible idle user to make room for (re)activating another, keeping at least `Min_Available_Licenses__c` free. |

---

## 3. Critical Platform Constraint — SSO is mandatory (read first)

> **A deactivated Salesforce user cannot authenticate through the standard username/password
> login page.** Salesforce rejects an inactive user's credentials *before any Apex, Login Flow,
> or trigger executes.* On-the-fly reactivation at the standard login page is therefore **not
> feasible** and is explicitly **out of scope** for this design.

Consequently, **managed users must authenticate via SSO** (SAML / OpenID Connect). The only two
supported entry points for (re)activation are:

| Entry point | Reactivates an inactive user on the fly? | Notes |
|-------------|:----------------------------------------:|-------|
| **SSO / SAML JIT** (§4.1) | ✅ **Yes** | The JIT/Registration handler runs in system context during the auth handshake and sets `IsActive = true` before login completes. **Primary path.** |
| **Out-of-band endpoint** (§4.3) | ✅ **Yes** | A platform-agnostic authenticated REST call reactivates a user *before* they initiate SSO. Used by Slack/Teams/portal/email/iPaaS integrations. |

Standard-login support (Login Flows for activity capture, password-login reactivation
workarounds) has been **removed** from this design. Activity is tracked from the platform-
maintained `User.LastLoginDate` (updated on every login) plus the JIT handler — no Login Flow is
required.

---

## 4. Login Detection & Reactivation Mechanisms

### 4.1 SSO / SAML JIT (primary, supports reactivation)

Implement `Auth.SamlJitHandler` (SAML) and/or an Auth Provider `Auth.RegistrationHandler`
(OpenID/social). During the authentication handshake:

1. Match the incoming federation/subject ID to an existing internal `User`.
2. If the matched user is **inactive**, set `IsActive = true` (reactivation).
3. Record the login (update `Last_Activity__c`; `User.LastLoginDate` is updated by the platform).
4. Enqueue an asynchronous **swap evaluation** (§6) to keep at least `Min_Available_Licenses__c` free.

Because the handler runs in a privileged context *as part of* the login, the user ends up
active and authenticated in a single flow — true "on-the-fly" activation.

### 4.2 Process modes (admin-selectable in the Setup Wizard)

The administrator selects **one or both** of the following modes. They are not mutually
exclusive — running **both** gives the cleanest reactivation *and* the gentlest swaps.

| Mode | What it does | When to choose |
|------|--------------|----------------|
| **A. SSO-only enforcement (recommended)** | Force SSO for managed users. Reactivation always works on the fly via the JIT handler (§4.1). The swap engine can be more aggressive because returning users are always reactivated seamlessly. | An IdP is available and all managed users authenticate through it. |
| **D. Keep-warm policy** | Bias the swap engine to keep **frequent-login** users (§6.5) active and avoid deactivating users close to the threshold. Deeper reclamation is deferred to the nightly job. Minimizes churn. | Low tolerance for users hitting a deactivated state. |
| **Both (A + D)** | SSO enforcement guarantees on-the-fly reactivation **and** keep-warm minimizes unnecessary churn. | Recommended default. |

Process mode is stored in `Process_Mode__c` (§5.1). It only tunes *how aggressively* deactivation
occurs (§6.5); reactivation logic is identical across modes.

### 4.3 Out-of-band reactivation (platform-agnostic feature)

A first-class, **platform-agnostic reactivation endpoint** so any external system (Slack, Teams,
a portal, an IdP pre-auth hook, an email "Get back in" link, a mobile app, an iPaaS flow) can
reactivate a managed user *before* they initiate SSO — useful when reactivation must be triggered
outside the auth handshake.

- **Transport:** Apex REST resource, e.g. `POST /services/apexrest/licenseflow/v1/reactivate`.
- **Identity:** the caller supplies a stable user identifier (federation ID, username, or email);
  the service resolves it to a managed `License_Assignment__c`.
- **Authentication of the request (required):** the endpoint is protected by one of —
  Connected App OAuth (client credentials / JWT bearer for server-to-server), a signed
  short-lived token (HMAC/JWT) embedded in an email/Slack link, or named-credential mutual TLS.
  Never expose it unauthenticated.
- **Behavior:** validates the request → confirms the target is a managed user → reactivates if
  inactive (respecting §6 rules and `AuthSession`/grace checks) → enqueues pool enforcement →
  returns a JSON result (`reactivated | already_active | not_managed | denied | error`).
- **Abuse controls:** per-identifier rate limiting, replay protection (nonce/expiry on signed
  tokens), and full `License_Swap_Log__c` auditing with `Trigger_Source__c = Out_Of_Band`.

```http
POST /services/apexrest/licenseflow/v1/reactivate
Authorization: Bearer <connected-app-or-signed-token>
Content-Type: application/json

{ "identifier": "jdoe@corp.com", "identifierType": "Email", "reason": "slack_button" }
```
```json
{ "status": "reactivated", "userId": "005...", "activeCount": 4, "runId": "a1B..." }
```

This satisfies on-the-fly reactivation as a reusable integration, independent of any one platform.

### 4.4 Live-session awareness (`AuthSession`) — always enforced

Before deactivating **any** user — in login swaps, the nightly job, or out-of-band flows — the
service queries `AuthSession` for a live, current session for that user. **If the user is
currently logged in (has a valid `AuthSession`), they are never deactivated**, even if their
inactivity exceeds the threshold. This is core logic with no on/off toggle. See §6.4 for the query.

### 4.5 Optional: real-time `LoginEvent` detection

If Event Monitoring/Shield is licensed, an Apex trigger on the `LoginEvent` platform event
can record activity and enqueue swaps. Useful as a belt-and-suspenders detector but **cannot
reactivate** inactive users (they generate no successful LoginEvent).

---

## 5. Data Model

### 5.1 Configuration — `License_Settings__c` (Hierarchy Custom Setting, org-default only)

A **Hierarchy Custom Setting** named `License_Settings__c`, read at runtime via
`License_Settings__c.getOrgDefaults()`. **Only the org-default record is used** — there is no
profile/user-level override and no List custom setting. It holds **only global behavioral
parameters**; *who* is managed is defined exclusively by `License_Assignment__c` (§5.2). Custom
Settings (vs Custom Metadata) let admins edit values directly and cache them cheaply at runtime.

| Field | API Name | Type | Default | Description |
|-------|----------|------|---------|-------------|
| Enabled | `Is_Enabled__c` | Checkbox | true | Master on/off switch. |
| Dry run | `Dry_Run__c` | Checkbox | false | Compute and log decisions without changing `IsActive`. |
| Inactivity threshold (hrs) | `Inactivity_Threshold_Hours__c` | Number(4,1) | 6 | **Single** threshold: inactivity above which a user is deactivation-eligible. Used by both login-triggered and nightly evaluations. |
| Min available licenses | `Min_Available_Licenses__c` | Number(4,0) | 1 | **Single availability target.** The system keeps at least this many licenses free (measured against the org's real `UserLicense` capacity). Deactivation runs only when available licenses fall below this value (§6.4e). Replaces the former pool-size + buffer pair. |
| Managed license type | `Managed_License_Name__c` | Text | `Salesforce` | The `UserLicense.Name` (or `LicenseDefinitionKey`) whose capacity is monitored for the availability calculation. |
| Process mode | `Process_Mode__c` | Picklist-like Text | `SSO_And_KeepWarm` | `SSO_Only`, `Keep_Warm`, or `SSO_And_KeepWarm` (§4.2). |
| Require prior login | `Require_Prior_Login__c` | Checkbox | true | **Global flag** (§6.4b). If true, a user who has never logged in (`LastLoginDate = null`) is **omitted** from the deactivation cycle. |
| Frequent-login window (days) | `Frequent_Login_Window_Days__c` | Number(2,0) | 2 | A user logging in at least once every N days is a **frequent-login user** and is protected from deactivation (§6.5d). Typical values: 1 or 2. |
| Frequency lookback (days) | `Frequency_Lookback_Days__c` | Number(3,0) | 14 | History horizon used to compute login cadence. |
| Async mode | `Run_Async__c` | Checkbox | true | Run swaps off the login transaction. |
| Daily job cron | `Daily_Job_Cron__c` | Text | `0 0 2 * * ?` | Cron for nightly job (2 AM). |
| Notify on deactivation | `Notify_On_Deactivation__c` | Checkbox | true | Email user when deactivated. |
| Reactivation grace (min) | `Reactivation_Grace_Minutes__c` | Number | 0 | Don't immediately re-deactivate a just-reactivated user. |
| Out-of-band enabled | `Out_Of_Band_Enabled__c` | Checkbox | false | Enable the §4.3 REST reactivation endpoint. |

> **Removed by design:** separate login/daily thresholds (now unified); the artificial pool-size
> cap and its separate buffer (now a **single** `Min_Available_Licenses__c` measured against real
> org capacity); and toggles for LastLoginDate / LastPasswordChangeDate / AuthSession — those three
> signals are **always** part of core logic and are not configurable.

### 5.2 `License_Assignment__c` — **the source of all managed users**

**The single source of truth for pool membership.** A user is managed **if and only if** an
admin has created a `License_Assignment__c` record for them. No profile/permission scanning is
performed anywhere in the system; enrollment is explicit and record-driven. One record per
managed user (enforce uniqueness on `User__c`).

| Field | API Name | Type | Description |
|-------|----------|------|-------------|
| User | `User__c` | Lookup(User), **required, unique** | The managed user. Presence of this record = "managed". |
| Enrolled / active in pool | `Is_Managed__c` | Checkbox (default true) | Lets an admin temporarily suspend management without deleting the record. |
| Status | `Status__c` | Picklist | `Active`, `Deactivated_By_System`, `Deactivated_Manual`, `Excluded`, `Pending_First_Login`. |
| Exclude from automation | `Is_Excluded__c` | Checkbox | Never auto-deactivate (admins, integration users). Replaces the old config username list. |
| Last activity | `Last_Activity__c` | DateTime | System-maintained activity signal; updated on every detected login. |
| Cached LastLoginDate | `Last_Login_Date__c` | DateTime | Snapshot of `User.LastLoginDate` at last evaluation (null ⇒ never logged in). |
| Cached LastPasswordChangeDate | `Last_Password_Change__c` | DateTime | Snapshot of `User.LastPasswordChangeDate`. |
| Has active session | `Has_Active_Session__c` | Checkbox | Last-known live-session state from `AuthSession` check (§4.4). |
| Login cadence (days) | `Avg_Login_Gap_Days__c` | Number(4,1) | Computed average gap between recent logins (from `LoginHistory`), used for frequent-login determination (§6.5d). |
| Is frequent user | `Is_Frequent_User__c` | Checkbox | Cached result: cadence ≤ `Frequent_Login_Window_Days__c`. |
| Deactivated at | `Deactivated_At__c` | DateTime | When the system deactivated. |
| Reactivated at | `Reactivated_At__c` | DateTime | When last reactivated. |
| Deactivation reason | `Reason__c` | Picklist | `Login_Swap`, `Daily_Job`, `Manual`, `Out_Of_Band`. |
| Locked for processing | `Processing_Lock__c` | Checkbox | Concurrency guard (see §8). |

> Admin enrollment workflow: create a `License_Assignment__c` per user (manually, via list view
> quick action, Data Loader, or a "bulk enroll" Flow). Deleting the record (or unchecking
> `Is_Managed__c`) removes the user from automation.

### 5.3 `License_Swap_Log__c` (audit)

Immutable audit trail for compliance and troubleshooting.

| Field | Type | Description |
|-------|------|-------------|
| `Action__c` | Picklist | `Deactivate`, `Reactivate`, `Skip`, `Error`. |
| `Affected_User__c` | Lookup(User) | Subject user. |
| `Trigger_Source__c` | Picklist | `SSO_Login`, `Daily_Job`, `Manual`, `Out_Of_Band`. |
| `Active_Count_Before__c` / `Active_Count_After__c` | Number | Pool occupancy. |
| `Details__c` | Long Text | Threshold used, signals (effective last-seen, session, cadence), candidate set, decision rationale. |
| `Run_Id__c` | Text | Correlates all records of one evaluation run. |

> `User` records cannot be `delete`d in Salesforce and `User` DML cannot be mixed with
> custom-object DML in the same transaction (User is a setup object). See §8.

---

## 6. Core Logic — `LicenseManagerService`

Central, reusable Apex service. All entry points (JIT handler, out-of-band REST endpoint,
scheduled job, manual admin action) call into it.

### 6.1 Responsibilities

- Resolve config via `License_Settings__c.getOrgDefaults()` (Hierarchy, org-default only).
- Enumerate managed users **strictly from `License_Assignment__c`** (no profile/permission scan).
- Apply the **deactivation eligibility algorithm** (§6.4) — always considering effective last-seen,
  prior-login, live session, login frequency, available-license buffer, and internal-user type.
- Decide and execute **deactivations**, **reactivations**, and **swaps**, honoring **process mode**.
- Enforce grace periods, dry-run, and idempotency.
- Write `License_Swap_Log__c` entries.

### 6.2 Conceptual interface

```apex
public with sharing class LicenseManagerService {

    // Called by SSO/JIT or the out-of-band endpoint when a (possibly inactive) user authenticates.
    // Reactivates if needed, records activity, then enforces the pool.
    public static void reactivateAndEnforce(Id userId, TriggerSource source);

    // Enforce pool: free licenses (deactivate) only when needed, per §6.4/§6.5.
    public static SwapResult enforcePool(TriggerSource source);

    // Nightly cleanup using the same threshold + eligibility rules (no reactivation).
    public static SwapResult dailyDeactivation();

    // Returns the set of managed userIds that currently have a live AuthSession.
    public static Set<Id> usersWithLiveSession(Set<Id> candidateUserIds);

    // Returns true if the user's login cadence is within the frequent-login window.
    public static Boolean isFrequentLoginUser(Id userId);
}
```

### 6.3 Effective last-seen & "longest out" selection

Inactivity is measured from **effective last-seen**, the **most recent** of three signals that are
**always** evaluated (no toggles, per design):

```
effectiveLastSeen(user) = MAX(
    Last_Activity__c,               // system-maintained
    User.LastLoginDate,             // platform-maintained, updates on every login
    User.LastPasswordChangeDate     // strong signal of an engaged user
)
inactivityHours(user) = (now - effectiveLastSeen) in hours
```

Taking the **MAX** means any one fresh signal protects the user — the design is deliberately
conservative. A recent login (`LastLoginDate`) or password change (`LastPasswordChangeDate`)
prevents a user from being wrongly treated as idle.

**Selection:** among **eligible** users (§6.4), order **ascending** by `effectiveLastSeen`
(oldest first) and pick the **first** — the user out of the system the longest. Ties broken by
`User.LastPasswordChangeDate` (older first), then `Id` for determinism.

### 6.4 Deactivation eligibility algorithm (the core check)

Run once per evaluation. A user is **eligible for deactivation** only if **all** steps pass. The
**available-license gate (e)** is a global short-circuit checked first.

```
INPUT: candidateScope (all managed users), threshold = cfg.Inactivity_Threshold_Hours__c

// (e) GLOBAL GATE — are enough licenses free in the ORG already?
lic = [SELECT TotalLicenses, UsedLicenses FROM UserLicense
       WHERE Name = :cfg.Managed_License_Name__c LIMIT 1]
availableLicenses = lic.TotalLicenses - lic.UsedLicenses          // real org capacity
deficit           = cfg.Min_Available_Licenses__c - availableLicenses
if deficit <= 0:
    log(Skip, "available licenses (" + availableLicenses + ") >= target (" +
              cfg.Min_Available_Licenses__c + ") — no deactivation needed")
    return []            // nothing to do — already enough headroom

// Build candidate set: a user is eligible only if ALL of (a)-(d),(f) hold
eligible = []
for each managed assignment A (Is_Managed__c = true, Is_Excluded__c = false):
    u = A.User

    // (f) INTERNAL USERS ONLY
    if u.UserType != 'Standard': continue

    // base: must currently hold a license
    if u.IsActive == false: continue

    // (a) INACTIVITY — last seen older than threshold
    if inactivityHours(u) < threshold: continue

    // (b) PRIOR-LOGIN — must have logged in at least once (global flag)
    if cfg.Require_Prior_Login__c AND u.LastLoginDate == null: continue

    // (c) NOT IN A LIVE SESSION
    if hasLiveAuthSession(u): continue

    // (d) NOT A FREQUENT-LOGIN USER (logs in within the configured window)
    if isFrequentLoginUser(u): continue        // protected; will be back soon

    // additional safety: not within reactivation grace window
    if withinGrace(A): continue

    eligible.add(u)

// deactivate only as many as needed to restore the target headroom
return (eligible ordered by effectiveLastSeen ASC).take(deficit)   // longest-out first
```

**Step details**

- **(a) Inactivity** — uses effective last-seen (§6.3) vs the single
  `Inactivity_Threshold_Hours__c` (default 6h).
- **(b) Prior login** — controlled by the global `Require_Prior_Login__c` flag. When **true**
  (default), a never-logged-in user (`LastLoginDate = null`) is **omitted** entirely (they get
  `Status__c = Pending_First_Login`). When **false**, never-logged-in users participate and their
  effective last-seen falls back to the assignment's `CreatedDate`.
- **(c) Live session** — `hasLiveAuthSession` is a **bulk** query (not per-row):
  ```sql
  SELECT UsersId FROM AuthSession
  WHERE UsersId IN :candidateIds
    AND IsCurrent = true
    AND SessionType IN ('UI','UI_OAuth','SubstituteUser')
  ```
  Any returned user is removed. **Always enforced** (no config toggle).
- **(d) Frequent-login** — `isFrequentLoginUser` derives cadence from `LoginHistory` over
  `Frequency_Lookback_Days__c` (default 14): if the average gap between successive logins
  ≤ `Frequent_Login_Window_Days__c` (default 2), the user is **frequent** and **protected** (they
  will return soon, so deactivating them only causes churn). The result is cached in
  `Is_Frequent_User__c` / `Avg_Login_Gap_Days__c` and refreshed by the nightly job.
- **(e) Availability gate** — the **single** `Min_Available_Licenses__c` target measured against the
  org's **real** capacity (`UserLicense.TotalLicenses − UsedLicenses`). If the org already has at
  least that many free licenses, the routine is a no-op; otherwise it deactivates exactly the
  `deficit` number of longest-out eligible users to restore the target. This one value replaces the
  former pool-size cap **and** the separate buffer.
- **(f) Internal users only** — `User.UserType = 'Standard'`. Portal/community/guest users are
  never managed.

### 6.5 Login-triggered swap (SSO / out-of-band)

```
INPUT: loginUserId, source
cfg = getSettings(); if not cfg.Is_Enabled__c: return

// 1. Reactivation — ensure the arriving user is active
if loginUser.IsActive == false:
    if not cfg.Dry_Run__c: setActive(loginUserId, true)   // own transaction (setup object)
    stampReactivated(loginUserId, now)
    log(Reactivate, loginUserId, source)
markActivity(loginUserId, now)   // Last_Activity__c; snapshot LastLoginDate / LastPasswordChangeDate

// 2. Free licenses only if the org is below its availability target (the §6.4 gate decides)
toDeactivate = eligibilityAlgorithm(threshold = cfg.Inactivity_Threshold_Hours__c)   // §6.4, returns up to `deficit`
if toDeactivate is empty:
    // either enough licenses free (gate e) OR everyone is protected (session/frequent/never-logged-in)
    return
for each victim in toDeactivate:                 // longest-out first, only as many as the deficit
    if not cfg.Dry_Run__c: setActive(victim, false)
    log(Deactivate, victim, reason=Login_Swap, source)
```

**Process-mode effect**
- `SSO_Only`: standard behavior above.
- `Keep_Warm` / `SSO_And_KeepWarm`: frequent-login users are already excluded by step (d), which
  *is* the keep-warm mechanism — frequent returners are preserved and reclamation leans on the
  nightly job.
- **Deadlock safeguard:** if the org is below the availability target **and** every candidate is
  protected only by frequency (d) (not by session/grace), the engine may deactivate the
  longest-out frequent user as a last resort to restore headroom, logging the override. Session
  protection (c) is **never** overridden.

If `Run_Async__c` is true, steps 2 run in a `Queueable` enqueued from the login context so login
latency is unaffected.

### 6.6 Nightly job

```
cfg = getSettings(); if not cfg.Is_Enabled__c: return
refreshLoginCadence(allManaged)                 // recompute Is_Frequent_User__c from LoginHistory
eligible = eligibilityAlgorithm(threshold = cfg.Inactivity_Threshold_Hours__c)   // §6.4, same rules
for each u in eligible (longest-out first):
    if not cfg.Dry_Run__c: setActive(u, false)
    log(Deactivate, u, reason=Daily_Job)
```

The nightly job uses the **same single threshold and eligibility rules** as login swaps; it simply
runs proactively at night and refreshes cached login-cadence data. It still respects the
available-license gate, live sessions, prior-login, frequent-user, and internal-user rules.

---

## 7. Scheduling

`LicenseDailyJobSchedulable implements Schedulable` calls
`LicenseManagerService.dailyDeactivation()`.

Provision via anonymous Apex (admin-runnable):

```apex
String cron = License_Settings__c.getOrgDefaults().Daily_Job_Cron__c;
System.schedule('LicenseFlow Daily Deactivation', cron, new LicenseDailyJobSchedulable());
```

- Cron is admin-configurable (§5.1) and set during the Setup Wizard.
- Re-scheduling on config change: provide an admin button/Quick Action that aborts the
  existing `CronTrigger` and reschedules with the new cron.
- The nightly job also **refreshes login-cadence** (`Is_Frequent_User__c`) from `LoginHistory`.

---

## 8. Platform Constraints & Concurrency

| Concern | Handling |
|---------|----------|
| **User is a setup object** | `User` DML cannot mix with custom-object (`License_Assignment__c`) DML in one transaction. Perform `User.IsActive` updates in a dedicated transaction (`@future`/`Queueable`), then write logs/assignments separately, or set `Database.DMLOptions`/use `System.runAs`-free async. |
| **Users can't be deleted** | Only `IsActive` toggling is used; assignments/roles/permission sets are retained through deactivation and restored automatically on reactivation. |
| **Login latency** | Default `Run_Async__c = true`: enqueue a `Queueable` so the swap evaluation never blocks the login transaction. |
| **Concurrency / race conditions** | Two near-simultaneous logins could both try to swap. Guard with a single-flight pattern: `FOR UPDATE` row lock on a control record (or `Processing_Lock__c`), or funnel all evaluations through one `Queueable` chain. Make operations idempotent (re-running produces the same end state). |
| **Governor limits** | Bulk-safe SOQL/DML; cap candidate queries with `LIMIT`; the managed set is small so volume is low. |
| **Don't deactivate the arriving user** | The just-logged-in user has fresh activity (fails the inactivity step) and a `Reactivation_Grace_Minutes__c` window prevents immediate re-deactivation. |
| **Excluded/system users** | Users flagged `Is_Excluded__c` on their `License_Assignment__c`, and any non-internal (`UserType != 'Standard'`) user, are never candidates. |
| **Live sessions** | `AuthSession` is queried in bulk before any deactivation; users with a current session are removed from candidates. Always enforced — no toggle. |
| **Frequent users** | Login cadence from `LoginHistory` protects users who return within `Frequent_Login_Window_Days__c`, reducing churn. |
| **Real license capacity** | Availability is computed from `UserLicense.TotalLicenses − UsedLicenses` for `Managed_License_Name__c`, not an artificial cap, so the system reacts to the org's actual license consumption. |
| **License type scope** | Managed membership is explicit via `License_Assignment__c`; enroll only users of the single license type named in `Managed_License_Name__c`. |

---

## 9. Sequence Diagrams

### 9.1 Returning inactive user via SSO (reactivation + swap)

```mermaid
sequenceDiagram
    participant U as User
    participant IdP
    participant SF as Salesforce Auth
    participant JIT as SamlJitHandler
    participant SVC as LicenseManagerService (Queueable)
    U->>IdP: Authenticate
    IdP->>SF: SAML assertion (federation id)
    SF->>JIT: updateUser(...)
    JIT->>JIT: IsActive=false? -> set IsActive=true
    JIT->>JIT: Last_Activity__c = now
    JIT-->>SF: user active -> complete login
    JIT->>SVC: enqueue enforcePool()
    SVC->>SVC: gate(e): availableLicenses < Min_Available_Licenses__c?
    SVC->>SVC: eligibility(a-d,f): pick longest-out eligible (up to deficit)
    SVC->>SF: User.IsActive=false (victim)
    SVC->>SF: insert License_Swap_Log__c
```

### 9.2 Out-of-band reactivation (external platform)

```mermaid
sequenceDiagram
    participant EXT as External system (Slack/iPaaS/email)
    participant API as Apex REST /licenseflow/v1/reactivate
    participant SVC as LicenseManagerService
    participant SF as Salesforce
    EXT->>API: POST {identifier} + auth token
    API->>API: authenticate + resolve managed user
    API->>SVC: reactivateAndEnforce(userId, Out_Of_Band)
    SVC->>SF: set IsActive=true (if inactive)
    SVC->>SVC: enforcePool() -> eligibility + gate
    SVC->>SF: deactivate longest-out eligible (if needed)
    API-->>EXT: { status, activeCount }
```

### 9.3 Nightly job

```mermaid
sequenceDiagram
    participant CRON as Scheduler
    participant JOB as LicenseDailyJobSchedulable
    participant SVC as LicenseManagerService
    CRON->>JOB: execute() at configured cron
    JOB->>SVC: dailyDeactivation()
    SVC->>SVC: refresh login cadence (LoginHistory)
    SVC->>SVC: eligibility(a-f) incl. available-license gate
    SVC->>SVC: deactivate eligible (longest-out first) + log
```

---

## 10. Worked Example (defaults: threshold=6h, min-available=1, freq-window=2d)

Org `Salesforce` license: **TotalLicenses = 10**, currently **UsedLicenses = 10** (fully consumed).
Managed users include A, B, C, D with effective last-seen:
A=10h ago, B=8h ago, C=1h ago, D=30m ago.

1. **User E logs in via SSO.** E was inactive → reactivated (now Used = 10, none free). Gate (e):
   availableLicenses = 10 − 10 = 0, target min = 1 → **deficit = 1 → deactivation needed**.
   Eligibility: candidates idle ≥ 6h are A(10h), B(8h). **B has a live `AuthSession`** → removed
   (step c). A logs in only ~every 5 days → not frequent (step d) → eligible. The engine takes
   `deficit = 1` longest-out eligible = **A** → deactivate A. Now 1 license free. Efficient swap.
2. **User C logs in again** (already active). No license-state change; gate sees availability still
   meets target → no-op.
3. **New user F** was just created and has never logged in (`LastLoginDate = null`). With
   `Require_Prior_Login__c = true`, F is **omitted** (step b); `Status__c = Pending_First_Login`.
4. **User G** changed their password 20 min ago but `Last_Activity__c` is 9h old. Because
   `effectiveLastSeen = MAX(...) = 20 min`, G fails the inactivity step (a) and is safe.
5. **User H** logs in every day (cadence ≈ 1 day ≤ 2-day window) → **frequent** → protected
   (step d) even if idle 7h; the engine prefers a non-frequent longest-out user instead.
6. **Admin raises `Min_Available_Licenses__c` to 3.** Next evaluation: availableLicenses = 1,
   deficit = 2 → the engine deactivates the **two** longest-out eligible users to reach 3 free.
7. **Nightly job at 2 AM.** Refreshes cadence, then applies the same rules and the same availability
   target, proactively freeing licenses so mornings start with the configured headroom.
8. **A returns next morning via SSO** (or the out-of-band endpoint) → reactivated; if that drops
   free licenses below the target, the longest-out *eligible* user is swapped out to restore it.

---

## 11. Setup Wizard (admin onboarding UI)

A guided **LWC Setup Wizard** (surfaced as a Lightning App page / Setup custom tab) lets a system
administrator configure the package end-to-end without touching code. It reads/writes the
`License_Settings__c` org-default Custom Setting and helps enroll users.

**Step 1 — Process mode.** Admin chooses how the system operates:

- ◉ **SSO-only enforcement (recommended)** — seamless on-the-fly reactivation via JIT.
- ◯ **Keep-warm policy** — protect frequent-login users from swaps; lean on the nightly job.
- ◯ **Both (SSO + Keep-warm)** — recommended default.

The selection persists to `Process_Mode__c`. The wizard reminds the admin that managed users
**must use SSO** (standard login reactivation is not supported, §3) and points to the out-of-band
endpoint for external-triggered reactivation.

**Step 2 — Threshold & availability.** Single inactivity threshold (default 6h), **minimum
available licenses** (`Min_Available_Licenses__c`, default 1), the managed license type
(`Managed_License_Name__c`, e.g. `Salesforce`), and the daily-job cron. The wizard shows the org's
current `TotalLicenses`/`UsedLicenses` for context.

**Step 3 — Frequency & safety.** Frequent-login window in days (default 2), frequency lookback
(default 14), `Require_Prior_Login__c`, `Reactivation_Grace_Minutes__c`,
`Notify_On_Deactivation__c`, and `Dry_Run__c`. (Live-session, LastLoginDate, and
LastPasswordChangeDate handling are always-on core logic and are shown as read-only info, not
toggles.)

**Step 4 — Out-of-band reactivation.** Enable/disable `Out_Of_Band_Enabled__c`; if enabled, the
wizard helps create/select the Connected App (or signing key) and shows the endpoint URL and a
sample request (§4.3).

**Step 5 — Enroll users.** A list view / multi-select to create `License_Assignment__c` records
for the **internal** users to manage (bulk enroll). Reminds the admin that **only enrolled internal
users are managed**.

**Step 6 — Schedule & review.** Schedules `LicenseDailyJobSchedulable` from the cron, shows a
summary, and offers a **Dry-run validation** that computes (but doesn't execute) the next
deactivation decision and displays the result.

---

## 12. Security & Permissions

- The service runs in a controlled context; restrict who can invoke manual actions and open the
  wizard via a permission set (`License_Manager_Admin`).
- JIT/Registration handlers execute in system context — keep them minimal and audited.
- The **out-of-band reactivation endpoint (§4.3) must authenticate every request** (Connected App
  OAuth / signed short-lived token / mTLS), rate-limit per identifier, and protect against replay.
- All deactivation/reactivation events are written to `License_Swap_Log__c` (immutable;
  no delete permission granted to operators).
- Notify deactivated users by email when `Notify_On_Deactivation__c` is true.

---

## 13. Failure Handling & Observability

| Scenario | Behavior |
|----------|----------|
| Async swap fails | Log `Error` in `License_Swap_Log__c`; retry via chained `Queueable` (bounded retries); availability self-heals on next login or nightly run. |
| Config missing/disabled | No-op; emit a single warning log. |
| No eligible users though licenses are needed | Log `Skip` (sessions/frequent/never-logged-in/grace may have excluded everyone); never deactivate an ineligible user. The deadlock safeguard (§6.5) may override frequency-only protection to restore headroom. |
| Nightly job misfire | Detect via a "heartbeat" log row; alert if no successful run in 26h. |
| `AuthSession` query unavailable/empty | Fail safe: if session state can't be confirmed, **skip** deactivation for that user rather than risk cutting a live session. |
| `LoginHistory` sparse (cadence unknown) | Treat as **not frequent** (eligible) so the engine isn't blocked; cadence refreshes nightly as history accrues. |
| `UserLicense` row not found for `Managed_License_Name__c` | Log `Error` and **skip** the run (cannot compute availability) — never guess capacity. Surface to admin. |
| License type exhausted org-wide on reactivation | Reactivation may fail at the platform level → log `Error`, surface to admin (raising `Min_Available_Licenses__c` proactively prevents this). |

Operational dashboards (reports on `License_Swap_Log__c`): swaps/day, current available licenses
vs target, average idle time at deactivation, error rate.

---

## 14. Testing Strategy

- **Unit (Apex tests, ≥75% + meaningful asserts):**
  - `enforcePool` deactivates exactly the **deficit** count of longest-out eligible users and only
    when the availability gate (§6.4e) shows the org is below `Min_Available_Licenses__c`.
  - Reactivation that drops free licenses below target triggers a single swap to restore it.
  - **`effectiveLastSeen`** uses `MAX` of `Last_Activity__c`/`LastLoginDate`/`LastPasswordChangeDate`;
    a recent password change or login protects a user from deactivation.
  - **`AuthSession` protection:** a user with a live session is never deactivated (always-on).
  - **Prior-login flag:** never-logged-in user omitted when `Require_Prior_Login__c = true`;
    included (via `CreatedDate`) when false.
  - **Frequent-login:** a user with cadence ≤ `Frequent_Login_Window_Days__c` is protected;
    deadlock safeguard can override frequency-only protection when availability demands it.
  - **Internal-user only:** a non-`Standard` `UserType` is never a candidate.
  - **Availability gate:** with a mocked `UserLicense` capacity, no deactivation when free
    licenses ≥ `Min_Available_Licenses__c`; exactly `deficit` deactivations when below.
  - Exclusions (`Is_Excluded__c`) and grace period prevent deactivation.
  - Idempotency: running twice yields the same end state.
  - Config read from `License_Settings__c.getOrgDefaults()`; tests seed the org-default in context.
- **Out-of-band endpoint:** auth required (401 without token), reactivates a managed user, rejects
  non-managed identifiers, rate-limits.
- **Concurrency:** simulate two logins; assert no double-deactivation (single-flight).
- **JIT handler tests:** `Test.loadData` SAML attributes; assert inactive→active transition.
- **Negative:** missing config, disabled flag, all users excluded/session-protected/frequent.
- **UAT:** SSO reactivation in a sandbox with a real IdP; out-of-band reactivation from an external
  platform.

---

## 15. Deployment & Rollout

1. Deploy metadata: `License_Settings__c` Hierarchy Custom Setting, `License_Assignment__c`,
   `License_Swap_Log__c`, Apex service/JIT handler/schedulable, Apex REST endpoint,
   Setup Wizard LWC, permission set.
2. Seed the `License_Settings__c` org-default row with org-specific threshold, **min available
   licenses**, managed license type, and process mode (via the Setup Wizard).
3. **Enroll** current managed users by creating `License_Assignment__c` records (wizard bulk-enroll
   or Data Loader) — this is the *only* thing that makes a user managed. Internal users only.
4. Configure SSO/JIT handler in the SAML/Auth Provider settings (required — SSO is mandatory).
5. Configure the out-of-band Connected App / signing key (if `Out_Of_Band_Enabled__c`).
6. Schedule the nightly job (wizard Step 6 or anonymous Apex).
7. **Phased rollout:** start with `Dry_Run__c = true` (compute and log decisions without changing
   `IsActive`), validate decisions, then disable dry-run.
8. Monitor dashboards for one cycle before full adoption.

---

## 16. Requirements Traceability

| # | Requirement | Where addressed |
|---|-------------|-----------------|
| 1 | On each login, find users inactive ≥ configurable hours (default 6) | §4, §6.3–6.5 |
| 2 | Deactivate the single longest-out user to free a license | §6.3, §6.4, §6.5 |
| 3 | Reactivate inactive user automatically on return | §4.1, §4.3, §6.5 |
| 4 | Keep a configurable number of licenses available, efficient swaps | §5.1, §6.4e, §10 |
| 5 | Nightly scheduled deactivation (single configurable threshold) | §6.6, §7 |
| 6 | All timing & availability parameters admin-configurable | §5.1, §11 (wizard) |
| 7 | On-the-fly activation via SSO (standard login out of scope) | §3, §4.1, §4.3 |
| S1 | Consider `LastLoginDate` & `LastPasswordChangeDate` (always-on) | §6.3 |
| S2 | Omit never-logged-in users via global `Require_Prior_Login__c` | §5.1, §6.4b |
| S3 | Never touch users with a live `AuthSession` (always-on) | §4.4, §6.4c |
| S4 | Frequent-login determination, configurable window | §5.1, §6.4d, §6.5 |
| S5 | Single availability value vs real org capacity (no pool cap) | §5.1, §6.4e |
| S6 | Only internal (`Standard`) users managed | §6.4f |
| S7 | Wizard selects SSO-only / Keep-warm / both | §4.2, §11 |
| S8 | Config in org-default Hierarchy Custom Setting, single threshold | §5.1 |
| S9 | Out-of-band reactivation endpoint (any platform) | §4.3 |
| S10 | `License_Assignment__c` is the managed-user source | §5.2 |

---

## 17. Open Questions / Decisions for the Administrator

1. Process mode: **SSO-only**, **Keep-warm**, or **both**? (Drives churn vs. reclamation balance.)
2. Will you enable the **out-of-band** endpoint, and on which platform (Slack/Teams/portal/email)?
3. `Require_Prior_Login__c`: omit or include **never-logged-in** users? (Default: omit.)
4. **Frequent-login window** — 1 day or 2 days? And the lookback horizon (default 14)?
5. **Min available licenses** buffer — keep 1 free, or more headroom?
6. Which `AuthSession` `SessionType`s count as "in session" (UI only, or also API/mobile)?
7. Single license type per pool, or multiple enrolled license types?
8. Notification channel for deactivated users — email only, or Slack/Teams too?
9. Retention policy for `License_Swap_Log__c`.
10. Is **Event Monitoring** licensed (enables §4.5 `LoginEvent` detection)?
