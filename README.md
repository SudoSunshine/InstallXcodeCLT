# Install Xcode CLT

![Version](https://img.shields.io/badge/version-1.5.0-green.svg)
![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Shell](https://img.shields.io/badge/shell-bash-yellow.svg)
![macOS](https://img.shields.io/badge/macOS-13.0+-blue.svg)
![Jamf Pro](https://img.shields.io/badge/Jamf%20Pro-10.32+-orange.svg)

Silently installs the Xcode Command Line Tools (CLT) from a Jamf Pro policy. No user prompt and no logged-in user needed.

- Skips Macs where CLT already works
- Never takes away a working Xcode
- Force reinstall rolls back if it fails
- Logs a `RESULT: SUCCESS`, `SKIPPED` or `FAILED` line at the end of normal runs

## Setup

1. In Jamf Pro, add `install_xcode_clt.sh` under **Settings > Computer Management > Scripts**.
2. Add it to a policy, set the frequency to **Once per computer**, and scope it.
3. Leave the parameters blank for a normal install.

| Parameter | Default | What it does |
|---|---|---|
| `$4` Install CLT | `true` | Installs CLT if it is missing or broken |
| `$5` Force reinstall | `false` | Reinstalls even if CLT works. The old CLT is restored if the reinstall fails |

Test on a Mac (the three `x` values stand in for the first three Jamf arguments):

```bash
sudo ./install_xcode_clt.sh x x x
```

## Upgrading from 1.3.x or earlier

Force reinstall moved from `$4` to `$5`. Old policies with `$4=false` now do nothing, so clear that parameter.

## License

[MIT](LICENSE)
