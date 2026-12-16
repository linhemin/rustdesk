# RustDesk msi project

Use Visual Studio 2022 to compile this project.

This project is mainly derived from <https://github.com/MediaPortal/MediaPortal-2.git> .

## Steps

1. `python preprocess.py`, see `python preprocess.py -h` for help.
2. Build the .sln solution.

Run `msiexec /i package.msi /l*v install.log` to record the log.

## Phone microphone

The normal x64 and ARM64 MSI builds include the standard [VB-CABLE](https://www.vb-cable.com/) package from VB-Audio.
VB-CABLE is donationware. Contributions are welcome. Review [VB-Audio's distribution and professional licensing terms](https://vb-audio.com/Services/licensing.htm) before deployment.

The preprocessor downloads Pack46 or reads the ZIP specified by `RUSTDESK_VBCABLE_ARCHIVE`.
It checks the pinned SHA-256 and uses Windows SDK SignTool to verify the INF and both driver binaries against the catalog.
Builds with `--without-vb-cable`, outgoing-only clients and builds with a separate RustDesk microphone driver use a clean distribution directory without VB-CABLE.

On Windows 10 build 17763 or later the driver is selected by default. Clear the checkbox or use `INSTALLVBCABLE=0` to opt out.
Upgrades remember the choice. To add or restore a missing driver, run `msiexec /i package.msi INSTALLVBCABLE=1 REINSTALL=ALL REINSTALLMODE=amus` with the same installed MSI, or install a newer MSI with `INSTALLVBCABLE=1`.
After a restart, check for **CABLE Input** under playback and select **CABLE Output** in the recording app.
RustDesk does not change audio defaults or remove the shared device on uninstall.

Run `python -m unittest test_vb_cable` from this directory to exercise the packaging defaults.

## Usage

1. Put the custom dialog bitmaps in "Resources" directory. The supported bitmaps are `['WixUIBannerBmp', 'WixUIDialogBmp', 'WixUIExclamationIco', 'WixUIInfoIco', 'WixUINewIco', 'WixUIUpIco']`.

## Knowledge

### properties

[wix-toolset-set-custom-action-run-only-on-uninstall](https://www.advancedinstaller.com/versus/wix-toolset/wix-toolset-set-custom-action-run-only-on-uninstall.html)

| Property Name | Install | Uninstall | Change | Repair | Upgrade |
| ------ | ------ | ------ | ------ | ------ | ------ |
| Installed | False | True | True | True | True |
| REINSTALL | False | False | False | True | False |
| UPGRADINGPRODUCTCODE | False | False | False | False | True |
| REMOVE | False | True | False | False | True |

## TODOs

1. Start menu. Uninstall
1. custom options
1. Custom client.
    1. firewall and tcp allow. Outgoing
    1. Show license ?
    1. Do create service. Outgoing.

## Refs

1. [windows-installer-portal](https://learn.microsoft.com/en-us/windows/win32/Msi/windows-installer-portal)
1. [wxs](https://wixtoolset.org/docs/schema/wxs/)
1. [wxs github](https://github.com/wixtoolset/wix)
