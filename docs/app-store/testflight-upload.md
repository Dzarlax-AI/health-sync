# Uploading a build to TestFlight from the command line

It works without an App Store Connect API key (.p8): xcodebuild uses the Apple ID account saved in Xcode.

## Prerequisite

Xcode → Settings → Accounts must contain an Apple ID account with App Store Connect access for team `EMVJLWPLVL`.

If xcodebuild cannot use the account, `xcodebuild -exportArchive` exits with code 70 and the error `Failed to Use Accounts` / `Failed to find an account with App Store Connect access for team EMVJLWPLVL`.

Do not check this with the `DVTDeveloperAccountManagerAppleIDLists` key in `com.apple.dt.Xcode.plist`: in Xcode 27 it is empty even when you are signed in and uploading works.

### If the upload fails on the account

The Xcode sign-in expires over time. On 2026-12-11 an upload succeeded at 21:32, and at 22:37 it failed with `Failed to Use Accounts`, although Xcode had been open the whole time.

1. Quit Xcode completely (Cmd+Q) and open it again.
2. If Xcode asks for the Apple ID password again, the owner enters it. The agent does not enter the password and does not change account settings.
3. Check authorization with a trial upload of an already uploaded build. If authorization works, App Store Connect will reject it only because of the build number (“The bundle version must be higher…”).
4. Retry the upload.

If this does not help, the archive stays in Organizer, and the owner uploads it from there.

## ExportOptions.plist

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>EMVJLWPLVL</string>
<key>signingStyle</key><string>automatic</string>
<key>uploadSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
```

## Archive and upload

The build number (`CURRENT_PROJECT_VERSION`) must be higher than the already uploaded one, otherwise App Store Connect rejects the upload (“The bundle version must be higher…”). The archive is placed in the Organizer folder so that it can be uploaded manually if the upload fails.

```bash
V=1.2; B=7
A="$HOME/Library/Developer/Xcode/Archives/$(date +%F)/Health Sync $V ($B).xcarchive"
xcodebuild -project health-sync.xcodeproj -scheme health-sync -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$A" -allowProvisioningUpdates archive
xcodebuild -exportArchive -archivePath "$A" -exportOptionsPlist ExportOptions.plist \
  -exportPath /tmp/hs-export -allowProvisioningUpdates
```

`-allowProvisioningUpdates` is needed in both commands: without it xcodebuild does not use the Xcode accounts. Success: `Upload succeeded` and `** EXPORT SUCCEEDED **`. On error, the detailed log is in the `*.xcdistributionlogs` folder; its path is printed in the output.

History: this is how Health Sync 1.1 (1)–(5) (2026-12-08 and 2026-12-09) and Evening News 1.1 (18)–(22) were uploaded. On 2026-12-11 the upload of 1.2 (6) failed with `Failed to Use Accounts`. Until then Xcode had been running without a restart since 2026-12-06. After restarting Xcode, 1.2 (7) was uploaded this way. 1.2 (8) was uploaded after restarting Xcode and entering the password again.
