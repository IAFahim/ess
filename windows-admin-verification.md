# Windows workstation verification

Host `admin`, fresh clone at `C:\Users\It\GitHub\ws\ess-win`. Tested source `98534ee3b29c4c236bc066f8874b590b6176a2df` with .NET SDK `10.0.404`, runtime and Native AOT compiler `10.0.15`, and StateSmith `0.22.2`. This branch adds only this report.

| Check | Command | Result | Notes |
| --- | --- | --- | --- |
| Native AOT publish | `dotnet publish src/Ess -c Release -r win-x64 -o out` | Pass | Exit 0, zero warnings. The local binary ran without an execution block. |
| Windows tests | `dotnet test tests/Ess.Tests` | Pass | 246/246 before and after adding the report, zero failed or skipped. The earlier hosted run reported 244/244 at `e1bc429`. |
| New | `out\ess.exe n` from an empty folder | Pass | Exit 0. The CLI checked the pinned `statesmith-win-x64.zip` fingerprint before unpacking, found `ss.cli.exe`, and generated `DoorLampSm.cs`, `.md`, and `.sim.html`. |
| Watch | `out\ess.exe w` | Pass | Valid save regenerated C# and advanced the local and remote Git refs and simulator. `[*] --> Off #brown` reported `no viable alternative at input ' #' at line 8 column 12`; Git refs and C# hash stayed fixed. The harness stopped the watcher. |
| Git | `out\ess.exe g` with isolated logged-out `gh`, then authenticated | Pass | Local bare remote repeat was a no-op. Logged-out save committed locally with no remote. Logged-in save created a private remote at `599710240583c9d310c15d77193daa845f02a8af`. Repeat said `Nothing new.` and kept the same SHA. |
| Offline install | `& .\install.ps1` twice with `ESS_BASE_URL=file:///C:/Users/It/GitHub/ws/ess-win/out/admin-verification/installer/dist` and temporary `ESS_INSTALL_DIR` | Pass | Created and removed two staging directories and their ZIP copies. Wrote and then replaced a byte-identical `ess.exe`. User PATH gained one entry across both runs. Restored the exact original value and type and removed the temporary install and ZIP. Process PATH and PowerShell profiles matched. |
| Windows Terminal readability | Visual inspection in Windows Terminal | Open | Redirected output was plain text without ANSI escapes. Visual inspection requires desktop interaction, which the task prohibits. |

The private synthetic fixture `IAFahim/ess-win-admin-check-e07bc29c2032` remains for verification. No Unity gate or release was part of this run.
