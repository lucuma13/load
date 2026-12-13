`load` is a personal script to load my frequently used apps and preferences in a new workstation.

### 🍏 macOS

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/lucuma13/load/main/src/load-mac.sh)
```

### 🪟 Windows

```powershell
& ([scriptblock]::Create((Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/lucuma13/load/main/src/load-win.ps1").Content))
```

Alternative:
```powershell
$f="$env:TEMP\load-win.ps1"; Invoke-WebRequest -Uri "https://raw.githubusercontent.com/lucuma13/load/main/src/load-win.ps1" -UseBasicParsing -OutFile $f -ErrorAction Stop; if(-not ((Get-Content $f -Raw).TrimEnd().EndsWith('# === END load-win.ps1 ==='))){throw "download incomplete - try again"}; powershell -ExecutionPolicy Bypass -File $f
```

Bare command runs the full setup. --fast applies only the quick preferences, with no installs. --dry-run and --mse are also available.

### 🐧 Linux

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/lucuma13/load/main/src/load-linux.sh)
```

### macOS 🍎

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/lucuma13/load/main/src/unload-mac.sh); unset HISTFILE; rm -f "${ZDOTDIR:-$HOME}/.zsh_history"
```

### Windows 🚪

```powershell
& ([scriptblock]::Create((Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/lucuma13/load/main/src/unload-win.ps1").Content))
```
