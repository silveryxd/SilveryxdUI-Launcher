# SilveryxdUI Launcher

One button for **Azeroth Survivors Reborn** + the **SilveryxdUI** addon:

**Play** → the launcher updates the addon from GitHub, then starts the game.

That's it. No installs, no accounts, no sign-ins.

## Getting started

1. **Download** this repo — the **Code → Download ZIP** button on the repo page works, no GitHub account needed (or `git clone` it).
2. **Unzip** the folder anywhere you like (Desktop is fine).
3. **Double-click `Play Azeroth Survivors`**
4. First run only: click **"Choose game folder..."** and pick your Azeroth Survivors folder (the one containing `AzerothSurvivorsGame.exe`). It is remembered afterwards, so from then on it's just: press Play.
5. **Press Play** — it updates SilveryxdUI from GitHub and starts the game.

## What's in the folder

| File | What it is |
|---|---|
| **Play Azeroth Survivors** | ← the one to double-click |
| **Launcher** | the engine behind Play (you never touch it) |
| **Troubleshoot** | the same thing with a console window (debugging only) |

## Notes

- **Offline-friendly** — if GitHub can't be reached, the launcher still starts the game with the addon you already have.
- **Won't destroy your work** — if the addon folder has local changes, the launcher leaves it exactly as found.
- **Needs:** the game installed. For auto-updates it also needs git — Git for Windows or GitHub Desktop both work (GitHub Desktop's bundled git is used automatically).
- **Troubleshoot from a terminal:**
  ```
  powershell -NoProfile -File Launcher.ps1 -SelfTest
  ```

## License

MIT — see the [LICENSE](LICENSE) file.
