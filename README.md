# install xcode clt

![Shell](https://img.shields.io/badge/shell-bash-yellow.svg)
![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Version](https://img.shields.io/badge/version-1.5.0-green.svg)
![Jamf Pro](https://img.shields.io/badge/Jamf%20Pro-11.0+-orange.svg)
![macOS](https://img.shields.io/badge/macOS-13.0+-blue.svg)


Silently installs the Xcode Command Line Tools from a Jamf Pro policy. No prompt, no logged-in user needed. Never replaces a working Xcode.

## Usage

Add the script in Jamf Pro under **Settings > Computer Management > Scripts**, then add it to a policy set to **Once per computer**. Leave the parameters blank for a normal install.

| Parameter | Default | Purpose |
|---|---|---|
| `$4` Install CLT | `true` | Install CLT if missing or broken |
| `$5` Force reinstall | `false` | Reinstall even if CLT works (rolls back on failure) |

The policy log ends with `RESULT: SUCCESS`, `SKIPPED` or `FAILED`. An interrupted run (exit 129, 130 or 143) prints no result line.

Test on a Mac:

```bash
sudo ./install_xcode_clt.sh x x x
```

## Upgrading from 1.3.x or earlier

Force reinstall moved from `$4` to `$5`. Clear `$4` in old policies, or they will do nothing.

## License

[MIT](LICENSE)
