# Security policy

## Report a vulnerability

Report it privately, through GitHub: on this repository's page open the **Security** tab (GitHub also calls it
**Security and quality**), choose **Report a vulnerability** and fill in the form. Do not open an issue or a pull
request for it: both are public. If the button is not there, open an issue that asks for a private way to report and
says nothing about the flaw.

Say which commit you built, what an attacker needs, what they get, and the steps that show it. Take the keys, the
addresses and the passwords out of any `system.conf` or log you attach.

No response time is promised.

## What is supported

The newest commit of `main`, and nothing older: there are no releases yet, and a fix lands on `main` alone.

**A fix never reaches a running host by itself.** No host fetches updates: its owner merges `main`, rebuilds and updates
the host (`README.md`, section 6). A rebuild also takes the packages Alpine 3.24 serves that day, so their fixes reach a
host the same way.

## Out of scope, by design

- **Whoever holds the stick or the console owns the host.** The stick is not encrypted: it holds the host's private ssh
  keys, the hash of root's console password and the host's settings. At the console, the boot menu lets anyone change
  the kernel's command line.
- **Secure Boot is off.** The boot loader, systemd-boot, is unsigned, so the firmware does not check what it boots.

A way into the host that needs neither the stick nor the console, from the network or from a guest, is in scope.
