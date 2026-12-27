# LicenseFlow admin guide

LicenseFlow keeps a set number of Salesforce licenses free. When too few are free, it deactivates the enrolled users who have been idle longest, and reactivates them when they sign in through single sign-on (SSO).

## Before you start

You need:

- System Administrator access.
- SAML single sign-on for the users you plan to manage. A deactivated user can't get back in through the normal username and password page.

You can install and try a dry run without SSO, but you can't go live.

## 1. Install

1. Open the [GitHub Salesforce Deploy Tool](https://githubsfdeploy.herokuapp.com/).
2. Enter the LicenseFlow repository and branch, and sign in to your org. Try a sandbox first.
3. Click Deploy.

## 2. Give people access

In Setup, open **Permission Sets** and assign:

| Permission set         | Who                                  | What they can do                         |
| ---------------------- | ------------------------------------ | ---------------------------------------- |
| License Manager Admin  | You, and anyone who runs LicenseFlow | Everything                               |
| License Manager Viewer | Auditors and managers                | See the overview, users and activity log |

Assign the Admin set to yourself even if you are a System Administrator. Until you do, LicenseFlow won't appear in the App Launcher.

## 3. Follow the Setup tab

Open **LicenseFlow** from the App Launcher. The Setup tab takes you through four steps:

1. **Make sure users can get back in.** In Single Sign-On Settings, turn on Custom SAML JIT with Apex handler and choose `LicenseJitHandler`. Then deactivate a test user and sign in as them.
2. **Choose your license target.** Pick the license type, how many to keep free, and how long someone must be idle.
3. **Enroll users.** Only enrolled users can ever be deactivated.
4. **Preview and start.** Check who would be affected, then click **Start With a Dry Run**.

## 4. Go live

Leave the dry run on for a few nights and read the results under **Recent Activity**. When they look right, go to **Settings**, choose **Live** and save.

## Everyday tasks

| To                                                    | Do this                                                 |
| ----------------------------------------------------- | ------------------------------------------------------- |
| Protect someone, such as an admin or integration user | Managed Users > row menu > **Always keep active**       |
| Let someone back in now                               | Managed Users > row menu > **Reactivate now**           |
| Stop managing someone                                 | Managed Users > row menu > **Remove from LicenseFlow**  |
| See why someone was deactivated                       | Overview > **Recent Activity**, or the Activity Log tab |
| Free licenses now                                     | Overview > **Run Now**                                  |
| Pause everything                                      | Settings > Operating Mode > **Off**                     |

## Upgrade

Salesforce won't replace LicenseFlow's code while its nightly job is scheduled.

1. On **Overview**, under Nightly Job, click **Turn Off**.
2. Install the new version as in step 1.
3. Click **Turn On**.

## If something looks wrong

| You see                                                                        | Try                                                                                 |
| ------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------- |
| Empty columns, or the app is missing                                           | Assign License Manager Admin to yourself, then reload the page                      |
| "Before going live, confirm that single sign-on works"                         | Connect SSO as in step 1 of the setup, then tick the SSO box in Settings            |
| "every enrolled user was active recently, is protected or has never logged in" | Enroll more users, lower the idle hours, or allow never-logged-in users in Settings |
| An Error row in the activity log                                               | Open it: the details say which user and why                                         |
| Install fails: "This schedulable class has jobs pending or in progress"        | Turn off the nightly job first. See [Upgrade](#upgrade)                             |
| Users aren't getting the deactivation email                                    | In Setup, open **Deliverability** and check that access is set to All Email         |
