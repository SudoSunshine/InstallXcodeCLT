# Install Xcode CLT

![Shell](https://img.shields.io/badge/shell-bash-yellow.svg)
![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Version](https://img.shields.io/badge/version-1.5.0-green.svg)
![Jamf Pro](https://img.shields.io/badge/Jamf%20Pro-11.0+-orange.svg)
![macOS](https://img.shields.io/badge/macOS-13.0+-blue.svg)

Silently install the Xcode Command Line Tools from a Jamf Pro policy. No user prompt, skips Macs where CLT already works, never takes away a working Xcode, and force reinstall rolls back on failure

## Features

- **Headless install** through `softwareupdate`, so no "Install Command Line Tools?" prompt appears.
- **Skips healthy Macs.** CLT counts as installed only if its `clang` actually runs.
- **Leaves Xcode alone.** If a working full Xcode is selected, it stays selected.
- **Safe force reinstall.** The old CLT is moved aside and put back if the reinstall fails or is interrupted.
- **Easy to read in the Jamf log.** Every run ends with `RESULT: SUCCESS`, `SKIPPED` or `FAILED`.

## Requirements

- macOS 13 or later
- Internet access to Apple's software update servers
- Runs as root (Jamf policies already do)

## Setup in Jamf Pro

**1. Add the script**

1. Go to **Settings > Computer Management > Scripts** and click **New**.
2. Name it, then paste the contents of `install_xcode_clt.sh` into the **Script** tab.
3. On the **Options** tab, set the parameter labels:
   - Parameter 4: `Install Xcode CLT`
   - Parameter 5: `Force reinstall`
4. Click **Save**.

**2. Create a policy**

1. Go to **Computers > Policies** and click **New**.
2. Under **Scripts**, add the script and fill in the parameters:

| Parameter | Default | What it does |
|---|---|---|
| `$4` Install Xcode CLT | `true` | Installs CLT if it's missing or broken |
| `$5` Force reinstall | `false` | Reinstalls even if CLT already works (implies `$4`) |

   Accepted values are `true`, `false`, `yes`, `no`, `1` and `0`. Leave a parameter blank to use its default.

3. Set a trigger, such as **Recurring Check-in** or **Enrollment Complete**, and set the frequency to **Once per computer**. To retry automatically, enable **Automatically re-run policy on failure**, for example when a Mac was offline.
4. Scope it to your target computers and click **Save**.

Leave both parameters blank for normal use: the policy installs CLT where it's needed and skips Macs that already have it working.

**3. Check the result**

Open the policy logs. Each run ends with one of these lines:

- `RESULT: SUCCESS`: CLT is installed and working.
- `RESULT: SKIPPED`: nothing was requested (`$4` false and `$5` false).
- `RESULT: FAILED`: the lines above it say why.

## Run it locally

Jamf passes three values before its parameters, so pass three placeholders first:

```bash
# Install if missing
sudo ./install_xcode_clt.sh x x x

# Force a reinstall
sudo ./install_xcode_clt.sh x x x "" true
```

## Exit codes

| Code | Meaning |
|---|---|
| `0` | CLT verified, or nothing requested |
| `1` | Install failed, catalog lookup failed, bad parameter, or not root |
| `129` / `130` / `143` | Interrupted (HUP / INT / TERM) |

## Upgrading from 1.3.x or earlier

`$4` used to be **Force reinstall**. It is now **Install**, and force moved to `$5`:

- **Old `$4=true` (force):** set `$5=true` instead.
- **Old `$4=false`:** this now means "do nothing", so clear `$4` or set it to `true`.

## License

[MIT](LICENSE)
