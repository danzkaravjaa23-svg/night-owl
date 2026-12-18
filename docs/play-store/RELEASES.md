# Builds given to Google Play

Google Play takes every build number once and only upwards. The first one is **101** (the iPhone builds count for themselves).

| Build | Date | Source | Server | Track | What is new |
|---|---|---|---|---|---|
| - | - | - | - | - | nothing uploaded yet |

How a build is made (Windows, after the owner has made the upload key once with `android_upload_key.ps1`):

```
powershell -ExecutionPolicy Bypass -File tools\deployment\build_android.ps1 -App play -Build 101
```

The script builds from the committed source, checks the bundle and puts it into `%USERPROFILE%\NightOwlBuilds`. Add the line above in the same commit as whatever belongs to the release.
