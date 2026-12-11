# Загрузка сборки в TestFlight из командной строки

Работает без ключа App Store Connect API (.p8): xcodebuild берёт учётную запись Apple ID, которая сохранена в Xcode.

## Условие

В Xcode → Settings → Accounts должна быть добавлена учётная запись Apple ID с доступом к App Store Connect для команды `EMVJLWPLVL`.

Проверка без вывода адреса: в выводе должна быть хотя бы одна запись, а не пустой список `( )`.

```bash
defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists | sed -E 's/[^ ]+@[^ ]+/<apple-id>/'
```

Если список пуст, `xcodebuild -exportArchive` завершается с кодом 70 и ошибкой `Failed to Use Accounts` / `Failed to find an account with App Store Connect access for team EMVJLWPLVL`.

Список может быть пуст, даже когда в Xcode выполнен вход и Organizer загружает сборки. Открытый Xcode держит учётную запись в памяти, а xcodebuild читает её из файла настроек `~/Library/Preferences/com.apple.dt.Xcode.plist`. 11 декабря 2026 Xcode работал без перезапуска с 6 декабря, и в файле настроек список был пуст, хотя в окне Xcode вход был. Причина, по которой список в файле опустел, не установлена.

Что делать:
1. Полностью закрыть Xcode (Cmd+Q) и открыть снова.
2. Если после этого в Settings → Accounts учётной записи нет, добавить Apple ID заново. Входит владелец сам.
3. Проверить командой выше, что список не пуст, и повторить загрузку.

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

История: так загружены 1.1 (1)–(5) Health Sync (8–9 декабря 2026) и Evening News 1.1 (18)–(22). 11 декабря 2026 загрузка 1.2 (6) не прошла из-за пустого списка учётных записей в Xcode.
