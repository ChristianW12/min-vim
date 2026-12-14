# Plan: `.zed/tasks.json` Support in Neovim

## Ziel
Ein eigenes, leichtgewichtiges Lua-Modul in dieser Neovim-Konfiguration (`lua/config/plugins/zed-tasks.lua` oder `lua/config/zed_tasks.lua`), das Tasks aus `.zed/tasks.json` einliest, über einen Picker auswählbar macht und direkt in Neovim ausführt – ohne externe Plugins nachinstallieren zu müssen (`telescope.nvim`, `plenary.nvim`, `nui.nvim` und `which-key.nvim` sind bereits vorhanden).

---

## Architektur & Komponenten

1. **Task-Discovery**
   - Suche ab dem Verzeichnis der aktuellen Datei bzw. dem aktuellen Working Directory aufwärts nach `.zed/tasks.json` (z. B. via `vim.fs.find(".zed/tasks.json", { upward = true })`).
   - Optional: Globale Zed-Tasks als Ergänzung mit einlesen (auf Windows z. B. unter `%APPDATA%/Zed/tasks.json`, auf Linux/macOS unter `~/.config/zed/tasks.json`).

2. **JSONC-Parsing**
   - Zed erlaubt Kommentare (`//`, `/* ... */`) und Trailing Commas in `tasks.json`.
   - Vor `vim.json.decode()` müssen Kommentare und Trailing Commas sauber entfernt werden, ohne Strings (z. B. URLs mit `//`) zu beschädigen.
   - Fehlerhafte JSON-Dateien sollen eine klare `vim.notify`-Meldung ausgeben, statt Neovim beim Start zu blockieren.

3. **Variablen-Substitution**
   - Zed-Platzhalter vor der Ausführung durch Neovim-Werte ersetzen (in `command`, `args`, `cwd` und `env`):
     - `$ZED_FILE` → Pfad zur aktuellen Datei
     - `$ZED_FILENAME` → Dateiname inkl. Endung
     - `$ZED_STEM` → Dateiname ohne Endung
     - `$ZED_DIRNAME` → Verzeichnis der aktuellen Datei
     - `$ZED_WORKTREE_ROOT` → Gefundener Projekt-Root (oder `getcwd()`)
     - `$ZED_ROW` / `$ZED_COLUMN` → Aktuelle Cursor-Position
     - `$ZED_SELECTED_TEXT` → Aktuelle Visual-Selection (falls im Visual Mode aufgerufen)

4. **Auswahl-UI**
   - Einfache Variante: `vim.ui.select` mit den `label`-Werten der Tasks.
   - Komfortable Variante: Eigener Telescope-Picker (nutzt das bereits installierte `telescope.nvim`), inkl. Vorschau von `command` und `args`.
   - Zusätzlich: Den zuletzt ausgeführten Task im Speicher behalten, um ihn per Shortcut sofort wiederholen zu können.

5. **Task-Ausführung (Runner)**
   - Ausführung in einem Neovim-Terminal-Split (unten/rechts) oder Floating Window.
   - Berücksichtigung der wichtigsten Zed-Task-Felder:
     - `command` & `args`: Befehl zusammensetzen (sauberes Quoting für Pfade mit Leerzeichen, besonders unter Windows).
     - `cwd`: Arbeitsverzeichnis vor Start setzen (Fallback: `$ZED_WORKTREE_ROOT`).
     - `env`: Umgebungsvariablen an den Job übergeben (`vim.fn.termopen(..., { env = ... })` bzw. `jobstart`).
     - `reveal` / `hide`: Optional steuern, ob das Terminal-Fenster fokussiert bleibt oder bei Erfolg automatisch schließt.
     - `use_new_terminal` / `allow_concurrent_runs`: Entscheiden, ob ein bestehender Task-Buffer wiederverwendet oder ein neuer geöffnet wird.

6. **Commands & Keymaps**
   - User-Commands bereitstellen, z. B. `:ZedTasks` (Picker öffnen) und `:ZedTaskLast` (letzten Task erneut starten).
   - Keymaps in `lua/config/keymaps.lua` oder direkt im Modul registrieren (mit `desc` für `which-key.nvim`).

---

## Vorgehensweise (Umsetzungsschritte)

1. **Modul anlegen & Discovery testen**
   - Datei unter `lua/config/plugins/zed-tasks.lua` erstellen (wird durch `init.lua` automatisch geladen).
   - Funktion zum Finden der `.zed/tasks.json` schreiben und mit einer Test-Datei prüfen.

2. **Parser implementieren**
   - Datei einlesen, JSONC-Bereinigung (Kommentare/Trailing Commas) umsetzen und mit `vim.json.decode` testen – inklusive Fehlerbehandlung bei ungültigem JSON.

3. **Variablen-Mapping bauen**
   - Mapping-Tabelle für die Zed-Variablen auf Neovim-Funktionen erstellen und Substitution auf `command`, `args`, `cwd` und `env` anwenden.

4. **Terminal-Runner umsetzen**
   - Terminal-Split öffnen, `cwd` und `env` übergeben und Befehl ausführen.
   - Auf Windows sicherstellen, dass Pfade, Backslashes und Shell-Aufrufe (`pwsh`/`cmd`) sauber funktionieren.

5. **Picker, Commands & Keymaps verdrahten**
   - Auswahlmenü (`vim.ui.select` oder Telescope) anbinden.
   - `:ZedTasks` und `:ZedTaskLast` als Commands sowie gewünschte Keymaps hinzufügen.

6. **Testen & Edge Cases absichern**
   - Prüfen bei: fehlender `.zed/tasks.json`, leerer Task-Liste, Tasks mit Leerzeichen in Pfaden, Tasks mit Umgebungsvariablen sowie Aufruf aus dem Normal- und Visual-Mode.
