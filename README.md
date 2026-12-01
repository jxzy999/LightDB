# LightDB for macOS

[简体中文](README.zh.md)

LightDB is a native macOS database client based on [TablePro v0.88.0](https://github.com/TableProApp/TablePro/tree/v0.88.0). The macOS application uses the identifier `com.zw.lightDB`. Open a SQLite file or connect to MySQL to browse tables, edit rows, and run SQL. Every local feature is available from the first launch.

- **Charts.** Run a query, select the chart view in the result pane, and choose a bar, line, area, or scatter chart.
- **Primary keys.** In the table structure editor, edit the primary key to add or remove columns, move it to other columns, or reorder a composite key. Review the generated SQL before saving. SQLite rebuilds the table in a transaction. MySQL submits a key replacement in a single ALTER TABLE statement.
- **Sync.** Choose a folder in Settings → Sync. Select the same shared folder on another Mac, including a folder in iCloud Drive if desired. The folder contains the selected connection metadata, preferences, and saved queries. Choose a folder whose users are allowed to see that information. Database passwords stay in Keychain. To transfer them to another Mac, include credentials in a password-encrypted connection export and import it on the other Mac.
- **Sharing.** Choose a shared Team Library folder for collaborative edits, or export a query or result as a `.lightdbshare` file. Recipients can preview it in LightDB. An exported file can be password protected.
- **Updates.** The app links to this fork for updates. Database services and optional third-party providers can still require their own credentials.

## Build

Follow the macOS toolchain instructions in [apple/CONTRIBUTING.md](apple/CONTRIBUTING.md). To build from a new checkout of the LightDB branch, run these commands.

```sh
git clone --single-branch --branch LightDB https://github.com/jxzy999/LightDB.git
cd LightDB
apple/scripts/download-libs.sh
apple/scripts/generate-project.sh macos
xcodebuild -project apple/TablePro.xcodeproj -scheme TablePro -configuration Debug -skipPackagePluginValidation build
```

LightDB requires an Apple silicon Mac with macOS 13 or later. Create a signed arm64 disk image with `apple/scripts/package-lightdb.sh /path/to/output`. The Developer ID Application certificate and its private key must be in the local keychain. The signing identity and development team can be overridden.

## Source and license

LightDB is an independent fork. Its macOS changes began on 2026-12-01. The application source, including the chart implementation from TablePro, remains available under [AGPL-3.0-or-later](LICENSE). See the original project's [trademark policy](TRADEMARKS.md). The other platform directories retain upstream code. The source for this build is on the [LightDB branch](https://github.com/jxzy999/LightDB/tree/LightDB).
