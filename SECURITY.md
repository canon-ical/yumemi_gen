# Security Policy

## Supported versions

Security fixes are released for the latest `1.x` version of `yumemi_gen`. Please upgrade to the latest release before reporting an issue.

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub's private vulnerability reporting for this repository: open the repository's **Security** tab and choose **Report a vulnerability**. Do not open a public issue or pull request for a suspected vulnerability.

Include, where you can:

- the affected command or module and the `yumemi_gen` version;
- a description of the impact and the conditions under which it occurs;
- a minimal reproduction (a declaration, a directory layout, or a command line).

## What to expect

- We acknowledge a report within 3 business days.
- We confirm or reject the report and tell you our assessment within 10 business days.
- We aim to release a fix for a confirmed vulnerability within 30 days, and credit the reporter in the changelog unless you ask us not to.

## Scope

In scope: the generator and its commands (`yumemi_gen`, `yumemi_gen/new`, `yumemi_gen/kit`, `yumemi_gen/gear`, `yumemi_gen/migrate`) when they read or write files outside the directories you pointed them at, run commands you did not ask for, or write generated code that weakens the guarantees of the `yumemi` runtime (origin checks, cookie handling, sealed values, secrets, database isolation).

Out of scope: vulnerabilities in your own application code, in dependencies (report those upstream), and in the deployment platforms.
