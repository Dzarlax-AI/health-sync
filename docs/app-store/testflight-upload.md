# Загрузка сборки в TestFlight из командной строки

Работает без ключа App Store Connect API (.p8): xcodebuild берёт учётную запись Apple ID, которая сохранена в Xcode.

## Условие

В Xcode → Settings → Accounts должна быть добавлена учётная запись Apple ID с доступом к App Store Connect для команды `EMVJLWPLVL`.

Если учётная запись недоступна xcodebuild, `xcodebuild -exportArchive` завершается с кодом 70 и ошибкой `Failed to Use Accounts` / `Failed to find an account with App Store Connect access for team EMVJLWPLVL`.

Ключ `DVTDeveloperAccountManagerAppleIDLists` в `com.apple.dt.Xcode.plist` по нему проверять нельзя: в Xcode 27 он пуст, даже когда вход выполнен и загрузка работает.

### Если загрузка падает на учётной записи

Вход в Xcode со временем истекает. 11 декабря 2026 загрузка прошла в 21:32, а в 22:37 упала с `Failed to Use Accounts`, хотя Xcode всё это время был открыт.

1. Полностью закрыть Xcode (Cmd+Q) и открыть снова.
2. Если Xcode заново попросит пароль Apple ID, его вводит владелец. Агент пароль не вводит и настройки учётных записей не меняет.
3. Проверить авторизацию пробной загрузкой уже загруженной сборки. Если авторизация работает, App Store Connect откажет только из-за номера сборки («The bundle version must be higher…»).
4. Повторить загрузку.

Если это не помогло, архив остаётся в Organizer, и владелец загружает его оттуда.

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

## Архив и загрузка

Номер сборки (`CURRENT_PROJECT_VERSION`) должен быть больше уже загруженного, иначе App Store Connect отклонит загрузку («The bundle version must be higher…»). Архив кладётся в папку Organizer, чтобы при неудаче его можно было загрузить вручную.

```bash
V=1.2; B=7
A="$HOME/Library/Developer/Xcode/Archives/$(date +%F)/Health Sync $V ($B).xcarchive"
xcodebuild -project health-sync.xcodeproj -scheme health-sync -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$A" -allowProvisioningUpdates archive
xcodebuild -exportArchive -archivePath "$A" -exportOptionsPlist ExportOptions.plist \
  -exportPath /tmp/hs-export -allowProvisioningUpdates
```

`-allowProvisioningUpdates` нужен в обеих командах: без него xcodebuild не обращается к учётным записям Xcode. Успех: `Upload succeeded` и `** EXPORT SUCCEEDED **`. Подробный журнал при ошибке лежит в папке `*.xcdistributionlogs`, путь к ней печатается в выводе.

История: так загружены 1.1 (1)–(5) Health Sync (8–9 декабря 2026) и Evening News 1.1 (18)–(22). 11 декабря 2026 загрузка 1.2 (6) не прошла с `Failed to Use Accounts`. Xcode до этого работал без перезапуска с 6 декабря. После перезапуска Xcode 1.2 (7) загрузилась этим способом. 1.2 (8) загрузилась после перезапуска Xcode и повторного ввода пароля.
